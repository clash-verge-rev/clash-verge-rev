use super::{CmdResult, CommandFailure};
use crate::{cmd::StringifyErr as _, config::Config, core::handle::Handle};
use clash_verge_proxy_view::ProxyViewV1;

fn selection_error(error: anyhow::Error) -> CommandFailure {
    if error.is::<crate::feat::UnavailableChainNode>() {
        CommandFailure::coded("PROXY_CHAIN_UNAVAILABLE", error)
    } else {
        CommandFailure::plain(error)
    }
}

#[tauri::command]
#[specta::specta]
pub async fn set_proxy_chain(
    profile_uid: String,
    group_names: Vec<tristr::alias::String>,
    action: crate::feat::ChainAction,
) -> CmdResult<Vec<tristr::alias::String>> {
    crate::feat::set_proxy_chain(&profile_uid, &group_names, action)
        .await
        .map_err(selection_error)
}

#[tauri::command]
#[specta::specta]
pub async fn switch_proxy_node(group_name: String, proxy_name: String, unfix: bool) -> CmdResult<()> {
    crate::feat::switch_proxy_node(&group_name, &proxy_name, unfix)
        .await
        .map_err(selection_error)
}

#[tauri::command]
#[specta::specta]
pub async fn get_proxy_view() -> CmdResult<ProxyViewV1> {
    let runtime = Config::runtime().await.latest_snapshot();
    let mihomo = Handle::mihomo();
    crate::feat::proxy_view::load_proxy_view(
        runtime.config.as_ref(),
        crate::feat::selectable_proxies(),
        mihomo.get_proxy_providers(),
    )
    .await
    .stringify_err()
}
