mod construction;
mod error;
pub mod selected_nodes;
mod subscription_schedule;

pub use construction::{CompanionKind, LoadChanges, RemoteProfileMetadata, RemoteProfileRefresh};
pub use error::{MissingProfileUrl, ProfileNotFound, ProfilePatchError, ProfileSourceChanged};
pub use policy::{CompanionRefs, ProxyPreference, RemoteUpdate, UpdateTrigger};
pub use subscription_schedule::{ScheduleOrigin, SubscriptionSchedule};

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use tristr::alias::String;

macro_rules! patch_opt_field {
    ($lv:expr, $rv:expr, $key:tt) => {
        if ($rv.$key).is_some() {
            $lv.$key = $rv.$key.clone();
        }
    };
}

mod policy;

#[derive(Debug, Clone, Deserialize, Serialize, Default, specta::Type)]
#[serde(default)]
pub struct PrfItem {
    pub uid: Option<String>,
    /// enum value: remote | local | script | merge
    #[serde(rename = "type")]
    pub itype: Option<String>,
    pub name: Option<String>,
    pub file: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub desc: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub selected: Option<Vec<PrfSelected>>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub proxy_chains: BTreeMap<String, ProxyChain>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub extra: Option<PrfExtra>,
    pub updated: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub option: Option<PrfOption>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub home: Option<String>,
    #[serde(skip)]
    pub file_data: Option<String>,
}

#[derive(Debug, Clone, Deserialize, Serialize, specta::Type)]
pub struct ProxyChain {
    pub name: String,
    pub nodes: Vec<String>,
    pub previous: Option<String>,
}

#[derive(Default, Debug, Clone, Deserialize, Serialize, PartialEq, Eq, specta::Type)]
#[serde(default)]
pub struct PrfSelected {
    pub name: Option<String>,
    pub now: Option<String>,
}

#[derive(Default, Debug, Clone, Copy, Deserialize, Serialize, specta::Type)]
pub struct PrfExtra {
    pub upload: u64,
    pub download: u64,
    pub total: u64,
    pub expire: u64,
}

#[derive(Default, Debug, Clone, Deserialize, Serialize, PartialEq, Eq, specta::Type)]
#[serde(default)]
pub struct PrfOption {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub user_agent: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub with_proxy: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub self_proxy: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub update_interval: Option<u64>,
    /// HTTP request timeout in seconds
    /// default is 60 seconds
    #[serde(skip_serializing_if = "Option::is_none")]
    pub timeout_seconds: Option<u64>,
    /// default is `false`
    #[serde(skip_serializing_if = "Option::is_none")]
    pub danger_accept_invalid_certs: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub allow_auto_update: Option<bool>,
    pub merge: Option<String>,
    pub script: Option<String>,
    pub rules: Option<String>,
    pub proxies: Option<String>,
    pub groups: Option<String>,
}

impl PrfOption {
    pub fn merge(base: Option<&Self>, overrides: Option<&Self>) -> Option<Self> {
        match (base, overrides) {
            (Some(base), Some(overrides)) => {
                let mut result = base.clone();
                patch_opt_field!(result, overrides, user_agent);
                patch_opt_field!(result, overrides, with_proxy);
                patch_opt_field!(result, overrides, self_proxy);
                patch_opt_field!(result, overrides, danger_accept_invalid_certs);
                patch_opt_field!(result, overrides, allow_auto_update);
                patch_opt_field!(result, overrides, update_interval);
                patch_opt_field!(result, overrides, merge);
                patch_opt_field!(result, overrides, script);
                patch_opt_field!(result, overrides, rules);
                patch_opt_field!(result, overrides, proxies);
                patch_opt_field!(result, overrides, groups);
                patch_opt_field!(result, overrides, timeout_seconds);
                Some(result)
            }
            (Some(base), None) => Some(base.clone()),
            (None, Some(overrides)) => Some(overrides.clone()),
            (None, None) => None,
        }
    }
}

macro_rules! current_field {
    ($name:ident, $field:ident) => {
        pub fn $name(&self) -> Option<&String> {
            self.option.as_ref().and_then(|o| o.$field.as_ref())
        }
    };
}

impl PrfItem {
    current_field!(current_merge, merge);
    current_field!(current_script, script);
    current_field!(current_rules, rules);
    current_field!(current_proxies, proxies);
    current_field!(current_groups, groups);

    pub fn selected_chains(&self) -> impl Iterator<Item = (&str, &ProxyChain)> {
        self.selected.iter().flatten().filter_map(|pick| {
            let group = pick.name.as_deref()?;
            let chain = self.proxy_chains.get(group)?;
            (pick.now.as_ref() == Some(&chain.name)).then_some((group, chain))
        })
    }
}

/// Define the `profiles.yaml` schema
#[derive(Default, Debug, Clone, Deserialize, Serialize, specta::Type)]
#[serde(default)]
pub struct IProfiles {
    pub current: Option<String>,
    pub items: Option<Vec<PrfItem>>,
}

pub struct IProfilePreview<'a> {
    pub uid: &'a String,
    pub name: &'a String,
    pub is_current: bool,
}

pub struct ProfilePatchChanges {
    pub timer_changed: bool,
}

pub struct ProfileDeletePlan {
    pub requires_runtime_update: bool,
    pub files: Vec<String>,
}

impl IProfiles {
    pub fn select_if_present(&mut self, current: Option<&String>) {
        let items = self.items.get_or_insert_with(Vec::new);
        if let Some(current) = current
            && items.iter().any(|item| item.uid.as_ref() == Some(current))
        {
            self.current = Some(current.clone());
        }
    }

    pub fn get_item(&self, uid: impl AsRef<str>) -> Result<&PrfItem, ProfileNotFound> {
        let uid = uid.as_ref();
        self.items
            .iter()
            .flatten()
            .find(|item| item.uid.as_deref() == Some(uid))
            .ok_or_else(|| ProfileNotFound { uid: uid.to_owned() })
    }

    pub fn get_item_mut(&mut self, uid: &str) -> Result<&mut PrfItem, ProfileNotFound> {
        self.items
            .iter_mut()
            .flatten()
            .find(|item| item.uid.as_deref() == Some(uid))
            .ok_or_else(|| ProfileNotFound { uid: uid.to_owned() })
    }

    /// Inserts a prepared entry after any required body write.
    pub fn append_item(&mut self, item: &PrfItem) {
        if self.current.is_none() && matches!(item.itype.as_deref(), Some("remote" | "local")) {
            self.current = item.uid.clone();
        }

        self.items.get_or_insert_with(Vec::new).push(item.clone());
    }

    /// Returns true if both IDs were found, including when the item stayed at its old position.
    pub fn try_reorder(&mut self, active_id: &str, over_id: &str) -> bool {
        let Some(items) = self.items.as_mut() else {
            return false;
        };
        let old_index = items.iter().rposition(|item| item.uid.as_deref() == Some(active_id));
        let new_index = items.iter().rposition(|item| item.uid.as_deref() == Some(over_id));
        let (Some(old_idx), Some(new_idx)) = (old_index, new_index) else {
            return false;
        };
        let item = items.remove(old_idx);
        items.insert(new_idx, item);
        true
    }

    pub fn remove_item_and_plan_cleanup(&mut self, uid: &str) -> Result<ProfileDeletePlan, ProfileNotFound> {
        let requires_runtime_update = self.current.as_deref().is_none_or(|current| current == uid);
        let missing_profile = || ProfileNotFound { uid: uid.to_owned() };
        let items = self.items.as_mut().ok_or_else(missing_profile)?;
        let profile = remove_item(items, Some(uid)).ok_or_else(missing_profile)?;
        let mut files = Vec::from_iter(profile.file);
        if let Some(options) = profile.option {
            for companion_uid in [
                options.merge,
                options.script,
                options.rules,
                options.proxies,
                options.groups,
            ] {
                if let Some(uid) = companion_uid.as_deref()
                    && (matches!(uid, "Merge" | "Script")
                        || items.iter().any(|item| {
                            matches!(item.itype.as_deref(), Some("local" | "remote"))
                                && item.companion_refs().uids().contains(&uid)
                        }))
                {
                    continue;
                }
                if let Some(file) = remove_item(items, companion_uid.as_deref()).and_then(|item| item.file) {
                    files.push(file);
                }
            }
        }

        if requires_runtime_update {
            self.current = items
                .iter()
                .find(|item| matches!(item.itype.as_deref(), Some("remote" | "local")))
                .and_then(|item| item.uid.clone());
        }
        files.retain(|file| !items.iter().any(|item| item.file.as_ref() == Some(file)));
        Ok(ProfileDeletePlan {
            requires_runtime_update,
            files,
        })
    }

    pub fn profiles_preview(&self) -> Option<Vec<IProfilePreview<'_>>> {
        self.items.as_ref().map(|items| {
            items
                .iter()
                .filter_map(|e| {
                    if let (Some(uid), Some(name)) = (e.uid.as_ref(), e.name.as_ref()) {
                        let is_current = self.current.as_ref() == Some(uid);
                        let preview = IProfilePreview { uid, name, is_current };
                        Some(preview)
                    } else {
                        None
                    }
                })
                .collect()
        })
    }
}

fn remove_item(items: &mut Vec<PrfItem>, target_uid: Option<&str>) -> Option<PrfItem> {
    let index = items.iter().position(|item| item.uid.as_deref() == target_uid)?;
    Some(items.remove(index))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn old_index_preserves_missing_and_explicit_values() -> Result<(), Box<dyn std::error::Error>> {
        let mut profiles: IProfiles = serde_yaml_ng::from_str(
            r#"
current: first
items:
  - uid: first
    type: remote
    option: {allow_auto_update: false, update_interval: 0, merge: ""}
    file_data: ignored
  - uid: second
    name: ""
"#,
        )?;
        let first = profiles.get_item("first")?;
        assert!(first.file_data.is_none());
        assert_eq!(first.current_merge().map(String::as_str), Some(""));
        assert!(first.current_script().is_none());
        if let Some(items) = profiles.items.as_mut() {
            items[0].file_data = Some("in memory".into());
        }
        assert_eq!(
            serde_json::to_value(&profiles)?,
            serde_json::json!({
                "current": "first",
                "items": [
                    {"uid": "first", "type": "remote", "name": null, "file": null, "updated": null,
                        "option": {"allow_auto_update": false, "update_interval": 0, "merge": "",
                            "script": null, "rules": null, "proxies": null, "groups": null}},
                    {"uid": "second", "type": null, "name": "", "file": null, "updated": null}
                ]
            })
        );
        assert_eq!(
            serde_json::to_value(serde_yaml_ng::from_str::<IProfiles>("{}")?)?,
            serde_json::json!({"current": null, "items": null})
        );
        Ok(())
    }

    #[test]
    fn merge_overrides_only_explicit_values() {
        let base = PrfOption {
            user_agent: Some("original".into()),
            allow_auto_update: Some(true),
            update_interval: Some(60),
            merge: Some("original-merge".into()),
            ..Default::default()
        };
        let overrides = PrfOption {
            user_agent: Some("".into()),
            allow_auto_update: Some(false),
            update_interval: Some(0),
            ..Default::default()
        };
        let expected = PrfOption {
            merge: base.merge.clone(),
            ..overrides.clone()
        };
        assert_eq!(PrfOption::merge(Some(&base), Some(&overrides)), Some(expected));
        assert_eq!(PrfOption::merge(None, None), None);
        assert_eq!(
            PrfOption::merge(None, Some(&PrfOption::default())),
            Some(PrfOption::default())
        );
    }

    #[test]
    fn lookup_preview_and_reorder_preserve_duplicate_uid_rules() -> Result<(), Box<dyn std::error::Error>> {
        let mut profiles: IProfiles = serde_yaml_ng::from_str(
            r#"
current: duplicate
items:
  - {uid: duplicate, name: first}
  - {uid: duplicate, name: last}
  - {uid: target, name: ""}
  - {name: no UID}
"#,
        )?;
        assert_eq!(profiles.get_item("duplicate")?.name.as_deref(), Some("first"));
        assert!(!profiles.try_reorder("missing", "target"));
        assert!(!profiles.try_reorder("duplicate", "missing"));
        assert!(profiles.try_reorder("duplicate", "duplicate"));
        assert!(profiles.try_reorder("duplicate", "target"));
        let preview = profiles.profiles_preview().unwrap_or_default();
        let names: Vec<_> = preview
            .iter()
            .map(|item| (item.name.as_str(), item.is_current))
            .collect();
        assert_eq!(names, [("first", true), ("", false), ("last", true)]);
        Ok(())
    }

    #[test]
    fn current_patch_initializes_missing_items_and_only_selects_an_existing_uid() {
        let mut profiles = IProfiles::default();
        profiles.select_if_present(None);
        assert!(matches!(&profiles.items, Some(items) if items.is_empty()));
        assert!(profiles.current.is_none());
        profiles.append_item(&PrfItem {
            uid: Some("script".into()),
            itype: Some("script".into()),
            ..Default::default()
        });
        assert!(profiles.current.is_none());
        profiles.append_item(&PrfItem {
            uid: Some("local".into()),
            itype: Some("local".into()),
            ..Default::default()
        });
        assert_eq!(profiles.current.as_deref(), Some("local"));
        profiles.select_if_present(None);
        profiles.select_if_present(Some(&String::from("missing")));
        assert_eq!(profiles.current.as_deref(), Some("local"));
        profiles.select_if_present(Some(&String::from("script")));
        assert_eq!(profiles.current.as_deref(), Some("script"));
    }

    #[test]
    fn deleting_a_profile_keeps_global_companions() -> Result<(), Box<dyn std::error::Error>> {
        let mut profiles: IProfiles = serde_yaml_ng::from_str(
            r"
items:
  - {uid: a, type: remote, option: {merge: Merge, script: Script}}
  - {uid: b, type: local, option: {merge: m, script: s}}
  - {uid: Merge, type: merge, file: Merge.yaml}
  - {uid: Script, type: script, file: Script.js}
",
        )?;
        assert!(profiles.remove_item_and_plan_cleanup("a")?.files.is_empty());
        profiles.get_item("Merge")?;
        profiles.get_item("Script")?;
        Ok(())
    }

    #[test]
    fn only_the_last_reference_releases_a_companion() -> Result<(), Box<dyn std::error::Error>> {
        let mut profiles: IProfiles = serde_yaml_ng::from_str(
            r"
items:
  - {uid: a, type: local, option: {script: shared}}
  - {uid: b, type: remote, option: {script: shared}}
  - {uid: shared, type: script, file: shared.js}
",
        )?;
        assert!(profiles.remove_item_and_plan_cleanup("a")?.files.is_empty());
        assert!(profiles.get_item("shared").is_ok());
        assert_eq!(profiles.remove_item_and_plan_cleanup("b")?.files, ["shared.js"]);
        Ok(())
    }

    #[test]
    fn delete_plan_preserves_file_order_and_legacy_missing_uid_matching() -> Result<(), Box<dyn std::error::Error>> {
        let mut profiles: IProfiles = serde_yaml_ng::from_str(
            r"
items:
  - {uid: active, type: remote, file: first.yaml, option: {merge: owned}}
  - {uid: owned, type: merge, file: owned.yaml}
  - {type: script, file: missing-uid.js}
  - {uid: next, type: local, file: next.yaml}
",
        )?;
        let plan = profiles.remove_item_and_plan_cleanup("active")?;
        assert!(plan.requires_runtime_update);
        assert_eq!(
            plan.files,
            ["first.yaml", "owned.yaml", "missing-uid.js"].map(String::from)
        );
        assert_eq!(profiles.current.as_deref(), Some("next"));
        assert!(profiles.get_item("owned").is_err());
        Ok(())
    }
}
