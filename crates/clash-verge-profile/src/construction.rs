use crate::{IProfiles, PrfExtra, PrfItem, PrfOption};
use tristr::alias::String;

pub enum CompanionKind {
    Merge,
    Script,
    Rules,
    Proxies,
    Groups,
}

impl PrfOption {
    pub fn prepare_missing_companions(
        &mut self,
        before_download: Option<&Self>,
        mut build: impl FnMut(CompanionKind) -> PrfItem,
    ) -> Vec<PrfItem> {
        let mut companions = Vec::new();
        let empty = Self::default();
        let previous = before_download.unwrap_or(&empty);
        for (reference, prior, kind) in [
            (&mut self.merge, &previous.merge, CompanionKind::Merge),
            (&mut self.script, &previous.script, CompanionKind::Script),
            (&mut self.rules, &previous.rules, CompanionKind::Rules),
            (&mut self.proxies, &previous.proxies, CompanionKind::Proxies),
            (&mut self.groups, &previous.groups, CompanionKind::Groups),
        ] {
            if reference.is_none() && prior.is_none() {
                let item = build(kind);
                reference.clone_from(&item.uid);
                companions.push(item);
            }
        }
        companions
    }
}

#[derive(Default)]
pub struct RemoteProfileMetadata<'a> {
    pub name: Option<&'a String>,
    pub desc: Option<&'a String>,
}

pub struct RemoteProfileRefresh {
    pub extra: Option<PrfExtra>,
    pub home: Option<String>,
    pub updated: usize,
    pub option: PrfOption,
    pub body: String,
}

impl PrfItem {
    fn with_file(uid: String, kind: &str, updated: usize, body: String) -> Self {
        let file = if kind == "script" {
            format!("{uid}.js")
        } else {
            format!("{uid}.yaml")
        };
        Self {
            file: Some(file.into()),
            uid: Some(uid),
            itype: Some(kind.into()),
            updated: Some(updated),
            file_data: Some(body),
            ..Self::default()
        }
    }

    pub fn local(uid: String, source: &Self, option: PrfOption, updated: usize, body: String) -> Self {
        Self {
            name: Some(source.name.clone().unwrap_or_else(|| "Local File".into())),
            desc: Some(source.desc.clone().unwrap_or_default()),
            option: Some(option),
            ..Self::with_file(uid, "local", updated, body)
        }
    }

    pub fn remote(
        uid: String,
        url: String,
        metadata: RemoteProfileMetadata<'_>,
        suggested_name: Option<std::string::String>,
        refresh: RemoteProfileRefresh,
    ) -> Self {
        let name = metadata
            .name
            .cloned()
            .or_else(|| suggested_name.map(Into::into))
            .unwrap_or_else(|| "Remote File".into());
        Self {
            name: Some(name),
            desc: metadata.desc.cloned(),
            url: Some(url),
            extra: refresh.extra,
            option: Some(refresh.option),
            home: refresh.home,
            ..Self::with_file(uid, "remote", refresh.updated, refresh.body)
        }
    }

    pub fn companion(kind: CompanionKind, uid: String, updated: usize, template: String) -> Self {
        let kind = match kind {
            CompanionKind::Merge => "merge",
            CompanionKind::Script => "script",
            CompanionKind::Rules => "rules",
            CompanionKind::Proxies => "proxies",
            CompanionKind::Groups => "groups",
        };
        Self::with_file(uid, kind, updated, template)
    }
}

pub struct LoadChanges {
    pub invalid_home_removed: bool,
}

impl IProfiles {
    /// Filling defaults alone must not trigger a save.
    pub fn apply_load_defaults(
        &mut self,
        mut next_uid: impl FnMut() -> String,
        valid_home: impl Fn(&str) -> bool,
    ) -> LoadChanges {
        let mut changes = LoadChanges {
            invalid_home_removed: false,
        };
        for item in self.items.get_or_insert_with(Vec::new) {
            item.uid.get_or_insert_with(&mut next_uid);
            if item.itype.as_deref() == Some("remote") {
                item.option
                    .get_or_insert_default()
                    .allow_auto_update
                    .get_or_insert(true);
            }
            if item.home.as_deref().is_some_and(|home| !valid_home(home)) {
                item.home = None;
                changes.invalid_home_removed = true;
            }
        }
        changes
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_defaults_do_not_replace_explicit_empty_values() {
        let mut source = PrfItem::default();
        for (name, expected) in [(None, "Local File"), (Some("".into()), "")] {
            source.name = name;
            let option = PrfOption {
                merge: Some("m1".into()),
                ..Default::default()
            };
            let item = PrfItem::local("L1".into(), &source, option, 42, "".into());
            assert_eq!(item.uid.as_deref(), Some("L1"));
            assert_eq!(item.updated, Some(42));
            assert_eq!(item.current_merge().map(String::as_str), Some("m1"));
            assert_eq!(item.name.as_deref(), Some(expected));
            assert_eq!(item.desc.as_deref(), Some(""));
            assert_eq!(item.file.as_deref(), Some("L1.yaml"));
            assert_eq!(item.file_data.as_deref(), Some(""));
        }
    }

    #[test]
    fn remote_name_prefers_explicit_then_suggested_then_default() {
        for (name, suggested, desc, expected) in [
            (Some("".into()), Some("server".to_owned()), Some("custom".into()), ""),
            (None, Some("server".to_owned()), None, "server"),
            (None, None, None, "Remote File"),
        ] {
            let refresh = RemoteProfileRefresh {
                extra: Some(PrfExtra {
                    total: 123,
                    ..Default::default()
                }),
                home: Some("https://example.org/".into()),
                updated: 7,
                option: PrfOption::for_remote(None, Some(120)),
                body: "proxies: []".into(),
            };
            let item = PrfItem::remote(
                "R1".into(),
                "https://example.org/sub".into(),
                RemoteProfileMetadata {
                    name: name.as_ref(),
                    desc: desc.as_ref(),
                },
                suggested,
                refresh,
            );
            assert_eq!(item.name.as_deref(), Some(expected));
            assert_eq!(item.home.as_deref(), Some("https://example.org/"));
            assert_eq!(item.file_data.as_deref(), Some("proxies: []"));
            assert_eq!(item.desc, desc);
            assert_eq!(item.url.as_deref(), Some("https://example.org/sub"));
            assert_eq!(item.extra.map(|e| e.total), Some(123));
            assert_eq!(item.option.and_then(|o| o.update_interval), Some(120));
        }
    }

    #[test]
    fn only_script_companions_use_javascript_files() {
        for (kind, tag, file) in [
            (CompanionKind::Merge, "merge", "id.yaml"),
            (CompanionKind::Script, "script", "id.js"),
            (CompanionKind::Rules, "rules", "id.yaml"),
            (CompanionKind::Proxies, "proxies", "id.yaml"),
            (CompanionKind::Groups, "groups", "id.yaml"),
        ] {
            let item = PrfItem::companion(kind, "id".into(), 7, "template".into());
            assert_eq!(item.itype.as_deref(), Some(tag));
            assert_eq!(item.file.as_deref(), Some(file));
            assert_eq!(item.file_data.as_deref(), Some("template"));
        }
    }

    #[test]
    fn load_defaults_only_request_a_save_for_removed_homes() -> Result<(), Box<dyn std::error::Error>> {
        let mut profiles: IProfiles = serde_yaml_ng::from_str(
            r#"
items:
  - type: remote
    home: " keep "
  - type: remote
    uid: ""
    option: {allow_auto_update: false}
  - type: local
    uid: L
"#,
        )?;
        let mut generated = 0;
        let mut load = |profiles: &mut IProfiles| {
            profiles.apply_load_defaults(
                || {
                    generated += 1;
                    format!("d{generated}").into()
                },
                |home| home.trim() == "keep",
            )
        };
        assert!(!load(&mut profiles).invalid_home_removed);
        let remote = profiles.get_item("d1")?;
        let disabled = profiles.get_item("")?;
        assert_eq!(remote.option.as_ref().and_then(|o| o.allow_auto_update), Some(true));
        assert_eq!(disabled.option.as_ref().and_then(|o| o.allow_auto_update), Some(false));
        assert!(profiles.get_item("L")?.option.is_none());
        profiles.get_item_mut("L")?.home = Some("invalid".into());
        assert!(load(&mut profiles).invalid_home_removed);
        assert!(profiles.get_item("L")?.home.is_none());
        assert_eq!(profiles.get_item("d1")?.home.as_deref(), Some(" keep "));
        assert!(!load(&mut profiles).invalid_home_removed);
        assert_eq!(generated, 1);
        Ok(())
    }
}
