mod chain;
pub(crate) mod proxy_chain;
mod tailscale;

pub(crate) use self::chain::invalidate_chain_item;
use self::chain::load_chain_item;
use crate::core::handle::Handle;
use crate::core::notify::NoticeStatus;
use crate::utils::dirs;
use crate::{
    config::{Config, IProfiles, IVerge, PrfItem, profiles::current_mapping},
    constants,
};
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
    let clash = Config::clash().await;
    let clash_arc = clash.latest_arc();
    let clash_config = clash_arc.0.clone();
    drop(clash_arc);
    drop(clash);

    let verge = Config::verge().await;

    let verge_arc = verge.latest_arc();
    let IVerge {
        ref enable_tun_mode,
        ref enable_builtin_enhanced,
        ref verge_socks_enabled,
        ref verge_http_enabled,
        ref enable_external_controller,
        ..
    } = **verge_arc;
    let enable_external_controller = enable_external_controller.unwrap_or(false);
    let dns_settings = verge_arc.dns_settings_for(profile_uid);
    let tailscale = verge_arc.tailscale.clone().filter(|settings| settings.enabled);

    let (enable_tun, enable_builtin, socks_enabled, http_enabled) = (
        enable_tun_mode.unwrap_or(false),
        enable_builtin_enhanced.unwrap_or(true),
        verge_socks_enabled.unwrap_or(false),
        verge_http_enabled.unwrap_or(false),
    );

    #[cfg(not(target_os = "windows"))]
    let redir_enabled = verge_arc.verge_redir_enabled.unwrap_or(false);

    #[cfg(target_os = "linux")]
    let tproxy_enabled = verge_arc.verge_tproxy_enabled.unwrap_or(false);

    drop(verge_arc);
    drop(verge);

    ConfigValues {
        render: RenderSettings {
            compute_prepend_end: tailscale.is_some(),
            clash_config,
            enable_tun,
            enable_builtin,
            socks_enabled,
            http_enabled,
            enable_external_controller,
            #[cfg(not(target_os = "windows"))]
            redir_enabled,
            #[cfg(target_os = "linux")]
            tproxy_enabled,
        },
        dns_settings,
        tailscale,
    }
}

async fn collect_profile_items(profiles: &IProfiles) -> Result<RenderProfile> {
    let current_profile_uid = match profiles.current.clone() {
        Some(uid) => uid,
        None => return Ok(RenderProfile::default()),
    };

    let current = current_mapping(profiles)
        .await
        .with_context(|| format!("failed to read current profile \"{current_profile_uid}\""))?;

    let current_item = match profiles.get_item(&current_profile_uid) {
        Ok(item) => item,
        Err(err) => {
            return Err(err).with_context(|| format!("failed to get current profile \"{current_profile_uid}\""));
        }
    };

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

    Ok(RenderProfile::new(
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

    let dns_path = dirs::app_home_dir().ok()?.join(constants::files::DNS_CONFIG);
    if !dns_path.exists() {
        return None;
    }
    let yaml = fs::read_to_string(&dns_path).await.ok()?;
    serde_yaml_ng::from_str(&yaml).ok()
}

/// Returns the enhanced profile, its original keys, script logs, and DNS override decision.
pub async fn render_runtime_config(
    profiles: &IProfiles,
) -> Result<(Mapping, HashSet<String>, HashMap<String, ResultLog>, DnsOverrideState)> {
    let profile_uid = profiles.current.as_deref().unwrap_or_default();
    let settings = get_config_values(profile_uid).await;
    let profile = collect_profile_items(profiles).await?;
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

    Ok((config, exists_keys, logs, dns_override))
}
