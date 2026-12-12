use super::{IProfiles, PrfItem};
use std::time::Duration;

/// Floor, in minutes, for how often a profile may auto-update (24 hours).
pub const MIN_UPDATE_INTERVAL: u64 = 1440;

/// Scheduling policy for a Profile, independent of the task queue and clock.
#[derive(Debug, PartialEq, Eq)]
pub struct SubscriptionSchedule {
    pub interval_minutes: u64,
    pub first_delay: Duration,
}

impl SubscriptionSchedule {
    pub fn for_profile(item: &PrfItem, initializing: bool, now: i64) -> Option<Self> {
        let option = item.option.as_ref()?;
        let interval = option.update_interval.filter(|interval| *interval > 0)?;
        if !option.allow_auto_update.unwrap_or(true) {
            return None;
        }

        let mut schedule = Self::new(interval, item.updated, now);
        // Startup historically treats an explicit zero timestamp as overdue.
        if initializing && item.updated == Some(0) {
            schedule.first_delay = Duration::ZERO;
        }
        Some(schedule)
    }

    pub fn new(interval_minutes: u64, updated: Option<usize>, now: i64) -> Self {
        let full = Self::interval_duration(interval_minutes);
        let elapsed = updated
            .filter(|updated| *updated > 0)
            .map_or(0, |updated| (now.max(0) as u64).saturating_sub(updated as u64));

        Self {
            interval_minutes,
            first_delay: full.saturating_sub(Duration::from_secs(elapsed)),
        }
    }

    pub const fn interval_duration(interval_minutes: u64) -> Duration {
        Duration::from_secs(interval_minutes.saturating_mul(60))
    }

    /// The UI deadline is based on the last saved update. The queue can delay retries further.
    pub fn reported_deadline(interval_minutes: u64, updated: Option<usize>) -> Option<i64> {
        let updated = i64::try_from(updated.filter(|updated| *updated > 0)?).ok()?;
        let interval = i64::try_from(interval_minutes).ok()?.checked_mul(60)?;
        updated.checked_add(interval)
    }
}

impl IProfiles {
    /// Raise intervals below `min_minutes`. `None`/`0` mean "never auto-update", left alone.
    /// Returns how many changed so the caller can skip a pointless write.
    pub fn raise_short_update_intervals(&mut self, min_minutes: u64) -> usize {
        let mut raised = 0;

        for item in self.items.iter_mut().flatten() {
            let Some(option) = item.option.as_mut() else {
                continue;
            };
            if option
                .update_interval
                .is_some_and(|interval| (1..min_minutes).contains(&interval))
            {
                option.update_interval = Some(min_minutes);
                raised += 1;
            }
        }

        raised
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::PrfOption;

    fn interval_item(uid: &str, update_interval: Option<u64>) -> PrfItem {
        PrfItem {
            uid: Some(uid.into()),
            itype: Some("remote".into()),
            option: Some(PrfOption {
                update_interval,
                ..PrfOption::default()
            }),
            ..PrfItem::default()
        }
    }

    #[test]
    fn raising_intervals_only_touches_those_scheduled_too_often() {
        let mut profiles = IProfiles {
            current: None,
            items: Some(vec![
                interval_item("too-often", Some(60)),
                interval_item("just-under", Some(1439)),
                interval_item("at-floor", Some(1440)),
                interval_item("relaxed", Some(4320)),
                // raising these would switch auto-update on
                interval_item("disabled-by-zero", Some(0)),
                interval_item("disabled-by-absence", None),
                PrfItem {
                    uid: Some("no-option".into()),
                    option: None,
                    ..PrfItem::default()
                },
            ]),
        };

        assert_eq!(profiles.raise_short_update_intervals(1440), 2);

        let intervals: Vec<Option<u64>> = profiles
            .items
            .iter()
            .flatten()
            .map(|item| item.option.as_ref().and_then(|o| o.update_interval))
            .collect();
        assert_eq!(
            intervals,
            vec![Some(1440), Some(1440), Some(1440), Some(4320), Some(0), None, None]
        );

        assert_eq!(
            profiles.raise_short_update_intervals(1440),
            0,
            "a second pass must be a no-op, so re-running the migration cannot churn the file"
        );
    }

    fn auto_update_item(
        update_interval: Option<u64>,
        allow_auto_update: Option<bool>,
        updated: Option<usize>,
    ) -> PrfItem {
        PrfItem {
            option: Some(PrfOption {
                update_interval,
                allow_auto_update,
                ..PrfOption::default()
            }),
            updated,
            ..PrfItem::default()
        }
    }

    #[test]
    fn a_profile_is_scheduled_only_with_a_positive_interval_and_updates_enabled() {
        assert_eq!(
            SubscriptionSchedule::for_profile(&auto_update_item(Some(60), None, Some(1_000)), false, 1_000),
            Some(SubscriptionSchedule {
                interval_minutes: 60,
                first_delay: Duration::from_secs(60 * 60),
            })
        );
        assert_eq!(
            SubscriptionSchedule::for_profile(&auto_update_item(Some(0), None, Some(1_000)), false, 1_000),
            None,
            "0 means never auto-update"
        );
        assert_eq!(
            SubscriptionSchedule::for_profile(&auto_update_item(Some(60), Some(false), Some(1_000)), false, 1_000),
            None,
            "auto-update can be switched off per profile"
        );
        assert_eq!(
            SubscriptionSchedule::for_profile(&PrfItem::default(), false, 1_000),
            None
        );
    }

    #[test]
    fn startup_treats_an_explicit_zero_timestamp_as_overdue() {
        let first_delay = |initializing: bool, updated: Option<usize>, now: i64| {
            SubscriptionSchedule::for_profile(&auto_update_item(Some(60), None, updated), initializing, now)
                .map(|schedule| schedule.first_delay)
        };

        assert_eq!(first_delay(true, Some(0), 0), Some(Duration::ZERO));
        assert_eq!(first_delay(false, Some(0), 0), Some(Duration::from_secs(60 * 60)));
        assert_eq!(first_delay(true, Some(5), 5), Some(Duration::from_secs(60 * 60)));
    }

    #[test]
    fn the_reported_deadline_counts_from_a_positive_timestamp() {
        assert_eq!(SubscriptionSchedule::reported_deadline(30, Some(1_000)), Some(2_800));
        assert_eq!(
            SubscriptionSchedule::reported_deadline(30, Some(0)),
            None,
            "0 means never updated"
        );
        assert_eq!(SubscriptionSchedule::reported_deadline(30, None), None);
    }
}
