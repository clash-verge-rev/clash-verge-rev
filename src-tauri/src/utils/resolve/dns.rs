use crate::{core::handle::Handle, process::AsyncHandler, utils::dirs};
use anyhow::{Context as _, bail, ensure};
use clash_verge_logging::{Type, logging};
use parking_lot::Mutex;
use std::{
    io::{self, Read as _},
    os::unix::process::CommandExt as _,
    path::Path,
    process::{Command, Stdio},
    time::{Duration, Instant},
};

const LEGACY_PLACEHOLDER_DNS: &str = "114.114.114.114\n223.5.5.5\n1.1.1.1";
const DNS_SCRIPT_TIMEOUT: Duration = Duration::from_secs(5);
static RECOVERY_PENDING: Mutex<bool> = Mutex::new(true);

pub(crate) fn wait_for_dns_recovery_exit() {
    if RECOVERY_PENDING.try_lock_for(Duration::from_secs(1)).is_none() {
        logging!(warn, Type::Setup, "DNS recovery did not stop before exit");
    }
}

fn has_backup(dir: &Path) -> io::Result<bool> {
    if dir.join(".original_dns.txt").is_file() {
        return Ok(true);
    }
    let entries = match std::fs::read_dir(dir.join(".original_dns")) {
        Ok(entries) => entries,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(false),
        Err(error) => return Err(error),
    };
    for entry in entries {
        let entry = entry?;
        if !entry.file_name().as_encoded_bytes().starts_with(b".") && entry.path().is_file() {
            return Ok(true);
        }
    }
    Ok(false)
}

pub(crate) async fn restore_legacy_dns() {
    if RECOVERY_PENDING.try_lock().is_some_and(|pending| !*pending) {
        return;
    }
    if let Err(error) = AsyncHandler::spawn_blocking(|| {
        let dir = dirs::app_home_dir()?;
        let resource_dir = dirs::app_resources_dir()?;
        let mut pending = RECOVERY_PENDING.lock();
        if has_backup(&dir)? || has_backup(&resource_dir)? {
            run_recovery_script(&dir, &resource_dir)?;
            *pending = has_backup(&dir)? || has_backup(&resource_dir)?;
        } else {
            *pending = false;
        }
        drop(pending);
        Ok(())
    })
    .await
    .context("DNS script task failed")
    .and_then(|result| result)
    {
        logging!(warn, Type::Setup, "Legacy DNS recovery failed: {error:#}");
    }
}

fn run_recovery_script(dir: &Path, resource_dir: &Path) -> anyhow::Result<()> {
    let script = resource_dir.join("unset_dns.sh");
    if Handle::global().is_exiting() {
        return Ok(());
    }
    let mut child = Command::new("/bin/bash")
        .arg(&script)
        .arg(LEGACY_PLACEHOLDER_DNS)
        .arg(resource_dir)
        .current_dir(dir)
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .process_group(0)
        .spawn()
        .with_context(|| format!("failed to run {}", script.display()))?;
    let deadline = Instant::now() + DNS_SCRIPT_TIMEOUT;
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break status;
        }
        let exiting = Handle::global().is_exiting();
        if exiting || Instant::now() >= deadline {
            unsafe { libc::killpg(libc::pid_t::try_from(child.id())?, libc::SIGKILL) };
            child.wait()?;
            if exiting {
                return Ok(());
            }
            bail!("timed out after {} s", DNS_SCRIPT_TIMEOUT.as_secs());
        }
        std::thread::sleep(Duration::from_millis(20));
    };
    let mut stderr = String::new();
    if let Some(mut pipe) = child.stderr.take() {
        pipe.read_to_string(&mut stderr)?;
    }
    ensure!(
        status.success(),
        "exit code {}: {}",
        status.code().unwrap_or(-1),
        stderr.trim()
    );
    Ok(())
}
