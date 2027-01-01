#![deny(clippy::expect_used, clippy::unwrap_used)]

use std::process::ExitCode;
#[cfg(not(feature = "perf-harness"))]
use std::sync::atomic::{AtomicUsize, Ordering};

#[cfg(feature = "perf-harness")]
#[path = "../../scripts/perf/app.rs"]
mod perf;

#[cfg(feature = "perf-harness")]
fn main() -> ExitCode {
    perf::run()
}

#[cfg(not(feature = "perf-harness"))]
fn main() -> ExitCode {
    let default_parallelism = std::thread::available_parallelism().map_or(1, |n| n.get());
    let worker_limit = std::cmp::min(default_parallelism, 4);
    let blocking_limit = 2 * worker_limit;

    #[allow(clippy::unwrap_used)]
    let tokio_runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(worker_limit)
        .max_blocking_threads(blocking_limit)
        .enable_all()
        .thread_name_fn(|| {
            static ATOMIC_ID: AtomicUsize = AtomicUsize::new(0);
            let id = ATOMIC_ID.fetch_add(1, Ordering::SeqCst);
            format!("clash-verge-runtime-{id}")
        })
        .build()
        .unwrap();
    let tokio_handle = tokio_runtime.handle();
    tauri::async_runtime::set(tokio_handle.clone());

    app_lib::run()
}
