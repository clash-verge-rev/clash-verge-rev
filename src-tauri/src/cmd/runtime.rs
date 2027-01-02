use super::CmdResult;
use crate::{
    cmd::StringifyErr as _,
    config::{Config, mihomo_yaml},
};
use anyhow::{Context as _, anyhow};
use std::collections::HashMap;
use tristr::alias::String;

#[tauri::command]
#[specta::specta]
pub async fn get_runtime_config() -> CmdResult<Option<crate::ipc::YamlMapping>> {
    Ok(Config::runtime()
        .await
        .latest_snapshot()
        .config
        .clone()
        .map(crate::ipc::YamlMapping))
}

#[tauri::command]
#[specta::specta]
pub async fn get_runtime_yaml() -> CmdResult<std::string::String> {
    let runtime = Config::runtime().await;
    let runtime = runtime.latest_snapshot();

    let config = runtime.config.as_ref();
    config
        .ok_or_else(|| anyhow!("failed to parse config to yaml file"))
        .and_then(|config| mihomo_yaml::serialize_for_export(config).context("failed to convert config to yaml"))
        .stringify_err()
}

#[tauri::command]
#[specta::specta]
pub async fn get_runtime_logs() -> CmdResult<RuntimeLogs> {
    Ok(RuntimeLogs(
        Config::runtime().await.latest_snapshot().chain_logs.clone(),
    ))
}

#[derive(serde::Serialize, specta::Type)]
#[serde(transparent)]
pub struct RuntimeLogs(HashMap<String, Vec<(String, String)>>);

#[tauri::command]
#[specta::specta]
pub fn take_discarded_keys_notice() -> Option<std::string::String> {
    crate::enhance::take_discarded_keys_notice().map(Into::into)
}
