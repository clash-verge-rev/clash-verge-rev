use super::{
    PrfItem, PrfOption, PrfSelected,
    prfitem::{build_companion, build_profile},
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
    NodeActivation, SelectedGroup, SelectionEdit, SelectionEvidence, reconcile_selected_nodes,
    selected_nodes_need_confirmation, unsettled_selections,
};
pub use clash_verge_profile::{IProfilePreview, IProfiles};
use clash_verge_profile::{ProfilePatchChanges, RemoteProfileRefresh};
use clash_verge_subscription::normalize_profile_home_url;
use clash_verge_task::retry::{RetryError, RetryPolicy, retry, retry_with_state};
use futures::FutureExt as _;
use serde_yaml_ng::Mapping;
use std::num::NonZeroUsize;
use std::{
    collections::{HashMap, HashSet},
    panic::AssertUnwindSafe,
    path::{Path, PathBuf},
    sync::{Arc, OnceLock},
    time::{Duration, Instant},
};
use tauri_plugin_mihomo::models::{Proxies, ProxyType};
use tokio::{
    fs,
    io::AsyncWriteExt as _,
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
            let changes = profiles.apply_load_defaults(
                || help::get_uid("d").into(),
                |home| normalize_profile_home_url(home).is_some(),
            );
            if changes.invalid_home_removed
                && let Err(err) = save_profiles(&profiles).await
            {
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
    save_profiles_at(&dirs::profiles_path()?, profiles).await
}

async fn save_profiles_at(path: &Path, profiles: &IProfiles) -> Result<()> {
    help::save_yaml(path, profiles, Some("# Profiles Config for Clash Verge")).await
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
    persist_new_profile(build_profile(item, file_data).await?).await
}

/// Applies `edit` to the committed profiles; commits only when the edit succeeds.
async fn with_profiles_edit<F, Fut>(edit: F) -> Result<()>
where
    F: FnOnce(IProfiles) -> Fut + Send,
    Fut: std::future::Future<Output = Result<IProfiles>> + Send,
{
    Config::profiles()
        .await
        .try_update_committed(|profiles| async move {
            let profiles = edit(profiles).await?;
            Ok((profiles, ()))
        })
        .await
}

pub(crate) async fn persist_new_profile(item: PrfItem) -> Result<()> {
    let _write = PROFILE_WRITE_LOCK.lock().await;
    let profiles = Config::profiles().await;
    persist_new_profile_at(&profiles, item, &dirs::app_profiles_dir()?, &dirs::profiles_path()?).await
}

async fn persist_new_profile_at(
    profiles: &Draft<IProfiles>,
    mut item: PrfItem,
    dir: &Path,
    index: &Path,
) -> Result<()> {
    let mut items = item
        .option
        .get_or_insert_default()
        .prepare_missing_companions(build_companion);
    items.push(item);
    profiles
        .try_update_committed(|mut candidate| async move {
            let created = stage_new_items(&mut candidate, dir, items).await?;
            save_profiles_at(index, &candidate).await?;
            created.commit();
            Ok((candidate, ()))
        })
        .await
}

struct PendingProfileFiles(Vec<PathBuf>);

impl PendingProfileFiles {
    fn commit(mut self) {
        self.0.clear();
    }
}

impl Drop for PendingProfileFiles {
    fn drop(&mut self) {
        for path in &self.0 {
            if let Err(error) = std::fs::remove_file(path) {
                logging!(warn, Type::Config, "Failed to roll back {}: {error}", path.display());
            }
        }
    }
}

async fn stage_new_items(candidate: &mut IProfiles, dir: &Path, items: Vec<PrfItem>) -> Result<PendingProfileFiles> {
    let mut created = PendingProfileFiles(Vec::with_capacity(items.len()));
    for mut item in items {
        let uid = item.uid.as_deref().context("missing new profile uid")?;
        if candidate.get_item(uid).is_ok() {
            bail!("profile uid already exists: {uid}");
        }
        let path = dir.join(item.file.as_deref().context("missing new profile file")?);
        let body = item.file_data.take().context("missing new profile body")?;
        let file = std::fs::File::create_new(&path).with_context(|| format!("failed to create {}", path.display()))?;
        created.0.push(path);
        let mut file = fs::File::from_std(file);
        file.write_all(body.as_bytes()).await?;
        file.flush().await?;
        candidate.append_item(&item);
    }
    Ok(created)
}

pub(super) async fn append_to_profile_index(profiles: &Draft<IProfiles>, item: &mut PrfItem) -> Result<()> {
    profiles
        .try_update_committed(|mut profiles| async move {
            append_item(&mut profiles, item).await?;
            Ok((profiles, ()))
        })
        .await
}

pub(crate) async fn patch_profile_item(index: &str, item: &PrfItem) -> Result<ProfilePatchChanges> {
    let _write = PROFILE_WRITE_LOCK.lock().await;
    Config::profiles()
        .await
        .try_update_committed(|mut profiles| async move {
            let changes = profiles.patch_item(index, item)?;
            save_profiles(&profiles).await?;
            Ok((profiles, changes))
        })
        .await
}

pub(crate) async fn reorder_profiles(active_id: &str, over_id: &str) -> Result<()> {
    with_profiles_edit(|mut profiles| async move {
        if profiles.try_reorder(active_id, over_id) {
            save_profiles(&profiles).await?;
        }
        Ok(profiles)
    })
    .await
}

pub(crate) async fn save_committed_profiles() -> Result<()> {
    with_profiles_edit(|profiles| async move { save_profiles(&profiles).await.map(|_| profiles) }).await
}

pub(crate) async fn save_remote_refresh(
    uid: &str,
    url: &str,
    before_download: Option<&PrfOption>,
    refresh: RemoteProfileRefresh,
) -> Result<()> {
    with_profiles_edit(|mut profiles| async move {
        let profile = profiles.get_item_mut(uid)?;
        profile.apply_remote_refresh(url, before_download, &refresh)?;
        let file = profile
            .file
            .get_or_insert_with(|| format!("{}.yaml", help::get_uid("R")).into());
        let dir = dirs::app_profiles_dir()?;
        let path = dir.join(file.as_str());
        let companions = profile
            .option
            .get_or_insert_default()
            .prepare_missing_companions(build_companion);
        let created = stage_new_items(&mut profiles, &dir, companions).await?;
        save_refresh_files(&path, &refresh.body, save_profiles(&profiles)).await?;
        created.commit();
        Ok(profiles)
    })
    .await
}

async fn save_refresh_files(path: &Path, body: &str, save_index: impl Future<Output = Result<()>>) -> Result<()> {
    let target;
    let path = match fs::symlink_metadata(path).await {
        Ok(metadata) if metadata.is_symlink() => {
            target = fs::canonicalize(path).await?;
            target.as_path()
        }
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => return Err(error.into()),
        _ => path,
    };
    let original = match fs::read(path).await {
        Ok(bytes) => Some(bytes),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => None,
        Err(error) => return Err(error).with_context(|| format!("failed to snapshot {}", path.display())),
    };
    help::save_yaml_str(path, body, None).await?;
    if let Err(error) = save_index.await {
        let rollback = match original {
            Some(bytes) => help::replace_file(path, &bytes, None).await,
            None => fs::remove_file(path).await.map_err(Into::into),
        };
        if let Err(rollback) = rollback {
            return Err(error).context(format!(
                "failed to restore subscription after index save failed: {rollback:#}"
            ));
        }
        return Err(error);
    }
    Ok(())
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
    let profiles = Config::profiles().await.committed_snapshot();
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

fn remaining_activations(activations: &[NodeActivation], completed: &HashMap<String, String>) -> Vec<NodeActivation> {
    activations
        .iter()
        .filter(|activation| completed.get(&activation.group) != Some(&activation.node))
        .cloned()
        .collect()
}

async fn apply_activations(
    activations: &[NodeActivation],
    completed: &mut HashMap<String, String>,
    generation: u64,
) -> Option<usize> {
    let mut activated_count = 0;
    for NodeActivation {
        group: group_name,
        node,
    } in remaining_activations(activations, completed)
    {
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

async fn persist_selected_update<F, Fut>(edit: F) -> Result<()>
where
    F: FnOnce(IProfiles) -> Fut + Send,
    Fut: std::future::Future<Output = Result<(IProfiles, SelectionEdit)>> + Send,
{
    let changed = Config::profiles().await.try_update_committed(edit).await?;
    if changed != SelectionEdit::Unchanged {
        if changed == SelectionEdit::Changed {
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
    edit_selected_node(|item| item.record_selected_node(group_name, node)).await
}

pub(crate) async fn forget_selected_node(group_name: &str) -> Result<()> {
    edit_selected_node(|item| item.forget_selected_node(group_name)).await
}

async fn edit_selected_node(edit: impl FnOnce(&mut PrfItem) -> SelectionEdit + Send) -> Result<()> {
    persist_selected_update(move |mut profiles| async move {
        let change = current_item_mut(&mut profiles).map_or(SelectionEdit::Unchanged, edit);
        if change != SelectionEdit::Unchanged {
            save_profiles(&profiles).await?;
        }
        Ok((profiles, change))
    })
    .await
}

pub(crate) async fn prune_refreshed_groups(
    uid: &str,
    snapshot: &clash_verge_draft::SharedDraft<IProfiles>,
    applied: &clash_verge_draft::SharedDraft<crate::config::runtime::IRuntime>,
) -> Result<()> {
    let profiles = Config::profiles().await;
    if !Arc::ptr_eq(snapshot, &profiles.committed_snapshot()) || snapshot.get_item(uid)?.selected.is_none() {
        return Ok(());
    }
    let runtime = Config::runtime().await;
    // Provider members may still be loading. Only the applied group declarations are authoritative.
    let Some(config) = applied.config.as_ref() else {
        return Ok(());
    };
    let groups = match config.get("proxy-groups") {
        None => &[][..],
        Some(serde_yaml_ng::Value::Sequence(groups)) => groups.as_slice(),
        Some(_) => return Ok(()),
    };
    let Some(names) = groups
        .iter()
        .map(|g| g.get("name")?.as_str().filter(|name| !name.is_empty()))
        .collect::<Option<HashSet<_>>>()
    else {
        return Ok(());
    };
    persist_selected_update(|mut data| async move {
        if data.current.as_deref() != Some(uid)
            || !Arc::ptr_eq(snapshot, &profiles.committed_snapshot())
            || !Arc::ptr_eq(snapshot, &profiles.latest_snapshot())
            || !Arc::ptr_eq(applied, &runtime.latest_snapshot())
            || !data
                .get_item_mut(uid)?
                .retain_selected_groups(|name| names.contains(name))
        {
            return Ok((data, SelectionEdit::Unchanged));
        }
        save_profiles(&data).await?;
        Ok((data, SelectionEdit::Repaired))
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

    persist_selected_update(move |mut profiles| async move {
        if !is_activation_current(generation) || profiles.current.as_deref() != Some(profile_uid) {
            return Ok((profiles, SelectionEdit::Unchanged));
        }

        let profile = profiles
            .items
            .as_mut()
            .and_then(|items| items.iter_mut().find(|item| item.uid.as_deref() == Some(profile_uid)))
            .with_context(|| format!("failed to find the profile item \"uid:{profile_uid}\""))?;
        if profile.selected.as_deref().unwrap_or(&[]) != original_selected {
            return Ok((profiles, SelectionEdit::Unchanged));
        }

        profile.selected = (!selected.is_empty()).then_some(selected);
        save_profiles(&profiles).await?;
        Ok((profiles, SelectionEdit::Repaired))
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
                let plan = reconcile_selected_nodes(selected, SelectionEvidence::Single(&snapshot), selected_group);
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
    let immediate_plan =
        reconcile_selected_nodes(&selected, SelectionEvidence::Single(&first_snapshot), selected_group);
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
        let confirmed_plan = reconcile_selected_nodes(
            &selected,
            SelectionEvidence::Recheck {
                previous: &first_snapshot,
                current: &second_snapshot,
            },
            selected_group,
        );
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
        let profiles = Config::profiles().await.committed_snapshot();
        let current = profiles.current.clone().context("no current profile running")?;
        let selected = profiles
            .get_item(&current)
            .context("failed to get current profile")?
            .selected
            .clone()
            .unwrap_or_default();

        if Config::clash().await.latest_snapshot().get_mode().as_deref() == Some("global")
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

    #[tokio::test]
    async fn profile_creation_publishes_only_after_the_index_is_saved() -> Result<()> {
        let root = std::env::temp_dir().join(format!("profile-create-{}", nanoid::nanoid!()));
        fs::create_dir(&root).await?;
        let root = std::mem::DropGuard::new(root, |path| {
            let _ = std::fs::remove_dir_all(path);
        });
        let index = root.join("profiles.yaml");
        let profiles = Draft::new(IProfiles::default());
        let item = || {
            PrfItem::local(
                "local".into(),
                &PrfItem::default(),
                PrfOption::default(),
                1,
                "body".into(),
            )
        };
        let body = root.join("local.yaml");
        fs::write(&body, "existing").await?;
        assert!(persist_new_profile_at(&profiles, item(), &root, &index).await.is_err());
        assert_eq!(fs::read_to_string(&body).await?, "existing");
        assert_eq!(std::fs::read_dir(&*root)?.count(), 1);
        fs::remove_file(&body).await?;

        fs::create_dir(&index).await?;
        assert!(persist_new_profile_at(&profiles, item(), &root, &index).await.is_err());
        assert_eq!(std::fs::read_dir(&*root)?.count(), 1);
        assert!(
            profiles
                .committed_snapshot()
                .items
                .as_deref()
                .unwrap_or_default()
                .is_empty()
        );
        assert!(profiles.committed_snapshot().current.is_none());

        fs::remove_dir(&index).await?;
        persist_new_profile_at(&profiles, item(), &root, &index).await?;
        let saved: IProfiles = serde_yaml_ng::from_slice(&fs::read(index).await?)?;
        assert_eq!(saved.current.as_deref(), Some("local"));
        assert_eq!(profiles.committed_snapshot().current, saved.current);
        for uid in saved.get_item("local")?.companion_refs().uids() {
            let file = saved.get_item(uid)?.file.as_deref().context("missing companion file")?;
            assert!(root.join(file).is_file());
        }
        assert_eq!(fs::read_to_string(&body).await?, "body");
        Ok(())
    }

    #[tokio::test]
    #[cfg(unix)]
    async fn refresh_preserves_a_linked_subscription() -> Result<()> {
        let root = std::env::temp_dir().join(format!("profile-link-{}", nanoid::nanoid!()));
        fs::create_dir(&root).await?;
        let root = std::mem::DropGuard::new(root, |path| {
            let _ = std::fs::remove_dir_all(path);
        });
        let target = root.join("target");
        let link = root.join("link");
        fs::write(&target, "original").await?;
        std::os::unix::fs::symlink(&target, &link)?;
        let error = save_refresh_files(&link, "replacement", async {
            assert_eq!(fs::read(&target).await?, b"replacement");
            bail!("index failure")
        })
        .await
        .unwrap_err();
        assert_eq!(error.to_string(), "index failure");
        assert_eq!(fs::read_link(&link).await?, target);
        assert_eq!(fs::read(&target).await?, b"original");
        Ok(())
    }

    #[tokio::test]
    async fn failed_index_save_restores_previous_subscription_or_absence() -> Result<()> {
        let path = std::env::temp_dir().join(format!("refresh-{}.yaml", nanoid::nanoid!()));
        for previous in [None, Some(b"original\xff".as_slice())] {
            if let Some(bytes) = previous {
                fs::write(&path, bytes).await?;
                #[cfg(unix)]
                {
                    use std::os::unix::fs::PermissionsExt as _;
                    fs::set_permissions(&path, std::fs::Permissions::from_mode(0o444)).await?;
                }
            }
            let result = save_refresh_files(&path, "replacement", async {
                assert_eq!(fs::read(&path).await?, b"replacement");
                bail!("index failure")
            })
            .await;
            assert_eq!(result.unwrap_err().to_string(), "index failure");
            if let Some(bytes) = previous {
                assert_eq!(fs::read(&path).await?, bytes);
                fs::remove_file(&path).await?;
            } else {
                assert!(!fs::try_exists(&path).await?);
            }
        }
        Ok(())
    }

    fn activation(group: &str, node: &str) -> NodeActivation {
        NodeActivation {
            group: group.into(),
            node: node.into(),
        }
    }

    fn selected(group: &str, node: &str) -> PrfSelected {
        PrfSelected {
            name: Some(group.into()),
            now: Some(node.into()),
        }
    }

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
    fn a_group_the_core_has_not_loaded_is_still_unsettled() {
        // The regression this pins. A provider-backed group is present but empty until its
        // provider loads, which on a cold start is exactly when restoring runs. Reconciling
        // produces no activation for it, so a restore that stopped after one re-check reported
        // success having left the group on the first entry of its `proxies:` list.
        let saved = vec![selected("provider-group", "saved")];
        let unloaded = proxies(vec![("provider-group", &[], None)]);

        assert!(
            reconcile_selected_nodes(
                &saved,
                SelectionEvidence::Recheck {
                    previous: &unloaded,
                    current: &unloaded
                },
                selected_group
            )
            .activations
            .is_empty(),
            "nothing can be activated while the group is empty"
        );
        assert_eq!(
            unsettled_selections(&saved, &unloaded, selected_group),
            vec![String::from("provider-group")],
            "so the restore must keep looking rather than call it done"
        );
    }

    #[test]
    fn a_group_the_core_is_already_on_is_settled() {
        let saved = vec![selected("Proxy", "Node A")];
        let loaded = proxies(vec![("Proxy", &["Node A", "Node B"], Some("Node A"))]);

        assert!(
            unsettled_selections(&saved, &loaded, selected_group).is_empty(),
            "a group already on its node needs nothing, even though it produces no activation"
        );
    }

    #[test]
    fn a_group_on_the_wrong_node_is_unsettled() {
        // Covers a `select` that failed transiently: the group is loaded, the node exists, and
        // the core is simply not on it. Retrying is the only thing that fixes that.
        let saved = vec![selected("Proxy", "Node A")];
        let wrong = proxies(vec![("Proxy", &["Node A", "Node B"], Some("Node B"))]);

        assert_eq!(
            unsettled_selections(&saved, &wrong, selected_group),
            vec![String::from("Proxy")]
        );
    }

    #[test]
    fn a_record_without_a_group_or_node_is_not_waited_on() {
        // A malformed record cannot be satisfied by waiting, and holding the settle loop open
        // for it would delay giving up on everything else.
        let malformed = vec![
            PrfSelected {
                name: Some("Proxy".into()),
                now: None,
            },
            PrfSelected {
                name: None,
                now: Some("Node A".into()),
            },
        ];

        assert!(unsettled_selections(&malformed, &proxies(vec![]), selected_group).is_empty());
    }

    #[test]
    fn a_group_missing_from_both_snapshots_is_dropped_from_the_records() {
        // This is the pruning a profile switch wants and a core start must not do: the record is
        // gone from the plan, and `persist_reconciled_selected` writes the plan back. Pinned here
        // because it is why `ActivationRequest` distinguishes these cases — the predicate is right, the question is
        // only who is entitled to act on it.
        let saved = vec![selected("provider-group", "saved")];
        let empty = proxies(vec![]);

        let plan = reconcile_selected_nodes(
            &saved,
            SelectionEvidence::Recheck {
                previous: &empty,
                current: &empty,
            },
            selected_group,
        );

        assert!(
            plan.selected.is_empty(),
            "a group absent from both looks invalid, so the record is dropped"
        );
        assert_eq!(plan.repaired_count, 1, "and dropping it counts as a repair");
    }

    #[test]
    fn a_group_missing_from_only_the_second_snapshot_is_kept() {
        // Absent once is not evidence: only a group that was already absent when the first
        // snapshot was taken is treated as gone.
        let saved = vec![selected("provider-group", "saved")];
        let had_it = proxies(vec![("provider-group", &["saved"], Some("saved"))]);
        let lost_it = proxies(vec![]);

        let plan = reconcile_selected_nodes(
            &saved,
            SelectionEvidence::Recheck {
                previous: &had_it,
                current: &lost_it,
            },
            selected_group,
        );

        assert_eq!(plan.selected, saved);
        assert_eq!(plan.repaired_count, 0);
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
    fn keeps_valid_selection_and_activates_when_needed() {
        let saved = vec![selected("group", "saved")];
        let plan = reconcile_selected_nodes(
            &saved,
            SelectionEvidence::Single(&proxies(vec![("group", &["current", "saved"], Some("current"))])),
            selected_group,
        );

        assert_eq!(plan.selected, saved);
        assert_eq!(plan.activations, vec![activation("group", "saved")]);
        assert_eq!(plan.repaired_count, 0);
    }

    #[test]
    fn replaces_missing_node_with_valid_current_node() {
        let snapshot = proxies(vec![("group", &["current"], Some("current"))]);
        let plan = reconcile_selected_nodes(
            &[selected("group", "renamed-node")],
            SelectionEvidence::Recheck {
                previous: &snapshot,
                current: &snapshot,
            },
            selected_group,
        );

        assert_eq!(plan.selected, vec![selected("group", "current")]);
        assert!(plan.activations.is_empty());
        assert_eq!(plan.repaired_count, 1);
    }

    #[test]
    fn validates_membership_in_group_not_global_existence() {
        let snapshot = proxies(vec![
            ("group", &["current"], Some("current")),
            ("other-node", &[], None),
        ]);
        let plan = reconcile_selected_nodes(
            &[selected("group", "other-node")],
            SelectionEvidence::Recheck {
                previous: &snapshot,
                current: &snapshot,
            },
            selected_group,
        );

        assert_eq!(plan.selected, vec![selected("group", "current")]);
        assert!(plan.activations.is_empty());
        assert_eq!(plan.repaired_count, 1);
    }

    #[test]
    fn does_not_activate_non_selectable_groups() {
        let snapshot = Proxies {
            proxies: HashMap::from([(
                "group".to_owned(),
                Proxy {
                    name: "group".to_owned(),
                    all: Some(vec!["current".to_owned(), "saved".to_owned()]),
                    now: Some("current".to_owned()),
                    proxy_type: ProxyType::Direct,
                    ..Proxy::default()
                },
            )]),
        };

        let plan = reconcile_selected_nodes(
            &[selected("group", "saved")],
            SelectionEvidence::Single(&snapshot),
            selected_group,
        );

        assert_eq!(plan.selected, vec![selected("group", "current")]);
        assert!(plan.activations.is_empty());
        assert_eq!(plan.repaired_count, 1);
    }

    #[test]
    fn removes_selection_when_group_or_fallback_is_invalid() {
        let snapshot = proxies(vec![("group", &["valid"], Some("invalid-current"))]);
        let plan = reconcile_selected_nodes(
            &[
                selected("missing-group", "node"),
                selected("group", "missing-node"),
                PrfSelected::default(),
            ],
            SelectionEvidence::Recheck {
                previous: &snapshot,
                current: &snapshot,
            },
            selected_group,
        );

        assert!(plan.selected.is_empty());
        assert!(plan.activations.is_empty());
        assert_eq!(plan.repaired_count, 3);
    }

    #[test]
    fn preserves_selection_until_missing_node_is_confirmed() {
        let saved = vec![selected("group", "saved")];
        let incomplete = proxies(vec![("group", &[], None)]);
        let complete = proxies(vec![("group", &["current"], Some("current"))]);

        let incomplete_plan = reconcile_selected_nodes(&saved, SelectionEvidence::Single(&incomplete), selected_group);
        let one_snapshot_plan = reconcile_selected_nodes(&saved, SelectionEvidence::Single(&complete), selected_group);

        assert_eq!(incomplete_plan.selected, saved);
        assert_eq!(incomplete_plan.repaired_count, 0);
        assert_eq!(one_snapshot_plan.selected, saved);
        assert_eq!(one_snapshot_plan.repaired_count, 0);
    }

    #[test]
    fn recovers_when_group_appears_in_second_snapshot() {
        let saved = vec![selected("group", "saved")];
        let incomplete = Proxies::default();
        let complete = proxies(vec![("group", &["current", "saved"], Some("current"))]);

        let plan = reconcile_selected_nodes(
            &saved,
            SelectionEvidence::Recheck {
                previous: &incomplete,
                current: &complete,
            },
            selected_group,
        );

        assert_eq!(plan.selected, saved);
        assert_eq!(plan.activations, vec![activation("group", "saved")]);
        assert_eq!(plan.repaired_count, 0);
    }

    #[test]
    fn keeps_last_selection_for_duplicate_group_entries() {
        let saved = vec![selected("group", "old"), selected("group", "new")];
        let snapshot = proxies(vec![("group", &["old", "new"], Some("old"))]);

        let plan = reconcile_selected_nodes(&saved, SelectionEvidence::Single(&snapshot), selected_group);

        assert_eq!(plan.selected, vec![selected("group", "new")]);
        assert_eq!(plan.activations, vec![activation("group", "new")]);
        assert_eq!(plan.repaired_count, 1);
    }

    #[test]
    fn activates_valid_nodes_before_confirming_invalid_records() {
        let saved = vec![selected("valid-group", "saved"), selected("stale-group", "missing")];
        let first_snapshot = proxies(vec![
            ("valid-group", &["current", "saved"], Some("current")),
            ("stale-group", &["fallback"], Some("fallback")),
        ]);

        assert!(selected_nodes_need_confirmation(
            &saved,
            &first_snapshot,
            selected_group
        ));
        let immediate_plan =
            reconcile_selected_nodes(&saved, SelectionEvidence::Single(&first_snapshot), selected_group);

        assert_eq!(immediate_plan.selected, saved);
        assert_eq!(immediate_plan.activations, vec![activation("valid-group", "saved")]);
        assert_eq!(immediate_plan.repaired_count, 0);
    }

    #[test]
    fn skips_only_activations_that_already_succeeded() {
        let activations = vec![
            activation("first-group", "saved"),
            activation("second-group", "new"),
            activation("first-group", "replacement"),
        ];
        let completed = HashMap::from([("first-group".into(), "saved".into())]);

        assert_eq!(
            remaining_activations(&activations, &completed),
            vec![
                activation("second-group", "new"),
                activation("first-group", "replacement"),
            ]
        );
    }
}
