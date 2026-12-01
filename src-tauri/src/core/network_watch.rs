//! Re-apply the system proxy when macOS gains, switches or wakes past its primary network service.
//!
//! Proxy settings live per network service. A write that found no service wrote nothing, and a
//! switch to another service leaves the proxy on the old one; both need the write repeated. A wake
//! can replace the service as well, and it drops the system DNS that TUN + fake-ip depends on.
//!
//! A wake also invalidates what the core resolved for itself at load time: the interface behind
//! `auto-detect-interface`, the TUN routes and the outbound sockets bound to them. Nothing tells
//! the core it slept, so it keeps dialing through a link that is gone and every proxy request
//! times out while DIRECT still works. Re-reading the configuration rebuilds that state.

use crate::{
    config::Config,
    core::{CoreManager, manager::RunningMode, proxy_control},
    process::AsyncHandler,
};
use clash_verge_logging::{Type, logging};
use clash_verge_task::scheduled_task::{self, CoalescingJob};
use parking_lot::Mutex;
use std::{
    sync::LazyLock,
    time::{Duration, Instant, SystemTime},
};
use sysproxy::NetworkServiceMonitor;

static MONITOR: Mutex<Option<NetworkServiceMonitor>> = Mutex::new(None);

static REAPPLY: LazyLock<CoalescingJob> = LazyLock::new(|| {
    AsyncHandler::start_driver(scheduled_task::coalescing(reapply_system_proxy, || {
        logging!(error, Type::Core, "network proxy reapply panicked");
    }))
});

static WAKE: LazyLock<CoalescingJob> = LazyLock::new(|| {
    AsyncHandler::start_driver(scheduled_task::coalescing(reapply_after_wake, || {
        logging!(error, Type::Core, "wake reapply panicked");
    }))
});

pub fn is_armed() -> bool {
    MONITOR.lock().is_some()
}

/// Subscribe to the primary IPv4 service on the main run loop. Armed on return, so a service
/// appearing from here on is never missed.
pub fn start() {
    match NetworkServiceMonitor::start(|| {
        REAPPLY.request();
    }) {
        Ok(monitor) => {
            *MONITOR.lock() = Some(monitor);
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
    start_wake_watch();
}

const WAKE_POLL: Duration = Duration::from_secs(10);
/// The two clocks run at the same rate unless the machine sleeps or the wall clock is stepped, so
/// a normal tick stays at zero. A short one is still far above that, and a suspended timer only
/// delays the tick that finds it.
const SLEEP_THRESHOLD: Duration = Duration::from_secs(30);
/// The primary service is recreated asynchronously after a wake; a write before it exists is lost.
const SERVICE_WAIT: Duration = Duration::from_secs(30);

fn start_wake_watch() {
    AsyncHandler::spawn(|| async {
        let mut previous = (SystemTime::now(), Instant::now());
        loop {
            tokio::time::sleep(WAKE_POLL).await;
            let current = (SystemTime::now(), Instant::now());
            // This timer is suspended while the system sleeps, so the first tick after a wake is
            // the one that finds the clocks apart.
            if slept(previous, current) {
                logging!(
                    info,
                    Type::Core,
                    "woke from sleep; re-applying the system proxy and DNS"
                );
                AsyncHandler::spawn(|| async {
                    wait_for_service().await;
                    WAKE.request();
                });
            }
            previous = current;
        }
    });
}

/// The wall clock keeps running while the machine sleeps; `Instant` does not.
fn slept(previous: (SystemTime, Instant), current: (SystemTime, Instant)) -> bool {
    let wall = current.0.duration_since(previous.0).unwrap_or_default();
    wall.saturating_sub(current.1.duration_since(previous.1)) >= SLEEP_THRESHOLD
}

async fn wait_for_service() {
    let deadline = Instant::now() + SERVICE_WAIT;
    while Instant::now() < deadline {
        if proxy_control::has_network_service().await {
            return;
        }
        tokio::time::sleep(Duration::from_secs(2)).await;
    }
}

/// The core keeps no wake handling of its own, so the configuration is read again once the
/// service is back: that re-detects the interface and reinstalls the TUN routes.
async fn reapply_after_wake() {
    reapply_system_proxy().await;
    reapply_core_config().await;
}

async fn reapply_system_proxy() {
    // Config lock first, then lifecycle: the repo's order. Holding both also means the config
    // read below is committed state, not a patch that may still roll back.
    let _config_write = Config::lock_config_write().await;
    let manager = CoreManager::global();
    let _life = manager.lifecycle_lock.lock().await;
    // Checked under the locks: a task that queued behind a restart may be stale by now.
    if !Config::verge()
        .await
        .latest_arc()
        .enable_system_proxy
        .unwrap_or_default()
    {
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

async fn reapply_core_config() {
    let manager = CoreManager::global();
    if matches!(*manager.get_running_mode(), RunningMode::NotRunning) {
        return;
    }
    let _config_write = Config::lock_config_write().await;
    match manager.update_config_checked().await {
        Ok(()) => {
            // A reload resets the groups to their defaults; this is what the app does after any
            // other configuration change, so a wake does not silently drop a chosen node.
            crate::config::profiles::restore_selected_nodes().await;
            logging!(info, Type::Core, "core configuration re-applied after a wake");
        }
        Err(error) => logging!(
            warn,
            Type::Core,
            "failed to re-apply the core configuration after a wake: {error:#}"
        ),
    }
}
