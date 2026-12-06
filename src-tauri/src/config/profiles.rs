use super::{
    PrfItem, PrfOption, PrfSelected, patch_opt_field,
    prfitem::{RemoteProfileRefresh, build_profile},
};
use crate::core::notify::{Refresh, announce};
use crate::{
    core::{handle, tray::Tray},
    process::AsyncHandler,
    utils::{
        dirs::{self, PathBufExec as _},
        help,
    },
};
use anyhow::{Context as _, Result, bail};
use clash_verge_draft::Draft;
use clash_verge_logging::{Type, logging};
use clash_verge_profile::selected_nodes::{
    SelectedGroup, reconcile_selected_nodes, remaining_activations, selected_nodes_need_confirmation,
    unsettled_selections,
};
use clash_verge_profile::validate_profile_file;
pub use clash_verge_profile::{IProfilePreview, IProfiles};
use clash_verge_subscription::normalize_profile_home_url;
use clash_verge_task::retry::{RetryError, RetryPolicy, retry, retry_with_state};
use futures::FutureExt as _;
use serde_yaml_ng::Mapping;
use std::num::NonZeroUsize;
use std::{
    collections::HashMap,
    panic::AssertUnwindSafe,
    sync::OnceLock,
    time::{Duration, Instant},
};
use tauri_plugin_mihomo::models::{Proxies, ProxyType};
use tokio::{
    fs,
    sync::{oneshot, watch},
};
use tristr::alias::String;

pub(crate) static PROFILE_WRITE_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

static SELECTED_ACTIVATION: OnceLock<watch::Sender<SelectedActivation>> = OnceLock::new();

// The plugin already limits the request/response phase to 5 seconds. This outer timeout also covers
// lock acquisition, connection-pool waiting, and local-socket connection establishment.
const MIHOMO_OPERATION_TIMEOUT: Duration = Duration::from_secs(10);
const SELECTED_NODES_RECHECK_DELAY: Duration = Duration::from_secs(1);
/// Bounds retries while provider-backed groups finish loading.
const SELECTED_NODES_SETTLE_DEADLINE: Duration = Duration::from_secs(30);
/// How often a restore looks again while waiting for those groups.
const SELECTED_NODES_SETTLE_INTERVAL: Duration = Duration::from_secs(1);
/// Bounds startup waiting; remaining selections continue restoring in the background.
const SELECTED_NODES_FIRST_PASS_BUDGET: Duration = Duration::from_secs(3);

pub(crate) async fn cleanup_profile_files(files: Vec<String>) {
    let Ok(dir) = dirs::app_profiles_dir() else {
        return;
    };
    for file in files {
        let path = dir.join(file.as_str());
        if let Err(error) = path.remove_if_exists().await {
            logging!(
                warn,
                Type::Config,
                "Failed to remove deleted profile file {}: {error:#}",
                path.display()
            );
        }
    }
}

pub(crate) async fn load_profiles() -> IProfiles {
    let path = match dirs::profiles_path() {
        Ok(p) => p,
        Err(err) => {
            logging!(error, Type::Config, "failed to get profiles path: {err:#}");
            return IProfiles::default();
        }
    };

    match help::read_yaml::<IProfiles>(&path).await {
        Ok(mut profiles) => {
            let items = profiles.items.get_or_insert_with(Vec::new);
            let mut home_changed = false;
            for item in items.iter_mut() {
                if item.uid.is_none() {
                    item.uid = Some(help::get_uid("d").into());
                }
                if item.itype.as_deref() == Some("remote") {
                    item.option
                        .get_or_insert_with(PrfOption::default)
                        .allow_auto_update
                        .get_or_insert(true);
                }

                if item
                    .home
                    .as_deref()
                    .is_some_and(|home| normalize_profile_home_url(home).is_none())
                {
                    item.home = None;
                    home_changed = true;
                }
            }

            if home_changed && let Err(err) = save_profiles(&profiles).await {
                logging!(error, Type::Config, "无法保存已清理的 profiles.yaml: {err:#}");
            }
            profiles
        }
        Err(err) => {
            logging!(error, Type::Config, "failed to read profiles.yaml: {err:#}");
            IProfiles::default()
        }
    }
}

pub(crate) async fn save_profiles(profiles: &IProfiles) -> Result<()> {
    help::save_yaml(
        &dirs::profiles_path()?,
        profiles,
        Some("# Profiles Config for Clash Verge"),
    )
    .await
}

async fn append_item(profiles: &mut IProfiles, item: &mut PrfItem) -> Result<()> {
    if item.uid.is_none() {
        bail!("the uid should not be null");
    }

    if let Some(file_data) = item.file_data.take() {
        if item.file.is_none() {
            bail!("the file should not be null");
        }

        let file = item
            .file
            .clone()
            .ok_or_else(|| anyhow::anyhow!("file field is required when file_data is provided"))?;
        let path = dirs::app_profiles_dir()?.join(file.as_str());

        fs::write(&path, file_data.as_bytes())
            .await
            .with_context(|| format!("failed to write to file \"{file}\""))?;
    }

    profiles.append_item(item);
    Ok(())
}

async fn patch_item(profiles: &mut IProfiles, uid: &str, item: &PrfItem) -> Result<()> {
    if let Some(file) = &item.file {
        validate_profile_file(file)?;
    }

    let mut items = profiles.items.take().unwrap_or_default();

    for each in items.iter_mut() {
        if each.uid.as_deref() == Some(uid) {
            patch_opt_field!(each, item, itype);
            patch_opt_field!(each, item, name);
            patch_opt_field!(each, item, desc);
            patch_opt_field!(each, item, file);
            patch_opt_field!(each, item, url);
            patch_opt_field!(each, item, selected);
            patch_opt_field!(each, item, extra);
            patch_opt_field!(each, item, updated);
            patch_opt_field!(each, item, option);

            profiles.items = Some(items);
            return save_profiles(profiles).await;
        }
    }

    profiles.items = Some(items);
    bail!("failed to find the profile item \"uid:{uid}\"")
}

pub(crate) async fn current_mapping(profiles: &IProfiles) -> Result<Mapping> {
    match (profiles.current.as_ref(), profiles.items.as_ref()) {
        (Some(current), Some(items)) => {
            if let Some(item) = items.iter().find(|e| e.uid.as_ref() == Some(current)) {
                let file_path = match item.file.as_ref() {
                    Some(file) => dirs::app_profiles_dir()?.join(file.as_str()),
                    None => bail!("failed to get the file field"),
                };
                return help::read_mapping(&file_path).await;
            }
            bail!("failed to find the current profile \"uid:{current}\"");
        }
        _ => Ok(Mapping::new()),
    }
}

// These helpers serialize asynchronous operations against committed profile data.
use crate::config::Config;

pub(crate) async fn create_profile(item: &PrfItem, file_data: Option<String>) -> Result<()> {
    let item = &mut build_profile(item, file_data).await?;
    append_profile(item).await
}

/// Applies `edit` to the committed profiles; commits only when the edit succeeds.
async fn with_profiles_edit<F, Fut>(edit: F) -> Result<()>
where
    F: FnOnce(IProfiles) -> Fut + Send,
    Fut: std::future::Future<Output = Result<IProfiles>> + Send,
{
    Config::profiles()
        .await
        .with_data_modify(|profiles| async move {
            let profiles = edit(profiles).await?;
            Ok((profiles, ()))
        })
        .await
}

pub(crate) async fn append_profile(item: &mut PrfItem) -> Result<()> {
    let profiles = Config::profiles().await;
    append_to_profile_index(&profiles, item).await
}

pub(super) async fn append_to_profile_index(profiles: &Draft<IProfiles>, item: &mut PrfItem) -> Result<()> {
    profiles
        .with_data_modify(|mut profiles| async move {
            append_item(&mut profiles, item).await?;
            Ok((profiles, ()))
        })
        .await
}

pub(crate) async fn patch_profile_item(index: &str, item: &PrfItem) -> Result<()> {
    with_profiles_edit(|mut profiles| async move {
        patch_item(&mut profiles, index, item).await?;
        Ok(profiles)
    })
    .await
}

pub(crate) async fn reorder_profiles(active_id: &str, over_id: &str) -> Result<()> {
    with_profiles_edit(|mut profiles| async move {
        if profiles.reorder(active_id, over_id) {
            save_profiles(&profiles).await?;
        }
        Ok(profiles)
    })
    .await
}

pub(crate) async fn save_committed_profiles() -> Result<()> {
    with_profiles_edit(|profiles| async move { save_profiles(&profiles).await.map(|_| profiles) }).await
}

pub(crate) async fn save_remote_refresh(uid: &str, url: &str, refresh: RemoteProfileRefresh) -> Result<()> {
    with_profiles_edit(|mut profiles| async move {
        let profile = profiles.get_item_mut(uid)?;
        anyhow::ensure!(
            profile.itype.as_deref() == Some("remote") && profile.url.as_deref() == Some(url),
            "profile source changed during refresh"
        );
        profile.extra = refresh.extra;
        profile.updated = Some(refresh.updated);
        profile.home = refresh.home;
        profile.option = PrfOption::merge(profile.option.as_ref(), Some(&refresh.option));
        let file = profile
            .file
            .get_or_insert_with(|| format!("{}.yaml", help::get_uid("R")).into());
        let path = dirs::app_profiles_dir()?.join(file.as_str());
        fs::write(&path, refresh.body.as_bytes())
            .await
            .with_context(|| format!("failed to write to file \"{file}\""))?;
        save_profiles(&profiles).await?;
        Ok(profiles)
    })
    .await
}

fn selected_group<'a>(snapshot: &'a Proxies, name: &str) -> Option<SelectedGroup<'a>> {
    let group = snapshot.proxies.get(name)?;
    Some(SelectedGroup {
        members: group.all.as_deref(),
        current: group.now.as_deref(),
        selectable: matches!(
            group.proxy_type,
            ProxyType::Selector | ProxyType::URLTest | ProxyType::Fallback | ProxyType::LoadBalance
        ),
    })
}

/// Cancels restoration so it cannot overwrite a newer selection or profile snapshot.
pub(crate) fn supersede_selected_activation() {
    if let Some(inbox) = SELECTED_ACTIVATION.get() {
        inbox.send_modify(|state| state.replace(None));
    }
}

fn is_activation_current(generation: u64) -> bool {
    SELECTED_ACTIVATION
        .get()
        .is_some_and(|inbox| inbox.borrow().generation == generation)
}

async fn fetch_proxies_with_timeout() -> Result<Proxies> {
    let interval = Duration::from_millis(500);
    let attempts =
        NonZeroUsize::MIN.saturating_add((MIHOMO_OPERATION_TIMEOUT.as_millis() / interval.as_millis()) as usize + 1);
    tokio::time::timeout(
        MIHOMO_OPERATION_TIMEOUT,
        retry(RetryPolicy::fixed(attempts, interval), |_| async {
            handle::Handle::mihomo().get_proxies().await.map_err(|error| {
                logging!(debug, Type::Config, "mihomo proxies are not ready yet: {error:#}");
                RetryError::Retry(error)
            })
        }),
    )
    .await
    .context("timed out while waiting for mihomo proxies")?
    .map_err(Into::into)
}

async fn select_node_with_timeout(group_name: &str, node: &str) -> Result<()> {
    tokio::time::timeout(MIHOMO_OPERATION_TIMEOUT, async {
        handle::Handle::mihomo().select_node_for_group(group_name, node).await
    })
    .await
    .with_context(|| format!("timed out while selecting node [{node}] for group [{group_name}]"))?
    .with_context(|| format!("failed to select node [{node}] for group [{group_name}]"))
}

// mihomo lists these first in GLOBAL, so an unpicked GLOBAL starts on DIRECT.
const GLOBAL_BUILTINS: [&str; 2] = ["DIRECT", "REJECT"];

/// GLOBAL's first visible group, else its first node, while GLOBAL is still on a built-in.
fn global_exit_target(proxies: &Proxies) -> Option<&str> {
    let global = proxies.proxies.get("GLOBAL")?;
    if !global.now.as_deref().is_some_and(|now| GLOBAL_BUILTINS.contains(&now)) {
        return None;
    }
    let members = global.all.as_deref()?;
    let is_visible_group = |name: &str| {
        proxies.proxies.get(name).is_some_and(|proxy| {
            proxy.hidden != Some(true)
                && matches!(
                    proxy.proxy_type,
                    ProxyType::Selector | ProxyType::URLTest | ProxyType::Fallback | ProxyType::LoadBalance
                )
        })
    };
    members
        .iter()
        .find(|name| is_visible_group(name))
        .or_else(|| members.iter().find(|name| !GLOBAL_BUILTINS.contains(&name.as_str())))
        .map(|name| name.as_str())
}

/// Moves GLOBAL off a built-in unless the profile records any GLOBAL choice.
pub(crate) async fn leave_default_global_exit() -> Result<()> {
    leave_default_global_exit_if(|| true).await
}

async fn leave_default_global_exit_if(is_current: impl FnOnce() -> bool) -> Result<()> {
    let profiles = Config::profiles().await.data_arc();
    let has_record = profiles
        .current
        .as_ref()
        .and_then(|current| profiles.get_item(current).ok())
        .and_then(|item| item.selected.as_deref())
        .is_some_and(|selected| selected.iter().any(|item| item.name.as_deref() == Some("GLOBAL")));
    if has_record {
        return Ok(());
    }
    let snapshot = fetch_proxies_with_timeout().await?;
    let Some(target) = global_exit_target(&snapshot).filter(|_| is_current()) else {
        return Ok(());
    };
    select_node_with_timeout(&String::from("GLOBAL"), &String::from(target)).await?;
    logging!(info, Type::Config, "moved GLOBAL off its built-in default to {target}");
    Ok(())
}

async fn apply_activations(
    activations: &[(String, String)],
    completed: &mut HashMap<String, String>,
    generation: u64,
) -> Option<usize> {
    let mut activated_count = 0;
    for (group_name, node) in remaining_activations(activations, completed) {
        if !is_activation_current(generation) {
            return None;
        }
        match select_node_with_timeout(&group_name, &node).await {
            Ok(()) => {
                if !is_activation_current(generation) {
                    return None;
                }
                logging!(
                    info,
                    Type::Config,
                    "Selected node for proxy: {group_name}, node: {node}"
                );
                completed.insert(group_name, node);
                activated_count += 1;
            }
            Err(err) => logging!(error, Type::Config, "{err:#}"),
        }
        if !is_activation_current(generation) {
            return None;
        }
    }
    Some(activated_count)
}

async fn update_tray_after_activation(generation: u64) {
    if !is_activation_current(generation) {
        return;
    }
    if let Err(err) = Tray::global().update_tooltip().await {
        logging!(
            warn,
            Type::Config,
            "failed to update tray tooltip after profile switch: {err:#}"
        );
    }

    if !is_activation_current(generation) {
        return;
    }
    if let Err(err) = Tray::global().update_menu().await {
        logging!(
            warn,
            Type::Config,
            "failed to update tray menu after profile switch: {err:#}"
        );
    }
}

async fn persist_selected_update<F, Fut>(supersede: bool, edit: F) -> Result<()>
where
    F: FnOnce(IProfiles) -> Fut + Send,
    Fut: std::future::Future<Output = Result<(IProfiles, bool)>> + Send,
{
    let changed = Config::profiles().await.with_data_modify(edit).await?;
    if changed {
        if supersede {
            supersede_selected_activation();
        }
        announce(Refresh::Profiles);
    }
    Ok(())
}

fn current_item_mut(profiles: &mut IProfiles) -> Option<&mut PrfItem> {
    let current = profiles.current.clone()?;
    profiles
        .items
        .as_mut()?
        .iter_mut()
        .find(|item| item.uid.as_ref() == Some(&current))
}

/// Records a backend-made selection so the next core start restores it.
pub(crate) async fn record_selected_node(group_name: &str, node: &str) -> Result<()> {
    persist_selected_update(true, move |mut profiles| async move {
        let Some(item) = current_item_mut(&mut profiles) else {
            return Ok((profiles, false));
        };
        if !item.record_selection(group_name, node) {
            return Ok((profiles, false));
        }
        save_profiles(&profiles).await?;
        Ok((profiles, true))
    })
    .await
}

pub(crate) async fn forget_selected_node(group_name: &str) -> Result<()> {
    persist_selected_update(true, move |mut profiles| async move {
        let Some(item) = current_item_mut(&mut profiles) else {
            return Ok((profiles, false));
        };
        if !item.forget_selection(group_name) {
            return Ok((profiles, false));
        }
        save_profiles(&profiles).await?;
        Ok((profiles, true))
    })
    .await
}

async fn persist_reconciled_selected(
    profile_uid: &str,
    original_selected: &[PrfSelected],
    selected: Vec<PrfSelected>,
    generation: u64,
) -> Result<()> {
    if !is_activation_current(generation) {
        return Ok(());
    }

    persist_selected_update(false, move |mut profiles| async move {
        if !is_activation_current(generation) || profiles.current.as_deref() != Some(profile_uid) {
            return Ok((profiles, false));
        }

        let profile = profiles
            .items
            .as_mut()
            .and_then(|items| items.iter_mut().find(|item| item.uid.as_deref() == Some(profile_uid)))
            .with_context(|| format!("failed to find the profile item \"uid:{profile_uid}\""))?;
        if profile.selected.as_deref().unwrap_or(&[]) != original_selected {
            return Ok((profiles, false));
        }

        profile.selected = (!selected.is_empty()).then_some(selected);
        save_profiles(&profiles).await?;
        Ok((profiles, true))
    })
    .await
}

/// Retries selections while provider-backed groups finish loading.
async fn settle_pending_selections(selected: &[PrfSelected], completed: &mut HashMap<String, String>, generation: u64) {
    let deadline = Instant::now() + SELECTED_NODES_SETTLE_DEADLINE;
    let attempts = NonZeroUsize::MIN.saturating_add(
        (SELECTED_NODES_SETTLE_DEADLINE.as_millis() / SELECTED_NODES_SETTLE_INTERVAL.as_millis()) as usize,
    );
    tokio::time::sleep(SELECTED_NODES_SETTLE_INTERVAL).await;
    let _ = retry_with_state(
        RetryPolicy::fixed(attempts, SELECTED_NODES_SETTLE_INTERVAL),
        (selected, completed, generation, deadline),
        |state, _| {
            Box::pin(async move {
                let (selected, completed, generation, deadline) = state;
                if !is_activation_current(*generation) {
                    return Ok(());
                }
                let Ok(snapshot) = fetch_proxies_with_timeout().await else {
                    return if Instant::now() >= *deadline {
                        Ok(())
                    } else {
                        Err(RetryError::Retry(()))
                    };
                };
                if !is_activation_current(*generation) {
                    return Ok(());
                }
                let pending = unsettled_selections(selected, &snapshot, selected_group);
                if pending.is_empty() {
                    return Ok(());
                }
                if Instant::now() >= *deadline {
                    logging!(
                        warn,
                        Type::Config,
                        "gave up putting back {} selected node(s) the core never loaded: {}",
                        pending.len(),
                        pending.iter().map(String::as_str).collect::<Vec<_>>().join(", ")
                    );
                    return Ok(());
                }
                let plan = reconcile_selected_nodes(selected, None, &snapshot, selected_group);
                if apply_activations(&plan.activations, completed, *generation)
                    .await
                    .is_none()
                {
                    return Ok(());
                }
                if is_activation_current(*generation) {
                    announce(Refresh::Clash);
                }
                Err(RetryError::Retry(()))
            })
        },
    )
    .await;
}

async fn activate_selected_nodes_worker(
    profile_uid: String,
    selected: Vec<PrfSelected>,
    generation: u64,
    request: ActivationRequest,
) -> Result<()> {
    let first_snapshot = fetch_proxies_with_timeout().await?;
    if !is_activation_current(generation) {
        return Ok(());
    }

    let needs_confirmation = selected_nodes_need_confirmation(&selected, &first_snapshot, selected_group);
    let immediate_plan = reconcile_selected_nodes(&selected, None, &first_snapshot, selected_group);
    logging!(
        debug,
        Type::Config,
        "immediate selected nodes activation plan: {immediate_plan:?}"
    );

    let mut completed_activations = HashMap::new();
    if apply_activations(&immediate_plan.activations, &mut completed_activations, generation)
        .await
        .is_none()
    {
        return Ok(());
    }

    if is_activation_current(generation) {
        announce(Refresh::Clash);
    }

    let plan = if needs_confirmation {
        tokio::time::sleep(SELECTED_NODES_RECHECK_DELAY).await;
        if !is_activation_current(generation) {
            return Ok(());
        }
        let second_snapshot = fetch_proxies_with_timeout().await?;
        if !is_activation_current(generation) {
            return Ok(());
        }
        let confirmed_plan =
            reconcile_selected_nodes(&selected, Some(&first_snapshot), &second_snapshot, selected_group);
        logging!(
            debug,
            Type::Config,
            "confirmed selected nodes activation plan: {confirmed_plan:?}"
        );
        let Some(confirmed_activated_count) =
            apply_activations(&confirmed_plan.activations, &mut completed_activations, generation).await
        else {
            return Ok(());
        };
        if confirmed_activated_count > 0 && is_activation_current(generation) {
            announce(Refresh::Clash);
        }
        confirmed_plan
    } else {
        immediate_plan
    };
    if !is_activation_current(generation) {
        return Ok(());
    }

    if let ActivationRequest::Restore(first_pass) = request {
        // Remaining selections depend on provider loading and continue in the background.
        let _ = first_pass.send(());
        settle_pending_selections(&selected, &mut completed_activations, generation).await;
        return Ok(());
    }

    if plan.repaired_count > 0 && is_activation_current(generation) {
        logging!(
            info,
            Type::Config,
            "repairing {} invalid selected node record(s) for profile {profile_uid}",
            plan.repaired_count
        );
        persist_reconciled_selected(&profile_uid, &selected, plan.selected, generation).await?;
    }

    Ok(())
}

enum ActivationRequest {
    /// Prune records after a fully loaded profile switch.
    Prune,
    /// Preserve records at startup and release the first-pass waiter on early exit.
    Restore(oneshot::Sender<()>),
}

#[derive(Default)]
struct SelectedActivation {
    generation: u64,
    pending: Option<ActivationRequest>,
}

impl SelectedActivation {
    fn replace(&mut self, request: Option<ActivationRequest>) {
        self.generation = self.generation.wrapping_add(1);
        self.pending = request;
    }
}

pub(crate) fn activate_selected_nodes() {
    submit_selected_activation(ActivationRequest::Prune);
}

/// Restores available selections before the system proxy points at the core, then retries the rest.
pub(crate) async fn restore_selected_nodes() {
    let (first_pass, done) = oneshot::channel();
    submit_selected_activation(ActivationRequest::Restore(first_pass));
    if tokio::time::timeout(SELECTED_NODES_FIRST_PASS_BUDGET, done)
        .await
        .is_err()
    {
        logging!(
            warn,
            Type::Config,
            "starting without having put the selected nodes back yet; still trying"
        );
    }
}

fn submit_selected_activation(request: ActivationRequest) {
    logging!(debug, Type::Config, "starting activating selected nodes");
    let inbox = SELECTED_ACTIVATION.get_or_init(|| {
        let (inbox, changes) = watch::channel(SelectedActivation::default());
        let worker_inbox = inbox.clone();
        AsyncHandler::spawn(move || run_selected_activation(worker_inbox, changes));
        inbox
    });
    inbox.send_modify(|state| state.replace(Some(request)));
}

async fn run_selected_activation(
    inbox: watch::Sender<SelectedActivation>,
    mut changes: watch::Receiver<SelectedActivation>,
) {
    while changes.changed().await.is_ok() {
        let mut activation = None;
        inbox.send_if_modified(|state| {
            activation = state.pending.take().map(|request| (state.generation, request));
            // Taking the request leaves the active generation unchanged.
            false
        });
        if let Some((generation, request)) = activation
            && AssertUnwindSafe(activate_selected_request(generation, request))
                .catch_unwind()
                .await
                .is_err()
        {
            logging!(error, Type::Config, "selected nodes activation panicked");
        }
    }
}

async fn activate_selected_request(generation: u64, request: ActivationRequest) {
    if !is_activation_current(generation) {
        return;
    }

    let result = async {
        // A draft may be a profile switch that has not passed validation yet.
        let profiles = Config::profiles().await.data_arc();
        let current = profiles.current.clone().context("no current profile running")?;
        let selected = profiles
            .get_item(&current)
            .context("failed to get current profile")?
            .selected
            .clone()
            .unwrap_or_default();

        if Config::clash().await.latest_arc().get_mode().as_deref() == Some("global")
            && is_activation_current(generation)
            && let Err(err) = leave_default_global_exit_if(|| is_activation_current(generation)).await
        {
            logging!(warn, Type::Config, "failed to move GLOBAL off its default: {err:#}");
        }

        if !is_activation_current(generation) {
            return Ok(());
        }
        if selected.is_empty() {
            announce(Refresh::Clash);
            return Ok(());
        }
        activate_selected_nodes_worker(current, selected, generation, request).await
    }
    .await;

    if is_activation_current(generation) {
        if let Err(err) = result {
            logging!(error, Type::Config, "failed to activate selected nodes: {err:#}");
            // The profile itself is already active even if node restoration failed.
            announce(Refresh::Clash);
        }
        update_tray_after_activation(generation).await;
        logging!(debug, Type::Config, "activating selected nodes done!");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tauri_plugin_mihomo::models::Proxy;

    fn proxies(groups: Vec<(&str, &[&str], Option<&str>)>) -> Proxies {
        Proxies {
            proxies: groups
                .into_iter()
                .map(|(name, all, now)| {
                    (
                        name.to_owned(),
                        Proxy {
                            name: name.to_owned(),
                            all: Some(all.iter().map(|node| (*node).to_owned()).collect()),
                            now: now.map(str::to_owned),
                            proxy_type: ProxyType::Selector,
                            ..Proxy::default()
                        },
                    )
                })
                .collect::<HashMap<_, _>>(),
        }
    }

    #[test]
    fn replacement_releases_a_pending_first_pass_and_invalidates_its_generation() {
        let mut activation = SelectedActivation::default();
        let (first_pass, mut done) = oneshot::channel();
        activation.replace(Some(ActivationRequest::Restore(first_pass)));
        let generation = activation.generation;

        activation.replace(None);

        assert_ne!(activation.generation, generation);
        assert!(matches!(done.try_recv(), Err(oneshot::error::TryRecvError::Closed)));
    }

    #[test]
    fn selected_group_follows_the_core_proxy_fields() {
        let mut proxies = proxies(vec![("group", &["Node A"], Some("Node A"))]);
        for selectable_type in [
            ProxyType::Selector,
            ProxyType::URLTest,
            ProxyType::Fallback,
            ProxyType::LoadBalance,
        ] {
            proxies.proxies.get_mut("group").unwrap().proxy_type = selectable_type;
            assert!(selected_group(&proxies, "group").unwrap().selectable);
        }
        proxies.proxies.get_mut("group").unwrap().proxy_type = ProxyType::Direct;
        assert!(
            !selected_group(&proxies, "group").unwrap().selectable,
            "a plain proxy is not a group"
        );
        let group = proxies.proxies.get("group").unwrap();
        let selected = selected_group(&proxies, "group").unwrap();
        assert_eq!(selected.members, group.all.as_deref());
        assert_eq!(selected.current, group.now.as_deref());
        proxies.proxies.insert(
            "bare".to_owned(),
            Proxy {
                name: "bare".to_owned(),
                ..Proxy::default()
            },
        );
        let bare = selected_group(&proxies, "bare").unwrap();
        assert_eq!((bare.members, bare.current), (None, None));
        assert!(selected_group(&proxies, "missing").is_none());
    }
}
