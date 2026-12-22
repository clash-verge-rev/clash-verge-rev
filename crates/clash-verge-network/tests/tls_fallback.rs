use clash_verge_network::NetworkClient;
use rcgen::{CertificateParams, DistinguishedName, DnType, KeyPair};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use std::{io, sync::Arc};
use tokio::{io::AsyncWriteExt as _, net::TcpListener};
use tokio_rustls::{
    TlsAcceptor,
    rustls::{self, ServerConfig},
};

async fn self_signed_tls_server() -> io::Result<(String, tokio::task::JoinHandle<()>)> {
    let mut params =
        CertificateParams::new(vec!["localhost".to_owned()]).map_err(|error| io::Error::other(error.to_string()))?;
    let mut distinguished_name = DistinguishedName::new();
    distinguished_name.push(DnType::CommonName, "clash-verge-network test");
    params.distinguished_name = distinguished_name;
    let key_pair = KeyPair::generate().map_err(|error| io::Error::other(error.to_string()))?;
    let certificate = params
        .self_signed(&key_pair)
        .map_err(|error| io::Error::other(error.to_string()))?;

    let server_config = ServerConfig::builder_with_provider(Arc::new(rustls::crypto::aws_lc_rs::default_provider()))
        .with_safe_default_protocol_versions()
        .map_err(|error| io::Error::other(error.to_string()))?
        .with_no_client_auth()
        .with_single_cert(
            vec![CertificateDer::from(certificate.der().to_vec())],
            PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(key_pair.serialize_der())),
        )
        .map_err(|error| io::Error::other(error.to_string()))?;
    let acceptor = TlsAcceptor::from(Arc::new(server_config));
    let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
    let address = listener.local_addr()?;
    // Keep accepting so a static-root retry also reaches a real handshake.
    let task = tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            let Ok(mut stream) = acceptor.accept(stream).await else {
                continue;
            };
            let _ = stream
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
                .await;
        }
    });

    Ok((format!("https://{address}/certificate/root"), task))
}

#[tokio::test]
#[ignore = "requires a local TLS listener"]
async fn real_tls_handshake_preserves_certificate_failure() {
    let (url, server) = self_signed_tls_server().await.expect("start TLS server");
    let result = NetworkClient::builder()
        .build()
        .expect("build network client")
        .get(&url)
        .await;
    server.abort();

    let error = result.expect_err("self-signed certificate should fail verification");
    let message = format!("{error:#}").to_ascii_lowercase();
    let certificate_failures = message.matches("invalid peer certificate").count();
    // Linux's platform verifier reports UnknownIssuer, which retries with static roots by design.
    if cfg!(target_os = "linux") {
        assert!(
            message.contains("static webpki roots fallback failed") && certificate_failures >= 2,
            "both verifiers should report the certificate failure: {message}"
        );
    } else {
        assert!(
            certificate_failures > 0 && message.contains("not trusted"),
            "missing certificate details in real TLS error: {message}"
        );
        assert!(!message.contains("static webpki roots fallback failed"));
    }
}
