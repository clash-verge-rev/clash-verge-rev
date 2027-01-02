#[cfg(loom)]
use loom::sync::Arc;
#[cfg(loom)]
use loom::sync::atomic::AtomicU64;
#[cfg(not(loom))]
use std::sync::Arc;
#[cfg(not(loom))]
use std::sync::atomic::AtomicU64;
use std::sync::atomic::Ordering;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

pub type SystemLimiter = Limiter<SystemClock>;

pub trait Clock: Send + Sync {
    fn now_ms(&self) -> u64;
}

impl<T: Clock + ?Sized> Clock for &T {
    fn now_ms(&self) -> u64 {
        (**self).now_ms()
    }
}

impl<T: Clock + ?Sized> Clock for Arc<T> {
    fn now_ms(&self) -> u64 {
        (**self).now_ms()
    }
}

pub struct SystemClock;

impl Clock for SystemClock {
    fn now_ms(&self) -> u64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as u64
    }
}

pub struct Limiter<C: Clock = SystemClock> {
    last_run_ms: AtomicU64,
    period_ms: u64,
    clock: C,
}

impl<C: Clock> Limiter<C> {
    #[cfg(not(loom))]
    pub const fn new(period: Duration, clock: C) -> Self {
        Self {
            last_run_ms: AtomicU64::new(0),
            period_ms: period.as_millis() as u64,
            clock,
        }
    }

    #[cfg(loom)]
    pub fn new(period: Duration, clock: C) -> Self {
        Self {
            last_run_ms: AtomicU64::new(0),
            period_ms: period.as_millis() as u64,
            clock,
        }
    }

    pub fn try_admit(&self) -> bool {
        // Load before sampling so a stale sample cannot move a newer admission backward.
        let last = self.last_run_ms.load(Ordering::Relaxed);
        let now = self.clock.now_ms();

        if now >= last && now - last < self.period_ms {
            return false;
        }

        self.last_run_ms
            .compare_exchange(last, now, Ordering::SeqCst, Ordering::Relaxed)
            .is_ok()
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::AtomicU64;

    use super::*;

    struct MockClock(AtomicU64);

    impl Clock for MockClock {
        fn now_ms(&self) -> u64 {
            self.0.load(Ordering::SeqCst)
        }
    }

    #[test]
    fn system_clock_reports_unix_epoch_milliseconds() {
        const MAX_DRIFT_MS: u64 = 5 * 60 * 1_000;

        let wall_clock_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as u64;
        let clock_ms = SystemClock.now_ms();

        assert!(
            clock_ms.abs_diff(wall_clock_ms) <= MAX_DRIFT_MS,
            "SystemClock::now_ms() should return Unix epoch milliseconds, got {clock_ms} while wall clock is {wall_clock_ms}"
        );
    }

    #[test]
    fn enforces_the_period_boundary() {
        let clock = MockClock(AtomicU64::new(1_000));
        let limiter = Limiter::new(Duration::from_millis(100), &clock);

        assert!(limiter.try_admit());
        clock.0.store(1_099, Ordering::SeqCst);
        assert!(!limiter.try_admit());
        clock.0.store(1_100, Ordering::SeqCst);
        assert!(limiter.try_admit());
    }

    #[test]
    fn concurrent_checks_admit_one_caller() {
        let clock = Arc::new(MockClock(AtomicU64::new(1_000)));
        let limiter = Arc::new(Limiter::new(Duration::from_millis(100), Arc::clone(&clock)));
        assert!(limiter.try_admit());
        clock.0.store(1_100, Ordering::SeqCst);

        let mut handles = Vec::with_capacity(8);
        for _ in 0..8 {
            let limiter = Arc::clone(&limiter);
            handles.push(std::thread::spawn(move || limiter.try_admit()));
        }
        let admitted = handles
            .into_iter()
            .map(|handle| match handle.join() {
                Ok(admitted) => admitted,
                Err(panic) => std::panic::resume_unwind(panic),
            })
            .filter(|passed| *passed)
            .count();

        assert_eq!(admitted, 1);
    }
}
