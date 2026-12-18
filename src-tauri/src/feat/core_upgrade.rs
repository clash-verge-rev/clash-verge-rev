//! On-demand core installation and in-app upgrades.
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
use binaries::Binary;

const PROXIES: &[ProxyType] = &[ProxyType::Localhost, ProxyType::System, ProxyType::None];
const VERSION_TIMEOUT_SECS: u64 = 20;
const MAX_VERSION_BYTES: usize = 128;
const PACKAGE_STALL_SECS: u64 = 30;
/// Well above any real core package, low enough that a wrong response cannot exhaust memory.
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
    let span = tracing::Span::current();
    span.record("core", tracing::field::display(&core));
    let target = dirs::clash_core_path(&core)?;
    let binary = Binary::current(&core)?;
    let installed = binary.installed_id(&target).await.unwrap_or_else(|error| {
        logging!(warn, Type::Core, "core upgrade: unreadable installed core: {error:#}");
        String::new()
    });
    span.record("from", tracing::field::display(&installed));
    let PreparedCore { staged, license } = binary.prepare(&target, &installed, force, &|_| {}, PROXIES).await?;
    let Some(staged) = staged else {
        if let Some(license) = license {
            license.save(&target)?;
        }
        return Ok(CoreUpgradeReport { upgraded: false });
    };

    // A failed service handoff can leave the new file on disk. Retry it even if
    // the executable matches, until both publication and restart have succeeded.
    if license.is_some() {
        atomic_write(&target.with_extension("pending"), b"")?;
    }

    // A hard link keeps the previous core reachable without touching the inode the running
    // core executes from, so publishing below stays one atomic rename.
    let rollback = target.with_file_name(format!(".{core}.rollback"));
    let _ = std::fs::remove_file(&rollback);
    // A missing or unreadable core can be repaired, but cannot serve as a rollback copy.
    let restorable = !installed.is_empty() && std::fs::hard_link(&target, &rollback).is_ok();

    // Decided before anything can crash: after a failed restart the mode reads NotRunning, which
    // says nothing about whether this upgrade went through the Service.
    let service_mode = matches!(*CoreManager::global().get_running_mode(), RunningMode::Service);

    let mut result = staged.publish(&target);
    // The Service executes its own administrator-approved copy, never this file; hand the new
    // bytes over before the restart below asks for them, or a service-mode restart would keep
    // running the previous core while the app reports the new version. Sidecar mode runs the
    // file directly and gets no elevation prompt.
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
            // Only a staging that SUCCEEDED left the failing bytes in the approved copy, and only
            // then must the restore reach it too — otherwise the restart below would spawn the
            // very core that just failed. Refused or never-attempted staging left the approved
            // copy untouched, and re-staging would raise an elevation prompt for a no-op. This is
            // deliberately not gated on the current running mode, which reads NotRunning after
            // the very crash being rolled back.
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
            .context("core restarted but failed to save the ClashRS license")?;
        std::fs::remove_file(target.with_extension("pending")).context("could not clear the ClashRS upgrade marker")?;
    }
    Ok(CoreUpgradeReport { upgraded: true })
}

/// Whether this upgrade handed bytes to the Service's approved core directory.
///
/// Three states matter, not two: a staging that never ran (publish failed, or sidecar mode) left
/// the approved copy alone just like a refused one, but only a SUCCEEDED staging obliges the
/// rollback path to restore that copy as well. A user who upgrades in sidecar mode and later
/// switches to service mode runs the previously approved core until the next elevated
/// (re)install or upgrade; the Service logs that drift on every spawn.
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
    if let Some(directory) = target.parent() {
        std::fs::create_dir_all(directory).with_context(|| format!("failed to create {}", directory.display()))?;
    }
    let binary = Binary::current(core)?;
    let PreparedCore { staged, license } = binary.prepare(target, "", true, on_event, PROXIES).await?;
    let staged = staged.context("missing staged core")?;
    if let Some(license) = license {
        license.save(target)?;
    }
    staged.publish(target)
}

fn atomic_write(target: &Path, bytes: &[u8]) -> Result<()> {
    let (path, file) = create_staging_file(
        target.parent().context("missing core directory")?,
        target.file_name().context("missing file name")?,
    )?;
    let staged = StagedCore { path };
    let mut file = file;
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
    name: &'static str,
}

impl License {
    fn save(&self, target: &Path) -> Result<()> {
        atomic_write(&target.with_file_name(self.name), &self.bytes)
    }
}

struct Release {
    tag: String,
    version: String,
    asset: String,
    sha256: Option<String>,
    native: Option<NativeLicense>,
}

struct NativeLicense {
    sha256: String,
    name: &'static str,
}

impl Binary {
    async fn installed_id(&self, target: &Path) -> Result<String> {
        if self.clash_rs {
            let path = target.to_owned();
            tokio::task::spawn_blocking(move || clash_verge_service_ipc::management::sha256_file(&path)).await?
        } else {
            read_core_version(target, false)
        }
    }

    async fn resolve_metadata(&self, proxies: &[ProxyType]) -> Result<(ProxyType, Release)> {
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
        Err(last_error.unwrap_or_else(|| anyhow!("no proxy candidates")))
            .with_context(|| format!("failed to resolve core metadata from {}", self.release_url))
    }

    async fn fetch_release(&self, proxy: ProxyType) -> Result<Release> {
        let network = NetworkManager::new();
        let response = network
            .get(
                self.release_url.as_str(),
                proxy,
                Some(VERSION_TIMEOUT_SECS),
                None,
                false,
            )
            .await?;
        anyhow::ensure!(
            response.status().is_success(),
            "{} returned status {}",
            self.release_url,
            response.status()
        );
        if self.clash_rs {
            let url = self.release_url.join("version.txt")?;
            let bytes = network
                .get_bytes(url.as_str(), proxy, VERSION_TIMEOUT_SECS, MAX_VERSION_BYTES, &|_, _| {})
                .await
                .with_context(|| format!("failed to download {url}"))?;
            self.native_release(response.text(), &bytes)
        } else {
            self.parse_archive(response.text())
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
        // Resolve once so every source must serve the same release.
        let (proxy, release) = self.resolve_metadata(proxies).await?;
        let mut errors = Vec::new();
        for source in &self.sources {
            let root = source.trim_end_matches('/');
            match release.prepare(proxy, root, target, installed, force, on_event).await {
                Ok(prepared) => {
                    if prepared.staged.is_some() {
                        on_event(DownloadEvent::Finished);
                    }
                    return Ok(prepared);
                }
                Err(error) => errors.push(format!("{root}: {error:#}")),
            }
        }
        bail!("all core sources failed: {}", errors.join("; "))
    }
}

impl Release {
    fn needs_replacement(&self, target: &Path, installed: &str, force: bool) -> Result<bool> {
        if self.native.is_some() {
            Ok(force || Some(installed) != self.sha256.as_deref() || target.with_extension("pending").try_exists()?)
        } else {
            Ok(force || installed != self.version)
        }
    }

    async fn prepare(
        &self,
        proxy: ProxyType,
        root: &str,
        target: &Path,
        installed: &str,
        force: bool,
        on_event: &(dyn Fn(DownloadEvent) + Sync),
    ) -> Result<PreparedCore> {
        tracing::Span::current().record("to", &self.version);
        logging!(debug, Type::Core, "core upgrade: latest release resolved via {proxy:?}");
        let base = format!("{root}/download/{}", self.tag);
        let replace = self.needs_replacement(target, installed, force)?;
        let license = if let Some(native) = &self.native
            && (replace
                || !std::fs::read(target.with_file_name(native.name))
                    .is_ok_and(|bytes| verify_sha256(&bytes, &native.sha256, "LICENSE").is_ok()))
        {
            let bytes = download_package(proxy, &format!("{base}/LICENSE"), &|_| {}).await?;
            verify_sha256(&bytes, &native.sha256, "LICENSE")?;
            Some(License {
                bytes,
                name: native.name,
            })
        } else {
            None
        };
        if !replace {
            return Ok(PreparedCore { staged: None, license });
        }

        let package = download_package(proxy, &format!("{base}/{}", self.asset), on_event).await?;
        if let Some(hash) = &self.sha256 {
            verify_sha256(&package, hash, &self.asset)?;
        }
        let staged = stage_core(target, &package, &self.version, self.native.is_some())?;
        Ok(PreparedCore {
            staged: Some(staged),
            license,
        })
    }
}

fn verify_sha256(bytes: &[u8], expected: &str, name: &str) -> Result<()> {
    use sha2::{Digest as _, Sha256};
    let actual = crate::utils::help::hex_encode(&Sha256::digest(bytes));
    anyhow::ensure!(actual == expected, "SHA256 mismatch for {name}");
    Ok(())
}

/// Versions and platform suffixes must each stay within a single URL segment.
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

/// A staged core that is removed unless publishing renamed it away.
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

/// Unpacks, permits, signs and runs the new core before it is allowed anywhere near the
/// live path, so a bad download can never replace a working core.
fn stage_core(target: &Path, package: &[u8], version: &str, clash_rs: bool) -> Result<StagedCore> {
    let staged = stage_executable(target, |file| {
        if clash_rs {
            file.write_all(package).context("failed to stage ClashRS")
        } else {
            unpack(package, file).with_context(|| format!("failed to unpack the core package for {version}"))
        }
    })?;
    let staged_version = read_core_version(&staged.path, clash_rs).context("the staged core is not runnable")?;
    if staged_version != version {
        bail!("the staged core reports {staged_version}, expected {version}");
    }

    Ok(staged)
}

fn stage_executable(target: &Path, write: impl FnOnce(&mut File) -> Result<()>) -> Result<StagedCore> {
    let directory = target
        .parent()
        .with_context(|| format!("the managed core has no parent directory: {}", target.display()))?;
    let core_name = target
        .file_name()
        .with_context(|| format!("the managed core has no file name: {}", target.display()))?;

    let (path, mut file) = create_staging_file(directory, core_name)?;
    let staged = StagedCore { path };

    write(&mut file)?;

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

#[cfg(windows)]
fn unpack(package: &[u8], out: &mut File) -> Result<()> {
    let mut archive = zip::ZipArchive::new(std::io::Cursor::new(package)).context("invalid core archive")?;
    let mut entry = archive.by_index(0).context("the core archive is empty")?;
    std::io::copy(&mut entry, out).context("failed to extract the core")?;
    Ok(())
}

#[cfg(not(windows))]
fn unpack(package: &[u8], out: &mut File) -> Result<()> {
    let mut decoder = flate2::read::GzDecoder::new(package);
    std::io::copy(&mut decoder, out).context("failed to decompress the core")?;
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
            // Say where the old core went when it cannot be put back either.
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

/// Parses the version out of `Mihomo Meta v1.19.30 darwin arm64 with go1.22.12 ...`.
fn read_core_version(path: &Path, clash_rs: bool) -> Result<std::string::String> {
    let output = new_command(path)
        .arg("-v")
        .output()
        .with_context(|| format!("failed to run {} -v", path.display()))?;

    if !output.status.success() {
        bail!("{} -v exited with {}", path.display(), output.status);
    }

    let stdout = String::from_utf8_lossy(&output.stdout);
    parse_version(&stdout, clash_rs)
        .with_context(|| format!("unexpected version output from {}: {stdout}", path.display()))
}

fn parse_version(stdout: &str, clash_rs: bool) -> Option<String> {
    let mut fields = stdout.split_whitespace();
    if !clash_rs {
        return fields.nth(2).map(str::to_owned);
    }
    if fields.next()? != "clash-rs" {
        return None;
    }
    let version = fields.next()?;
    (fields.next().is_none() && version.starts_with(|c: char| c.is_ascii_digit())).then(|| version.to_owned())
}

#[cfg(test)]
mod tests {
    use super::{Binary, ProxyType, is_plain_token, parse_version};
    use anyhow::Result;

    #[test]
    fn versions_match_the_release_channel() {
        for (stdout, clash_rs, expected) in [
            ("Mihomo Meta v1.19.35 windows amd64", false, Some("v1.19.35")),
            ("Mihomo Meta alpha-148bb6b windows amd64", false, Some("alpha-148bb6b")),
            ("clash-rs 0.13.0", true, Some("0.13.0")),
            (
                "clash-rs 0.13.0-alpha+sha.62e1d0f",
                true,
                Some("0.13.0-alpha+sha.62e1d0f"),
            ),
            ("clash-rs 0.13.0 extra", true, None),
            ("Mihomo Meta v1.19.35", true, None),
        ] {
            assert_eq!(parse_version(stdout, clash_rs).as_deref(), expected);
        }
    }

    #[test]
    fn native_replacement_uses_the_executable_digest_and_retries_pending_upgrades() -> Result<()> {
        let release = super::Release {
            version: "v1".into(),
            tag: "v1".into(),
            asset: "clash-rs".into(),
            sha256: Some("digest".into()),
            native: Some(super::NativeLicense {
                sha256: "license".into(),
                name: "LICENSE",
            }),
        };
        let (path, file) = super::create_staging_file(&std::env::temp_dir(), "clash-rs".as_ref())?;
        drop(file);
        let target = super::StagedCore { path };
        let marker = super::StagedCore {
            path: target.path.with_extension("pending"),
        };
        assert!(!release.needs_replacement(&target.path, "digest", false)?);
        assert!(release.needs_replacement(&target.path, "digest", true)?);
        assert!(release.needs_replacement(&target.path, "different", false)?);
        super::atomic_write(&marker.path, b"")?;
        assert!(release.needs_replacement(&target.path, "digest", false)?);
        Ok(())
    }

    #[tokio::test]
    async fn failed_packages_retry_in_order_against_one_digest() -> Result<()> {
        use tokio::io::{AsyncBufReadExt as _, AsyncWriteExt as _, BufReader};
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let root = format!("http://{}", listener.local_addr()?);
        let mut binary = Binary::current("verge-mihomo-alpha")?;
        binary.release_url = format!("{root}/checksums.txt").parse()?;
        binary.sources = vec![format!("{root}/first"), format!("{root}/second")];
        let sums = format!(
            "{}  ./{}-alpha-123abcd.{}",
            "a".repeat(64),
            binary.asset,
            binary.extension
        );
        let server = async {
            for (path, body) in [
                ("/checksums.txt", sums.as_str()),
                ("/first/download/Prerelease-Alpha/mihomo-", "broken archive"),
                ("/second/download/Prerelease-Alpha/mihomo-", "also broken"),
            ] {
                let (mut socket, _) = listener.accept().await?;
                let mut line = String::new();
                BufReader::new(&mut socket).read_line(&mut line).await?;
                assert!(line.starts_with(&format!("GET {path}")), "{line}");
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                socket.write_all(response.as_bytes()).await?;
            }
            Ok::<_, anyhow::Error>(())
        };
        let target = std::env::temp_dir().join("mihomo");
        let download = binary.prepare(&target, "v1", false, &|_| {}, &[ProxyType::None]);
        let run = async { tokio::join!(server, download) };
        let (served, result) = tokio::time::timeout(std::time::Duration::from_secs(10), run).await?;
        served?;
        let error = result
            .err()
            .ok_or_else(|| anyhow::anyhow!("accepted corrupt packages"))?;
        assert_eq!(error.to_string().matches("SHA256 mismatch").count(), 2);
        Ok(())
    }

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
