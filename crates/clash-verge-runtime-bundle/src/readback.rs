use super::RemoteProviderRef;
use std::{collections::HashMap, time::Duration};

/// Core load timestamps keyed by provider section and name.
pub type ProviderLoadTimes = HashMap<(&'static str, String), Option<u64>>;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FileIdentity {
    pub len: u64,
    pub mtime_ns: Option<u64>,
}

impl FileIdentity {
    pub fn matches_eof(self, observed: Self, payload_empty: bool) -> bool {
        payload_empty && self == observed
    }

    pub fn provider_loaded(
        self,
        provider: &RemoteProviderRef,
        before: &ProviderLoadTimes,
        after: &ProviderLoadTimes,
        settle: Duration,
    ) -> bool {
        let key = (provider.section, provider.name.clone());
        let loaded = after.get(&key);
        if before.get(&key) != loaded {
            return false;
        }
        // Allow timestamp granularity; missing load times fall back to settling.
        // Windows may retain the old mtime until a writer closes its handle.
        match (self.mtime_ns, loaded) {
            (Some(mtime), Some(Some(updated))) => u128::from(mtime) <= u128::from(*updated) + settle.as_nanos(),
            _ => true,
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum ChunkAction {
    Write,
    Complete,
    NotReady,
}

#[derive(Default)]
pub struct FileRead {
    identity: Option<FileIdentity>,
    written: u64,
}

impl FileRead {
    pub const fn offset(&self) -> u64 {
        self.written
    }

    pub fn observe(&mut self, file: FileIdentity, settle: Duration, now_ns: impl FnOnce() -> u128) -> ChunkAction {
        if file.len == 0
            || file
                .mtime_ns
                .is_some_and(|mtime| now_ns().saturating_sub(u128::from(mtime)) < settle.as_nanos())
            || *self.identity.get_or_insert(file) != file
        {
            return ChunkAction::NotReady;
        }
        if self.written == file.len {
            ChunkAction::Complete
        } else {
            ChunkAction::Write
        }
    }

    #[must_use]
    pub fn record_write(&mut self, bytes: usize) -> bool {
        let Some(written) = self.written.checked_add(bytes as u64) else {
            return false;
        };
        if self.identity.is_none_or(|file| written > file.len) {
            return false;
        }
        self.written = written;
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SETTLE: Duration = Duration::from_nanos(2);
    const FILE: FileIdentity = FileIdentity {
        len: 3,
        mtime_ns: Some(10),
    };

    #[test]
    fn completion_needs_a_settled_matching_observation_after_the_last_write() {
        let mut read = FileRead::default();
        assert_eq!(read.offset(), 0);
        assert_eq!(read.observe(FILE, SETTLE, || 12), ChunkAction::Write);
        assert!(read.record_write(1));
        assert_eq!(read.offset(), 1);
        assert_eq!(read.observe(FILE, SETTLE, || 12), ChunkAction::Write);
        assert!(read.record_write(2));
        assert_eq!(read.observe(FILE, SETTLE, || 11), ChunkAction::NotReady);
        assert_eq!(read.observe(FILE, SETTLE, || 12), ChunkAction::Complete);
        assert!(FILE.matches_eof(FILE, true));
        assert!(!FILE.matches_eof(FILE, false));
        for changed in [FileIdentity { len: 4, ..FILE }, FileIdentity { mtime_ns: None, ..FILE }] {
            assert_eq!(read.observe(changed, SETTLE, || 12), ChunkAction::NotReady);
            assert!(!FILE.matches_eof(changed, true));
        }
    }

    #[test]
    fn empty_and_undated_files_skip_the_clock_but_not_length_checks() {
        let mut read = FileRead::default();
        let empty = FileIdentity { len: 0, ..FILE };
        assert_eq!(read.observe(empty, SETTLE, || unreachable!()), ChunkAction::NotReady);
        let undated = FileIdentity { mtime_ns: None, ..FILE };
        assert_eq!(read.observe(undated, SETTLE, || unreachable!()), ChunkAction::Write);
        assert!(read.record_write(1));
        assert!(!read.record_write(3));
        assert!(!read.record_write(usize::MAX));
        assert_eq!(read.offset(), 1);
        assert!(read.record_write(2));
        assert_eq!(read.observe(undated, SETTLE, || unreachable!()), ChunkAction::Complete);
        let mut unobserved = FileRead::default();
        assert!(!unobserved.record_write(1));
        assert_eq!(unobserved.offset(), 0);
    }

    #[test]
    fn matching_provider_loads_allow_clock_granularity_but_distinguish_absent_from_unknown() {
        let provider = RemoteProviderRef {
            section: "rule-providers",
            name: "shared".into(),
            destination: "rules.yaml".into(),
            url: "https://example.invalid".into(),
        };
        let snapshot = |time| ProviderLoadTimes::from([((provider.section, provider.name.clone()), time)]);
        let stable = |time| FILE.provider_loaded(&provider, &snapshot(time), &snapshot(time), SETTLE);
        assert!(stable(Some(8)));
        assert!(!stable(Some(7)));
        assert!(stable(Some(u64::MAX)));
        assert!(stable(None));
        assert!(!FILE.provider_loaded(&provider, &snapshot(Some(8)), &snapshot(Some(9)), SETTLE));
        assert!(!FILE.provider_loaded(&provider, &snapshot(None), &ProviderLoadTimes::new(), SETTLE));
    }
}
