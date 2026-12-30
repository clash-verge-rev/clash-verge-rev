//! Reconcile networking after macOS gains or switches its primary network service.
//!
//! Proxy settings live per network service. A write that found no service wrote nothing, and a
//! switch to another service leaves the proxy on the old one; both need the write repeated.

use crate::{
    config::Config,
    core::{CoreManager, handle::Handle, manager::RunningMode, proxy_control},
    process::AsyncHandler,
};
use clash_verge_logging::{Type, logging};
use clash_verge_task::scheduled_task::{self, CoalescingJob};
use parking_lot::Mutex;
use std::{sync::LazyLock, time::Duration};
use sysproxy::NetworkServiceMonitor;

static MONITOR: Mutex<Option<NetworkServiceMonitor>> = Mutex::new(None);
static PRIMARY_INTERFACE: Mutex<Option<String>> = Mutex::new(None);

static REAPPLY: LazyLock<CoalescingJob> = LazyLock::new(|| {
    AsyncHandler::start_driver(scheduled_task::coalescing(reapply, || {
        logging!(error, Type::Core, "network proxy reapply panicked");
    }))
});

pub fn is_armed() -> bool {
    MONITOR.lock().is_some()
}

pub fn start() {
    match NetworkServiceMonitor::start(|| {
        REAPPLY.request();
    }) {
        Ok(monitor) => {
            *MONITOR.lock() = Some(monitor);
            REAPPLY.request();
            logging!(
                debug,
                Type::Core,
                "network watch armed; the system proxy is re-applied on network changes"
            );
        }
        Err(error) => logging!(
            warn,
            Type::Core,
            "could not watch the network; the proxy is not re-applied on changes: {error}"
        ),
    }
}

async fn reapply() {
    tokio::time::sleep(Duration::from_millis(500)).await;
    let interface = physical_default_interface().await;
    // Keep the last interface across the gap between disconnect and reconnect.
    let handoff = interface.and_then(|current| {
        let previous = PRIMARY_INTERFACE.lock().replace(current.clone())?;
        (previous != current).then_some((previous, current))
    });
    // The config lock keeps a concurrent settings change from invalidating the restart decision.
    let _config_write = Config::lock_config_write().await;
    let manager = CoreManager::global();
    let verge = Config::verge().await.latest_arc();
    let system_proxy = verge.enable_system_proxy.unwrap_or_default();
    if let Some((previous, current)) = handoff
        && !system_proxy
        && verge.enable_tun_mode.unwrap_or_default()
        && !Handle::global().is_exiting()
        && !matches!(*manager.get_running_mode(), RunningMode::NotRunning)
        && Config::runtime()
            .await
            .latest_arc()
            .config
            .as_ref()
            .and_then(|config| config.get("tun"))
            .and_then(|tun| tun.get("dns-mode"))
            .and_then(serde_yaml_ng::Value::as_str)
            == Some("native")
    {
        logging!(
            info,
            Type::Core,
            "restarting TUN after network handoff: {previous} -> {current}"
        );
        // restart_core acquires the lifecycle lock itself.
        match manager.restart_core().await {
            Ok(()) => return,
            Err(error) => logging!(warn, Type::Core, "TUN recovery after network handoff failed: {error:#}"),
        }
    }
    let _life = manager.lifecycle_lock.lock().await;
    if !system_proxy {
        crate::utils::resolve::dns::sync_public_dns().await;
        return;
    }
    if !proxy_control::has_network_service().await {
        logging!(
            debug,
            Type::Core,
            "network changed without a service to write the proxy on; waiting for the next change"
        );
        return;
    }
    if let Err(error) = manager.apply_proxy_after_start().await {
        logging!(
            warn,
            Type::Core,
            "failed to re-apply the system proxy after a network change: {error:#}"
        );
    }
}

async fn physical_default_interface() -> Option<String> {
    let output = tokio::task::spawn_blocking(|| {
        std::process::Command::new("/sbin/route")
            .args(["-n", "get", "-inet", "default"])
            .output()
    })
    .await
    .ok()?
    .ok()?;
    if !output.status.success() {
        return None;
    }
    String::from_utf8_lossy(&output.stdout)
        .lines()
        .find_map(|line| line.trim().strip_prefix("interface:").map(str::trim))
        .filter(|name| {
            name.strip_prefix("en")
                .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
        })
        .map(str::to_owned)
}
