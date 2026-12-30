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

#[derive(Debug, Clone, Default)]
pub struct CleanupResult {
    pub core_stopped: bool,
    /// Why the stop failed, for the cancelled-exit notice.
    pub stop_error: Option<String>,
}

const fn should_abort_exit_after_cleanup(core_stopped: bool) -> bool {
    !core_stopped
}

async fn run_interactive_cleanup_transition(stop_core: impl Future<Output = anyhow::Result<()>>) -> CleanupResult {
    let stop_error = stop_core.await.err().map(|error| {
        logging!(
            warn,
            Type::Window,
            "Controlled core stop failed; interactive quit or restart must remain cancelled: {error:#}"
        );
        format!("{error:#}")
    });
    CleanupResult {
        core_stopped: stop_error.is_none(),
        stop_error,
    }
}

async fn run_session_ending_cleanup_transition(
    stop_core: impl Future<Output = bool>,
    stop_deadline: impl Future<Output = ()>,
) -> CleanupResult {
    let core_stopped = tokio::select! {
        biased;
        stopped = stop_core => stopped,
        () = stop_deadline => false,
    };
    CleanupResult {
        core_stopped,
        stop_error: None,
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

pub(crate) async fn run_exit_cleanup_flow(stop_failed_notice: NoticeStatus) -> CleanupResult {
    handle::Handle::global().set_is_exiting();

    Config::apply_all_and_save_file().await;

    let cleanup_result = clean_async().await;

    logging!(
        info,
        Type::System,
        "资源清理完成，退出代码: {}",
        if cleanup_result.core_stopped { 0 } else { 1 }
    );

    if should_abort_exit_after_cleanup(cleanup_result.core_stopped) {
        handle::Handle::global().clear_is_exiting();
        handle::Handle::notice(
            stop_failed_notice,
            cleanup_result.stop_error.clone().unwrap_or_default(),
        );
    }

    cleanup_result
}

pub async fn quit() {
    logging!(debug, Type::System, "启动退出流程");
    let cleanup_result = run_exit_cleanup_flow(NoticeStatus::AppQuitCoreStopFailed).await;

    utils::server::shutdown_embedded_server();
    let app_handle = handle::Handle::app_handle();
    app_handle.exit(if cleanup_result.core_stopped { 0 } else { 1 });
}

pub async fn clean_async() -> CleanupResult {
    logging!(debug, Type::System, "Stopping core for interactive quit or restart");
    let result = run_interactive_cleanup_transition(CoreManager::global().stop_core()).await;

    logging!(
        info,
        Type::System,
        "Interactive cleanup complete - core stopped: {}",
        result.core_stopped
    );

    result
}

pub fn clean_session_ending_with_hard_deadline() -> Option<CleanupResult> {
    match run_with_hard_deadline(clean_session_ending_best_effort, SESSION_ENDING_HARD_DEADLINE) {
        Ok(result) => Some(result),
        Err(error) => {
            logging!(
                warn,
                Type::System,
                "Session-ending cleanup abandoned; exiting without it: {error:#}"
            );
            None
        }
    }
}

/// Avoids the app runtime, whose workers may wait on the blocked main thread.
fn run_with_hard_deadline<F, Fut, T>(cleanup: F, deadline: Duration) -> anyhow::Result<T>
where
    F: FnOnce() -> Fut + Send + 'static,
    Fut: std::future::Future<Output = T>,
    T: Send + 'static,
{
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
            // Send first: dropping the runtime waits for blocking tasks.
            let _ = sender.send(Ok(runtime.block_on(cleanup())));
        })
        .context("failed to spawn the cleanup thread")?;
    match receiver.recv_timeout(deadline) {
        Ok(result) => result.context("failed to build the cleanup runtime"),
        Err(RecvTimeoutError::Timeout) => Err(anyhow!("still running after {} ms", deadline.as_millis())),
        Err(RecvTimeoutError::Disconnected) => Err(anyhow!("cleanup thread ended without a result")),
    }
}

async fn clean_session_ending_best_effort() -> CleanupResult {
    logging!(
        info,
        Type::System,
        "Starting bounded session-ending best-effort cleanup"
    );

    let result = run_session_ending_cleanup_transition(
        async {
            let _ = handle::Handle::mihomo().clear_all_ws_connections();
            match CoreManager::global().stop_core().await {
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
            tokio::time::sleep(SESSION_ENDING_STOP_TIMEOUT).await;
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
        "Session-ending best-effort cleanup finished - core stopped: {}",
        result.core_stopped
    );

    result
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
    use super::{
        run_interactive_cleanup_transition, run_session_ending_cleanup_transition, run_with_hard_deadline,
        should_abort_exit_after_cleanup,
    };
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

    struct CancellationProbe {
        cancelled: Arc<AtomicBool>,
        completed: Arc<AtomicBool>,
    }

    impl Drop for CancellationProbe {
        fn drop(&mut self) {
            if !self.completed.load(Ordering::Acquire) {
                self.cancelled.store(true, Ordering::Release);
            }
        }
    }

    #[test]
    fn exit_aborts_when_controlled_core_stop_fails() {
        assert!(should_abort_exit_after_cleanup(false));
        assert!(!should_abort_exit_after_cleanup(true));
    }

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
            || async {
                tokio::time::sleep(Duration::from_millis(10)).await;
                true
            },
            Duration::from_secs(5),
        );

        assert!(result.is_ok_and(|done| done));
    }

    #[tokio::test]
    async fn interactive_cleanup_awaits_barrier_controlled_stop_without_cancellation() {
        let stop_started = Arc::new(Barrier::new(2));
        let release_stop = Arc::new(Barrier::new(2));
        let stop_cancelled = Arc::new(AtomicBool::new(false));
        let stop_completed = Arc::new(AtomicBool::new(false));

        let mut cleanup = Box::pin(run_interactive_cleanup_transition(async {
            let _probe = CancellationProbe {
                cancelled: Arc::clone(&stop_cancelled),
                completed: Arc::clone(&stop_completed),
            };
            stop_started.wait().await;
            release_stop.wait().await;
            stop_completed.store(true, Ordering::Release);
            Ok(())
        }));

        assert!(matches!(futures::poll!(cleanup.as_mut()), Poll::Pending));
        stop_started.wait().await;
        assert!(matches!(futures::poll!(cleanup.as_mut()), Poll::Pending));
        assert!(!stop_cancelled.load(Ordering::Acquire));

        release_stop.wait().await;
        let result = cleanup.await;

        assert!(result.core_stopped);
        assert!(!stop_cancelled.load(Ordering::Acquire));
        assert!(stop_completed.load(Ordering::Acquire));
    }

    #[tokio::test]
    async fn interactive_cleanup_reports_stop_failure() {
        let result = run_interactive_cleanup_transition(async { anyhow::bail!("stop failed") }).await;

        assert!(!result.core_stopped);
        assert_eq!(result.stop_error.as_deref(), Some("stop failed"));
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

        assert!(!result.core_stopped);
        assert!(stop_cancelled.load(Ordering::Acquire));
    }
}
