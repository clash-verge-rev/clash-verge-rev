use crate::utils::dirs;
use anyhow::{Context as _, Result};
use chrono::Local;
use std::{
    fs::OpenOptions,
    io::Write as _,
    path::{Path, PathBuf},
};

const STARTUP_LOG_FILE: &str = "startup.log";

#[cfg(target_os = "macos")]
pub(crate) fn raise_file_descriptor_limit() -> Result<()> {
    const TARGET_SOFT_LIMIT: libc::rlim_t = 4096;

    let mut limit = libc::rlimit {
        rlim_cur: 0,
        rlim_max: 0,
    };
    // SAFETY: limit is writable and lives for the entire getrlimit call.
    if unsafe { libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit) } != 0 {
        return Err(std::io::Error::last_os_error()).context("getrlimit(RLIMIT_NOFILE)");
    }

    let target = TARGET_SOFT_LIMIT.min(limit.rlim_max);
    if limit.rlim_cur >= target {
        return Ok(());
    }

    limit.rlim_cur = target;
    // SAFETY: limit is initialized and remains readable for the entire setrlimit call.
    if unsafe { libc::setrlimit(libc::RLIMIT_NOFILE, &limit) } != 0 {
        return Err(std::io::Error::last_os_error()).context("setrlimit(RLIMIT_NOFILE)");
    }
    Ok(())
}

pub(crate) fn report_error(error: &anyhow::Error) {
    let detail = format!("{error:#}");
    eprintln!("[clash-verge] startup failed: {detail}");

    let log_result = startup_log_path().and_then(|path| {
        append_error(&path, &detail).with_context(|| format!("startup log {}", path.display()))?;
        Ok(path)
    });
    let message = match log_result {
        Ok(path) => format!(
            "Clash Verge could not start.\n\n{detail}\n\nDiagnostic log:\n{}",
            path.display()
        ),
        Err(log_error) => {
            eprintln!("[clash-verge] failed to write startup log: {log_error:#}");
            format!(
                "Clash Verge could not start.\n\n{detail}\n\nThe diagnostic log could not be written:\n{log_error:#}"
            )
        }
    };

    show_error_dialog(&message);
}

#[cfg(target_os = "linux")]
fn show_error_dialog(message: &str) {
    use gtk::prelude::DialogExt as _;

    // rfd's GTK3 MessageDialog waits indefinitely if its GTK worker fails to initialize.
    if gtk::init().is_err() {
        return;
    }

    gtk::MessageDialog::builder()
        .message_type(gtk::MessageType::Error)
        .title("Clash Verge startup failed")
        .text(message)
        .buttons(gtk::ButtonsType::Ok)
        .build()
        .run();
}

#[cfg(not(target_os = "linux"))]
fn show_error_dialog(message: &str) {
    let _ = rfd::MessageDialog::new()
        .set_level(rfd::MessageLevel::Error)
        .set_title("Clash Verge startup failed")
        .set_description(message)
        .set_buttons(rfd::MessageButtons::Ok)
        .show();
}

fn startup_log_path() -> Result<PathBuf> {
    Ok(dirs::preinit_app_data_dir()?.join("logs").join(STARTUP_LOG_FILE))
}

fn append_error(path: &Path, detail: &str) -> Result<()> {
    let parent = path.parent().context("startup log has no parent directory")?;
    std::fs::create_dir_all(parent).context("failed to create startup log directory")?;

    let mut options = OpenOptions::new();
    options.create(true).append(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt as _;
        options.mode(0o600);
    }
    let mut file = options.open(path).context("failed to open startup log")?;
    writeln!(
        file,
        "[{}] ERROR [Startup] {detail}",
        Local::now().format("%Y-%m-%d %H:%M:%S%.3f")
    )
    .context("failed to write startup log")?;
    file.flush().context("failed to flush startup log")?;
    Ok(())
}
