use super::CmdResult;
use crate::{cmd::StringifyErr as _, config::Config, core::handle::Handle};
use clash_verge_proxy_view::ProxyViewV1;

/// Merges one selection pair into fresh backend state to avoid stale-list overwrites.
#[tauri::command]
#[specta::specta]
pub async fn record_selected_node(group_name: String, node: String) -> CmdResult<()> {
    crate::config::profiles::record_selected_node(&group_name, &node)
        .await
        .stringify_err()
}

#[tauri::command]
#[specta::specta]
pub async fn switch_proxy_node(group_name: String, proxy_name: String, unfix: bool) -> CmdResult<()> {
    crate::feat::switch_proxy_node(&group_name, &proxy_name, unfix)
        .await
        .stringify_err()
}

#[tauri::command]
#[specta::specta]
pub async fn get_proxy_view() -> CmdResult<ProxyViewV1> {
    let runtime = Config::runtime().await.latest_arc();
    let mihomo = Handle::mihomo();
    crate::feat::proxy_view::load_proxy_view(
        runtime.config.as_ref(),
        mihomo.get_proxies(),
        mihomo.get_proxy_providers(),
    )
    .await
    .stringify_err()
}

#[tauri::command]
#[specta::specta]
pub async fn measure_proxy_delay(
    proxy_name: String,
    test_url: String,
    timeout: u32,
    provider_name: Option<String>,
) -> CmdResult<u32> {
    crate::feat::proxy_delay::measure_proxy_delay(
        Handle::mihomo(),
        &proxy_name,
        &test_url,
        timeout,
        provider_name.as_deref(),
    )
    .await
    .stringify_err()
}
