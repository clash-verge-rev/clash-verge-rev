//! Keyed timers whose runs never overlap per key.

use futures::StreamExt as _;
use std::{borrow::Borrow, collections::HashMap, hash::Hash, time::Duration};
use tokio_util::time::{DelayQueue, delay_queue::Key};

/// When a timer fires.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TimerPlan {
    /// Delay until the first fire, or until the next fire after the interval changed.
    pub first_delay: Duration,
    /// Delay from one finished run to the next fire.
    pub interval: Duration,
}

/// What applying a schedule changed, removals first.
#[derive(Debug, PartialEq, Eq)]
pub enum TimerChange<K> {
    /// Removed while its run was in flight; dropped once the run reports back.
    Retired(K),
    Removed(K),
    Added(K),
    Updated(K),
}

struct TaskState {
    key: Option<Key>,
    interval: Duration,
    running: bool,
    /// Disabled mid-update. Entry outlives removal so re-enabling reuses the `running` guard
    /// instead of building a fresh state that would fire a second update at zero delay.
    retired: bool,
}

/// One timer per key. A key whose run is in flight does not fire again until it reports back.
pub struct KeyedTimers<K> {
    queue: DelayQueue<K>,
    tasks: HashMap<K, TaskState>,
}

impl<K: Eq + Hash + Clone> Default for KeyedTimers<K> {
    fn default() -> Self {
        Self::new()
    }
}

impl<K: Eq + Hash + Clone> KeyedTimers<K> {
    pub fn new() -> Self {
        Self {
            queue: DelayQueue::new(),
            tasks: HashMap::new(),
        }
    }

    /// Forgets every timer; a run still in flight reports back to nothing.
    pub fn clear(&mut self) {
        self.queue = DelayQueue::new();
        self.tasks.clear();
    }

    /// Replaces the schedule. Timers that stay keep their next fire unless their interval
    /// changed: an idle timer then restarts from the new plan's `first_delay`, while one whose
    /// run is in flight is re-armed with the new interval by `finish`.
    pub fn apply(&mut self, schedule: HashMap<K, TimerPlan>) -> Vec<TimerChange<K>> {
        let Self { queue, tasks } = self;
        let mut changes = Vec::new();

        tasks.retain(|key, state| {
            if schedule.contains_key(key) {
                return true;
            }

            if let Some(entry) = state.key.take() {
                queue.remove(&entry);
            }

            if state.running {
                state.retired = true;
                changes.push(TimerChange::Retired(key.clone()));
                return true;
            }

            changes.push(TimerChange::Removed(key.clone()));
            false
        });

        for (key, plan) in schedule {
            match tasks.get_mut(&key) {
                None => {
                    let entry = queue.insert(key.clone(), plan.first_delay);
                    tasks.insert(
                        key.clone(),
                        TaskState {
                            key: Some(entry),
                            interval: plan.interval,
                            running: false,
                            retired: false,
                        },
                    );
                    changes.push(TimerChange::Added(key));
                }
                Some(state) => {
                    // Re-enabled before retirement took effect; finish re-arms it.
                    state.retired = false;

                    if state.interval == plan.interval {
                        continue;
                    }

                    state.interval = plan.interval;

                    if let Some(entry) = state.key.as_ref() {
                        queue.reset(entry, plan.first_delay);
                    } else if !state.running {
                        state.key = Some(queue.insert(key.clone(), plan.first_delay));
                    }

                    changes.push(TimerChange::Updated(key));
                }
            }
        }

        changes
    }

    /// Resolves with the next due key, or `None` once the queue is empty.
    pub async fn next_expired(&mut self) -> Option<K> {
        self.queue.next().await.map(|expired| expired.into_inner())
    }

    /// Marks the key running; `false` when the key is unknown or a run is already in flight.
    /// Only a key that `next_expired` returned may be started: starting any other key forgets
    /// its queue handle and leaves the entry armed.
    pub fn start(&mut self, key: &K) -> bool {
        let Some(state) = self.tasks.get_mut(key) else {
            return false;
        };

        state.key = None;
        if state.running {
            return false;
        }
        state.running = true;
        true
    }

    /// Reports that the run finished and re-arms the timer. Returns `true` when the timer was
    /// retired meanwhile and is now dropped.
    pub fn finish(&mut self, key: &K) -> bool {
        let Some(state) = self.tasks.get_mut(key) else {
            return false;
        };

        state.running = false;

        if state.retired {
            self.tasks.remove(key);
            return true;
        }

        // Full interval, not from `updated`: a failed run leaves `updated` in the past, so
        // counting from it would retry at zero delay and spin.
        state.key = Some(self.queue.insert(key.clone(), state.interval));
        false
    }

    /// The interval of a timer that is not retired, running or not; `None` for an unknown or
    /// retired key. Takes any borrowed form of the key, so a `&str` lookup needs no owned key.
    pub fn interval<Q>(&self, key: &Q) -> Option<Duration>
    where
        K: Borrow<Q>,
        Q: Eq + Hash + ?Sized,
    {
        self.tasks
            .get(key)
            .filter(|state| !state.retired)
            .map(|state| state.interval)
    }
}
