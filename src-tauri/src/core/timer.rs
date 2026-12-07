use crate::{
    config::{Config, IProfiles, PrfItem},
    feat,
    process::AsyncHandler,
    singleton,
    utils::resolve::is_resolve_done,
};
use anyhow::{Context as _, Result};
use clash_verge_draft::Draft;
use clash_verge_logging::{Type, logging, logging_error};
use clash_verge_profile::SubscriptionSchedule as TaskSchedule;
use clash_verge_task::timers::{KeyedTimers, TimerChange, TimerPlan};
use futures::FutureExt as _;
use std::{collections::HashMap, panic::AssertUnwindSafe, time::Duration};
use tokio::{
    sync::{mpsc, oneshot},
    time::{sleep, timeout},
};
use tristr::alias::String;

enum TimerCommand {
    Initialize(oneshot::Sender<()>),
    Refresh(oneshot::Sender<()>),
    NextUpdateTime(String, oneshot::Sender<Option<i64>>),
    TaskFinished(String),
}

async fn run_timer_profile_update_transition<Started, Update, UpdateFuture, Finished, Completed, Output>(
    update_started: Started,
    update_profile: Update,
    update_finished: Finished,
    update_completed: Completed,
) where
    Started: FnOnce(),
    Update: FnOnce() -> UpdateFuture,
    UpdateFuture: std::future::Future<Output = Output>,
    Finished: FnOnce(std::thread::Result<Output>),
    Completed: FnOnce(),
{
    update_started();
    let result = AssertUnwindSafe(async { update_profile().await }).catch_unwind().await;
    update_finished(result);
    update_completed();
}

pub struct Timer {
    command_tx: mpsc::UnboundedSender<TimerCommand>,
}

singleton!(Timer, TIMER_INSTANCE);

impl Timer {
    fn new() -> Self {
        let (command_tx, command_rx) = mpsc::unbounded_channel();
        let scheduler_tx = command_tx.clone();
        AsyncHandler::spawn(move || async move {
            let profiles = Config::profiles().await;
            Self::run_scheduler(command_rx, scheduler_tx, profiles).await;
        });
        Self { command_tx }
    }

    pub async fn init(&self) -> Result<()> {
        self.update_schedule(TimerCommand::Initialize).await
    }

    pub async fn refresh(&self) -> Result<()> {
        self.update_schedule(TimerCommand::Refresh).await
    }

    async fn update_schedule(&self, command: fn(oneshot::Sender<()>) -> TimerCommand) -> Result<()> {
        let (reply, done) = oneshot::channel();
        self.command_tx
            .send(command(reply))
            .context("profile timer scheduler stopped")?;
        done.await.context("profile timer scheduler stopped")
    }

    fn gen_map_from_items(items: &[PrfItem], initializing: bool) -> HashMap<String, TaskSchedule> {
        let now = chrono::Local::now().timestamp();
        let mut new_map = HashMap::new();

        for item in items {
            if let Some(uid) = &item.uid
                && let Some(schedule) = TaskSchedule::for_profile(item, initializing, now)
            {
                new_map.insert(uid.clone(), schedule);
            }
        }

        new_map
    }

    async fn run_scheduler(
        mut command_rx: mpsc::UnboundedReceiver<TimerCommand>,
        command_tx: mpsc::UnboundedSender<TimerCommand>,
        profiles: Draft<IProfiles>,
    ) {
        let mut timers = KeyedTimers::<String>::new();
        let mut initialized = false;

        loop {
            tokio::select! {
                Some(expired) = timers.next_expired(), if initialized => {
                    if timers.start(&expired) {
                        Self::spawn_update_task(expired, command_tx.clone());
                    }
                }

                command = command_rx.recv() => {
                    match command {
                        Some(TimerCommand::Initialize(reply)) => {
                            if !initialized {
                                // Pre-init refreshes are queryable. Start from the current
                                // timestamps when the queue first becomes eligible to fire.
                                let profiles = profiles.data_arc();
                                let schedule = Self::gen_map_from_items(profiles.items.as_deref().unwrap_or_default(), true);
                                timers.clear();
                                Self::log_changes(&schedule, timers.apply(Self::plans(&schedule)));
                                initialized = true;
                                logging!(info, Type::Timer, "Timer initialization completed");
                            }
                            let _ = reply.send(());
                        }
                        Some(TimerCommand::Refresh(reply)) => {
                            let profiles = profiles.data_arc();
                            let schedule = Self::gen_map_from_items(profiles.items.as_deref().unwrap_or_default(), false);
                            if initialized {
                                Self::log_changes(&schedule, timers.apply(Self::plans(&schedule)));
                            } else {
                                timers.apply(Self::plans(&schedule));
                            }
                            let _ = reply.send(());
                        }
                        Some(TimerCommand::NextUpdateTime(uid, reply)) => {
                            let next = Self::next_update_time(&timers, &profiles.latest_arc(), &uid);
                            let _ = reply.send(next);
                        }
                        Some(TimerCommand::TaskFinished(uid)) => {
                            if timers.finish(&uid) {
                                logging!(debug, Type::Timer, "Dropped retired timer task now that its update finished: uid={uid}");
                            }
                        }
                        None => break,
                    }
                }
            }
        }
    }

    fn plans(schedule: &HashMap<String, TaskSchedule>) -> HashMap<String, TimerPlan> {
        schedule
            .iter()
            .map(|(uid, schedule)| {
                (
                    uid.clone(),
                    TimerPlan {
                        first_delay: schedule.first_delay,
                        interval: TaskSchedule::interval_duration(schedule.interval_minutes),
                    },
                )
            })
            .collect()
    }

    fn log_changes(schedule: &HashMap<String, TaskSchedule>, changes: Vec<TimerChange<String>>) {
        for change in changes {
            match change {
                TimerChange::Retired(uid) => {
                    logging!(
                        debug,
                        Type::Timer,
                        "Retiring timer task once its in-flight update reports back: uid={}",
                        uid
                    );
                }
                TimerChange::Removed(uid) => {
                    logging!(debug, Type::Timer, "Removed timer task for uid={}", uid);
                }
                TimerChange::Added(uid) => {
                    let Some(schedule) = schedule.get(&uid) else {
                        continue;
                    };
                    logging!(
                        debug,
                        Type::Timer,
                        "Added timer task: uid={}, interval={}min, first fire in {}s",
                        uid,
                        schedule.interval_minutes,
                        schedule.first_delay.as_secs()
                    );
                }
                TimerChange::Updated(uid) => {
                    let Some(schedule) = schedule.get(&uid) else {
                        continue;
                    };
                    logging!(
                        debug,
                        Type::Timer,
                        "Updated timer task interval: uid={}, interval={}min, next fire in {}s",
                        uid,
                        schedule.interval_minutes,
                        schedule.first_delay.as_secs()
                    );
                }
            }
        }
    }

    fn spawn_update_task(uid: String, command_tx: mpsc::UnboundedSender<TimerCommand>) {
        logging!(debug, Type::Timer, "Starting timer task: uid={}", uid);
        AsyncHandler::spawn(move || async move {
            Self::wait_until_resolve_done(Duration::from_millis(5000)).await;
            Self::async_task(&uid).await;
            let _ = command_tx.send(TimerCommand::TaskFinished(uid));
        });
    }

    pub async fn get_next_update_time(&self, uid: &str) -> Option<i64> {
        let (reply, result) = oneshot::channel();
        self.command_tx
            .send(TimerCommand::NextUpdateTime(uid.into(), reply))
            .ok()?;
        result.await.ok().flatten()
    }

    fn next_update_time(timers: &KeyedTimers<String>, profiles: &IProfiles, uid: &str) -> Option<i64> {
        let updated = profiles.get_item(uid).ok()?.updated;
        TaskSchedule::reported_deadline(Self::minutes(timers.interval(uid)?)?, updated)
    }

    /// A saturated interval is not a whole number of minutes, so the query stays unanswered as before.
    const fn minutes(interval: Duration) -> Option<u64> {
        let secs = interval.as_secs();
        if secs.is_multiple_of(60) { Some(secs / 60) } else { None }
    }

    fn emit_update_event(uid: &str, is_start: bool) {
        if is_start {
            super::handle::Handle::notify_profile_update_started(uid);
        } else {
            super::handle::Handle::notify_profile_update_completed(uid);
        }
    }

    #[tracing::instrument(skip_all, level = "info", fields(uid = %uid))]
    async fn async_task(uid: &String) {
        logging!(debug, Type::Timer, "Running timer task for profile: {}", uid);

        run_timer_profile_update_transition(
            || Self::emit_update_event(uid, true),
            || feat::update_profile(uid, None, false),
            |result| match result {
                Ok(Ok(_)) => {
                    logging!(debug, Type::Timer, "timer task completed for uid: {}", uid);
                }
                Ok(Err(e)) => {
                    logging_error!(Type::Timer, "Failed to update profile uid {}: {e:#}", uid);
                }
                Err(_) => logging!(error, Type::Timer, "Profile update worker panicked"),
            },
            || Self::emit_update_event(uid, false),
        )
        .await;
    }

    async fn wait_until_resolve_done(max_wait: Duration) {
        let _ = timeout(max_wait, async {
            while !is_resolve_done() {
                logging!(debug, Type::Timer, "Waiting for resolve to be done...");
                sleep(Duration::from_millis(200)).await;
            }
        })
        .await;
    }
}

#[cfg(test)]
mod tests {
    use super::{TaskSchedule, Timer, run_timer_profile_update_transition};
    use crate::config::{PrfItem, PrfOption};
    use parking_lot::Mutex;
    use std::{
        sync::{
            Arc,
            atomic::{AtomicBool, Ordering},
        },
        task::Poll,
        time::Duration,
    };
    use tokio::sync::Barrier;

    struct CancellationProbe {
        cancelled: Arc<AtomicBool>,
        completed: Arc<AtomicBool>,
    }

    impl Drop for CancellationProbe {
        fn drop(&mut self) {
            if !self.completed.load(Ordering::Acquire) {
                self.cancelled.store(true, Ordering::Release);
            }
        }
    }

    fn remote_profile(uid: &str, allow_auto_update: Option<bool>, update_interval: Option<u64>) -> PrfItem {
        PrfItem {
            uid: Some(uid.into()),
            itype: Some("remote".into()),
            option: Some(PrfOption {
                allow_auto_update,
                update_interval,
                ..PrfOption::default()
            }),
            ..PrfItem::default()
        }
    }

    #[test]
    fn timer_map_only_contains_enabled_profiles_with_positive_intervals() {
        let items = vec![
            remote_profile("enabled", Some(true), Some(30)),
            remote_profile("disabled", Some(false), Some(30)),
            remote_profile("missing-flag", None, Some(30)),
            remote_profile("zero-interval", Some(true), Some(0)),
            remote_profile("missing-interval", Some(true), None),
        ];

        let map = Timer::gen_map_from_items(&items, false);

        assert_eq!(map.len(), 2);
        assert_eq!(map.get("enabled").map(|s| s.interval_minutes), Some(30));
        assert_eq!(map.get("missing-flag").map(|s| s.interval_minutes), Some(30));
    }

    #[test]
    fn first_fire_counts_from_the_last_update_not_from_now() {
        const NOW: i64 = 1_700_000_000;
        const HOUR: u64 = 60;

        let fresh = TaskSchedule::new(HOUR, Some(NOW as usize), NOW);
        assert_eq!(
            fresh.first_delay,
            Duration::from_secs(3600),
            "a profile updated this instant waits the whole interval"
        );

        let half_elapsed = TaskSchedule::new(HOUR, Some((NOW - 1800) as usize), NOW);
        assert_eq!(
            half_elapsed.first_delay,
            Duration::from_secs(1800),
            "half the interval already spent leaves half of it, not a fresh hour"
        );

        // Guards the reported bug: raising an interval used to push the deadline a full
        // interval past the raise while the UI still reported `updated + interval`.
        let raised = TaskSchedule::new(1440, Some((NOW - 1439 * 60) as usize), NOW);
        assert_eq!(raised.first_delay, Duration::from_secs(60));

        let overdue = TaskSchedule::new(HOUR, Some((NOW - 7200) as usize), NOW);
        assert_eq!(
            overdue.first_delay,
            Duration::ZERO,
            "a deadline already past fires as soon as the queue is drained"
        );

        for unknown in [None, Some(0)] {
            assert_eq!(
                TaskSchedule::new(HOUR, unknown, NOW).first_delay,
                Duration::from_secs(3600),
                "with no recorded update there is no deadline to count from"
            );
        }

        let skewed = TaskSchedule::new(HOUR, Some((NOW + 9999) as usize), NOW);
        assert_eq!(
            skewed.first_delay,
            Duration::from_secs(3600),
            "a timestamp in the future must not extend the delay past one interval"
        );
    }

    #[tokio::test(start_paused = true)]
    async fn timer_profile_update_runs_past_former_deadline_and_pairs_events() -> anyhow::Result<()> {
        let calls = Arc::new(Mutex::new(Vec::new()));
        let update_started = Arc::new(Barrier::new(2));
        let release_update = Arc::new(Barrier::new(2));
        let update_cancelled = Arc::new(AtomicBool::new(false));
        let update_completed = Arc::new(AtomicBool::new(false));

        let mut update = Box::pin(run_timer_profile_update_transition(
            {
                let calls = Arc::clone(&calls);
                move || calls.lock().push("update-started")
            },
            {
                let update_started = Arc::clone(&update_started);
                let release_update = Arc::clone(&release_update);
                let update_cancelled = Arc::clone(&update_cancelled);
                let update_completed = Arc::clone(&update_completed);
                move || async move {
                    let _probe = CancellationProbe {
                        cancelled: update_cancelled,
                        completed: Arc::clone(&update_completed),
                    };
                    update_started.wait().await;
                    release_update.wait().await;
                    update_completed.store(true, Ordering::Release);
                    Ok::<(), anyhow::Error>(())
                }
            },
            {
                let calls = Arc::clone(&calls);
                move |result| {
                    assert!(matches!(result, Ok(Ok(()))));
                    calls.lock().push("terminal-result");
                }
            },
            {
                let calls = Arc::clone(&calls);
                move || calls.lock().push("update-completed")
            },
        ));

        assert!(matches!(futures::poll!(update.as_mut()), Poll::Pending));
        update_started.wait().await;
        tokio::time::advance(Duration::from_secs(41)).await;

        assert!(matches!(futures::poll!(update.as_mut()), Poll::Pending));
        assert!(!update_cancelled.load(Ordering::Acquire));
        assert_eq!(&*calls.lock(), &["update-started"]);

        release_update.wait().await;
        update.await;
        assert!(update_completed.load(Ordering::Acquire));
        assert!(!update_cancelled.load(Ordering::Acquire));
        assert_eq!(
            &*calls.lock(),
            &["update-started", "terminal-result", "update-completed"]
        );
        Ok(())
    }
}
