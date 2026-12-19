use crate::{
    config::{
        Config, PrfOption, download_subscription, prepare_remote_refresh,
        profiles::{PROFILE_WRITE_LOCK, save_remote_refresh},
        subscription_proxy,
    },
    core::{
        CoreManager, Timer, handle,
        manager::ConfigUpdate,
        notify::{NoticeStatus, Refresh, announce},
        validate::ValidationOutcome,
    },
    utils::{
        help::{mask_err, mask_url},
        network::ProxyType,
    },
};
use anyhow::{Result, bail};
use clash_verge_logging::{Type, logging};
use clash_verge_profile::{RemoteUpdate, UpdateTrigger};
use tristr::alias::String;

async fn remote_update_source(uid: &str, trigger: UpdateTrigger<'_>) -> Result<Option<(String, Option<PrfOption>)>> {
    let profiles = Config::profiles().await;
    let profiles = profiles.latest_snapshot();
    let item = profiles.get_item(uid)?;
    match item.remote_update(trigger).inspect_err(|_| {
        logging!(warn, Type::Config, "[订阅更新] 缺少URL，无法更新");
    })? {
        RemoteUpdate::NotRemote => {
            logging!(info, Type::Config, "[订阅更新] 不是远程订阅，跳过更新");
            Ok(None)
        }
        RemoteUpdate::Disabled => {
            logging!(info, Type::Config, "[订阅更新] 禁止自动更新，跳过更新");
            Ok(None)
        }
        RemoteUpdate::Fetch(url) => {
            logging!(info, Type::Config, "[订阅更新] 远程订阅，URL: {}", mask_url(url));
            Ok(Some((url.clone(), item.option.clone())))
        }
    }
}

#[tracing::instrument(skip_all, level = "info", fields(uid = %uid, strategy = tracing::field::Empty, configured_elapsed = tracing::field::Empty, clash_elapsed = tracing::field::Empty, system_elapsed = tracing::field::Empty))]
async fn perform_profile_update(
    uid: &str,
    url: &str,
    original_profile_options: Option<&PrfOption>,
    trigger: UpdateTrigger<'_>,
) -> Result<tokio::sync::MutexGuard<'static, ()>> {
    let overrides = match trigger {
        UpdateTrigger::Manual { overrides } => overrides,
        UpdateTrigger::Scheduled => None,
    };
    let effective_options = PrfOption::merge(original_profile_options, overrides);
    let effective_options = effective_options.as_ref();
    let configured_proxy = subscription_proxy(effective_options);
    let profiles = Config::profiles().await;
    let profiles_arc = profiles.latest_snapshot();
    let profile_name = profiles_arc
        .get_item(uid)
        .ok()
        .and_then(|item| item.name.clone())
        .unwrap_or_else(|| String::from("UnKnown Profile"));

    #[derive(Clone, Copy)]
    enum Strategy {
        Configured,
        Clash,
        System,
    }

    let result = clash_verge_task::retry::try_strategies(
        Strategy::Configured,
        [Strategy::Clash, Strategy::System],
        |strategy| async move {
            let (name, proxy, elapsed_field, success, failure) = match strategy {
                Strategy::Configured => (
                    "configured",
                    configured_proxy,
                    "configured_elapsed",
                    "[订阅更新] 更新订阅配置成功",
                    "[订阅更新] 直接更新失败: {}，尝试使用Clash代理更新",
                ),
                Strategy::Clash => (
                    "clash",
                    ProxyType::Localhost,
                    "clash_elapsed",
                    "[订阅更新] 使用 Clash代理 更新订阅配置成功",
                    "[订阅更新] Clash代理更新失败: {}，尝试使用系统代理更新",
                ),
                Strategy::System => (
                    "system",
                    ProxyType::System,
                    "system_elapsed",
                    "[订阅更新] 使用 系统代理 更新订阅配置成功",
                    "[订阅更新] 系统代理更新失败: {}，所有重试均已失败",
                ),
            };
            tracing::Span::current().record("strategy", name);
            let started = std::time::Instant::now();
            let result = download_subscription(url, effective_options, proxy).await;
            tracing::Span::current().record(elapsed_field, tracing::field::debug(started.elapsed()));
            match &result {
                Ok(_) => logging!(info, Type::Config, "{success}"),
                Err(error) => logging!(
                    warn,
                    Type::Config,
                    "{}",
                    failure.replace("{}", &mask_err(&format!("{error:#}")))
                ),
            }
            result
        },
    )
    .await;
    let last_err = match result {
        Ok((strategy, downloaded)) => {
            // A persistence error must not replay a successful download with another transport.
            let refresh = prepare_remote_refresh(downloaded, effective_options);
            // Serialize the saved source with its reload and selection cleanup, not the download.
            let write = PROFILE_WRITE_LOCK.lock().await;
            save_remote_refresh(uid, url, original_profile_options, refresh).await?;
            if trigger.is_manual() {
                if let Err(error) = Timer::global().refresh_after_manual_save(uid).await {
                    logging!(error, Type::Timer, "Failed to refresh timer: {error:#}");
                } else {
                    handle::Handle::notify_timer_updated(uid);
                }
            }
            if !matches!(strategy, Strategy::Configured) {
                handle::Handle::notice(NoticeStatus::UpdateWithClashProxy, profile_name.as_str());
            }
            return Ok(write);
        }
        Err(error) => error,
    };

    let last_err = mask_err(&last_err.to_string());
    if trigger.is_manual() {
        handle::Handle::notice(
            NoticeStatus::UpdateFailedEvenWithClash,
            format!("{profile_name} - {last_err}"),
        );
    }
    bail!(last_err)
}

#[tracing::instrument(skip_all, level = "info", fields(uid = %uid, manual = trigger.is_manual()))]
pub async fn update_profile(uid: &str, trigger: UpdateTrigger<'_>) -> Result<()> {
    let subscription = remote_update_source(uid, trigger).await?;

    let profile_persisted = subscription.is_some();
    let _write = match subscription {
        Some((url, profile_options)) => perform_profile_update(uid, &url, profile_options.as_ref(), trigger).await?,
        None => PROFILE_WRITE_LOCK.lock().await,
    };
    let profiles = Config::profiles().await;
    let snapshot = profiles.latest_snapshot();
    let is_current = snapshot.current.as_deref() == Some(uid);
    let should_refresh = is_current || (!profile_persisted && trigger.is_manual());

    if should_refresh {
        logging!(debug, Type::Config, "[订阅更新] 更新内核配置");
        let update = ConfigUpdate {
            force: trigger.is_manual(),
            refreshed: (profile_persisted && is_current).then_some((uid, &snapshot)),
        };
        match CoreManager::global().update_config(update).await {
            Ok(outcome) if outcome.is_valid() => announce(Refresh::Clash),
            Ok(outcome @ (ValidationOutcome::Skipped { .. } | ValidationOutcome::Busy)) if !trigger.is_manual() => {
                logging!(info, Type::Config, "[订阅更新] 本次配置刷新已跳过: {}", outcome);
            }
            result => {
                let message = match result {
                    Ok(outcome) => outcome.to_string(),
                    Err(err) => err.to_string(),
                };
                let message = mask_err(&message);
                let message = if profile_persisted {
                    format!("订阅已保存，但未能确认已应用到内核: {message}")
                } else {
                    message
                };
                logging!(error, Type::Config, "[订阅更新] 更新失败: {}", message);
                handle::Handle::notice(NoticeStatus::UpdateFailed, message.as_str());
                bail!(message);
            }
        }
    }

    Ok(())
}
