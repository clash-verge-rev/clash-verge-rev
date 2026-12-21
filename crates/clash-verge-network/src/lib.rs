use anyhow::{Context as _, Result};
use base64::{Engine as _, engine::general_purpose};
use reqwest::{
    Client, Proxy, StatusCode, Url,
    header::{HeaderMap, HeaderValue, USER_AGENT},
};
use std::{string::String, sync::Arc, time::Duration};

const MAX_TEXT_BYTES: usize = 8 * 1024 * 1024;

#[derive(Debug)]
pub struct HttpResponse {
    status: StatusCode,
    headers: HeaderMap,
    body: String,
}

impl HttpResponse {
    const fn new(status: StatusCode, headers: HeaderMap, body: String) -> Self {
        Self { status, headers, body }
    }

    pub const fn status(&self) -> StatusCode {
        self.status
    }

    pub const fn headers(&self) -> &HeaderMap {
        &self.headers
    }

    pub fn text(&self) -> &str {
        &self.body
    }
}

#[derive(Debug, Clone, Copy)]
enum TlsRootMode {
    PlatformVerifier,
    StaticWebpkiRoots,
}

#[derive(Debug, Clone)]
pub struct NetworkClientBuilder {
    proxy_url: Option<String>,
    user_agent: Option<String>,
    timeout_secs: Option<u64>,
    accept_invalid_certs: bool,
}

impl NetworkClientBuilder {
    pub const fn new() -> Self {
        Self {
            proxy_url: None,
            user_agent: None,
            timeout_secs: None,
            accept_invalid_certs: false,
        }
    }

    pub fn proxy(mut self, proxy_url: Option<String>) -> Self {
        self.proxy_url = proxy_url;
        self
    }

    pub fn user_agent(mut self, user_agent: Option<String>) -> Self {
        self.user_agent = user_agent;
        self
    }

    pub const fn timeout_secs(mut self, timeout_secs: Option<u64>) -> Self {
        self.timeout_secs = timeout_secs;
        self
    }

    pub const fn accept_invalid_certs(mut self, accept_invalid_certs: bool) -> Self {
        self.accept_invalid_certs = accept_invalid_certs;
        self
    }

    pub fn build(self) -> Result<NetworkClient> {
        let mut default_headers = HeaderMap::new();
        if let Some(user_agent) = self.user_agent {
            default_headers.insert(USER_AGENT, HeaderValue::from_str(user_agent.as_str())?);
        }

        Ok(NetworkClient {
            proxy_url: self.proxy_url,
            default_headers,
            timeout_secs: self.timeout_secs,
            accept_invalid_certs: self.accept_invalid_certs,
        })
    }
}

impl Default for NetworkClientBuilder {
    fn default() -> Self {
        Self::new()
    }
}

#[derive(Debug, Clone)]
pub struct NetworkClient {
    proxy_url: Option<String>,
    default_headers: HeaderMap,
    timeout_secs: Option<u64>,
    accept_invalid_certs: bool,
}

impl NetworkClient {
    pub const fn builder() -> NetworkClientBuilder {
        NetworkClientBuilder::new()
    }

    fn build_client(&self, tls_root_mode: TlsRootMode) -> Result<Client> {
        let mut builder = Client::builder()
            .tls_backend_rustls()
            .redirect(reqwest::redirect::Policy::limited(10))
            .tcp_keepalive(Duration::from_secs(60))
            .pool_max_idle_per_host(0)
            .pool_idle_timeout(None);

        if matches!(tls_root_mode, TlsRootMode::StaticWebpkiRoots) {
            builder = builder.tls_backend_preconfigured(Self::build_static_webpki_tls_config()?);
        }

        if let Some(proxy_url) = &self.proxy_url {
            builder = builder.proxy(Proxy::all(proxy_url.as_str())?);
        } else {
            builder = builder.no_proxy();
        }

        builder = builder.default_headers(self.default_headers.clone());

        if self.accept_invalid_certs {
            builder = builder
                .danger_accept_invalid_certs(true)
                .danger_accept_invalid_hostnames(true);
        }

        if let Some(secs) = self.timeout_secs {
            builder = builder
                .timeout(Duration::from_secs(secs))
                .connect_timeout(Duration::from_secs(secs.min(30)));
        }

        Ok(builder.build()?)
    }

    fn build_static_webpki_tls_config() -> Result<rustls::ClientConfig> {
        let mut config = build_webpki_rooted_tls_config()?;
        config.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];
        Ok(config)
    }

    fn should_retry_with_static_webpki_roots(err: &anyhow::Error) -> bool {
        if Self::error_chain_matches(err, Self::is_legacy_tls_protocol_error) {
            return false;
        }

        if Self::error_chain_matches(err, |error| {
            let msg = error.to_string().to_ascii_lowercase();
            [
                "expired",
                "not yet valid",
                "notvalidbefore",
                "notvalidafter",
                "hostname",
                "dns name",
                "dnsname",
                "common name",
            ]
            .iter()
            .any(|keyword| msg.contains(keyword))
        }) {
            return false;
        }

        Self::error_chain_matches(err, |error| {
            let msg = error.to_string().to_ascii_lowercase();
            msg.contains("certificate")
                && ["issuer", "unknownissuer", "unknown issuer", "root", "chain"]
                    .iter()
                    .any(|keyword| msg.contains(keyword))
        })
    }

    fn context_reqwest_error(err: reqwest::Error, context: &'static str) -> anyhow::Error {
        let legacy_tls = Self::is_legacy_tls_protocol_error(&err);
        let err = anyhow::Error::new(err).context(context);

        if legacy_tls {
            err.context("Remote server uses legacy TLS; only TLS 1.2/1.3 is supported. TLS 1.0/1.1 is insecure")
        } else {
            err
        }
    }

    fn is_legacy_tls_protocol_error(err: &(dyn std::error::Error + 'static)) -> bool {
        let mut current = Some(err);
        while let Some(error) = current {
            if error.downcast_ref::<reqwest::Error>().is_none() {
                let detail = format!("{error:#?}").to_ascii_lowercase();
                if detail.contains("protocolversion") || detail.contains("protocol version") {
                    return true;
                }
            }
            current = error.source();
        }

        false
    }

    fn error_chain_matches<F>(err: &anyhow::Error, mut predicate: F) -> bool
    where
        F: FnMut(&(dyn std::error::Error + 'static)) -> bool,
    {
        if let Some(reqwest_error) = err
            .chain()
            .find(|error| error.downcast_ref::<reqwest::Error>().is_some())
        {
            Self::source_chain_matches(reqwest_error.source(), &mut predicate)
        } else {
            predicate(err.root_cause())
        }
    }

    fn source_chain_matches<F>(mut source: Option<&(dyn std::error::Error + 'static)>, predicate: &mut F) -> bool
    where
        F: FnMut(&(dyn std::error::Error + 'static)) -> bool,
    {
        while let Some(error) = source {
            if predicate(error) {
                return true;
            }
            source = error.source();
        }
        false
    }

    fn combine_fallback_errors(platform: anyhow::Error, fallback: anyhow::Error) -> anyhow::Error {
        #[derive(Debug)]
        struct FallbackError {
            platform: anyhow::Error,
            fallback: anyhow::Error,
        }

        impl std::fmt::Display for FallbackError {
            fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                write!(
                    formatter,
                    "static webpki roots fallback failed after platform TLS verifier failed: {:#}",
                    self.fallback
                )
            }
        }

        impl std::error::Error for FallbackError {
            fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
                Some(self.platform.as_ref())
            }
        }

        anyhow::Error::new(FallbackError { platform, fallback })
    }

    async fn request_with_static_webpki_fallback<T, F, Fut>(&self, mut request: F) -> Result<T>
    where
        F: FnMut(TlsRootMode) -> Fut,
        Fut: std::future::Future<Output = Result<T>>,
    {
        match request(TlsRootMode::PlatformVerifier).await {
            Ok(value) => Ok(value),
            Err(err) if !self.accept_invalid_certs && Self::should_retry_with_static_webpki_roots(&err) => {
                request(TlsRootMode::StaticWebpkiRoots)
                    .await
                    .map_err(|fallback_err| Self::combine_fallback_errors(err, fallback_err))
            }
            Err(err) => Err(err),
        }
    }

    async fn get_with_tls_mode(&self, url: &str, tls_root_mode: TlsRootMode) -> Result<HttpResponse> {
        let mut parsed = Url::parse(url)?;
        let mut extra_headers = HeaderMap::new();

        if !parsed.username().is_empty() {
            let username = percent_encoding::percent_decode_str(parsed.username())
                .decode_utf8_lossy()
                .into_owned();
            let password = percent_encoding::percent_decode_str(parsed.password().unwrap_or_default())
                .decode_utf8_lossy()
                .into_owned();
            let encoded = general_purpose::STANDARD.encode(format!("{username}:{password}"));
            extra_headers.insert("Authorization", HeaderValue::from_str(&format!("Basic {encoded}"))?);
        }

        parsed.set_username("").ok();
        parsed.set_password(None).ok();

        let client = self.build_client(tls_root_mode)?;
        let response = client
            .get(parsed)
            .headers(extra_headers)
            .send()
            .await
            .map_err(|e| Self::context_reqwest_error(e, "Request failed"))?;

        let response: http::Response<reqwest::Body> = response.into();
        let response = reqwest::Response::from(
            response.map(|body| reqwest::Body::wrap(http_body_util::Limited::new(body, MAX_TEXT_BYTES))),
        );
        let status = response.status();
        let headers = response.headers().to_owned();
        let body = response
            .text()
            .await
            .map_err(|e| Self::context_reqwest_error(e, "Failed to read response body"))?;

        Ok(HttpResponse::new(status, headers, body))
    }

    pub async fn get(&self, url: &str) -> Result<HttpResponse> {
        self.request_with_static_webpki_fallback(|tls_root_mode| self.get_with_tls_mode(url, tls_root_mode))
            .await
    }

    async fn get_bytes_with_tls_mode(
        &self,
        url: &str,
        stall_secs: u64,
        max_bytes: usize,
        on_chunk: &(dyn Fn(usize, Option<u64>) + Sync),
        tls_root_mode: TlsRootMode,
    ) -> Result<Vec<u8>> {
        let client = self.build_client(tls_root_mode)?;
        let stall = Duration::from_secs(stall_secs);
        let stalled = || format!("no data received for {stall_secs} s");

        let mut response = tokio::time::timeout(stall, client.get(url).send())
            .await
            .with_context(stalled)?
            .map_err(|e| Self::context_reqwest_error(e, "Request failed"))?;

        let status = response.status();
        if !status.is_success() {
            anyhow::bail!("request failed with status {status}");
        }

        let content_length = response.content_length();
        let mut body = Vec::new();
        while let Some(chunk) = tokio::time::timeout(stall, response.chunk())
            .await
            .with_context(stalled)?
            .map_err(|e| Self::context_reqwest_error(e, "Failed to read response body"))?
        {
            if body.len() + chunk.len() > max_bytes {
                anyhow::bail!("response exceeded the {max_bytes} byte limit");
            }
            body.extend_from_slice(&chunk);
            on_chunk(chunk.len(), content_length);
        }

        Ok(body)
    }

    pub async fn get_bytes(
        &self,
        url: &str,
        stall_secs: u64,
        max_bytes: usize,
        on_chunk: &(dyn Fn(usize, Option<u64>) + Sync),
    ) -> Result<Vec<u8>> {
        self.request_with_static_webpki_fallback(|tls_root_mode| {
            self.get_bytes_with_tls_mode(url, stall_secs, max_bytes, on_chunk, tls_root_mode)
        })
        .await
    }
}

/// Builds a rustls client configuration using the static webpki root set.
///
/// ALPN stays unset for raw TLS connectors. HTTP clients add h2 and HTTP/1.1
/// themselves because reqwest needs to advertise those protocols.
pub fn build_webpki_rooted_tls_config() -> Result<rustls::ClientConfig> {
    let root_store = rustls::RootCertStore::from_iter(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    Ok(
        rustls::ClientConfig::builder_with_provider(Arc::new(rustls::crypto::aws_lc_rs::default_provider()))
            .with_safe_default_protocol_versions()?
            .with_root_certificates(root_store)
            .with_no_client_auth(),
    )
}

#[cfg(test)]
#[path = "../tests/unit/mod.rs"]
mod tests;
