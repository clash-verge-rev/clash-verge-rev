use anyhow::{Result, ensure};
use percent_encoding::{NON_ALPHANUMERIC, utf8_percent_encode};
use reqwest::{Method, StatusCode};
use std::time::Duration;
use tauri_plugin_mihomo::{Mihomo, models::ProxyDelay};

const CONTROLLER_TIMEOUT_GRACE: Duration = Duration::from_secs(5);

pub(crate) async fn measure_proxy_delay(
    mihomo: &Mihomo,
    proxy_name: &str,
    test_url: &str,
    timeout: u32,
    provider_name: Option<&str>,
) -> Result<u32> {
    let proxy = utf8_percent_encode(proxy_name, NON_ALPHANUMERIC);
    let path = if let Some(provider_name) = provider_name {
        let provider = utf8_percent_encode(provider_name, NON_ALPHANUMERIC);
        format!("/providers/proxies/{provider}/{proxy}/healthcheck")
    } else {
        format!("/proxies/{proxy}/delay")
    };

    // Use the current controller transport and leave time for Mihomo's timeout response.
    let request = mihomo
        .load_ctx()
        .build_request(Method::GET, &path)?
        .query(&[("url", test_url), ("timeout", &timeout.to_string())])
        .timeout(Duration::from_millis(u64::from(timeout)) + CONTROLLER_TIMEOUT_GRACE);
    let response = request.send().await?;
    let status = response.status();
    if status == StatusCode::GATEWAY_TIMEOUT {
        return Ok(0);
    }
    ensure!(status.is_success(), "Proxy latency request failed with HTTP {status}");
    Ok(response.json::<ProxyDelay>().await?.delay)
}
