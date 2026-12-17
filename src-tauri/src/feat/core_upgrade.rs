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

const RELEASES_PER_PAGE: usize = 10;
const CLASH_RS_RELEASES: &str = "https://api.github.com/repos/oxi-proxy/clash-rs/releases";
const CLASH_RS_DOWNLOAD: &str = "https://github.com/oxi-proxy/clash-rs/releases/download";
const RELEASE_VERSION_URL: &str = "https://github.com/MetaCubeX/mihomo/releases/latest/download/version.txt";
const ALPHA_BASE_URL: &str = "https://github.com/MetaCubeX/mihomo/releases/download/Prerelease-Alpha";
const RELEASE_DOWNLOAD_URL: &str = "https://github.com/MetaCubeX/mihomo/releases/download";
const VERSION_TIMEOUT_SECS: u64 = 20;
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
    let (proxy, release) = CoreRelease::resolve(&core).await?;
    let installed = release.installed_id(&target).await.unwrap_or_else(|error| {
        logging!(warn, Type::Core, "core upgrade: unreadable installed core: {error:#}");
        String::new()
    });

    span.record("from", tracing::field::display(&installed));
    span.record("to", release.id());
    logging!(debug, Type::Core, "core upgrade: latest release resolved via {proxy:?}");

    if !force && installed == release.id() {
        return Ok(CoreUpgradeReport { upgraded: false });
    }

    let staged = release.stage(proxy, &target, &|_| {}).await?;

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
    let (proxy, release) = CoreRelease::resolve(core).await?;
    release.stage(proxy, target, on_event).await?.publish(target)
}

enum CoreRelease {
    Mihomo { alpha: bool, version: String },
    ClashRs(ClashRsRelease),
}

impl CoreRelease {
    async fn resolve(core: &str) -> Result<(ProxyType, Self)> {
        if IVerge::is_clash_rs(core) {
            let (proxy, release) = ClashRsRelease::resolve(core == IVerge::CLASH_RS_ALPHA).await?;
            return Ok((proxy, Self::ClashRs(release)));
        }
        let alpha = core.ends_with("-alpha");
        let (proxy, version) = resolve_latest_version(alpha).await?;
        Ok((proxy, Self::Mihomo { alpha, version }))
    }

    fn id(&self) -> &str {
        match self {
            Self::Mihomo { version, .. } => version,
            Self::ClashRs(release) => &release.sha256,
        }
    }

    async fn installed_id(&self, target: &Path) -> Result<String> {
        match self {
            Self::Mihomo { .. } => read_core_version(target),
            Self::ClashRs(_) => {
                // The latest tag moves, and the same version can be rebuilt with different bytes.
                let path = target.to_owned();
                tokio::task::spawn_blocking(move || clash_verge_service_ipc::management::sha256_file(&path)).await?
            }
        }
    }

    async fn stage(
        &self,
        proxy: ProxyType,
        target: &Path,
        on_event: &(dyn Fn(DownloadEvent) + Sync),
    ) -> Result<StagedCore> {
        match self {
            Self::Mihomo { alpha, version } => {
                let package = download_package(proxy, &package_url(*alpha, version)?, on_event).await?;
                stage_core(target, &package, version)
            }
            Self::ClashRs(release) => release.stage(proxy, target, on_event).await,
        }
    }
}

#[derive(serde::Deserialize)]
struct GithubRelease {
    tag_name: String,
    draft: bool,
    prerelease: bool,
    published_at: Option<String>,
    assets: Vec<GithubAsset>,
}

#[derive(serde::Deserialize)]
struct GithubAsset {
    name: String,
    digest: Option<String>,
}

struct ClashRsRelease {
    tag: String,
    asset: String,
    sha256: String,
    license_sha256: String,
}

impl ClashRsRelease {
    async fn resolve(alpha: bool) -> Result<(ProxyType, Self)> {
        if alpha {
            return resolve_metadata(&format!("{CLASH_RS_RELEASES}/tags/latest"), Self::parse_alpha).await;
        }
        // GitHub's designated latest release need not be a versioned release.
        let mut page = 1;
        loop {
            let url = format!("{CLASH_RS_RELEASES}?per_page={RELEASES_PER_PAGE}&page={page}");
            let (proxy, release) = resolve_metadata(&url, Self::parse_stable_page).await?;
            if let Some(release) = release {
                return Ok((proxy, release));
            }
            page += 1;
        }
    }

    fn parse_alpha(body: &str) -> Result<Self> {
        let release: GithubRelease = serde_json::from_str(body).context("invalid ClashRS Alpha release metadata")?;
        anyhow::ensure!(
            !release.draft && release.tag_name == "latest",
            "expected the ClashRS latest tag"
        );
        Self::from_release(release)
    }

    fn parse_stable_page(body: &str) -> Result<Option<Self>> {
        let releases: Vec<GithubRelease> = serde_json::from_str(body).context("invalid ClashRS release list")?;
        let last_page = releases.len() < RELEASES_PER_PAGE;
        let latest = releases
            .into_iter()
            .filter(|r| !r.draft && !r.prerelease && r.tag_name.starts_with('v') && r.published_at.is_some())
            .max_by(|a, b| a.published_at.cmp(&b.published_at));
        anyhow::ensure!(
            latest.is_some() || !last_page,
            "no published ClashRS release with a v-prefixed tag"
        );
        latest.map(Self::from_release).transpose()
    }

    fn from_release(release: GithubRelease) -> Result<Self> {
        anyhow::ensure!(is_usable_version(&release.tag_name), "invalid ClashRS release tag");
        let digest = |name: &str| {
            let asset = release
                .assets
                .iter()
                .find(|asset| asset.name == name)
                .with_context(|| format!("missing ClashRS release asset: {name}"))?;
            asset
                .digest
                .as_deref()
                .and_then(|s| s.strip_prefix("sha256:"))
                .filter(|hash| hash.len() == 64 && hash.bytes().all(|b| b.is_ascii_hexdigit()))
                .map(str::to_ascii_lowercase)
                .with_context(|| format!("missing or invalid SHA256 for ClashRS asset: {name}"))
        };
        let suffix = if cfg!(windows) { "-static-crt.exe" } else { "" };
        let asset = format!("clash-rs-{}{suffix}", env!("CLASH_RS_TARGET"));
        Ok(Self {
            sha256: digest(&asset)?,
            license_sha256: digest("LICENSE")?,
            tag: release.tag_name,
            asset,
        })
    }

    async fn stage(
        &self,
        proxy: ProxyType,
        target: &Path,
        on_event: &(dyn Fn(DownloadEvent) + Sync),
    ) -> Result<StagedCore> {
        let base = format!("{CLASH_RS_DOWNLOAD}/{}", self.tag);
        let license = download_package(proxy, &format!("{base}/LICENSE"), &|_| {}).await?;
        verify_sha256(&license, &self.license_sha256, "LICENSE")?;
        let bytes = download_package(proxy, &format!("{base}/{}", self.asset), on_event).await?;
        verify_sha256(&bytes, &self.sha256, &self.asset)?;
        let staged = stage_executable(target, |file| file.write_all(&bytes).context("failed to stage ClashRS"))?;
        let output = new_command(&staged.path)
            .arg("-v")
            .output()
            .context("the staged ClashRS core is not runnable")?;
        anyhow::ensure!(
            output.status.success() && output.stdout.starts_with(b"clash-rs "),
            "unexpected ClashRS version output"
        );
        let license_name = if self.tag == "latest" {
            "ClashRS-Alpha-LICENSE.txt"
        } else {
            "ClashRS-LICENSE.txt"
        };
        let license_path = target.with_file_name(license_name);
        let (path, mut file) = create_staging_file(
            target.parent().context("missing core directory")?,
            OsStr::new(license_name),
        )?;
        let staged_license = StagedCore { path };
        file.write_all(&license)?;
        file.sync_all()?;
        drop(file);
        std::fs::rename(&staged_license.path, license_path)?;
        Ok(staged)
    }
}

fn verify_sha256(bytes: &[u8], expected: &str, name: &str) -> Result<()> {
    use sha2::{Digest as _, Sha256};
    let actual = crate::utils::help::hex_encode(&Sha256::digest(bytes));
    anyhow::ensure!(actual == expected, "SHA256 mismatch for {name}");
    Ok(())
}

/// Pins the package to the resolved version, so a release moving on mid-upgrade cannot 404.
fn package_url(alpha: bool, version: &str) -> Result<std::string::String> {
    let asset = asset_base_name(alpha)?;
    let extension = if cfg!(windows) { "zip" } else { "gz" };
    Ok(if alpha {
        format!("{ALPHA_BASE_URL}/{asset}-{version}.{extension}")
    } else {
        format!("{RELEASE_DOWNLOAD_URL}/{version}/{asset}-{version}.{extension}")
    })
}

/// Mirrors the asset map in `scripts/prebuild.mjs` so an upgrade keeps the build variant
/// the bundled sidecar was taken from.
fn asset_base_name(alpha: bool) -> Result<&'static str> {
    let arch = std::env::consts::ARCH;
    let unsupported = || anyhow!("no mihomo release asset for {}-{arch}", std::env::consts::OS);

    let name = if cfg!(target_os = "windows") {
        match arch {
            "x86_64" => "mihomo-windows-amd64-v2",
            "x86" => "mihomo-windows-386",
            "aarch64" => "mihomo-windows-arm64",
            _ => return Err(unsupported()),
        }
    } else if cfg!(target_os = "macos") {
        match arch {
            "x86_64" if alpha => "mihomo-darwin-amd64-v1-go122",
            "x86_64" => "mihomo-darwin-amd64-v2-go122",
            "aarch64" => "mihomo-darwin-arm64-go122",
            _ => return Err(unsupported()),
        }
    } else {
        match arch {
            "x86_64" => "mihomo-linux-amd64-v2",
            "x86" => "mihomo-linux-386",
            "aarch64" => "mihomo-linux-arm64",
            "arm" => "mihomo-linux-armv7",
            "riscv64" => "mihomo-linux-riscv64",
            "loongarch64" => "mihomo-linux-loong64",
            _ => return Err(unsupported()),
        }
    };
    Ok(name)
}

/// Returns the proxy that reached GitHub so the package download reuses it.
#[tracing::instrument(skip_all, level = "debug", fields(alpha))]
async fn resolve_latest_version(alpha: bool) -> Result<(ProxyType, std::string::String)> {
    let url = if alpha {
        format!("{ALPHA_BASE_URL}/version.txt")
    } else {
        RELEASE_VERSION_URL.to_owned()
    };
    resolve_metadata(&url, |body| {
        let version = body.trim();
        anyhow::ensure!(is_usable_version(version), "{url} returned an unusable version");
        Ok(version.to_owned())
    })
    .await
}

async fn resolve_metadata<T>(url: &str, parse: impl Fn(&str) -> Result<T>) -> Result<(ProxyType, T)> {
    let mut last_error = None;

    for proxy in [ProxyType::Localhost, ProxyType::System, ProxyType::None] {
        let attempt = NetworkManager::new()
            .get(url, proxy, Some(VERSION_TIMEOUT_SECS), None, false)
            .await;

        match attempt {
            Ok(response) if response.status().is_success() => match parse(response.text()) {
                Ok(value) => return Ok((proxy, value)),
                Err(error) => last_error = Some(error),
            },
            Ok(response) => {
                logging!(
                    debug,
                    Type::Core,
                    "core upgrade: version probe via {proxy:?}: status {}",
                    response.status()
                );
                last_error = Some(anyhow!("{url} returned status {}", response.status()));
            }
            Err(error) => {
                logging!(
                    debug,
                    Type::Core,
                    "core upgrade: version probe via {proxy:?} failed: {error:#}"
                );
                last_error = Some(error.context(format!("{proxy:?} could not reach {url}")));
            }
        }
    }

    Err(last_error.unwrap_or_else(|| anyhow!("failed to read the latest core version from {url}")))
}

/// Keeps error pages, and anything that could steer the package URL, out of the version.
fn is_usable_version(version: &str) -> bool {
    version.starts_with(|c: char| c.is_ascii_alphanumeric())
        && version.len() <= 64
        && version
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_'))
}

async fn download_package(proxy: ProxyType, url: &str, on_event: &(dyn Fn(DownloadEvent) + Sync)) -> Result<Vec<u8>> {
    logging!(info, Type::Core, "core upgrade: downloading {url}");

    let started = AtomicBool::new(false);
    let package = NetworkManager::new()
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
        .with_context(|| format!("failed to download {url}"))?;
    on_event(DownloadEvent::Finished);
    Ok(package)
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
fn stage_core(target: &Path, package: &[u8], version: &str) -> Result<StagedCore> {
    let staged = stage_executable(target, |file| {
        unpack(package, file).with_context(|| format!("failed to unpack the core package for {version}"))
    })?;
    let staged_version = read_core_version(&staged.path).context("the staged core is not runnable")?;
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
fn read_core_version(path: &Path) -> Result<std::string::String> {
    let output = new_command(path)
        .arg("-v")
        .output()
        .with_context(|| format!("failed to run {} -v", path.display()))?;

    if !output.status.success() {
        bail!("{} -v exited with {}", path.display(), output.status);
    }

    let stdout = String::from_utf8_lossy(&output.stdout);
    stdout
        .split_whitespace()
        .nth(2)
        .map(str::to_owned)
        .with_context(|| format!("unexpected version output from {}: {stdout}", path.display()))
}

#[cfg(test)]
mod tests {
    use super::{ClashRsRelease, CoreRelease, is_usable_version, package_url, verify_sha256};

    #[test]
    fn clash_rs_requires_the_native_asset_and_verified_bytes() -> anyhow::Result<()> {
        let suffix = if cfg!(windows) { "-static-crt.exe" } else { "" };
        let asset = format!("clash-rs-{}{suffix}", env!("CLASH_RS_TARGET"));
        let digest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
        let mut release = serde_json::json!({"tag_name":"latest","draft":false,"prerelease":true,"assets":[
            {"name":"LICENSE","digest":digest},
            {"name":"clash-rs-other","digest":digest}
        ]});
        assert!(ClashRsRelease::parse_alpha(&release.to_string()).is_err());
        release["assets"][1]["name"] = asset.into();
        let parsed = ClashRsRelease::parse_alpha(&release.to_string())?;
        verify_sha256(b"abc", &parsed.sha256, &parsed.asset)?;
        assert!(verify_sha256(b"abcd", &parsed.sha256, &parsed.asset).is_err());
        assert_eq!(parsed.tag, "latest");
        release["assets"][0]["digest"] = serde_json::Value::Null;
        assert!(ClashRsRelease::parse_alpha(&release.to_string()).is_err());
        Ok(())
    }

    #[test]
    fn stable_clash_rs_selects_the_newest_published_v_tag_only() -> anyhow::Result<()> {
        let suffix = if cfg!(windows) { "-static-crt.exe" } else { "" };
        let asset = format!("clash-rs-{}{suffix}", env!("CLASH_RS_TARGET"));
        let digest = format!("sha256:{}", "a".repeat(64));
        let entry = |tag: &str, day: u8, draft: bool, prerelease: bool| {
            serde_json::json!({
                "tag_name":tag, "draft":draft, "prerelease":prerelease,
                "published_at":format!("2026-01-{day:02}T00:00:00Z"),
                "assets":[{"name":"LICENSE","digest":digest},{"name":asset,"digest":digest}]
            })
        };
        let releases = serde_json::json!([
            entry("v1.0", 1, false, false),
            entry("latest", 6, false, true),
            entry("nightly", 5, false, false),
            entry("v2.0", 4, true, false),
            entry("v2.0-rc", 3, false, true),
            entry("v1.1", 2, false, false)
        ]);
        let stable = ClashRsRelease::parse_stable_page(&releases.to_string())?.unwrap();
        assert_eq!(stable.tag, "v1.1");
        assert!(ClashRsRelease::parse_alpha(&releases[0].to_string()).is_err());
        assert!(ClashRsRelease::parse_stable_page("[]").is_err());
        Ok(())
    }

    #[tokio::test]
    async fn clash_rs_update_compares_the_installed_bytes_with_the_release_digest() -> anyhow::Result<()> {
        let release = CoreRelease::ClashRs(ClashRsRelease {
            tag: "v0.13.0".into(),
            asset: "clash-rs".into(),
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad".into(),
            license_sha256: String::new(),
        });
        let (path, file) = super::create_staging_file(&std::env::temp_dir(), std::ffi::OsStr::new("clash-rs"))?;
        drop(file);
        let installed = super::StagedCore { path };
        std::fs::write(&installed.path, b"abc")?;
        assert_eq!(release.installed_id(&installed.path).await?, release.id());
        std::fs::write(&installed.path, b"abd")?;
        assert_ne!(release.installed_id(&installed.path).await?, release.id());
        Ok(())
    }

    #[test]
    fn only_plain_version_tokens_reach_the_package_url() {
        assert!(is_usable_version("v1.19.30"));
        assert!(is_usable_version("alpha-c0e43eb"));
        for rejected in [
            "",
            ".",
            "..",
            "/etc/passwd",
            "v1.19.30 extra",
            "<html>nope</html>",
            &"v".repeat(65),
        ] {
            assert!(!is_usable_version(rejected), "accepted {rejected:?}");
        }
    }

    #[test]
    fn package_urls_pin_the_resolved_version() {
        let release = package_url(false, "v1.19.30").unwrap();
        let alpha = package_url(true, "alpha-c0e43eb").unwrap();
        assert!(release.contains("/releases/download/v1.19.30/"), "{release}");
        assert!(
            release.ends_with("-v1.19.30.gz") || release.ends_with("-v1.19.30.zip"),
            "{release}"
        );
        assert!(alpha.contains("/Prerelease-Alpha/"), "{alpha}");
    }
}
