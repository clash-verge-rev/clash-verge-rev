//! In-app core upgrade.
//!
//! The core replaces itself by truncating its own running executable in place, which macOS
//! kills under Hardened Runtime and which leaves a 0-byte core behind when interrupted
//! (clash-verge-rev#6834). Verge downloads the release itself instead, stages a verified
//! copy beside the managed core and renames it into place: `rename` never touches the inode
//! the running core is executing from, so no page validation can fail.

use crate::{
    config::{Config, IVerge},
    core::{CoreManager, manager::RunningMode, updater::DownloadEvent},
    utils::{
        dirs,
        network::{NetworkManager, ProxyType},
    },
};
use anyhow::{Context as _, Result, anyhow, bail};
use clash_verge_logging::{Type, logging};
use std::{
    ffi::OsStr,
    fs::File,
    io::Write as _,
    path::{Path, PathBuf},
    process::Command,
    sync::atomic::{AtomicBool, AtomicU64, Ordering},
};
use tokio_util::sync::CancellationToken;

mod binaries;
use binaries::{Archive, Binary, Release, VersionProbe};

const VERSION_TIMEOUT_SECS: u64 = 20;
const PROXIES: &[ProxyType] = &[ProxyType::Localhost, ProxyType::System, ProxyType::None];
const PACKAGE_STALL_SECS: u64 = 30;
const MAX_VERSION_BYTES: usize = 1024;
const MAX_PACKAGE_BYTES: usize = 64 * 1024 * 1024;

static STAGING_GENERATION: AtomicU64 = AtomicU64::new(0);
/// `.rollback` and `.old` are fixed paths, so two upgrades must not overlap.
static UPGRADE_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
static DOWNLOAD_CANCEL: parking_lot::Mutex<Option<CancellationToken>> = parking_lot::Mutex::new(None);

#[derive(Debug, serde::Serialize, specta::Type)]
pub struct CoreUpgradeReport {
    /// False when the managed core was already at the latest version.
    pub upgraded: bool,
}

pub async fn upgrade_core(force: bool) -> Result<CoreUpgradeReport> {
    let _serialized = UPGRADE_LOCK.lock().await;
    let core = Config::verge().await.latest_arc().get_valid_clash_core();
    tracing::Span::current().record("core", tracing::field::display(&core));
    let binary = Binary::current(&core)?;
    let target = dirs::clash_core_path(&core)?;

    // A core already broken by the in-place updater cannot report a version; upgrading is the repair.
    let installed = binary.installed_id(&target).await.unwrap_or_else(|error| {
        logging!(warn, Type::Core, "core upgrade: unreadable installed core: {error:#}");
        std::string::String::new()
    });

    let span = tracing::Span::current();
    span.record("from", tracing::field::display(&installed));
    let PreparedCore { staged, license } = binary.prepare(&target, &installed, force, &|_| {}, PROXIES).await?;
    let Some(staged) = staged else {
        if let Some(license) = license {
            license.save(&target)?;
        }
        return Ok(CoreUpgradeReport { upgraded: false });
    };

    if binary.compare_sha256 {
        atomic_write(&target.with_extension("pending"), b"")?;
    }

    let rollback = target.with_file_name(format!(".{core}.rollback"));
    let _ = std::fs::remove_file(&rollback);
    let restorable = !installed.is_empty() && std::fs::hard_link(&target, &rollback).is_ok();

    // Decided before anything can crash: after a failed restart the mode reads NotRunning, which
    // says nothing about whether this upgrade went through the Service.
    let service_mode = matches!(*CoreManager::global().get_running_mode(), RunningMode::Service);

    let mut result = staged.publish(&target);
    let service_staging = if result.is_ok() && service_mode {
        result =
            crate::core::service::stage_approved_core(&target).context("core replaced but not accepted by the service");
        if result.is_ok() {
            ServiceStaging::Succeeded
        } else {
            ServiceStaging::Refused
        }
    } else {
        ServiceStaging::NotAttempted
    };
    if result.is_ok() {
        result = CoreManager::global()
            .restart_core()
            .await
            .context("core replaced but failed to restart");
    }

    if let Err(error) = result {
        // Put the previous core back when its file is gone or its process is down. A failure
        // after the new core started must keep the new file instead. A service that refused the
        // new core also restores: leaving the new file would make a retry read the new version
        // and report nothing to do while the service keeps running the old core.
        let core_is_down = matches!(*CoreManager::global().get_running_mode(), RunningMode::NotRunning);
        if restorable
            && (matches!(service_staging, ServiceStaging::Refused) || core_is_down || !target.exists())
            && std::fs::rename(&rollback, &target).is_ok()
        {
            logging!(warn, Type::Core, "core upgrade: rolled back to {installed:?}");
            if matches!(service_staging, ServiceStaging::Succeeded)
                && let Err(stage_error) = crate::core::service::stage_approved_core(&target)
            {
                logging!(
                    warn,
                    Type::Core,
                    "core upgrade: could not restore the service copy: {stage_error:#}"
                );
            }
            if core_is_down {
                let _ = CoreManager::global().restart_core().await;
            }
        }
        // Renaming one hard link over the other succeeds without consuming the name.
        let _ = std::fs::remove_file(&rollback);
        // Redundant once the rollback link exists; without one it is the only copy left.
        #[cfg(windows)]
        if restorable {
            let _ = std::fs::remove_file(target.with_extension("old"));
        }
        return Err(error);
    }
    let _ = std::fs::remove_file(&rollback);
    // The displaced core could not be deleted while it was still executing.
    #[cfg(windows)]
    let _ = std::fs::remove_file(target.with_extension("old"));

    if let Some(license) = license {
        license
            .save(&target)
            .context("core restarted but failed to save the core license")?;
    }
    if binary.compare_sha256 {
        std::fs::remove_file(target.with_extension("pending")).context("could not clear the core upgrade marker")?;
    }

    Ok(CoreUpgradeReport { upgraded: true })
}

#[derive(Clone, Copy)]
enum ServiceStaging {
    NotAttempted,
    Succeeded,
    Refused,
}

/// Installs a core that is not bundled with the app; returns false when cancelled.
pub async fn download_core(core: &str, on_event: impl Fn(DownloadEvent) + Sync) -> Result<bool> {
    if core == IVerge::BUNDLED_CLASH_CORE || !IVerge::VALID_CLASH_CORES.contains(&core) {
        bail!("clash core {core} cannot be downloaded");
    }
    // A download waiting here has no cancel token yet, so it must not queue behind an upgrade.
    let _serialized = UPGRADE_LOCK
        .try_lock()
        .context("another core upgrade or download is in progress")?;
    let target = dirs::clash_core_path(core)?;
    if target.is_file() {
        return Ok(true);
    }

    let cancel = CancellationToken::new();
    *DOWNLOAD_CANCEL.lock() = Some(cancel.clone());
    let installed = tokio::select! {
        installed = install_core(core, &target, &on_event) => installed,
        () = cancel.cancelled() => Ok(()),
    };
    DOWNLOAD_CANCEL.lock().take();
    installed?;
    // A cancel that raced the last poll still wins.
    Ok(!cancel.is_cancelled())
}

pub fn cancel_core_download() {
    // Cancelled under the lock, so the state `download_core` reads after taking the token back is final.
    let mut slot = DOWNLOAD_CANCEL.lock();
    if let Some(cancel) = slot.take() {
        cancel.cancel();
    }
}

async fn install_core(core: &str, target: &Path, on_event: &(dyn Fn(DownloadEvent) + Sync)) -> Result<()> {
    let binary = Binary::current(core)?;
    if let Some(directory) = target.parent() {
        std::fs::create_dir_all(directory).with_context(|| format!("failed to create {}", directory.display()))?;
    }
    let PreparedCore { staged, license } = binary.prepare(target, "", true, on_event, PROXIES).await?;
    let staged = staged.context("missing staged core")?;
    if let Some(license) = license {
        license.save(target)?;
    }
    staged.publish(target)
}

fn atomic_write(target: &Path, bytes: &[u8]) -> Result<()> {
    let (path, mut file) = create_staging_file(
        target.parent().context("missing core directory")?,
        target.file_name().context("missing file name")?,
    )?;
    let staged = StagedCore { path };
    file.write_all(bytes)?;
    file.sync_all()?;
    drop(file);
    std::fs::rename(&staged.path, target).with_context(|| format!("failed to publish {}", target.display()))
}

struct PreparedCore {
    staged: Option<StagedCore>,
    license: Option<License>,
}

struct License {
    bytes: Vec<u8>,
    file: String,
}

impl License {
    fn save(&self, target: &Path) -> Result<()> {
        atomic_write(&target.with_file_name(&self.file), &self.bytes)
    }
}

impl Binary {
    async fn installed_id(&self, target: &Path) -> Result<String> {
        if self.compare_sha256 {
            let path = target.to_owned();
            tokio::task::spawn_blocking(move || clash_verge_service_ipc::management::sha256_file(&path)).await?
        } else {
            read_core_version(target, &self.probe)
        }
    }

    fn needs_replacement(&self, release: &Release, target: &Path, installed: &str, force: bool) -> Result<bool> {
        if self.compare_sha256 {
            Ok(force
                || Some(installed) != release.sha256.as_deref()
                || target.with_extension("pending").try_exists()?)
        } else {
            Ok(force || installed != release.version)
        }
    }

    async fn prepare(
        &self,
        target: &Path,
        installed: &str,
        force: bool,
        on_event: &(dyn Fn(DownloadEvent) + Sync),
        proxies: &[ProxyType],
    ) -> Result<PreparedCore> {
        let (proxy, release) = self.resolve(proxies).await?;
        tracing::Span::current().record("to", tracing::field::display(&release.version));
        logging!(debug, Type::Core, "core upgrade: latest release resolved via {proxy:?}");
        let replace = self.needs_replacement(&release, target, installed, force)?;
        let need_license = release.license.as_ref().is_some_and(|spec| {
            replace
                || !std::fs::read(target.with_file_name(&spec.file))
                    .is_ok_and(|bytes| verify_sha256(&bytes, &spec.sha256, &spec.asset).is_ok())
        });
        if !replace && !need_license {
            return Ok(PreparedCore {
                staged: None,
                license: None,
            });
        }

        let mut errors = Vec::new();
        for source in &self.sources {
            let base = format!("{}/download/{}", source.as_str().trim_end_matches('/'), release.tag);
            match self
                .prepare_from_source(proxy, &base, &release, target, replace, need_license, on_event)
                .await
            {
                Ok(prepared) => {
                    if prepared.staged.is_some() {
                        on_event(DownloadEvent::Finished);
                    }
                    return Ok(prepared);
                }
                Err(error) => errors.push(format!("{source}: {error:#}")),
            }
        }
        bail!("all core sources failed: {}", errors.join("; "))
    }

    #[allow(clippy::too_many_arguments)]
    async fn prepare_from_source(
        &self,
        proxy: ProxyType,
        base: &str,
        release: &Release,
        target: &Path,
        replace: bool,
        need_license: bool,
        on_event: &(dyn Fn(DownloadEvent) + Sync),
    ) -> Result<PreparedCore> {
        let license = if need_license && let Some(spec) = &release.license {
            let bytes = download_package(proxy, &format!("{base}/{}", spec.asset), &|_| {}).await?;
            verify_sha256(&bytes, &spec.sha256, &spec.asset)?;
            Some(License {
                bytes,
                file: spec.file.clone(),
            })
        } else {
            None
        };
        if !replace {
            return Ok(PreparedCore { staged: None, license });
        }

        let package = download_package(proxy, &format!("{base}/{}", release.asset), on_event).await?;
        if let Some(hash) = &release.sha256 {
            verify_sha256(&package, hash, &release.asset)?;
        }
        let staged = stage_core(self, target, &package, &release.version)?;
        Ok(PreparedCore {
            staged: Some(staged),
            license,
        })
    }

    #[tracing::instrument(skip_all, level = "debug")]
    async fn resolve(&self, proxies: &[ProxyType]) -> Result<(ProxyType, Release)> {
        let mut last_error = None;
        for &proxy in proxies {
            match self.fetch_release(proxy).await {
                Ok(release) => return Ok((proxy, release)),
                Err(error) => {
                    logging!(
                        debug,
                        Type::Core,
                        "core upgrade: metadata via {proxy:?} failed: {error:#}"
                    );
                    last_error = Some(error);
                }
            }
        }
        Err(last_error.unwrap_or_else(|| anyhow!("failed to read core metadata from {}", self.release_url())))
    }

    async fn fetch_release(&self, proxy: ProxyType) -> Result<Release> {
        let url = self.release_url().as_str();
        let network = NetworkManager::new();
        let response = network
            .get(url, proxy, Some(VERSION_TIMEOUT_SECS), None, false)
            .await
            .with_context(|| format!("{proxy:?} could not reach {url}"))?;
        anyhow::ensure!(
            response.status().is_success(),
            "{url} returned status {}",
            response.status()
        );
        if let Some(version_asset) = self.version_asset() {
            let version_url = self.release_url().join(version_asset)?;
            let bytes = network
                .get_bytes(
                    version_url.as_str(),
                    proxy,
                    VERSION_TIMEOUT_SECS,
                    MAX_VERSION_BYTES,
                    &|_, _| {},
                )
                .await
                .with_context(|| format!("failed to download {version_url}"))?;
            self.parse_release_with_version(response.text(), &bytes)
                .with_context(|| format!("invalid metadata from {url}"))
        } else {
            self.parse_release(response.text())
                .with_context(|| format!("invalid metadata from {url}"))
        }
    }
}

fn verify_sha256(bytes: &[u8], expected: &str, name: &str) -> Result<()> {
    use sha2::{Digest as _, Sha256};
    let actual = hex::encode(Sha256::digest(bytes));
    anyhow::ensure!(actual == expected, "SHA256 mismatch for {name}");
    Ok(())
}

fn is_plain_token(version: &str) -> bool {
    version.starts_with(|c: char| c.is_ascii_alphanumeric())
        && version.len() <= 64
        && version
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_'))
}

async fn download_package(proxy: ProxyType, url: &str, on_event: &(dyn Fn(DownloadEvent) + Sync)) -> Result<Vec<u8>> {
    logging!(info, Type::Core, "core upgrade: downloading {url}");

    let started = AtomicBool::new(false);
    NetworkManager::new()
        .get_bytes(
            url,
            proxy,
            PACKAGE_STALL_SECS,
            MAX_PACKAGE_BYTES,
            &|chunk_length, content_length| {
                if !started.swap(true, Ordering::Relaxed) {
                    on_event(DownloadEvent::Started { content_length });
                }
                on_event(DownloadEvent::Progress { chunk_length });
            },
        )
        .await
        .with_context(|| format!("failed to download {url}"))
}

struct StagedCore {
    path: PathBuf,
}

impl Drop for StagedCore {
    fn drop(&mut self) {
        match std::fs::remove_file(&self.path) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => logging!(
                warn,
                Type::Core,
                "core upgrade: failed to clean {}: {error}",
                self.path.display()
            ),
        }
    }
}

fn stage_core(binary: &Binary, target: &Path, package: &[u8], version: &str) -> Result<StagedCore> {
    let directory = target
        .parent()
        .with_context(|| format!("the managed core has no parent directory: {}", target.display()))?;
    let core_name = target
        .file_name()
        .with_context(|| format!("the managed core has no file name: {}", target.display()))?;

    let (path, mut file) = create_staging_file(directory, core_name)?;
    let staged = StagedCore { path };

    unpack(binary.archive, package, &mut file)
        .with_context(|| format!("failed to unpack the core package for {version}"))?;

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;

        let mut permissions = file
            .metadata()
            .with_context(|| format!("failed to inspect {}", staged.path.display()))?
            .permissions();
        permissions.set_mode(0o755);
        file.set_permissions(permissions)
            .with_context(|| format!("failed to make {} executable", staged.path.display()))?;
    }

    file.sync_all()
        .with_context(|| format!("failed to flush {}", staged.path.display()))?;
    drop(file);

    let staged_version = read_core_version(&staged.path, &binary.probe).context("the staged core is not runnable")?;
    if staged_version != version {
        bail!("the staged core reports {staged_version}, expected {version}");
    }

    Ok(staged)
}

fn create_staging_file(directory: &Path, core_name: &OsStr) -> Result<(PathBuf, File)> {
    use clash_verge_task::retry::{RetryError, RetryPolicy, retry_sync};
    retry_sync(
        RetryPolicy::fixed(
            std::num::NonZeroUsize::MIN.saturating_add(31),
            std::time::Duration::ZERO,
        ),
        |_| {
            let generation = STAGING_GENERATION.fetch_add(1, Ordering::Relaxed);
            let path = directory.join(format!(
                ".{}.{}.{generation}.tmp",
                core_name.to_string_lossy(),
                std::process::id()
            ));

            match File::options().write(true).create_new(true).open(&path) {
                Ok(file) => Ok((path, file)),
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => Err(RetryError::Retry(
                    anyhow::anyhow!("failed to create a unique staging file in {}", directory.display()),
                )),
                Err(error) => Err(RetryError::Stop(
                    anyhow::Error::from(error).context(format!("failed to create {}", path.display())),
                )),
            }
        },
    )
}

fn unpack(format: Archive, package: &[u8], out: &mut File) -> Result<()> {
    match format {
        Archive::Zip => {
            let mut archive = zip::ZipArchive::new(std::io::Cursor::new(package)).context("invalid core archive")?;
            let mut entry = archive.by_index(0).context("the core archive is empty")?;
            std::io::copy(&mut entry, out).context("failed to extract the core")?;
        }
        Archive::Gz => {
            let mut decoder = flate2::read::GzDecoder::new(package);
            std::io::copy(&mut decoder, out).context("failed to decompress the core")?;
        }
        Archive::Raw => {
            out.write_all(package).context("failed to write the core")?;
        }
    }
    Ok(())
}

impl StagedCore {
    #[cfg(not(windows))]
    fn publish(self, target: &Path) -> Result<()> {
        std::fs::rename(&self.path, target)
            .with_context(|| format!("failed to publish the core to {}", target.display()))
    }

    #[cfg(windows)]
    fn publish(self, target: &Path) -> Result<()> {
        if std::fs::rename(&self.path, target).is_ok() {
            return Ok(());
        }

        // A running executable cannot be replaced on Windows, but it can be moved aside.
        let displaced = target.with_extension("old");
        let _ = std::fs::remove_file(&displaced);
        std::fs::rename(target, &displaced)
            .with_context(|| format!("failed to move the running core aside from {}", target.display()))?;

        if let Err(error) = std::fs::rename(&self.path, target) {
            return match std::fs::rename(&displaced, target) {
                Ok(()) => Err(error).with_context(|| format!("failed to publish the core to {}", target.display())),
                Err(restore) => Err(error).with_context(|| {
                    format!(
                        "failed to publish the core to {} and to restore it from {}: {restore}",
                        target.display(),
                        displaced.display()
                    )
                }),
            };
        }

        let _ = std::fs::remove_file(&displaced);
        Ok(())
    }
}

/// Keeps the `-v` probe and codesign from flashing a console window.
#[cfg(windows)]
fn new_command(program: impl AsRef<OsStr>) -> Command {
    use std::os::windows::process::CommandExt as _;

    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    let mut command = Command::new(program);
    command.creation_flags(CREATE_NO_WINDOW);
    command
}

#[cfg(not(windows))]
fn new_command(program: impl AsRef<OsStr>) -> Command {
    Command::new(program)
}

fn read_core_version(path: &Path, probe: &VersionProbe) -> Result<String> {
    let output = new_command(path)
        .arg(&probe.arg)
        .output()
        .with_context(|| format!("failed to run {} {}", path.display(), probe.arg))?;

    if !output.status.success() {
        bail!("{} {} exited with {}", path.display(), probe.arg, output.status);
    }

    let stdout = String::from_utf8_lossy(&output.stdout);
    probe
        .parse(&stdout)
        .map(str::to_owned)
        .with_context(|| format!("unexpected version output from {}: {stdout}", path.display()))
}

#[cfg(test)]
mod tests {
    use super::is_plain_token;

    #[test]
    fn only_plain_version_tokens_reach_the_package_url() {
        assert!(is_plain_token("v1.19.30"));
        assert!(is_plain_token("alpha-c0e43eb"));
        for rejected in [
            "",
            ".",
            "..",
            "/etc/passwd",
            "v1.19.30 extra",
            "<html>nope</html>",
            &"v".repeat(65),
        ] {
            assert!(!is_plain_token(rejected), "accepted {rejected:?}");
        }
    }
}
