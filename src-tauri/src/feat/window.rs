use crate::config::Config;
use crate::core::lightweight;
use crate::core::notify::NoticeStatus;
use crate::core::{CoreManager, handle};
use crate::utils;
use crate::utils::window_manager::WindowManager;
use anyhow::{Context as _, anyhow};
use clash_verge_logging::{Type, logging};
use std::sync::mpsc::RecvTimeoutError;
use tokio::time::Duration;

#[cfg(target_os = "windows")]
const SESSION_ENDING_STOP_TIMEOUT: Duration = Duration::from_secs(2);
#[cfg(not(target_os = "windows"))]
const SESSION_ENDING_STOP_TIMEOUT: Duration = Duration::from_secs(3);

// Backstop for when the cleanup's own deadlines cannot fire.
const SESSION_ENDING_HARD_DEADLINE: Duration = SESSION_ENDING_STOP_TIMEOUT.saturating_add(Duration::from_secs(1));

async fn run_interactive_cleanup_transition(
    stop_core: impl Future<Output = anyhow::Result<()>>,
    on_failure: impl FnOnce(String),
) -> bool {
    if let Err(error) = stop_core.await {
        logging!(warn, Type::Window, "Controlled core stop failed: {error:#}");
        on_failure(format!("{error:#}"));
        return false;
    }
    true
}

async fn run_session_ending_cleanup_transition(
    stop_core: impl Future<Output = bool>,
    stop_deadline: impl Future<Output = ()>,
) -> bool {
    tokio::select! {
        biased;
        stopped = stop_core => stopped,
        () = stop_deadline => false,
    }
}

pub async fn open_or_close_dashboard() {
    if lightweight::is_in_lightweight_mode() {
        let _ = lightweight::exit_lightweight_mode().await;
        return;
    }

    let result = WindowManager::toggle_main_window().await;
    logging!(info, Type::Window, "Window toggle result: {result:?}");
}

pub(super) async fn run_exit_cleanup_flow(stop_failed_notice: NoticeStatus) -> bool {
    handle::Handle::global().set_is_exiting();

    Config::apply_all_and_save_file().await;

    let stopped = run_interactive_cleanup_transition(CoreManager::global().stop_core(None), |message| {
        handle::Handle::global().clear_is_exiting();
        handle::Handle::notify_run_state(&crate::core::runstate::RUN_STATE.state().to_view());
        handle::Handle::notice(stop_failed_notice, message);
    })
    .await;
    #[cfg(target_os = "macos")]
    if !stopped {
        let enabled = Config::verge().await.data_arc().enable_tray_speed.unwrap_or(false);
        crate::core::tray::Tray::global().update_speed_task(enabled);
    }
    stopped
}

pub async fn quit() {
    logging!(debug, Type::System, "启动退出流程");
    if !run_exit_cleanup_flow(NoticeStatus::AppQuitCoreStopFailed).await {
        return;
    }
    utils::server::shutdown_embedded_server();
    handle::Handle::app_handle().exit(0);
}

pub(crate) fn clean_session_ending_with_hard_deadline() {
    if let Err(error) = run_with_hard_deadline(clean_session_ending_best_effort, SESSION_ENDING_HARD_DEADLINE) {
        logging!(
            warn,
            Type::System,
            "Session-ending cleanup abandoned; exiting without it: {error:#}"
        );
    }
}

/// Avoids the app runtime, whose workers may wait on the blocked main thread.
fn run_with_hard_deadline<Fut: Future<Output = ()>>(
    cleanup: impl FnOnce() -> Fut + Send + 'static,
    deadline: Duration,
) -> anyhow::Result<()> {
    let (sender, receiver) = std::sync::mpsc::sync_channel(1);
    std::thread::Builder::new()
        .name("clash-verge-session-ending".into())
        .spawn(move || {
            let runtime = match tokio::runtime::Builder::new_current_thread().enable_all().build() {
                Ok(runtime) => runtime,
                Err(error) => {
                    let _ = sender.send(Err(error));
                    return;
                }
            };
            runtime.block_on(cleanup());
            // Send first: dropping the runtime waits for blocking tasks.
            let _ = sender.send(Ok(()));
        })
        .context("failed to spawn the cleanup thread")?;
    match receiver.recv_timeout(deadline) {
        Ok(result) => result.context("failed to build the cleanup runtime"),
        Err(RecvTimeoutError::Timeout) => Err(anyhow!("still running after {} ms", deadline.as_millis())),
        Err(RecvTimeoutError::Disconnected) => Err(anyhow!("cleanup thread ended without a result")),
    }
}

async fn clean_session_ending_best_effort() {
    logging!(
        info,
        Type::System,
        "Starting bounded session-ending best-effort cleanup"
    );

    let deadline = tokio::time::Instant::now() + SESSION_ENDING_STOP_TIMEOUT;
    let core_stopped = run_session_ending_cleanup_transition(
        async {
            let _ = handle::Handle::mihomo().clear_all_ws_connections();
            match CoreManager::global().stop_core(Some(deadline - Duration::from_millis(250))).await {
                Ok(()) => true,
                Err(error) => {
                    logging!(
                        warn,
                        Type::Window,
                        "Session-ending best-effort core stop failed; OS or session exit is already in progress: {error:#}"
                    );
                    false
                }
            }
        },
        async move {
            tokio::time::sleep_until(deadline).await;
            logging!(
                warn,
                Type::Window,
                "Session-ending best-effort core stop timed out after {} seconds; OS or session exit is already in progress",
                SESSION_ENDING_STOP_TIMEOUT.as_secs()
            );
        },
    )
    .await;

    logging!(
        info,
        Type::System,
        "Session-ending best-effort cleanup finished - core stopped: {core_stopped}"
    );
}

#[cfg(target_os = "macos")]
pub async fn hide() {
    crate::core::lightweight::add_light_weight_timer().await;

    if let Some(window) = WindowManager::get_main_window()
        && window.is_visible().unwrap_or(false)
    {
        let _ = window.hide();
    }
    handle::Handle::global().leave_dock();
}

#[cfg(test)]
mod tests {
    use super::{run_interactive_cleanup_transition, run_session_ending_cleanup_transition, run_with_hard_deadline};
    use std::{
        future::pending,
        sync::{
            Arc,
            atomic::{AtomicBool, Ordering},
            mpsc,
        },
        task::Poll,
        time::Duration,
    };
    use tokio::sync::Barrier;

    use crate::test_support::CancellationProbe;

    #[test]
    fn hard_deadline_returns_while_cleanup_blocks_its_thread() {
        let (release, blocked) = mpsc::channel::<()>();

        let result = run_with_hard_deadline(
            move || async move {
                let _ = blocked.recv();
            },
            Duration::from_millis(50),
        );

        assert!(matches!(result, Err(error) if error.to_string().starts_with("still running")));
        drop(release);
    }

    #[test]
    fn hard_deadline_cleanup_runs_its_own_timers() {
        let result = run_with_hard_deadline(
            || async { tokio::time::sleep(Duration::from_millis(10)).await },
            Duration::from_secs(5),
        );

        assert!(result.is_ok());
    }

    #[tokio::test]
    async fn interactive_cleanup_awaits_barrier_controlled_stop_without_cancellation() {
        let stop_started = Arc::new(Barrier::new(2));
        let release_stop = Arc::new(Barrier::new(2));
        let stop_cancelled = Arc::new(AtomicBool::new(false));
        let stop_completed = Arc::new(AtomicBool::new(false));

        let mut notice = None;
        let mut cleanup = Box::pin(run_interactive_cleanup_transition(
            async {
                let _probe = CancellationProbe {
                    cancelled: Arc::clone(&stop_cancelled),
                    completed: Arc::clone(&stop_completed),
                };
                stop_started.wait().await;
                release_stop.wait().await;
                stop_completed.store(true, Ordering::Release);
                Ok(())
            },
            |message| notice = Some(message),
        ));

        assert!(matches!(futures::poll!(cleanup.as_mut()), Poll::Pending));
        stop_started.wait().await;
        assert!(matches!(futures::poll!(cleanup.as_mut()), Poll::Pending));
        assert!(!stop_cancelled.load(Ordering::Acquire));

        release_stop.wait().await;
        let result = cleanup.await;

        assert!(result);
        assert!(notice.is_none());
        assert!(!stop_cancelled.load(Ordering::Acquire));
        assert!(stop_completed.load(Ordering::Acquire));
    }

    #[tokio::test]
    async fn interactive_cleanup_reports_stop_failure() {
        let mut notice = None;
        let stopped = run_interactive_cleanup_transition(async { anyhow::bail!("stop failed") }, |message| {
            notice = Some(message);
        })
        .await;

        assert!(!stopped);
        assert_eq!(notice.as_deref(), Some("stop failed"));
    }

    #[tokio::test]
    async fn session_ending_cleanup_may_cancel_stop_after_timeout() {
        let stop_started = Arc::new(Barrier::new(2));
        let deadline_started = Arc::new(Barrier::new(2));
        let release_deadline = Arc::new(Barrier::new(2));
        let stop_cancelled = Arc::new(AtomicBool::new(false));
        let stop_completed = Arc::new(AtomicBool::new(false));

        let mut cleanup = Box::pin(run_session_ending_cleanup_transition(
            async {
                let _probe = CancellationProbe {
                    cancelled: Arc::clone(&stop_cancelled),
                    completed: Arc::clone(&stop_completed),
                };
                stop_started.wait().await;
                pending::<bool>().await
            },
            async {
                deadline_started.wait().await;
                release_deadline.wait().await;
            },
        ));

        assert!(matches!(futures::poll!(cleanup.as_mut()), Poll::Pending));
        stop_started.wait().await;
        deadline_started.wait().await;
        assert!(matches!(futures::poll!(cleanup.as_mut()), Poll::Pending));
        assert!(!stop_cancelled.load(Ordering::Acquire));

        release_deadline.wait().await;
        let result = cleanup.await;

        assert!(!result);
        assert!(stop_cancelled.load(Ordering::Acquire));
    }
}
