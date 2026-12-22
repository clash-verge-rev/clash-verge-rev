use super::*;
use std::{
    io::{Read as _, Write as _},
    net::TcpListener,
    sync::{
        Arc, Mutex,
        atomic::{AtomicUsize, Ordering},
    },
    thread::JoinHandle,
    time::Duration,
};

fn response_server(body: Vec<u8>, status: &str) -> (String, JoinHandle<Vec<u8>>) {
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind test server");
    let address = listener.local_addr().expect("read test server address");
    let status = status.to_owned();
    let handle = std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().expect("accept test request");
        let mut request = Vec::new();
        let mut chunk = [0; 1024];
        loop {
            let read = stream.read(&mut chunk).expect("read test request");
            request.extend_from_slice(&chunk[..read]);
            if request.windows(4).any(|window| window == b"\r\n\r\n") {
                break;
            }
        }

        write!(
            stream,
            "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            body.len()
        )
        .expect("write test response headers");
        stream.write_all(&body).expect("write test response body");
        request
    });

    (format!("http://{address}/profile"), handle)
}

#[test]
fn builder_preserves_explicit_policy() {
    let client = NetworkClient::builder()
        .proxy(Some("http://127.0.0.1:7890".into()))
        .user_agent(Some("test-agent".into()))
        .timeout_secs(Some(20))
        .accept_invalid_certs(true)
        .build()
        .expect("policy should build");

    assert_eq!(client.proxy_url.as_deref(), Some("http://127.0.0.1:7890"));
    assert_eq!(client.timeout_secs, Some(20));
    assert!(client.accept_invalid_certs);
}

#[tokio::test]
#[ignore = "requires a local HTTP listener"]
async fn get_preserves_response_metadata_and_moves_url_credentials_to_basic_auth() {
    let (url, server) = response_server(b"ok".to_vec(), "200 OK");
    let response = NetworkClient::builder()
        .user_agent(None)
        .proxy(None)
        .build()
        .expect("build client")
        .get(&url.replace("http://", "http://user:p%40ss@"))
        .await
        .expect("request should succeed");
    let request = std::string::String::from_utf8(server.join().expect("join test server")).expect("utf8 request");

    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(response.text(), "ok");
    assert!(request.to_ascii_lowercase().contains("authorization: basic"));
    assert!(request.contains("dXNlcjpwQHNz"));
    assert!(request.starts_with("GET /profile HTTP/1.1"));
}

#[tokio::test]
#[ignore = "requires a local HTTP listener"]
async fn get_rejects_text_bodies_over_the_limit() {
    let (url, server) = response_server(vec![b'x'; MAX_TEXT_BYTES + 1], "200 OK");
    let result = NetworkClient::builder().build().expect("build client").get(&url).await;
    server.join().expect("join test server");

    assert!(result.is_err());
}

#[tokio::test]
#[ignore = "requires a local HTTP listener"]
async fn get_bytes_reports_progress_and_rejects_bodies_over_the_limit() {
    let (url, server) = response_server(b"abc".to_vec(), "200 OK");
    let progress = Arc::new(Mutex::new(Vec::new()));
    let observed_progress = Arc::clone(&progress);
    let body = NetworkClient::builder()
        .build()
        .expect("build client")
        .get_bytes(&url, 5, 10, &move |size, total| {
            observed_progress.lock().expect("lock progress").push((size, total));
        })
        .await
        .expect("download should succeed");
    server.join().expect("join test server");

    assert_eq!(body, b"abc");
    assert_eq!(*progress.lock().expect("lock progress"), vec![(3, Some(3))]);

    let (url, server) = response_server(b"abc".to_vec(), "200 OK");
    let result = NetworkClient::builder()
        .build()
        .expect("build client")
        .get_bytes(&url, 5, 2, &|_, _| {})
        .await;
    server.join().expect("join test server");

    assert!(result.is_err());
}

#[tokio::test]
#[ignore = "requires a local HTTP listener"]
async fn get_bytes_rejects_non_success_statuses() {
    let (url, server) = response_server(Vec::new(), "500 Internal Server Error");
    let result = NetworkClient::builder()
        .build()
        .expect("build client")
        .get_bytes(&url, 5, 10, &|_, _| {})
        .await;
    server.join().expect("join test server");

    assert!(result.is_err());
}

#[test]
fn legacy_tls_errors_do_not_use_static_root_fallback() {
    let error = anyhow::anyhow!("tls protocol version is unsupported");
    assert!(!NetworkClient::should_retry_with_static_webpki_roots(&error));
}

#[test]
fn certificate_errors_use_static_root_fallback() {
    let error = anyhow::anyhow!("certificate verifier rejected the issuer");
    assert!(NetworkClient::should_retry_with_static_webpki_roots(&error));
}

#[test]
fn only_issuer_and_chain_errors_use_static_root_fallback() {
    assert!(NetworkClient::should_retry_with_static_webpki_roots(&anyhow::anyhow!(
        "certificate unknown issuer"
    )));
    assert!(NetworkClient::should_retry_with_static_webpki_roots(&anyhow::anyhow!(
        "certificate chain could not build to a trusted root"
    )));
    assert!(!NetworkClient::should_retry_with_static_webpki_roots(&anyhow::anyhow!(
        "tls handshake eof"
    )));
    assert!(!NetworkClient::should_retry_with_static_webpki_roots(&anyhow::anyhow!(
        "certificate hostname mismatch"
    )));
    assert!(!NetworkClient::should_retry_with_static_webpki_roots(&anyhow::anyhow!(
        "certificate expired"
    )));
}

#[test]
fn expiry_and_hostname_errors_never_use_static_root_fallback() {
    assert!(!NetworkClient::should_retry_with_static_webpki_roots(&anyhow::anyhow!(
        "certificate expired: issuer unknown"
    )));
    assert!(!NetworkClient::should_retry_with_static_webpki_roots(&anyhow::anyhow!(
        "certificate hostname mismatch: issuer unknown"
    )));
}

#[test]
fn outer_url_context_does_not_suppress_issuer_fallback() {
    let error = anyhow::anyhow!("certificate unknown issuer")
        .context("request failed for https://example.test/protocolversion");

    assert!(NetworkClient::should_retry_with_static_webpki_roots(&error));
}

#[tokio::test]
async fn fallback_error_keeps_platform_error_in_the_error_chain() {
    #[derive(Debug)]
    struct TestError(&'static str);

    impl std::fmt::Display for TestError {
        fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            formatter.write_str(self.0)
        }
    }

    impl std::error::Error for TestError {}

    let client = NetworkClient::builder().build().expect("build client");
    let result: Result<(), _> = client
        .request_with_static_webpki_fallback(|mode| async move {
            match mode {
                TlsRootMode::PlatformVerifier => Err(anyhow::Error::new(TestError(
                    "certificate unknown issuer: platform verifier failed",
                ))
                .context("platform request wrapper")),
                TlsRootMode::StaticWebpkiRoots => {
                    Err(anyhow::Error::new(TestError("static roots failed")).context("fallback request wrapper"))
                }
            }
        })
        .await;

    let error = result.expect_err("both requests should fail");
    assert!(error.chain().any(|source| {
        source
            .downcast_ref::<TestError>()
            .is_some_and(|error| error.0 == "certificate unknown issuer: platform verifier failed")
    }));
    assert!(error.to_string().contains("fallback request wrapper"));
    assert!(error.to_string().contains("static roots failed"));
}

#[tokio::test]
#[allow(clippy::excessive_nesting)]
#[ignore = "requires a local HTTP listener"]
async fn transport_url_text_does_not_trigger_fallback_or_legacy_wording() {
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind test server");
    listener.set_nonblocking(true).expect("set nonblocking");
    let address = listener.local_addr().expect("read test server address");
    let connections = Arc::new(AtomicUsize::new(0));
    let observed_connections = Arc::clone(&connections);
    let server = std::thread::spawn(move || {
        let mut deadline = std::time::Instant::now() + Duration::from_secs(2);
        while std::time::Instant::now() < deadline && observed_connections.load(Ordering::Relaxed) < 2 {
            let Ok((_, _)) = listener.accept() else {
                std::thread::sleep(Duration::from_millis(10));
                continue;
            };
            observed_connections.fetch_add(1, Ordering::Relaxed);
            deadline = std::time::Instant::now() + Duration::from_millis(200);
        }
    });

    let url = format!("http://{address}/certificate/root/protocolversion");
    let result = NetworkClient::builder().build().expect("build client").get(&url).await;
    server.join().expect("join test server");

    assert!(result.is_err());
    assert_eq!(connections.load(Ordering::Relaxed), 1);
    assert!(
        !result
            .expect_err("request should fail")
            .to_string()
            .contains("Remote server uses legacy TLS")
    );
}
