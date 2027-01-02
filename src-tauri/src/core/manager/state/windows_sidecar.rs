use anyhow::{Context as _, Result};
use std::{
    io::{self, BufReader, PipeReader},
    path::Path,
    sync::Arc,
    thread,
};
use tauri_plugin_shell::process::{CommandEvent, TerminatedPayload};
use tokio::sync::mpsc::{self, Receiver, Sender};
use win_custody::{Job, JobLimits, Launch};

#[derive(Debug)]
pub(super) struct Child {
    pid: u32,
    job: Arc<Job>,
}

impl Child {
    pub(super) const fn pid(&self) -> u32 {
        self.pid
    }

    pub(super) fn kill(self) -> io::Result<()> {
        self.job.terminate(1)
    }
}

pub(super) fn spawn(program: &Path, args: &[&str], pipe_sddl: &str) -> Result<(Receiver<CommandEvent>, Child)> {
    let job = Arc::new(Job::create(&JobLimits::new().kill_on_close(true)).context("creating sidecar job")?);
    let (stdout, out) = io::pipe()?;
    let (stderr, err) = io::pipe()?;
    let process = Launch::new(program)
        .args(args)
        .env("LISTEN_NAMEDPIPE_SDDL", pipe_sddl)
        .stdout(&out)
        .stderr(&err)
        .spawn_in_job(&job)
        .context("starting sidecar in its job")?;
    let pid = process.pid()?;
    let (tx, rx) = mpsc::channel(1);
    let output = drain(stdout, tx.clone(), CommandEvent::Stdout)?;
    let errors = drain(stderr, tx.clone(), CommandEvent::Stderr)?;
    let remaining = Arc::downgrade(&job);
    thread::Builder::new().spawn(move || {
        let status = process.wait(None).and_then(|_| process.exit_code());
        if let Some(job) = remaining.upgrade() {
            let _ = job.terminate(1);
        }
        let _ = output.join();
        let _ = errors.join();
        let event = match status {
            Ok(code) => CommandEvent::Terminated(TerminatedPayload {
                code: code.map(|value| value as i32),
                signal: None,
            }),
            Err(error) => CommandEvent::Error(error.to_string()),
        };
        let _ = tx.blocking_send(event);
    })?;
    Ok((rx, Child { pid, job }))
}

fn drain(
    pipe: PipeReader,
    tx: Sender<CommandEvent>,
    event: fn(Vec<u8>) -> CommandEvent,
) -> io::Result<thread::JoinHandle<()>> {
    thread::Builder::new().spawn(move || {
        let mut reader = BufReader::new(pipe);
        loop {
            let mut line = Vec::new();
            match tauri::utils::io::read_line(&mut reader, &mut line) {
                Ok(0) => break,
                Ok(_) => {
                    let _ = tx.blocking_send(event(line));
                }
                Err(error) => {
                    let _ = tx.blocking_send(CommandEvent::Error(error.to_string()));
                    break;
                }
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{path::PathBuf, time::Duration};
    use win_custody::{Process, ProcessAccess, WaitOutcome};

    #[test]
    fn dropping_the_sidecar_ends_its_process() -> Result<()> {
        let program = PathBuf::from(std::env::var_os("SystemRoot").context("missing SystemRoot")?)
            .join("System32")
            .join("ping.exe");
        let (_events, child) = spawn(&program, &["-n", "999", "127.0.0.1"], "")?;
        let process = Process::open(child.pid(), ProcessAccess::Synchronize)?;
        assert_eq!(process.wait(Some(Duration::ZERO))?, WaitOutcome::TimedOut);
        drop(child);
        assert_eq!(process.wait(Some(Duration::from_secs(5)))?, WaitOutcome::Signaled);
        Ok(())
    }
}
