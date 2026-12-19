#![cfg(loom)]

use std::sync::atomic::Ordering;
use std::time::Duration;

use clash_verge_limiter::{Clock, Limiter};
use loom::sync::Arc;
use loom::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize};

const PERIOD_MS: u64 = 100;
const START_MS: u64 = 1_000;

struct MockClock(AtomicU64);

impl Clock for MockClock {
    fn now_ms(&self) -> u64 {
        self.0.load(Ordering::SeqCst)
    }
}

type TestLimiter = Limiter<Arc<MockClock>>;

struct AdvancingClock(AtomicU64);

impl Clock for AdvancingClock {
    fn now_ms(&self) -> u64 {
        self.0.fetch_add(1, Ordering::SeqCst)
    }
}

fn limiter_at(now_ms: u64) -> (Arc<MockClock>, Arc<TestLimiter>) {
    let clock = Arc::new(MockClock(AtomicU64::new(now_ms)));
    let limiter = Limiter::new(Duration::from_millis(PERIOD_MS), Arc::clone(&clock));
    (clock, Arc::new(limiter))
}

fn run_two_concurrent_checks<C: Clock + 'static>(limiter: &Arc<Limiter<C>>) -> usize {
    let handles: [_; 2] = std::array::from_fn(|_| {
        let limiter = Arc::clone(limiter);
        loom::thread::spawn(move || limiter.try_admit())
    });

    handles
        .into_iter()
        .map(|handle| match handle.join() {
            Ok(admitted) => admitted,
            Err(panic) => std::panic::resume_unwind(panic),
        })
        .filter(|admitted| *admitted)
        .count()
}

#[test]
fn admits_exactly_one_caller_in_an_eligible_window() {
    loom::model(|| {
        let (_clock, limiter) = limiter_at(START_MS);

        assert_eq!(run_two_concurrent_checks(&limiter), 1);
    });
}

#[test]
fn rejects_concurrent_callers_inside_the_restricted_period() {
    loom::model(|| {
        let (clock, limiter) = limiter_at(START_MS);
        assert!(limiter.try_admit());

        clock.0.store(START_MS + PERIOD_MS - 1, Ordering::SeqCst);

        assert_eq!(run_two_concurrent_checks(&limiter), 0);
    });
}

#[test]
fn admits_exactly_one_caller_at_the_period_boundary() {
    loom::model(|| {
        let (clock, limiter) = limiter_at(START_MS);
        assert!(limiter.try_admit());

        clock.0.store(START_MS + PERIOD_MS, Ordering::SeqCst);

        assert_eq!(run_two_concurrent_checks(&limiter), 1);
    });
}

#[test]
fn concurrent_clock_advancement_admits_exactly_one_caller() {
    loom::model(|| {
        let clock = Arc::new(AdvancingClock(AtomicU64::new(START_MS)));
        let limiter = Arc::new(Limiter::new(Duration::from_millis(PERIOD_MS), Arc::clone(&clock)));

        assert_eq!(run_two_concurrent_checks(&limiter), 1);
    });
}

struct StaleClock {
    current: AtomicU64,
    reads: AtomicUsize,
    stale_reads: usize,
    sampled: AtomicUsize,
    released: AtomicBool,
}

impl StaleClock {
    fn new(now_ms: u64, stale_reads: usize) -> Self {
        Self {
            current: AtomicU64::new(now_ms),
            reads: AtomicUsize::new(0),
            stale_reads,
            sampled: AtomicUsize::new(0),
            released: AtomicBool::new(false),
        }
    }

    fn release(&self) {
        self.released.store(true, Ordering::SeqCst);
    }
}

impl Clock for StaleClock {
    fn now_ms(&self) -> u64 {
        if self.reads.fetch_add(1, Ordering::SeqCst) < self.stale_reads {
            let stale = self.current.load(Ordering::SeqCst);
            self.sampled.fetch_add(1, Ordering::SeqCst);

            // Parking can wake spuriously; re-check the release flag on each
            // wake. Unparking after setting the flag avoids a lost wakeup.
            while !self.released.load(Ordering::SeqCst) {
                loom::thread::park();
            }

            stale
        } else {
            self.current.load(Ordering::SeqCst)
        }
    }
}

/// Regression: a caller that sampled the clock before a newer admission must
/// not overwrite that admission when it resumes.
#[test]
fn stale_clock_sample_does_not_reopen_the_period() {
    loom::model(|| {
        const LATER_MS: u64 = START_MS + PERIOD_MS * 10;

        let clock = Arc::new(StaleClock::new(START_MS, 1));
        let limiter = Arc::new(Limiter::new(Duration::from_millis(PERIOD_MS), Arc::clone(&clock)));

        let stale_caller = {
            let limiter = Arc::clone(&limiter);
            loom::thread::spawn(move || limiter.try_admit())
        };

        while clock.sampled.load(Ordering::SeqCst) < 1 {
            loom::thread::yield_now();
        }
        clock.current.store(LATER_MS, Ordering::SeqCst);

        let later_caller = {
            let limiter = Arc::clone(&limiter);
            loom::thread::spawn(move || limiter.try_admit())
        };

        let later_admitted = later_caller.join().unwrap();
        assert!(
            later_admitted,
            "the later caller must be admitted before the stale caller resumes"
        );

        clock.release();
        stale_caller.thread().unpark();

        let stale_admitted = stale_caller.join().unwrap();
        let reopened = limiter.try_admit();

        assert!(
            !stale_admitted,
            "stale caller must not be admitted after the later caller"
        );
        assert!(
            !reopened,
            "stale caller admitted={stale_admitted} moved last_run_ms from {LATER_MS} back to {START_MS}"
        );
    });
}

#[test]
fn multiple_stale_clock_samples_cannot_reopen_the_period() {
    loom::model(|| {
        const LATER_MS: u64 = START_MS + PERIOD_MS * 10;

        let clock = Arc::new(StaleClock::new(START_MS, 2));
        let limiter = Arc::new(Limiter::new(Duration::from_millis(PERIOD_MS), Arc::clone(&clock)));

        let stale_callers: [_; 2] = std::array::from_fn(|_| {
            let limiter = Arc::clone(&limiter);
            loom::thread::spawn(move || limiter.try_admit())
        });

        while clock.sampled.load(Ordering::SeqCst) < 2 {
            loom::thread::yield_now();
        }
        clock.current.store(LATER_MS, Ordering::SeqCst);
        assert!(
            limiter.try_admit(),
            "the later caller must be admitted before the stale callers resume"
        );

        clock.release();
        for caller in &stale_callers {
            caller.thread().unpark();
        }

        let stale_admitted = stale_callers
            .into_iter()
            .map(|caller| caller.join().unwrap())
            .filter(|admitted| *admitted)
            .count();
        assert_eq!(
            stale_admitted, 0,
            "stale callers must not be admitted after the later caller"
        );
        assert!(!limiter.try_admit(), "stale callers reopened the period at {LATER_MS}");
    });
}
