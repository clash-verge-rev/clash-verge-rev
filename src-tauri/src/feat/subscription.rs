use crate::{
    config::{
        Config, PrfOption, download_subscription, prepare_remote_refresh, profiles::save_remote_refresh,
        subscription_proxy,
    },
    core::{
        CoreManager, handle,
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
use tristr::alias::String;

async fn should_update_profile(uid: &str, ignore_auto_update: bool) -> Result<Option<(String, Option<PrfOption>)>> {
    let profiles = Config::profiles().await;
    let profiles = profiles.latest_arc();
    let item = profiles.get_item(uid)?;
    let is_remote = item.itype.as_ref().is_some_and(|s| s == "remote");

    if !is_remote {
        logging!(info, Type::Config, "[订阅更新] 不是远程订阅，跳过更新");
        Ok(None)
    } else if item.url.is_none() {
        logging!(warn, Type::Config, "[订阅更新] 缺少URL，无法更新");
        bail!("failed to get the profile item url");
    } else if !ignore_auto_update && !item.option.as_ref().and_then(|o| o.allow_auto_update).unwrap_or(true) {
        logging!(info, Type::Config, "[订阅更新] 禁止自动更新，跳过更新");
        Ok(None)
    } else {
        logging!(
            info,
            Type::Config,
            "[订阅更新] 远程订阅，URL: {}",
            mask_url(
                item.url
                    .as_ref()
                    .ok_or_else(|| anyhow::anyhow!("Profile URL is None"))?
            )
        );
        Ok(Some((
            item.url.clone().ok_or_else(|| anyhow::anyhow!("Profile URL is None"))?,
            item.option.clone(),
        )))
    }
}

#[tracing::instrument(skip_all, level = "info", fields(uid = %uid, strategy = tracing::field::Empty, configured_elapsed = tracing::field::Empty, clash_elapsed = tracing::field::Empty, system_elapsed = tracing::field::Empty))]
async fn perform_profile_update(
    uid: &str,
    url: &str,
    profile_options: Option<&PrfOption>,
    overrides: Option<&PrfOption>,
    is_manual_trigger: bool,
) -> Result<()> {
    let options = PrfOption::merge(profile_options, overrides);
    let options = options.as_ref();
    let configured_proxy = subscription_proxy(options);
    let profiles = Config::profiles().await;
    let profiles_arc = profiles.latest_arc();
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
            let result = download_subscription(url, options, proxy).await;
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
            let profiles = Config::profiles().await;
            let snapshot = profiles.latest_arc();
            let current = snapshot.get_item(uid)?;
            anyhow::ensure!(
                current.itype.as_deref() == Some("remote") && current.url.as_deref() == Some(url),
                "profile source changed during refresh"
            );
            let refresh = prepare_remote_refresh(downloaded, options).await?;
            save_remote_refresh(uid, url, refresh).await?;
            if !matches!(strategy, Strategy::Configured) {
                handle::Handle::notice(NoticeStatus::UpdateWithClashProxy, profile_name.as_str());
            }
            return Ok(());
        }
        Err(error) => error,
    };

    let last_err = mask_err(&last_err.to_string());
    if is_manual_trigger {
        handle::Handle::notice(
            NoticeStatus::UpdateFailedEvenWithClash,
            format!("{profile_name} - {last_err}"),
        );
    }
    bail!(last_err)
}

#[tracing::instrument(skip_all, level = "info", fields(uid = %uid, manual = is_manual_trigger))]
pub async fn update_profile(uid: &str, option: Option<&PrfOption>, is_manual_trigger: bool) -> Result<()> {
    let subscription = should_update_profile(uid, is_manual_trigger).await?;

    let profile_persisted = match subscription {
        Some((url, profile_options)) => {
            perform_profile_update(uid, &url, profile_options.as_ref(), option, is_manual_trigger).await?;
            true
        }
        None => false,
    };
    let _write = crate::config::profiles::PROFILE_WRITE_LOCK.lock().await;
    let profiles = Config::profiles().await;
    let is_current = profiles.latest_arc().current.as_deref() == Some(uid);
    let should_refresh = is_current || (!profile_persisted && is_manual_trigger);

    if should_refresh {
        logging!(debug, Type::Config, "[订阅更新] 更新内核配置");
        match CoreManager::global().update_config_with_force(is_manual_trigger).await {
            Ok(outcome) if outcome.is_valid() => announce(Refresh::Clash),
            Ok(outcome @ (ValidationOutcome::Skipped { .. } | ValidationOutcome::Busy)) if !is_manual_trigger => {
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
