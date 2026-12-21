use super::profile::ProxySwitch;
use crate::{
    config::{
        Config, PrfSelected,
        profiles::{restore_selected_nodes, save_profiles},
    },
    core::{
        CoreManager,
        handle::Handle,
        notify::{Refresh, announce},
    },
    enhance::proxy_chain::PREFIX,
};
use anyhow::{Context as _, Result, ensure};
use clash_verge_profile::ProxyChain;
use tauri_plugin_mihomo::models::{Proxies, Proxy, ProxyType};
use tristr::alias::String;

#[derive(serde::Deserialize, specta::Type)]
#[serde(rename_all = "camelCase")]
pub enum ChainAction {
    Connect(Vec<String>),
    Disconnect,
    Delete,
    ClearUnused,
    #[serde(skip)]
    Pick(Option<String>),
}

#[derive(Debug)]
pub(crate) struct UnavailableChainNode(String);

impl std::fmt::Display for UnavailableChainNode {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Proxy unavailable: {}", self.0)
    }
}

// Saved chains remain selectable in the app and tray without adding idle hops to Mihomo.
pub(crate) async fn selectable_proxies() -> tauri_plugin_mihomo::Result<Proxies> {
    let mut snapshot = Handle::mihomo().get_proxies().await?;
    let profiles = Config::profiles().await.committed_snapshot();
    if let Some(item) = profiles.current.as_ref().and_then(|uid| profiles.get_item(uid).ok()) {
        for (name, chain) in &item.proxy_chains {
            if let Some(group) = snapshot.proxies.get_mut(name.as_str())
                && matches!(group.proxy_type, ProxyType::Selector | ProxyType::URLTest)
                && let Some(members) = &mut group.all
            {
                let exit = chain.name.as_str();
                if let Some(index) = members.iter().position(|member| member == exit) {
                    members[..=index].rotate_right(1);
                } else {
                    members.insert(0, exit.to_owned());
                }
                snapshot.proxies.entry(exit.to_owned()).or_insert_with(|| Proxy {
                    name: exit.to_owned(),
                    proxy_type: ProxyType::Unknown("Chain".into()),
                    ..Default::default()
                });
            }
        }
    }
    Ok(snapshot)
}

pub(super) async fn chain_selection(group: &str, node: &str, unfix: bool) -> Option<(String, ChainAction)> {
    let profiles = Config::profiles().await.committed_snapshot();
    let uid = profiles.current.as_ref()?;
    let item = profiles.get_item(uid).ok()?;
    let chain = item.proxy_chains.get(group)?;
    let action = if node == chain.name.as_str() && !unfix {
        ChainAction::Connect(chain.nodes.clone())
    } else if item.selected_chains().any(|(name, _)| name == group) {
        ChainAction::Pick((!unfix).then(|| node.into()))
    } else {
        return None;
    };
    Some((uid.clone(), action))
}

async fn connect(group: &str, nodes: &[String], live: &Proxy, previous: Option<String>) -> Result<ProxyChain> {
    ensure!(nodes.len() >= 2, "A chain needs at least two nodes");
    ensure!(
        matches!(live.proxy_type, ProxyType::Selector | ProxyType::URLTest),
        "Proxy group is not selectable"
    );
    let members = live.all.as_ref().context("Proxy group unavailable")?;
    let runtime = Config::runtime().await.committed_snapshot();
    let proxies = runtime
        .config
        .as_ref()
        .and_then(|config| config.get("proxies"))
        .and_then(|nodes| nodes.as_sequence())
        .context("No proxy nodes")?;
    for node in nodes {
        ensure!(
            !node.starts_with(PREFIX)
                && members.iter().any(|member| member == node.as_str())
                && proxies
                    .iter()
                    .any(|p| p.get("name").and_then(|n| n.as_str()) == Some(node.as_str())),
            UnavailableChainNode(node.clone())
        );
    }
    let path = nodes.iter().map(|node| node.as_str()).collect::<Vec<_>>().join(" → ");
    Ok(ProxyChain {
        name: format!("{PREFIX}{path} 〔{group}〕").into(),
        nodes: nodes.to_vec(),
        previous,
    })
}

pub(super) async fn apply_proxy_chain(
    uid: &str,
    groups: &[String],
    action: ChainAction,
    parent: Option<&str>,
) -> Result<ProxySwitch> {
    let profiles = Config::profiles().await;
    let (guard, mut change) = profiles
        .try_update_committed::<_, _, _, anyhow::Error>(|mut candidate| async move {
            ensure!(candidate.current.as_deref() == Some(uid), "The active profile changed");
            let original = candidate.clone();
            let item = candidate.get_item_mut(uid)?;
            let snapshot = Handle::mihomo().get_proxies().await?;
            let mut change = ProxySwitch::default();
            let mut changes = Vec::new();
            let follow = parent
                .zip(groups.first())
                .map(|(parent, child)| (String::from(parent), ChainAction::Pick(Some(child.clone()))));
            for (group, action) in groups
                .iter()
                .map(|group| (group, &action))
                .chain(follow.as_ref().map(|(group, pick)| (group, pick)))
            {
                let live = snapshot.proxies.get(group.as_str());
                let current = live.and_then(|proxy| match proxy.proxy_type {
                    ProxyType::URLTest => proxy.fixed.as_deref().filter(|name| !name.is_empty()),
                    _ => proxy.now.as_deref(),
                });
                let saved = item.proxy_chains.get(group);
                let active =
                    saved.is_some_and(|chain| live.and_then(|proxy| proxy.now.as_deref()) == Some(chain.name.as_str()));
                let previous = if active {
                    saved.and_then(|chain| chain.previous.clone())
                } else {
                    current.map(String::from)
                };
                let target = match action {
                    ChainAction::Connect(nodes) => {
                        let chain = connect(group, nodes, live.context("Proxy group unavailable")?, previous).await?;
                        let name = chain.name.clone();
                        item.proxy_chains.insert(group.clone(), chain);
                        Some(name)
                    }
                    ChainAction::Pick(node) => node.clone(),
                    ChainAction::Disconnect | ChainAction::Delete | ChainAction::ClearUnused => {
                        if saved.is_none() {
                            continue;
                        }
                        let selected = item.selected_chains().any(|(name, _)| name == group.as_str());
                        if matches!(action, ChainAction::ClearUnused) && active {
                            continue;
                        }
                        if !matches!(action, ChainAction::Disconnect) {
                            item.proxy_chains.remove(group);
                            change.deleted.push(group.clone());
                        }
                        if !active && !selected {
                            continue;
                        }
                        // A subscription refresh may have removed the old selection. Let the group use its default.
                        previous.filter(|node| {
                            live.and_then(|group| group.all.as_ref())
                                .is_some_and(|members| members.iter().any(|member| member == node.as_str()))
                        })
                    }
                };
                let selections = item.selected.get_or_insert_default();
                selections.retain(|pick| pick.name.as_ref() != Some(group));
                if let Some(node) = &target {
                    selections.push(PrfSelected {
                        name: Some(group.clone()),
                        now: Some(node.clone()),
                    });
                }
                if let Some(proxy) = live {
                    if let Some(now) = &proxy.now
                        && target.as_deref() != Some(now.as_str())
                    {
                        change.stale_proxies.push((group.to_string(), now.clone()));
                    }
                    changes.push((group.clone(), target));
                }
            }
            if changes.is_empty() {
                save_profiles(&candidate).await?;
                return Ok((candidate, (None, change)));
            }
            let guard = CoreManager::global()
                .update_config_forced_with_profiles(&candidate, &original, &changes)
                .await?
                .map_err(|outcome| anyhow::anyhow!("{outcome}"))?;
            Ok((candidate, (Some(guard), change)))
        })
        .await?;
    change.reloaded = guard.is_some();
    if change.reloaded {
        restore_selected_nodes().await;
    }
    drop(guard);
    announce(Refresh::Profiles);
    Ok(change)
}
