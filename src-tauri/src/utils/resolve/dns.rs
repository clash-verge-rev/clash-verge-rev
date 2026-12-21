use anyhow::{Context as _, bail, ensure};
use clash_verge_logging::{Type, logging};
use serde_yaml_ng::{Mapping, Value};
use std::{
    io::Read as _,
    os::unix::process::CommandExt as _,
    path::PathBuf,
    process::{Command, Stdio},
    time::{Duration, Instant},
};
use tokio::sync::{Mutex, MutexGuard};

// Some clients auto-upgrade recognized system resolvers to DoH before DNS hijacking can apply.
const PLACEHOLDER_DNS: &str = "114.114.114.114\n223.5.5.5\n1.1.1.1";
// Scripts run under lifecycle_lock, and networksetup waits for other preference writers without a limit.
pub(crate) const DNS_SCRIPT_TIMEOUT: Duration = Duration::from_secs(5);

static DNS_LOCK: Mutex<()> = Mutex::const_new(());

fn dns_state_dir() -> anyhow::Result<PathBuf> {
    // The DNS scripts persist their backups relative to their working directory.
    let dir = crate::utils::dirs::app_home_dir()?;
    std::fs::create_dir_all(&dir).with_context(|| format!("failed to create DNS state directory {}", dir.display()))?;
    Ok(dir)
}

// Without the placeholder, a LAN resolver is reached outside TUN and fake-ip is bypassed.
fn needs_public_dns(config: &Mapping) -> bool {
    let section = |name: &str| config.get(name).and_then(Value::as_mapping);
    let enabled = |name: &str| {
        section(name)
            .and_then(|map| map.get("enable"))
            .and_then(Value::as_bool)
            .unwrap_or(false)
    };
    enabled("tun")
        && enabled("dns")
        && section("dns")
            .and_then(|dns| dns.get("enhanced-mode"))
            .and_then(Value::as_str)
            == Some("fake-ip")
}

/// Sets the placeholder DNS while the running config needs it, and restores the system DNS otherwise.
#[allow(
    clippy::significant_drop_tightening,
    reason = "the DNS lock covers the state read and is transferred to the script worker"
)]
pub async fn sync_public_dns() {
    use crate::{
        config::Config,
        core::{CoreManager, handle::Handle, manager::RunningMode},
    };

    let guard = DNS_LOCK.lock().await;
    // Exit cleanup restores DNS on its own budget; a sync queued behind it must not undo that.
    if Handle::global().is_exiting() {
        return;
    }
    let core_running = !matches!(*CoreManager::global().get_running_mode(), RunningMode::NotRunning);
    let runtime = Config::runtime().await.latest_arc();
    if core_running && runtime.config.as_ref().is_some_and(needs_public_dns) {
        set_public_dns(guard).await;
    } else {
        let _ = unset_public_dns(guard).await;
    }
}

pub async fn restore_public_dns() -> anyhow::Result<()> {
    unset_public_dns(DNS_LOCK.lock().await).await
}

async fn set_public_dns(guard: MutexGuard<'static, ()>) {
    logging!(debug, Type::Config, "try to set system dns");
    let result = run_dns_script(DnsScript::Set, guard).await;
    match result {
        Ok(DnsScriptOutcome::Complete) => logging!(info, Type::Config, "set system dns successfully"),
        Ok(DnsScriptOutcome::Deferred) => {
            logging!(debug, Type::Config, "system DNS waits for a primary network service")
        }
        Err(err) => logging!(error, Type::Config, "set system dns failed: {err:#}"),
    }
}

async fn unset_public_dns(guard: MutexGuard<'static, ()>) -> anyhow::Result<()> {
    logging!(debug, Type::Config, "try to unset system dns");
    let result = run_dns_script(DnsScript::Restore, guard).await.map(|_| ());
    match &result {
        Ok(()) => logging!(info, Type::Config, "unset system dns successfully"),
        Err(err) => logging!(error, Type::Config, "unset system dns failed: {err:#}"),
    }
    result
}

fn placeholder_dns(servers: &[tristr::alias::String]) -> anyhow::Result<String> {
    if servers.is_empty() {
        return Ok(PLACEHOLDER_DNS.to_owned());
    }
    let mut addresses = Vec::new();
    for value in servers {
        let ip = value
            .trim()
            .parse::<std::net::IpAddr>()
            .context("invalid tun_placeholder_dns address")?;
        ensure!(
            !ip.is_unspecified() && !ip.is_multicast(),
            "invalid tun_placeholder_dns address"
        );
        if !addresses.contains(&ip) {
            addresses.push(ip);
        }
    }
    Ok(addresses.iter().map(ToString::to_string).collect::<Vec<_>>().join("\n"))
}

enum DnsScript {
    Set,
    Restore,
}

enum DnsScriptOutcome {
    Complete,
    Deferred,
}

/// On timeout the script's whole process group is killed, so no networksetup it started writes late.
async fn run_dns_script(action: DnsScript, guard: MutexGuard<'static, ()>) -> anyhow::Result<DnsScriptOutcome> {
    let placeholders = match action {
        DnsScript::Set => {
            let verge = crate::config::Config::verge().await.data_arc();
            placeholder_dns(verge.tun_placeholder_dns.as_deref().unwrap_or_default())?
        }
        DnsScript::Restore => PLACEHOLDER_DNS.to_owned(),
    };
    let script_name = match action {
        DnsScript::Set => "set_dns.sh",
        DnsScript::Restore => "unset_dns.sh",
    };
    let resource_dir = crate::utils::dirs::app_resources_dir()?;
    let script = resource_dir.join(script_name);
    let dir = dns_state_dir()?;
    ensure!(script.exists(), "DNS script not found: {}", script.display());
    let mut child = Command::new("bash")
        .arg(&script)
        .arg(placeholders)
        .arg(resource_dir)
        .arg(PLACEHOLDER_DNS)
        .current_dir(dir)
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .process_group(0)
        .spawn()
        .with_context(|| format!("failed to run {}", script.display()))?;
    crate::process::AsyncHandler::spawn_blocking(move || {
        // The caller can time out while the child is still running.
        let _guard = guard;
        let deadline = Instant::now() + DNS_SCRIPT_TIMEOUT;
        let status = loop {
            if let Some(status) = child.try_wait()? {
                break status;
            }
            if Instant::now() >= deadline {
                unsafe { libc::killpg(libc::pid_t::try_from(child.id())?, libc::SIGKILL) };
                child.wait()?;
                bail!("timed out after {} s", DNS_SCRIPT_TIMEOUT.as_secs());
            }
            std::thread::sleep(Duration::from_millis(20));
        };
        let mut stderr = String::new();
        if let Some(mut pipe) = child.stderr.take() {
            pipe.read_to_string(&mut stderr)?;
        }
        // EX_TEMPFAIL is reserved by set_dns.sh for a network service that is not ready.
        if matches!(action, DnsScript::Set) && status.code() == Some(75) {
            return Ok(DnsScriptOutcome::Deferred);
        }
        ensure!(
            status.success(),
            "exit code {}: {}",
            status.code().unwrap_or(-1),
            stderr.trim()
        );
        Ok(DnsScriptOutcome::Complete)
    })
    .await
    .context("DNS script task failed")?
}

#[cfg(test)]
mod tests {
    use super::{PLACEHOLDER_DNS, placeholder_dns};

    #[test]
    fn placeholder_dns_defaults_and_preserves_order() -> anyhow::Result<()> {
        assert_eq!(placeholder_dns(&[])?, PLACEHOLDER_DNS);
        let servers = [" 198.18.0.2 ", "2001:db8::1", "198.18.0.2"].map(Into::into);
        assert_eq!(placeholder_dns(&servers)?, "198.18.0.2\n2001:db8::1");
        for invalid in ["", "https://example.org", "0.0.0.0", "ff02::1"] {
            assert!(placeholder_dns(&["192.0.2.1".into(), invalid.into()]).is_err());
        }
        Ok(())
    }
}
