#[cfg(test)]
use super::claim_core_readiness_generation;
use super::{CoreManager, PROFILE_SELECTIONS_PENDING_COMMIT, RunningMode};
use crate::{
    AsyncHandler,
    config::Config,
    core::{handle, logger::Logger, manager::CLASH_LOGGER, proxy_control, service},
    logging,
    utils::dirs,
};
use anyhow::{Context as _, Result};
use clash_verge_logging::Type;
#[cfg(windows)]
use clash_verge_task::retry::{RetryError, RetryPolicy, retry};
use futures::{
    FutureExt as _,
    future::{BoxFuture, Shared},
};
use log::Level;
#[cfg(windows)]
use std::num::NonZeroUsize;
use std::path::Path;
use std::sync::Arc;
use tauri_plugin_mihomo::MihomoExt as _;
use tokio::io::{AsyncBufReadExt as _, AsyncRead, BufReader};
use tokio::sync::{oneshot, watch};
use tokio::task::JoinError;
use tokio::time::{Duration, Instant};

pub(super) fn explain_core_occupancy(error: anyhow::Error) -> anyhow::Error {
    let detail = error.to_string();
    if detail.starts_with("process verge-mihomo") && detail.ends_with("; refusing a second core") {
        error.context(clash_verge_i18n::t!("core.alreadyRunning").into_owned())
    } else {
        error
    }
}

#[cfg(target_os = "windows")]
fn sidecar_config_without_tun(yaml: &str) -> Result<std::string::String> {
    use crate::config::mihomo_yaml;
    use serde_yaml_ng::{Mapping, Value};

    let mut config: Mapping = serde_yaml_ng::from_str(yaml)?;
    let tun = config
        .entry(Value::from("tun"))
        .or_insert_with(|| Value::Mapping(Mapping::new()));
    if !tun.is_mapping() {
        *tun = Value::Mapping(Mapping::new());
    }
    tun.as_mapping_mut()
        .context("invalid Sidecar TUN configuration")?
        .insert(Value::from("enable"), Value::Bool(false));
    Ok(mihomo_yaml::serialize(&config)?)
}

const CORE_API_READY_TIMEOUT: Duration = Duration::from_secs(15);
const SIDECAR_SHUTDOWN_GRACE: Duration = Duration::from_secs(5);

#[cfg(target_os = "windows")]
async fn retry_service_start<Start, StartFuture>(
    attempts: usize,
    retry_delay: std::time::Duration,
    mut start: Start,
) -> Result<()>
where
    Start: FnMut() -> StartFuture + Send,
    StartFuture: std::future::Future<Output = Result<()>> + Send,
{
    let attempts = NonZeroUsize::new(attempts).ok_or_else(|| anyhow::anyhow!("service start failed"))?;
    retry(RetryPolicy::fixed(attempts, retry_delay), |attempt| {
        let future = Box::pin(start());
        async move {
            future.await.map_err(|error| {
                logging!(
                    warn,
                    Type::Core,
                    "service start attempt {}/{} failed: {error:#}",
                    attempt + 1,
                    attempts
                );
                if handle::Handle::global().is_exiting()
                    || error
                        .downcast_ref::<service::ServiceStartRefusal>()
                        .is_some_and(|refusal| service::StageRequest::is_about_the_bundle(refusal.code))
                {
                    RetryError::Stop(error)
                } else {
                    RetryError::Retry(error)
                }
            })
        }
    })
    .await
}

impl CoreManager {
    pub(super) async fn restore_selected_nodes(&self) {
        if PROFILE_SELECTIONS_PENDING_COMMIT
            .try_with(|pending| *pending)
            .unwrap_or(false)
        {
            return;
        }
        crate::config::profiles::restore_selected_nodes().await;
    }
}

async fn poll_core_readiness<F, Fut>(deadline: Instant, mut check_api: F) -> Result<()>
where
    F: FnMut() -> Fut + Send,
    Fut: std::future::Future<Output = Result<()>> + Send,
{
    loop {
        let Err(error) = tokio::time::timeout_at(deadline, check_api())
            .await
            .context("Mihomo API readiness timed out")?
        else {
            return Ok(());
        };
        tokio::time::sleep_until(deadline.min(Instant::now() + Duration::from_millis(100))).await;
        if Instant::now() >= deadline {
            return Err(error).context("Mihomo API did not become ready");
        }
    }
}

impl CoreManager {
    pub(in crate::core) async fn wait_for_core_api() -> Result<()> {
        tokio::select! {
            biased;
            () = handle::Handle::global().wait_for_exit_request() => anyhow::bail!("Application exiting during core startup"),
            result = poll_core_readiness(Instant::now() + CORE_API_READY_TIMEOUT, || async {
                handle::Handle::mihomo().get_version().await?;
                Ok(())
            }) => result,
        }
    }
}

fn should_clear_terminated_sidecar(
    running_mode: &RunningMode,
    current_generation: Option<u64>,
    terminated_generation: u64,
) -> bool {
    matches!(running_mode, RunningMode::Sidecar) && current_generation == Some(terminated_generation)
}

type SidecarExit = Shared<BoxFuture<'static, Result<(), Arc<JoinError>>>>;

fn share_exit(exit: impl Future<Output = Result<(), JoinError>> + Send + 'static) -> SidecarExit {
    exit.map(|result| result.map_err(Arc::new)).boxed().shared()
}

#[derive(Debug, Default)]
pub(super) struct SidecarSession {
    process: Option<SidecarProcess>,
    exit: Option<SidecarExit>,
    pub(super) pending_proxy_handoff: Option<crate::core::sysopt::ProxyTarget>,
}

#[derive(Debug)]
struct SidecarProcess {
    generation: u64,
    stop: watch::Sender<Option<Instant>>,
    session_deadline: Option<Instant>,
    #[cfg(target_os = "windows")]
    _job: OwnedHandle,
}

async fn drain_sidecar_output(stream: impl AsyncRead + Unpin) {
    let mut lines = BufReader::new(stream).split(b'\n');
    while let Ok(Some(line)) = lines.next_segment().await {
        let message = String::from_utf8_lossy_owned(line);
        Logger::global().writer_sidecar_log(Level::Error, &message);
        CLASH_LOGGER.append_log(message);
    }
}

async fn wait_for_exit_and_drain_output<T>(wait: impl Future<Output = T>, output: impl Future) -> T {
    tokio::pin!(wait, output);
    tokio::select! {
        status = &mut wait => {
            if tokio::time::timeout(Duration::from_millis(500), output).await.is_err() {
                logging!(warn, Type::Core, "Timed out draining sidecar output");
            }
            status
        }
        _ = &mut output => wait.await,
    }
}

#[cfg(unix)]
fn request_shutdown(pid: u32) -> bool {
    let Ok(pid) = i32::try_from(pid) else { return false };
    // SAFETY: the caller owns the unreaped child.
    unsafe { libc::kill(pid, libc::SIGTERM) == 0 }
}

#[cfg(windows)]
fn windows_creation_flags() -> u32 {
    use windows_sys::Win32::System::{
        Console::GetConsoleCP,
        Threading::{CREATE_NEW_PROCESS_GROUP, CREATE_NO_WINDOW},
    };
    if unsafe { GetConsoleCP() } == 0 {
        CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW
    } else {
        CREATE_NEW_PROCESS_GROUP
    }
}

#[cfg(windows)]
fn request_shutdown(pid: u32) -> bool {
    use windows_sys::Win32::System::Console::{
        AttachConsole, CTRL_BREAK_EVENT, FreeConsole, GenerateConsoleCtrlEvent, GetConsoleCP, GetStdHandle,
        STD_ERROR_HANDLE, STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, SetStdHandle,
    };
    // SAFETY: the live child handle pins the group leader. Never detach an inherited console.
    unsafe {
        if GetConsoleCP() != 0 {
            return GenerateConsoleCtrlEvent(CTRL_BREAK_EVENT, pid) != 0;
        }
        let handles = [STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE].map(|id| (id, GetStdHandle(id)));
        if AttachConsole(pid) == 0 {
            return false;
        }
        let sent = GenerateConsoleCtrlEvent(CTRL_BREAK_EVENT, pid) != 0;
        FreeConsole();
        for (id, handle) in handles {
            SetStdHandle(id, handle);
        }
        sent
    }
}

async fn wait_for_child(
    child: &mut tokio::process::Child,
    mut stop: watch::Receiver<Option<Instant>>,
) -> std::io::Result<std::process::ExitStatus> {
    let deadline = tokio::select! {
        status = child.wait() => return status,
        _ = stop.changed() => *stop.borrow_and_update(),
    };
    if let Some(mut deadline) = deadline
        && Instant::now() < deadline
        && child.id().is_some_and(request_shutdown)
    {
        loop {
            tokio::select! {
                status = child.wait() => return status,
                () = tokio::time::sleep_until(deadline) => break,
                update = stop.changed() => {
                    if update.is_err() { break; }
                    let requested = *stop.borrow_and_update();
                    if let Some(earlier) = requested {
                        deadline = deadline.min(earlier);
                    }
                }
            }
        }
    }
    child.start_kill()?;
    child.wait().await
}

#[cfg(target_os = "windows")]
use {
    std::os::windows::io::{AsRawHandle as _, FromRawHandle as _, OwnedHandle},
    windows_sys::Win32::{
        Foundation::HANDLE,
        System::{
            JobObjects::{
                AssignProcessToJobObject, CreateJobObjectW, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
                JOBOBJECT_EXTENDED_LIMIT_INFORMATION, JobObjectExtendedLimitInformation, SetInformationJobObject,
            },
            Threading::{OpenProcess, PROCESS_QUERY_INFORMATION, PROCESS_SET_QUOTA, PROCESS_TERMINATE},
        },
    },
};

#[cfg(unix)]
struct PreviousUmask(libc::mode_t);

#[cfg(unix)]
impl Drop for PreviousUmask {
    fn drop(&mut self) {
        // SAFETY: umask takes a mode by value; this is the mode returned at entry.
        unsafe { libc::umask(self.0) };
    }
}

impl CoreManager {
    pub async fn get_clash_logs(&self) -> Result<Vec<String>> {
        match *self.get_running_mode() {
            RunningMode::Service => service::get_clash_logs_by_service().await,
            RunningMode::Sidecar => Ok(CLASH_LOGGER.get_logs()),
            RunningMode::NotRunning => Ok(Vec::new()),
        }
    }

    #[tracing::instrument(skip_all, level = "info", fields(pid = tracing::field::Empty))]
    pub(super) async fn start_core_by_sidecar(&self) -> Result<()> {
        self.wait_for_sidecar_exit().await?;
        CLASH_LOGGER.clear_logs();
        let execution = clash_verge_service_ipc::execution::reserve_sidecar()
            .await
            .inspect_err(service::record_residual_service)
            .map_err(explain_core_occupancy)?;
        self.core_stopped();

        let sidecar_ipc = dirs::sidecar_ipc_path()?;
        handle::Handle::app_handle()
            .mihomo()
            .update_socket_path(dirs::path_to_str(&sidecar_ipc)?.to_owned())?;
        #[cfg(target_os = "windows")]
        let config_file = if crate::core::runstate::RUN_STATE.state().is_admin {
            Config::generate_file().await?
        } else {
            // Reconciliation persists the preference later; the first spawn must already have TUN off.
            let yaml = sidecar_config_without_tun(&Config::runtime_config_yaml().await?)?;
            Config::write_runtime_file(&yaml).await?
        };
        #[cfg(not(target_os = "windows"))]
        let config_file = Config::generate_file().await?;
        let clash_core = Config::verge().await.latest_arc().get_valid_clash_core();
        let config_dir = dirs::app_home_dir()?;
        #[cfg(unix)]
        discard_unwritable_core_cache(&config_dir);

        let command = super::core_command(clash_core.as_str())
            .map_err(|error| anyhow::anyhow!("failed to build sidecar command for core {clash_core:?}: {error:#}"))?;
        let command = command.args([
            "-d",
            dirs::path_to_str(&config_dir)?,
            "-f",
            dirs::path_to_str(&config_file)?,
            if cfg!(windows) {
                "-ext-ctl-pipe"
            } else {
                "-ext-ctl-unix"
            },
            dirs::path_to_str(&sidecar_ipc)?,
        ]);
        #[cfg(windows)]
        let command = command.env(
            "LISTEN_NAMEDPIPE_SDDL",
            crate::core::owner_identity::current_user_pipe_sddl()?,
        );
        let mut command = tokio::process::Command::from(std::process::Command::from(command));
        #[cfg(windows)]
        command.creation_flags(windows_creation_flags());
        command.kill_on_drop(true);
        let spawned = {
            #[cfg(unix)]
            // SAFETY: 0o077 is a valid file creation mask; umask takes no pointers.
            let _previous_mask = PreviousUmask(unsafe { libc::umask(0o077) });
            command.spawn()
        };
        let mut child = spawned.map_err(|error| {
            anyhow::anyhow!(
                "failed to start sidecar core {clash_core:?} with config {} and data directory {}: {error:#}",
                config_file.display(),
                config_dir.display()
            )
        })?;
        let pid = child.id().context("missing sidecar PID")?;
        tracing::Span::current().record("pid", pid);
        let (terminated, termination) = oneshot::channel();
        let released = execution.release_after_exit(pid, termination);
        let (finished, drained) = oneshot::channel();
        let exit = share_exit(async move {
            let _ = drained.await;
            released.await
        });
        self.sidecar.lock().exit = Some(exit.clone());
        #[cfg(target_os = "windows")]
        let job = create_and_assign_sidecar_job(pid)?;
        let stdout = child.stdout.take().context("missing sidecar stdout")?;
        let stderr = child.stderr.take().context("missing sidecar stderr")?;
        let (stop, request) = watch::channel(None);
        tokio::spawn(async move {
            let status = wait_for_exit_and_drain_output(
                wait_for_child(&mut child, request),
                futures::future::join(drain_sidecar_output(stdout), drain_sidecar_output(stderr)),
            )
            .await;
            match status {
                Ok(status) => {
                    Logger::global().writer_sidecar_log(Level::Info, &format!("Process terminated: {status}"));
                    let _ = terminated.send(());
                }
                Err(error) => logging!(warn, Type::Core, "Failed to stop sidecar PID {pid}: {error:#}"),
            }
            let _ = finished.send(());
        });

        let readiness = tokio::select! {
            biased;
            result = exit.clone() => {
                result.context("Sidecar exit monitoring failed")?;
                anyhow::bail!("Sidecar exited before the API became ready");
            }
            result = Self::wait_for_core_api() => result,
        };
        if let Err(readiness_error) = readiness {
            drop(stop);
            self.wait_for_sidecar_exit().await?;
            return Err(readiness_error);
        }
        anyhow::ensure!(!stop.is_closed(), "Sidecar exited during startup");
        let generation = self.mark_core_ready();
        self.sidecar.lock().process = Some(SidecarProcess {
            generation,
            stop,
            session_deadline: None,
            #[cfg(target_os = "windows")]
            _job: job,
        });
        AsyncHandler::spawn(move || async move {
            if exit.await.is_ok() {
                let manager = Self::global();
                manager.invalidate_core_readiness_if(generation);
                manager.clear_terminated_sidecar(generation).await;
            }
        });
        self.core_started(RunningMode::Sidecar);
        self.restore_selected_nodes().await;

        Ok(())
    }

    pub(super) fn shorten_sidecar_stop(&self, deadline: Instant) {
        if let Some(process) = self.sidecar.lock().process.as_mut() {
            process.session_deadline = Some(process.session_deadline.map_or(deadline, |time| time.min(deadline)));
            process.stop.send_if_modified(|current| {
                if current.is_some_and(|time| deadline < time) {
                    *current = Some(deadline);
                    return true;
                }
                false
            });
        }
    }

    pub(super) async fn stop_core_by_sidecar_unprepared(&self, deadline: Option<Instant>) -> Result<()> {
        let latest = Instant::now() + SIDECAR_SHUTDOWN_GRACE;
        let kill_by = deadline.map_or(latest, |time| time.min(latest));
        if let Some(process) = &self.sidecar.lock().process {
            let kill_by = process.session_deadline.map_or(kill_by, |time| time.min(kill_by));
            process
                .stop
                .send_modify(|current| *current = Some(current.map_or(kill_by, |time| time.min(kill_by))));
        }
        self.wait_for_sidecar_exit().await?;
        self.sidecar.lock().process.take();
        CLASH_LOGGER.clear_logs();
        self.core_stopped();
        Ok(())
    }

    pub(super) async fn wait_for_sidecar_exit(&self) -> Result<()> {
        // The lifecycle lock serializes callers. Keep a receipt in the session across timeouts.
        let exit = self.sidecar.lock().exit.clone();
        if let Some(exit) = exit {
            tokio::time::timeout(SIDECAR_SHUTDOWN_GRACE + Duration::from_secs(1), exit)
                .await
                .context("Sidecar has not exited; core handoff is blocked")?
                .context("Sidecar exit monitoring failed")?;
            self.sidecar.lock().exit.take();
        }
        Ok(())
    }

    pub(super) async fn start_core_by_service(&self) -> Result<()> {
        self.core_starting();
        let service_ipc = dirs::ipc_path()?;
        let config_file = Config::generate_file().await?;
        handle::Handle::app_handle()
            .mihomo()
            .update_socket_path(dirs::path_to_str(&service_ipc)?.to_owned())?;

        self.start_core_by_service_with_config(&config_file).await
    }

    #[tracing::instrument(skip_all, level = "info", fields(config_file = %config_file.display()))]
    pub(super) async fn start_core_by_service_with_config(&self, config_file: &Path) -> Result<()> {
        #[cfg(target_os = "windows")]
        {
            use crate::constants::timing;
            retry_service_start(timing::SERVICE_START_RETRIES, timing::SERVICE_START_RETRY_DELAY, || {
                service::run_core_by_service(config_file)
            })
            .await?;
            self.mark_core_ready();
            self.core_started(RunningMode::Service);
            self.restore_selected_nodes().await;
            service::request_runtime_provider_sync(timing::RUNTIME_PROVIDER_SYNC_DELAY);
            Ok(())
        }

        #[cfg(not(target_os = "windows"))]
        {
            service::run_core_by_service(config_file).await?;
            self.mark_core_ready();
            self.core_started(RunningMode::Service);
            self.restore_selected_nodes().await;
            service::request_runtime_provider_sync(crate::constants::timing::RUNTIME_PROVIDER_SYNC_DELAY);
            Ok(())
        }
    }

    pub(super) async fn stop_core_by_service(&self) -> Result<()> {
        service::stop_core_by_service().await?;
        self.core_stopped();
        Ok(())
    }

    async fn clear_terminated_sidecar(&self, terminated_generation: u64) {
        let _life = self.lifecycle_lock.lock().await;
        let process = {
            let mut session = self.sidecar.lock();
            let current = session.process.as_ref().map(|process| process.generation);
            if !should_clear_terminated_sidecar(&self.get_running_mode(), current, terminated_generation) {
                return;
            }
            session.process.take()
        };
        drop(process);
        CLASH_LOGGER.clear_logs();
        proxy_control::stop_guard().await;
        self.core_stopped();
        if let Err(error) = self.clear_abandoned_proxy_handoff().await {
            logging!(
                warn,
                Type::Core,
                "Failed to clear proxy after late Sidecar exit: {error:#}"
            );
        }
    }
}

#[cfg(unix)]
fn discard_unwritable_core_cache(config_dir: &Path) {
    let cache = config_dir.join("cache.db");
    // Appending neither creates nor truncates, so this only asks whether a write would be allowed.
    match std::fs::OpenOptions::new().append(true).open(&cache) {
        Ok(_) => {}
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(error) if error.kind() == std::io::ErrorKind::PermissionDenied => {
            // Unlinking is governed by the directory, which the current user owns.
            match std::fs::remove_file(&cache) {
                Ok(()) => logging!(
                    info,
                    Type::Core,
                    "Discarded a core cache the current user cannot write: {}",
                    cache.display()
                ),
                Err(error) => logging!(
                    warn,
                    Type::Core,
                    "Failed to discard the unwritable core cache {}: {error}",
                    cache.display()
                ),
            }
        }
        Err(error) => logging!(
            warn,
            Type::Core,
            "Failed to probe the core cache {}: {error}",
            cache.display()
        ),
    }
}

#[cfg(all(test, unix))]
mod core_cache_tests {
    use super::discard_unwritable_core_cache;
    use std::os::unix::fs::PermissionsExt as _;

    fn scratch(name: &str) -> anyhow::Result<std::path::PathBuf> {
        let root = std::env::temp_dir().join(format!("clash-verge-core-cache-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root)?;
        Ok(root)
    }

    #[test]
    fn an_unwritable_cache_is_discarded() -> anyhow::Result<()> {
        // root ignores the permission bits, so the probe cannot fail there.
        if unsafe { tauri_plugin_clash_verge_sysinfo::libc::geteuid() } == 0 {
            return Ok(());
        }
        let root = scratch("unwritable")?;
        let cache = root.join("cache.db");
        std::fs::write(&cache, b"stale")?;
        std::fs::set_permissions(&cache, std::fs::Permissions::from_mode(0o444))?;

        discard_unwritable_core_cache(&root);

        assert!(!cache.exists(), "an unwritable cache must not be handed to the core");
        let _ = std::fs::remove_dir_all(&root);
        Ok(())
    }

    #[test]
    fn a_writable_cache_is_kept() -> anyhow::Result<()> {
        let root = scratch("writable")?;
        let cache = root.join("cache.db");
        std::fs::write(&cache, b"live")?;

        discard_unwritable_core_cache(&root);

        assert_eq!(
            std::fs::read(&cache)?,
            b"live",
            "a writable cache carries the stored selections and must survive"
        );
        let _ = std::fs::remove_dir_all(&root);
        Ok(())
    }

    #[test]
    fn a_missing_cache_is_not_an_error() -> anyhow::Result<()> {
        let root = scratch("missing")?;

        discard_unwritable_core_cache(&root);

        assert!(!root.join("cache.db").exists());
        let _ = std::fs::remove_dir_all(&root);
        Ok(())
    }
}

#[cfg(test)]
mod readiness_tests {
    use super::{claim_core_readiness_generation, poll_core_readiness, should_clear_terminated_sidecar};
    use crate::core::manager::{CoreManager, RunningMode};
    use std::{
        sync::atomic::{AtomicU64, Ordering},
        time::Duration,
    };

    #[test]
    fn core_occupancy_explanation_preserves_the_original_error() {
        for detail in [
            "process verge-mihomo remains after IPC failure; refusing a second core",
            "process verge-mihomo-alpha.exe (PID 123) is still running; refusing a second core",
        ] {
            let error = super::explain_core_occupancy(anyhow::anyhow!(detail));
            assert_eq!(error.to_string(), clash_verge_i18n::t!("core.alreadyRunning"));
            assert_eq!(error.root_cause().to_string(), detail);
        }
        let error = super::explain_core_occupancy(anyhow::anyhow!("could not inspect remaining cores"));
        assert_eq!(error.to_string(), "could not inspect remaining cores");
    }

    #[tokio::test(start_paused = true)]
    async fn core_api_retries_connection_failures_until_ready() -> anyhow::Result<()> {
        let start = tokio::time::Instant::now();
        poll_core_readiness(start + super::CORE_API_READY_TIMEOUT, || async {
            anyhow::ensure!(start.elapsed() >= Duration::from_secs(8), "not listening");
            Ok(())
        })
        .await
    }

    #[tokio::test(start_paused = true)]
    async fn sidecar_stop_requires_exit_confirmation() {
        let manager = CoreManager::isolated();
        manager.core_started(RunningMode::Sidecar);
        let (tx, rx) = tokio::sync::oneshot::channel();
        manager.sidecar.lock().exit = Some(super::share_exit(tokio::spawn(async move {
            let _ = rx.await;
        })));
        assert!(manager.stop_core_by_sidecar_unprepared(None).await.is_err());
        assert_eq!(*manager.get_running_mode(), RunningMode::Sidecar);
        assert!(manager.stop_core_by_sidecar_unprepared(None).await.is_err());
        tx.send(()).unwrap();
        manager.stop_core_by_sidecar_unprepared(None).await.unwrap();
        assert_eq!(*manager.get_running_mode(), RunningMode::NotRunning);
    }

    #[tokio::test(start_paused = true)]
    async fn a_slow_api_response_can_finish_within_the_startup_budget() -> anyhow::Result<()> {
        poll_core_readiness(tokio::time::Instant::now() + super::CORE_API_READY_TIMEOUT, || async {
            tokio::time::sleep(Duration::from_millis(500)).await;
            Ok(())
        })
        .await
    }

    #[tokio::test(start_paused = true)]
    async fn stalled_api_request_times_out_at_the_startup_deadline() {
        let start = tokio::time::Instant::now();
        let result = poll_core_readiness(start + super::CORE_API_READY_TIMEOUT, std::future::pending).await;
        assert!(result.is_err());
        assert_eq!(start.elapsed(), Duration::from_secs(15));
    }

    #[tokio::test(start_paused = true)]
    async fn sidecar_exit_drains_tail_without_waiting_forever_for_inherited_pipes() {
        let mut drained = false;
        super::wait_for_exit_and_drain_output(std::future::ready(()), async {
            tokio::task::yield_now().await;
            drained = true;
        })
        .await;
        assert!(drained);
        tokio::time::timeout(
            Duration::from_secs(1),
            super::wait_for_exit_and_drain_output(std::future::ready(()), std::future::pending::<()>()),
        )
        .await
        .unwrap();
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn session_ending_shortens_an_in_flight_sidecar_stop() -> anyhow::Result<()> {
        use tokio::io::AsyncReadExt as _;
        use tokio::time::{Instant, timeout};
        for ending_first in [true, false] {
            let manager = CoreManager::isolated();
            let mut child = tokio::process::Command::new("/bin/sh")
                .args(["-c", "trap '' TERM; printf x; exec sleep 10"])
                .kill_on_drop(true)
                .stdout(std::process::Stdio::piped())
                .spawn()?;
            child.stdout.take().unwrap().read_u8().await?;
            let (stop, request) = tokio::sync::watch::channel(None);
            let mut observed = request.clone();
            let exit = tokio::spawn(async move {
                let status = super::wait_for_child(&mut child, request).await.unwrap();
                assert!(!status.success());
            });
            manager.sidecar.lock().exit = Some(super::share_exit(exit));
            manager.sidecar.lock().process = Some(super::SidecarProcess {
                generation: 1,
                stop,
                session_deadline: None,
            });
            manager.core_started(RunningMode::Sidecar);
            let life = manager.lifecycle_lock.lock().await;
            let deadline = Instant::now() + Duration::from_millis(200);
            let ending = manager.stop_core(Some(deadline));
            let stop = manager.stop_core_by_sidecar_unprepared(None);
            tokio::pin!(ending, stop);
            if !ending_first {
                assert!(futures::poll!(&mut stop).is_pending());
                assert!(observed.borrow_and_update().is_some_and(|time| time > deadline));
            }
            assert!(futures::poll!(&mut ending).is_pending());
            if ending_first {
                assert!(observed.borrow().is_none());
                assert!(futures::poll!(&mut stop).is_pending());
            }
            assert_eq!(*observed.borrow(), Some(deadline));
            timeout(Duration::from_secs(2), stop).await??;
            drop(life);
            ending.await?;
        }
        Ok(())
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn sidecar_uses_term_before_escalating_to_kill() -> anyhow::Result<()> {
        use std::os::unix::process::ExitStatusExt as _;
        use tokio::io::AsyncReadExt as _;
        use tokio::time::Instant;
        for (handler, signal) in [("exit 42", None), ("", Some(libc::SIGKILL))] {
            let mut child = tokio::process::Command::new("/bin/sh")
                .args(["-c", &format!("trap '{handler}' TERM; printf x; while :; do :; done")])
                .kill_on_drop(true)
                .stdout(std::process::Stdio::piped())
                .spawn()?;
            child.stdout.take().unwrap().read_u8().await?;
            let (tx, rx) = tokio::sync::watch::channel(None);
            let grace = if signal.is_none() {
                super::SIDECAR_SHUTDOWN_GRACE
            } else {
                Duration::from_millis(200)
            };
            let deadline = Instant::now() + grace;
            tx.send(Some(deadline)).unwrap();
            let status = super::wait_for_child(&mut child, rx).await?;
            assert_eq!(status.signal(), signal);
            if signal.is_none() {
                assert_eq!(status.code(), Some(42));
            } else {
                assert!(Instant::now() >= deadline);
            }
        }
        Ok(())
    }

    #[test]
    fn only_the_current_sidecar_termination_clears_local_state() {
        assert!(should_clear_terminated_sidecar(&RunningMode::Sidecar, Some(42), 42));
        assert!(!should_clear_terminated_sidecar(&RunningMode::Sidecar, Some(43), 42));
        assert!(!should_clear_terminated_sidecar(&RunningMode::Service, Some(42), 42));
        assert!(!should_clear_terminated_sidecar(&RunningMode::NotRunning, None, 42));
    }

    #[test]
    fn core_readiness_generation_can_only_be_claimed_once() {
        let generation = AtomicU64::new(7);

        assert!(claim_core_readiness_generation(&generation, 7));
        assert_eq!(generation.load(Ordering::Acquire), 8);
        assert!(!claim_core_readiness_generation(&generation, 7));
    }

    #[test]
    fn invalidated_core_readiness_cannot_be_recaptured_from_stale_mode() {
        let manager = CoreManager::isolated();
        manager.mark_core_ready();
        manager.core_started(RunningMode::Service);

        manager.invalidate_core_readiness();

        assert_eq!(*manager.get_running_mode(), RunningMode::Service);
        assert_eq!(manager.current_core_readiness_generation(), None);
    }
}

#[cfg(target_os = "windows")]
fn create_and_assign_sidecar_job(child_pid: u32) -> Result<OwnedHandle> {
    unsafe {
        let raw_job: HANDLE = CreateJobObjectW(std::ptr::null(), std::ptr::null());
        if raw_job.is_null() {
            return Err(last_win32_error("CreateJobObjectW failed"));
        }
        let job = OwnedHandle::from_raw_handle(raw_job);
        let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;

        let set_info_result = SetInformationJobObject(
            job.as_raw_handle() as HANDLE,
            JobObjectExtendedLimitInformation,
            &mut info as *mut _ as *mut _,
            std::mem::size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
        );
        if set_info_result == 0 {
            return Err(last_win32_error("SetInformationJobObject failed"));
        }

        let raw_process_handle = OpenProcess(
            PROCESS_SET_QUOTA | PROCESS_TERMINATE | PROCESS_QUERY_INFORMATION,
            0,
            child_pid,
        );
        if raw_process_handle.is_null() {
            return Err(last_win32_error("OpenProcess failed"));
        }
        let process_handle = OwnedHandle::from_raw_handle(raw_process_handle);

        let assign_result = AssignProcessToJobObject(job.as_raw_handle(), process_handle.as_raw_handle());
        if assign_result == 0 {
            return Err(last_win32_error("AssignProcessToJobObject failed"));
        }

        Ok(job)
    }
}

#[cfg(target_os = "windows")]
fn last_win32_error(operation: &'static str) -> anyhow::Error {
    anyhow::Error::new(std::io::Error::last_os_error()).context(operation)
}

#[cfg(all(test, target_os = "windows"))]
mod tests {
    use super::create_and_assign_sidecar_job;
    use anyhow::Result;
    use std::{
        process::{Child, Command, Stdio},
        thread::sleep,
        time::{Duration, Instant},
    };

    // Use ping directly as a long-lived process without a cmd.exe intermediary.
    fn spawn_long_lived() -> Result<Child> {
        let child = Command::new("ping")
            .args(["-n", "999", "127.0.0.1"])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()?;
        Ok(child)
    }

    fn wait_until_exited(child: &mut Child, timeout: Duration) -> Result<bool> {
        let deadline = Instant::now() + timeout;
        loop {
            if child.try_wait()?.is_some() {
                return Ok(true);
            }
            if Instant::now() >= deadline {
                return Ok(false);
            }
            sleep(Duration::from_millis(50));
        }
    }

    #[test]
    fn job_kills_child_on_handle_drop() -> Result<()> {
        let mut child = spawn_long_lived()?;

        let job = create_and_assign_sidecar_job(child.id())?;

        assert!(
            child.try_wait()?.is_none(),
            "child should still be running after being assigned to the job"
        );

        drop(job);

        assert!(
            wait_until_exited(&mut child, Duration::from_secs(5))?,
            "child should be terminated after the job handle is dropped"
        );

        Ok(())
    }

    #[test]
    fn returns_err_for_invalid_pid() {
        let result = create_and_assign_sidecar_job(0xFFFF_FFFC);
        assert!(result.is_err(), "expected Err for a non-existent PID");
    }
}
