use super::CmdResult;
use crate::{
    cmd::StringifyErr as _,
    config::{Config, mihomo_yaml},
};
use anyhow::{Context as _, anyhow};
use std::collections::HashMap;
use tauri_plugin_mihomo::models::{Rule, RuleType};
use tristr::alias::String;

#[derive(serde::Serialize, specta::Type)]
#[serde(rename_all = "camelCase")]
pub struct RuntimeSummary {
    mixed_port: Option<f64>,
    mode: Option<std::string::String>,
}

impl From<&serde_yaml_ng::Mapping> for RuntimeSummary {
    fn from(config: &serde_yaml_ng::Mapping) -> Self {
        Self {
            mixed_port: config.get("mixed-port").and_then(|value| value.as_f64()),
            mode: config.get("mode").and_then(|value| value.as_str()).map(str::to_owned),
        }
    }
}

#[tauri::command]
#[specta::specta]
pub async fn get_runtime_summary() -> Option<RuntimeSummary> {
    Config::runtime()
        .await
        .latest_arc()
        .config
        .as_ref()
        .map(RuntimeSummary::from)
}

#[derive(serde::Serialize, specta::Type)]
#[serde(rename_all = "camelCase")]
pub struct RuleSummary {
    total: usize,
    counts: HashMap<std::string::String, usize>,
    match_target: Option<std::string::String>,
}

impl From<Vec<Rule>> for RuleSummary {
    fn from(rules: Vec<Rule>) -> Self {
        let total = rules.len();
        let mut counts = HashMap::new();
        let mut match_target = None;
        for rule in rules {
            if match_target.is_none() && rule.rule_type == RuleType::Match {
                match_target = Some(rule.proxy.clone());
            }
            *counts.entry(rule.proxy).or_default() += 1;
        }
        Self {
            total,
            counts,
            match_target,
        }
    }
}

#[tauri::command]
#[specta::specta]
pub async fn get_rule_summary() -> CmdResult<RuleSummary> {
    let rules = crate::core::handle::Handle::mihomo()
        .get_rules()
        .await
        .stringify_err()?;
    Ok(RuleSummary::from(rules.rules))
}

#[tauri::command]
#[specta::specta]
pub async fn get_runtime_config() -> CmdResult<Option<crate::ipc::YamlMapping>> {
    Ok(Config::runtime()
        .await
        .latest_arc()
        .config
        .clone()
        .map(crate::ipc::YamlMapping))
}

#[tauri::command]
#[specta::specta]
pub async fn get_runtime_yaml() -> CmdResult<std::string::String> {
    let runtime = Config::runtime().await;
    let runtime = runtime.latest_arc();

    let config = runtime.config.as_ref();
    config
        .ok_or_else(|| anyhow!("failed to parse config to yaml file"))
        .and_then(|config| mihomo_yaml::serialize_for_export(config).context("failed to convert config to yaml"))
        .stringify_err()
}

#[tauri::command]
#[specta::specta]
pub async fn get_runtime_logs() -> CmdResult<RuntimeLogs> {
    Ok(RuntimeLogs(Config::runtime().await.latest_arc().chain_logs.clone()))
}

#[derive(serde::Serialize, specta::Type)]
#[serde(transparent)]
pub struct RuntimeLogs(HashMap<String, Vec<(String, String)>>);

#[tauri::command]
#[specta::specta]
pub fn take_discarded_keys_notice() -> Option<std::string::String> {
    crate::enhance::take_discarded_keys_notice().map(Into::into)
}
