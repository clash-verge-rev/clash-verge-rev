use crate::{
    IProfiles, MissingProfileUrl, PrfItem, PrfOption, ProfilePatchChanges, ProfilePatchError, ProfileSourceChanged,
    RemoteProfileRefresh,
};
use std::path::{Component, Path};
use tristr::alias::String;

impl IProfiles {
    pub fn patch_item(&mut self, uid: &str, patch: &PrfItem) -> Result<ProfilePatchChanges, ProfilePatchError> {
        if let Some(file) = patch.file.as_deref() {
            let mut components = Path::new(file).components();
            if file.contains(['/', '\\'])
                || !matches!(
                    (components.next(), components.next()),
                    (Some(Component::Normal(_)), None)
                )
            {
                return Err(ProfilePatchError::InvalidFile);
            }
        }
        let item = self
            .get_item_mut(uid)
            .map_err(|err| ProfilePatchError::NotFound(err.uid))?;
        patch_opt_field!(item, patch, itype);
        patch_opt_field!(item, patch, name);
        patch_opt_field!(item, patch, desc);
        patch_opt_field!(item, patch, file);
        patch_opt_field!(item, patch, url);
        patch_opt_field!(item, patch, selected);
        patch_opt_field!(item, patch, extra);
        patch_opt_field!(item, patch, updated);
        let timer_changed = patch.option.as_ref().is_some_and(|new| {
            let old = item.option.as_ref();
            old.and_then(|o| o.update_interval) != new.update_interval
                || old.and_then(|o| o.allow_auto_update) != new.allow_auto_update
        });
        patch_opt_field!(item, patch, option);
        Ok(ProfilePatchChanges { timer_changed })
    }

    /// Zero and missing intervals disable scheduling.
    pub fn raise_short_update_intervals(&mut self, min_minutes: u64) -> usize {
        let mut raised = 0;
        for item in self.items.iter_mut().flatten() {
            if let Some(interval) = item.option.as_mut().and_then(|o| o.update_interval.as_mut())
                && (1..min_minutes).contains(interval)
            {
                *interval = min_minutes;
                raised += 1;
            }
        }
        raised
    }

    pub fn affects_runtime(&self, uid: &str) -> bool {
        self.current.as_ref().is_some_and(|current| {
            current == uid
                || self
                    .get_item(current)
                    .is_ok_and(|item| item.companion_refs().uids().contains(&uid))
        })
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum ProxyPreference {
    Clash,
    System,
}

impl PrfOption {
    pub fn proxy_preference(&self) -> Option<ProxyPreference> {
        if self.self_proxy == Some(true) {
            Some(ProxyPreference::Clash)
        } else if self.with_proxy == Some(true) {
            Some(ProxyPreference::System)
        } else {
            None
        }
    }

    pub fn for_local(source: Option<&Self>) -> Self {
        let Some(source) = source else { return Self::default() };
        Self {
            update_interval: source.update_interval,
            merge: source.merge.clone(),
            script: source.script.clone(),
            rules: source.rules.clone(),
            proxies: source.proxies.clone(),
            groups: source.groups.clone(),
            ..Self::default()
        }
    }

    pub fn for_remote(source: Option<&Self>, server_interval: Option<u64>) -> Self {
        let mut options = Self::for_local(source);
        options.update_interval = options.update_interval.or(server_interval);
        options.allow_auto_update = Some(source.and_then(|o| o.allow_auto_update).unwrap_or(true));
        options
    }
}

#[derive(Clone, Copy)]
pub enum UpdateTrigger<'a> {
    Manual { overrides: Option<&'a PrfOption> },
    Scheduled,
}

impl UpdateTrigger<'_> {
    pub const fn is_manual(self) -> bool {
        matches!(self, Self::Manual { .. })
    }
}

pub enum RemoteUpdate<'a> {
    NotRemote,
    Disabled,
    Fetch(&'a String),
}

pub struct CompanionRefs<'a> {
    pub merge: &'a str,
    pub script: &'a str,
    pub rules: &'a str,
    pub proxies: &'a str,
    pub groups: &'a str,
}

impl<'a> CompanionRefs<'a> {
    pub const fn uids(&self) -> [&'a str; 5] {
        [self.merge, self.script, self.rules, self.proxies, self.groups]
    }
}

impl PrfItem {
    pub fn companion_refs(&self) -> CompanionRefs<'_> {
        CompanionRefs {
            merge: self.current_merge().map_or("Merge", String::as_str),
            script: self.current_script().map_or("Script", String::as_str),
            rules: self.current_rules().map_or("Rules", String::as_str),
            proxies: self.current_proxies().map_or("Proxies", String::as_str),
            groups: self.current_groups().map_or("Groups", String::as_str),
        }
    }

    pub fn remote_update(&self, trigger: UpdateTrigger<'_>) -> Result<RemoteUpdate<'_>, MissingProfileUrl> {
        if self.itype.as_deref() != Some("remote") {
            return Ok(RemoteUpdate::NotRemote);
        }
        let url = self.url.as_ref().ok_or(MissingProfileUrl)?;
        if !trigger.is_manual() && self.option.as_ref().and_then(|o| o.allow_auto_update) == Some(false) {
            return Ok(RemoteUpdate::Disabled);
        }
        Ok(RemoteUpdate::Fetch(url))
    }

    pub fn check_remote_source(&self, url: &str) -> Result<(), ProfileSourceChanged> {
        if self.itype.as_deref() != Some("remote") || self.url.as_deref() != Some(url) {
            return Err(ProfileSourceChanged);
        }
        Ok(())
    }

    /// Compare against the stored options before request overrides were applied.
    pub fn apply_remote_refresh(
        &mut self,
        url: &str,
        before_download: Option<&PrfOption>,
        refresh: &RemoteProfileRefresh,
    ) -> Result<(), ProfileSourceChanged> {
        self.check_remote_source(url)?;
        self.extra = refresh.extra;
        self.home.clone_from(&refresh.home);
        self.updated = Some(refresh.updated);

        let current = self.option.get_or_insert_default();
        macro_rules! refresh_unchanged {
            ($field:ident) => {
                if current.$field.as_ref() == before_download.and_then(|o| o.$field.as_ref()) {
                    patch_opt_field!(current, refresh.option, $field);
                }
            };
        }
        refresh_unchanged!(update_interval);
        refresh_unchanged!(allow_auto_update);
        refresh_unchanged!(merge);
        refresh_unchanged!(script);
        refresh_unchanged!(rules);
        refresh_unchanged!(proxies);
        refresh_unchanged!(groups);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use crate::*;

    #[test]
    fn subscription_prefers_clash_over_system_proxy() {
        let mut options = PrfOption {
            self_proxy: Some(true),
            with_proxy: Some(true),
            ..Default::default()
        };
        assert_eq!(options.proxy_preference(), Some(ProxyPreference::Clash));
        options.self_proxy = Some(false);
        assert_eq!(options.proxy_preference(), Some(ProxyPreference::System));
        options.with_proxy = None;
        assert_eq!(options.proxy_preference(), None);
    }

    #[test]
    fn patch_validates_before_lookup_and_replaces_options() -> Result<(), Box<dyn std::error::Error>> {
        let mut profiles: IProfiles = serde_yaml_ng::from_str(
            "items: [{uid: a, name: old, home: keep, option: {update_interval: 5}}, {uid: a}]",
        )?;
        let mut patch: PrfItem = serde_yaml_ng::from_str("uid: b\nhome: changed\noption: {merge: ''}")?;
        for file in ["", ".", "..", "a/b", "a\\b"] {
            patch.file = Some(file.into());
            assert!(matches!(
                profiles.patch_item("absent", &patch),
                Err(ProfilePatchError::InvalidFile)
            ));
        }
        patch.file = Some("a.yaml".into());
        assert!(matches!(
            profiles.patch_item("absent", &patch),
            Err(ProfilePatchError::NotFound(_))
        ));
        assert!(profiles.patch_item("a", &patch)?.timer_changed);
        assert!(!profiles.patch_item("a", &patch)?.timer_changed);
        let mut toggle = patch.clone();
        toggle.option.as_mut().ok_or("missing options")?.allow_auto_update = Some(false);
        let first = profiles.get_item("a")?;
        assert_eq!(first.option, patch.option);
        assert_eq!(first.file, patch.file);
        assert_eq!(first.name.as_deref(), Some("old"));
        assert_eq!(first.home.as_deref(), Some("keep"));
        assert!(profiles.patch_item("a", &toggle)?.timer_changed);
        assert!(profiles.patch_item("a", &patch)?.timer_changed);
        assert!(profiles.items.ok_or("missing profiles")?[1].file.is_none());
        Ok(())
    }

    #[test]
    fn runtime_uses_explicit_even_empty_chain_ids() -> Result<(), Box<dyn std::error::Error>> {
        let mut profiles: IProfiles =
            serde_yaml_ng::from_str("current: a\nitems: [{uid: a, option: {merge: '', groups: g}}]")?;
        assert_eq!(
            profiles.get_item("a")?.companion_refs().uids(),
            ["", "Script", "Rules", "Proxies", "g"]
        );
        assert!(profiles.affects_runtime(""));
        assert!(!profiles.affects_runtime("Merge"));
        assert!(profiles.affects_runtime("g"));
        profiles.items = None;
        assert!(profiles.affects_runtime("a"));
        assert!(!profiles.affects_runtime("Script"));
        Ok(())
    }

    #[test]
    fn local_options_preserve_companions_without_request_settings() -> Result<(), serde_yaml_ng::Error> {
        let source: PrfOption = serde_yaml_ng::from_str(
            "merge: ''\nscript: s\nrules: r\nproxies: p\ngroups: g\nupdate_interval: 0\nallow_auto_update: false\ntimeout_seconds: 5",
        )?;
        assert_eq!(
            PrfOption::for_local(Some(&source)),
            PrfOption {
                allow_auto_update: None,
                timeout_seconds: None,
                ..source
            }
        );
        Ok(())
    }

    #[test]
    fn refresh_preserves_edits_made_during_download() -> Result<(), Box<dyn std::error::Error>> {
        let mut item: PrfItem = serde_yaml_ng::from_str(
            "type: remote\nurl: original\noption: {update_interval: 30, allow_auto_update: true, script: old, rules: removed}",
        )?;
        let original = item.option.clone();
        let refresh = RemoteProfileRefresh {
            option: PrfOption {
                merge: Some("generated".into()),
                ..PrfOption::for_remote(original.as_ref(), None)
            },
            extra: None,
            home: None,
            updated: 2,
            body: String::new(),
        };
        item.option = Some(serde_yaml_ng::from_str(
            "update_interval: 60\nallow_auto_update: false\nscript: new",
        )?);
        item.apply_remote_refresh("original", original.as_ref(), &refresh)?;
        let edited = item.option.as_mut().unwrap();
        let created = edited.prepare_missing_companions(original.as_ref(), |kind| {
            PrfItem::companion(kind, "created".into(), 2, String::new())
        });
        assert!(edited.rules.is_none());
        assert_eq!(created.len(), 2);
        assert_eq!(edited.update_interval, Some(60));
        assert_eq!(edited.allow_auto_update, Some(false));
        assert_eq!(edited.script.as_deref(), Some("new"));
        assert_eq!(edited.merge.as_deref(), Some("generated"));
        assert_eq!(item.updated, Some(2));
        Ok(())
    }

    #[test]
    fn refresh_checks_source_before_merging_metadata() -> Result<(), Box<dyn std::error::Error>> {
        let mut item: PrfItem = serde_yaml_ng::from_str(
            "type: remote\nhome: old\noption: {allow_auto_update: false, timeout_seconds: 5, update_interval: 0}",
        )?;
        let manual = UpdateTrigger::Manual { overrides: None };
        assert!(item.remote_update(UpdateTrigger::Scheduled).is_err());
        item.url = Some("new".into());
        assert!(matches!(
            item.remote_update(UpdateTrigger::Scheduled),
            Ok(RemoteUpdate::Disabled)
        ));
        assert!(matches!(item.remote_update(manual), Ok(RemoteUpdate::Fetch(url)) if url == "new"));
        let original = item.option.clone();
        let options = PrfOption::for_remote(original.as_ref(), Some(60));
        assert_eq!(options.update_interval, Some(0));
        assert_eq!(options.allow_auto_update, Some(false));
        assert_eq!(options.timeout_seconds, None);
        let refresh = RemoteProfileRefresh {
            option: options,
            extra: None,
            home: None,
            updated: 2,
            body: String::new(),
        };
        assert!(item.apply_remote_refresh("old", original.as_ref(), &refresh).is_err());
        assert_eq!(item.home.as_deref(), Some("old"));
        item.apply_remote_refresh("new", original.as_ref(), &refresh)?;
        assert!(item.home.is_none());
        assert_eq!(item.updated, Some(2));
        assert_eq!(item.option.as_ref().and_then(|o| o.timeout_seconds), Some(5));
        item.itype = Some("local".into());
        assert!(item.check_remote_source("new").is_err());
        assert!(matches!(item.remote_update(manual), Ok(RemoteUpdate::NotRemote)));
        Ok(())
    }

    #[test]
    fn raising_intervals_only_touches_those_scheduled_too_often() {
        let items = [Some(60), Some(1439), Some(1440), Some(4320), Some(0), None].map(|update_interval| PrfItem {
            option: Some(PrfOption {
                update_interval,
                ..Default::default()
            }),
            ..Default::default()
        });
        let mut profiles = IProfiles {
            current: None,
            items: Some(items.into_iter().chain([PrfItem::default()]).collect()),
        };
        assert_eq!(profiles.raise_short_update_intervals(1440), 2);
        let intervals: Vec<_> = profiles
            .items
            .iter()
            .flatten()
            .map(|item| item.option.as_ref().and_then(|o| o.update_interval))
            .collect();
        assert_eq!(
            intervals,
            [Some(1440), Some(1440), Some(1440), Some(4320), Some(0), None, None]
        );
        assert_eq!(profiles.raise_short_update_intervals(1440), 0);
    }
}
