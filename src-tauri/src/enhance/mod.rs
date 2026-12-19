mod chain;
pub(crate) mod proxy_chain;
mod tailscale;

pub(crate) use self::chain::invalidate_chain_item;
use self::chain::load_chain_item;
use crate::config::{Config, IProfiles, PrfItem, profiles::current_mapping};
use crate::core::handle::Handle;
use crate::core::notify::NoticeStatus;
use crate::utils::dirs;
use anyhow::{Context as _, Result};
use clash_verge_config_render::{
    ChainItem, RenderChain, RenderProfile, RenderSettings, RenderedConfig, ResultLog, render,
};
use clash_verge_dns_policy::{DnsOverrideState, ProfileDnsSettings, dns_override_source};
use parking_lot::Mutex;
use serde_yaml_ng::Mapping;
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use tokio::fs;
use tristr::alias::String;

struct ConfigValues {
    render: RenderSettings,
    dns_settings: ProfileDnsSettings,
    tailscale: Option<crate::config::tailscale::TailscaleSettings>,
}

async fn load_optional_item(item: Option<&PrfItem>) -> Option<Arc<ChainItem>> {
    load_chain_item(item?).await
}

async fn get_config_values(profile_uid: &str) -> ConfigValues {
    let clash_config = Config::clash().await.latest_snapshot().0.clone();
    let verge = Config::verge().await.latest_snapshot();
    let tailscale = verge.tailscale.as_ref().filter(|settings| settings.enabled).cloned();

    ConfigValues {
        render: RenderSettings {
            compute_prepend_end: tailscale.is_some(),
            clash_config,
            enable_tun: verge.enable_tun_mode.unwrap_or(false),
            enable_builtin: verge.enable_builtin_enhanced.unwrap_or(true),
            socks_enabled: verge.verge_socks_enabled.unwrap_or(false),
            http_enabled: verge.verge_http_enabled.unwrap_or(false),
            enable_external_controller: verge.enable_external_controller.unwrap_or(false),
            #[cfg(not(target_os = "windows"))]
            redir_enabled: verge.verge_redir_enabled.unwrap_or(false),
            #[cfg(target_os = "linux")]
            tproxy_enabled: verge.verge_tproxy_enabled.unwrap_or(false),
        },
        dns_settings: verge.dns_settings_for(profile_uid),
        tailscale,
    }
}

async fn collect_profile_items(profiles: &IProfiles) -> Result<(RenderProfile, bool)> {
    let Some(current_profile_uid) = profiles.current.as_deref() else {
        return Ok((RenderProfile::default(), false));
    };

    let current = current_mapping(profiles)
        .await
        .with_context(|| format!("failed to read current profile \"{current_profile_uid}\""))?;

    let current_item = profiles
        .get_item(current_profile_uid)
        .with_context(|| format!("failed to get current profile \"{current_profile_uid}\""))?;

    let [merge_uid, script_uid, rules_uid, proxies_uid, groups_uid] = current_item.chain_refs();

    let name = current_item.name.clone().unwrap_or_default();

    let (merge_item, script_item, rules_item, proxies_item, groups_item, global_merge, global_script) = tokio::join!(
        load_optional_item(profiles.get_item(merge_uid).ok()),
        load_optional_item(profiles.get_item(script_uid).ok()),
        load_optional_item(profiles.get_item(rules_uid).ok()),
        load_optional_item(profiles.get_item(proxies_uid).ok()),
        load_optional_item(profiles.get_item(groups_uid).ok()),
        load_optional_item(profiles.get_item("Merge").ok()),
        load_optional_item(profiles.get_item("Script").ok()),
    );

    let loaded = merge_item.is_some()
        && script_item.is_some()
        && global_merge.is_some()
        && global_script.is_some()
        && (rules_item.is_some() || current_item.current_rules().is_none())
        && (proxies_item.is_some() || current_item.current_proxies().is_none())
        && (groups_item.is_some() || current_item.current_groups().is_none());
    Ok((
        RenderProfile::new(
            current,
            name,
            RenderChain {
                merge_item,
                script_item,
                rules_item,
                proxies_item,
                groups_item,
                global_merge,
                global_script,
            },
        ),
        loaded,
    ))
}

struct DiscardedKeysNotice {
    pending: Option<String>,
    last: Vec<String>,
}

static DISCARDED_KEYS_NOTICE: Mutex<DiscardedKeysNotice> = Mutex::new(DiscardedKeysNotice {
    pending: None,
    last: Vec::new(),
});

pub(crate) fn take_discarded_keys_notice() -> Option<String> {
    DISCARDED_KEYS_NOTICE.lock().pending.take()
}

/// One notice per distinct set, so regenerations with unchanged extensions stay quiet.
fn notify_discarded_keys(keys: Vec<String>) {
    let mut notice = DISCARDED_KEYS_NOTICE.lock();
    if notice.last == keys {
        return;
    }
    let should_notify = !keys.is_empty();
    if should_notify {
        notice.pending = Some(keys.join(", ").into());
    }
    notice.last = keys;
    drop(notice);

    if should_notify {
        Handle::notice(NoticeStatus::EnhanceDiscardedKeys, "");
    }
}

async fn read_dns_settings(enabled: bool) -> Option<Mapping> {
    if !enabled {
        return None;
    }

    let dns_path = dirs::dns_config_path().ok()?;
    if !dns_path.exists() {
        return None;
    }
    let yaml = fs::read_to_string(&dns_path).await.ok()?;
    serde_yaml_ng::from_str(&yaml).ok()
}

pub async fn render_runtime_config(
    profiles: &IProfiles,
) -> Result<(
    Mapping,
    HashSet<String>,
    HashMap<String, ResultLog>,
    DnsOverrideState,
    bool,
)> {
    let profile_uid = profiles.current.as_deref().unwrap_or_default();
    let settings = get_config_values(profile_uid).await;
    let (profile, loaded) = collect_profile_items(profiles).await?;
    let dns_override = DnsOverrideState::new(
        profile_uid,
        dns_override_source(profile_uid, &profile.config)?,
        settings.dns_settings,
    );
    let dns_config = read_dns_settings(dns_override.enabled()).await;
    let RenderedConfig {
        mut config,
        prepend_end,
        exists_keys,
        logs,
        discarded_keys,
    } = render(
        profile,
        settings.render,
        dns_config,
        clash_verge_profile_script::execute,
    )
    .await;
    if let Ok(item) = profiles.get_item(profile_uid) {
        proxy_chain::apply(&mut config, item);
    }
    if let Some(network) = settings.tailscale {
        tailscale::apply(&mut config, &network, prepend_end)?;
    }
    notify_discarded_keys(discarded_keys);

    Ok((config, exists_keys, logs, dns_override, loaded))
}
