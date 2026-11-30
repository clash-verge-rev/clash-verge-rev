use serde::{Deserialize, Serialize};
use serde_yaml_ng::{Mapping, Sequence, Value};
use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SeqMap {
    pub prepend: Sequence,
    pub append: Sequence,
    pub delete: Vec<String>,
    #[serde(default, rename = "fallback-order", skip_serializing_if = "HashMap::is_empty")]
    pub fallback_order: HashMap<String, Vec<String>>,
}

fn collect_proxy_names(seq: &Sequence) -> Vec<String> {
    seq.iter()
        .filter_map(|item| match item {
            Value::Mapping(map) => map.get("name").and_then(Value::as_str).map(str::to_owned),
            Value::String(name) => Some(name.to_owned()),
            _ => None,
        })
        .collect()
}

fn is_selector_group(group_map: &Mapping) -> bool {
    group_map.get("type").and_then(Value::as_str).is_some_and(|value| {
        let value = value.to_ascii_lowercase();
        value == "select" || value == "selector"
    })
}

fn fallback_group_name(group: &Value) -> Option<&str> {
    if group.get("type").and_then(Value::as_str) == Some("fallback") {
        group.get("name").and_then(Value::as_str)
    } else {
        None
    }
}

fn sort_fallback_members(members: &mut [Value], order: &[String]) {
    let ranks = order
        .iter()
        .map(String::as_str)
        .enumerate()
        .map(|(index, name)| (name, index))
        .collect::<HashMap<_, _>>();
    // The stable sort keeps unranked members in subscription order.
    members.sort_by_key(|member| {
        member
            .as_str()
            .and_then(|name| ranks.get(name))
            .copied()
            .unwrap_or(usize::MAX)
    });
}

pub(crate) fn reconcile_groups_override(
    overrides: &str,
    subscription: &str,
) -> Result<Option<String>, serde_yaml_ng::Error> {
    // Existing overrides that the enhancement loader cannot read remain editable.
    let Ok(mut seq) = serde_yaml_ng::from_str::<SeqMap>(overrides) else {
        return Ok(None);
    };
    if seq.fallback_order.is_empty() {
        return Ok(None);
    }

    let mut config: Mapping = serde_yaml_ng::from_str(subscription)?;
    let Some(groups) = config.get_mut("proxy-groups").and_then(Value::as_sequence_mut) else {
        return Ok(None);
    };

    let mut changed = false;
    for group in groups {
        if let Some(order) = fallback_group_name(group).and_then(|name| seq.fallback_order.get_mut(name))
            && let Some(members) = group.get_mut("proxies").and_then(Value::as_sequence_mut)
        {
            sort_fallback_members(members, order);
            let reconciled = members
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect::<Vec<_>>();
            if *order != reconciled {
                *order = reconciled;
                changed = true;
            }
        }
    }
    if !changed {
        return Ok(None);
    }

    let mut mapping: Mapping = serde_yaml_ng::from_str(overrides)?;
    mapping.insert("fallback-order".into(), serde_yaml_ng::to_value(seq.fallback_order)?);
    serde_yaml_ng::to_string(&mapping).map(Some)
}

pub fn use_seq(seq: SeqMap, mut config: Mapping, field: &str) -> Mapping {
    let SeqMap {
        prepend,
        append,
        delete,
        fallback_order,
    } = seq;

    let added_proxy_names = if field == "proxies" {
        let mut names = collect_proxy_names(&prepend);
        names.extend(collect_proxy_names(&append));
        let mut seen = HashSet::new();
        names
            .into_iter()
            .filter(|name| seen.insert(name.clone()))
            .collect::<Vec<String>>()
    } else {
        Vec::new()
    };

    let mut updated_items = Sequence::new();
    updated_items.extend(prepend);

    if let Some(Value::Sequence(existing_items)) = config.remove(field) {
        // Filter out deleted items
        let mut kept_items: Sequence = existing_items
            .into_iter()
            .filter(|item| {
                if let Value::String(s) = item {
                    !delete.contains(s)
                } else if let Value::Mapping(m) = item {
                    if let Some(Value::String(name)) = m.get("name") {
                        !delete.contains(name)
                    } else {
                        true
                    }
                } else {
                    true
                }
            })
            .collect();
        if field == "proxy-groups" && !fallback_order.is_empty() {
            for group in &mut kept_items {
                if let Some(order) = fallback_group_name(group).and_then(|name| fallback_order.get(name))
                    && let Some(members) = group.get_mut("proxies").and_then(Value::as_sequence_mut)
                {
                    sort_fallback_members(members, order);
                }
            }
        }
        updated_items.extend(kept_items);
    }

    updated_items.extend(append);
    config.insert(Value::String(field.into()), Value::Sequence(updated_items));

    if field != "proxies" {
        return config;
    }

    let Some(proxy_groups_value) = config.remove("proxy-groups") else {
        return config;
    };

    let Value::Sequence(proxy_groups) = proxy_groups_value else {
        config.insert(Value::String("proxy-groups".into()), proxy_groups_value);
        return config;
    };

    let mut updated_groups = Sequence::new();
    let mut appended_to_selector = false;
    for group in proxy_groups {
        if let Value::Mapping(mut group_map) = group {
            let mut group_proxies = match group_map.remove("proxies") {
                Some(Value::Sequence(proxies)) => Some(
                    proxies
                        .into_iter()
                        .filter(|p| {
                            if let Value::String(name) = p {
                                !delete.contains(name)
                            } else {
                                true
                            }
                        })
                        .collect::<Sequence>(),
                ),
                Some(value) => {
                    group_map.insert(Value::String("proxies".into()), value);
                    None
                }
                None => None,
            };

            if !appended_to_selector && !added_proxy_names.is_empty() && is_selector_group(&group_map) {
                let base_group_proxies = group_proxies.unwrap_or_else(Sequence::new);
                let mut merged_proxies = Sequence::new();
                let mut seen_proxy_names = HashSet::new();
                for name in &added_proxy_names {
                    if seen_proxy_names.insert(name.clone()) {
                        merged_proxies.push(Value::String(name.clone()));
                    }
                }
                for value in base_group_proxies {
                    if let Value::String(name) = &value
                        && !seen_proxy_names.insert(name.to_owned())
                    {
                        continue;
                    }

                    merged_proxies.push(value);
                }
                group_proxies = Some(merged_proxies);
                appended_to_selector = true;
            }

            if let Some(group_proxies) = group_proxies {
                group_map.insert(Value::String("proxies".into()), Value::Sequence(group_proxies));
            }
            updated_groups.push(Value::Mapping(group_map));
        } else {
            updated_groups.push(group);
        }
    }
    config.insert(Value::String("proxy-groups".into()), Value::Sequence(updated_groups));

    config
}

#[cfg(test)]
mod tests {
    use super::*;
    #[allow(unused_imports)]
    use serde_yaml_ng::Value;

    #[test]
    #[allow(clippy::expect_used)]
    fn test_delete_proxy_and_references() {
        let config_str = r#"
proxies:
- name: "proxy1"
  type: "ss"
- name: "proxy2"
  type: "vmess"
proxy-groups:
- name: "group1"
  type: "select"
  proxies:
    - "proxy1"
    - "proxy2"
- name: "group2"
  type: "select"
  proxies:
    - "proxy1"
"#;
        let mut config: Mapping = serde_yaml_ng::from_str(config_str).expect("Failed to parse test config YAML");

        let seq = SeqMap {
            prepend: Sequence::new(),
            append: Sequence::new(),
            delete: vec!["proxy1".to_string()],
            ..SeqMap::default()
        };

        config = use_seq(seq, config, "proxies");

        // Check if proxy1 is removed from proxies
        let proxies = config
            .get("proxies")
            .expect("proxies field should exist")
            .as_sequence()
            .expect("proxies should be a sequence");
        assert_eq!(proxies.len(), 1);
        assert_eq!(
            proxies[0]
                .as_mapping()
                .expect("proxy should be a mapping")
                .get("name")
                .expect("proxy should have name")
                .as_str()
                .expect("name should be string"),
            "proxy2"
        );

        // Check if proxy1 is removed from all groups
        let groups = config
            .get("proxy-groups")
            .expect("proxy-groups field should exist")
            .as_sequence()
            .expect("proxy-groups should be a sequence");
        let group1_proxies = groups[0]
            .as_mapping()
            .expect("group should be a mapping")
            .get("proxies")
            .expect("group should have proxies")
            .as_sequence()
            .expect("group proxies should be a sequence");
        let group2_proxies = groups[1]
            .as_mapping()
            .expect("group should be a mapping")
            .get("proxies")
            .expect("group should have proxies")
            .as_sequence()
            .expect("group proxies should be a sequence");

        assert_eq!(group1_proxies.len(), 1);
        assert_eq!(
            group1_proxies[0].as_str().expect("proxy name should be string"),
            "proxy2"
        );
        assert_eq!(group2_proxies.len(), 0);
    }

    #[test]
    #[allow(clippy::expect_used)]
    fn test_add_new_proxies_to_first_selector_group() {
        let config_str = r#"
proxies:
- name: "proxy1"
  type: "ss"
proxy-groups:
- name: "group1"
  type: "select"
  proxies:
    - "proxy1"
- name: "group2"
  type: "select"
  proxies:
    - "proxy1"
"#;
        let mut config: Mapping = serde_yaml_ng::from_str(config_str).expect("Failed to parse test config YAML");

        let prepend: Sequence = serde_yaml_ng::from_str(
            r#"
- name: "proxy3"
  type: "ss"
"#,
        )
        .expect("Failed to parse prepend proxies");

        let append: Sequence = serde_yaml_ng::from_str(
            r#"
- name: "proxy4"
  type: "vmess"
"#,
        )
        .expect("Failed to parse append proxies");

        let seq = SeqMap {
            prepend,
            append,
            delete: vec![],
            ..SeqMap::default()
        };

        config = use_seq(seq, config, "proxies");

        let groups = config
            .get("proxy-groups")
            .expect("proxy-groups field should exist")
            .as_sequence()
            .expect("proxy-groups should be a sequence");
        let group1_proxies = groups[0]
            .as_mapping()
            .expect("group should be a mapping")
            .get("proxies")
            .expect("group should have proxies")
            .as_sequence()
            .expect("group proxies should be a sequence");
        let names: Vec<&str> = group1_proxies.iter().filter_map(Value::as_str).collect();
        assert_eq!(names, vec!["proxy3", "proxy4", "proxy1"]);

        let group2_proxies = groups[1]
            .as_mapping()
            .expect("group should be a mapping")
            .get("proxies")
            .expect("group should have proxies")
            .as_sequence()
            .expect("group proxies should be a sequence");
        let names: Vec<&str> = group2_proxies.iter().filter_map(Value::as_str).collect();
        assert_eq!(names, vec!["proxy1"]);
    }

    #[test]
    #[allow(clippy::expect_used)]
    fn test_preserve_non_sequence_proxy_groups() {
        let config_str = r#"
proxies:
- name: "proxy1"
  type: "ss"
proxy-groups: "invalid"
"#;
        let mut config: Mapping = serde_yaml_ng::from_str(config_str).expect("Failed to parse test config YAML");

        let seq = SeqMap {
            prepend: Sequence::new(),
            append: Sequence::new(),
            delete: vec!["proxy1".to_string()],
            ..SeqMap::default()
        };

        config = use_seq(seq, config, "proxies");

        assert_eq!(config.get("proxy-groups").and_then(Value::as_str), Some("invalid"));
    }

    #[test]
    #[allow(clippy::expect_used)]
    fn fallback_priority_tracks_refreshed_subscription_members() {
        let mut overrides = r"
prepend: [{name: Local, type: fallback, proxies: [A, C]}]
append: [{name: Backup, type: select, proxies: [A]}]
delete: [Removed]
fallback-order:
  Subscription: [C, A, B]
  Local: [C, A]
  Selector: [C, A]
"
        .to_owned();

        for (members, expected, changed) in [
            ("[A, B, C]", vec!["C", "A", "B"], false),
            ("[D, A, E, C]", vec!["C", "A", "D", "E"], true),
            ("[F, E, A, C, D]", vec!["C", "A", "D", "E", "F"], true),
            ("[D, C, B, A, F]", vec!["C", "A", "D", "F", "B"], true),
        ] {
            let subscription = format!(
                "proxy-groups:\n  - {{name: Subscription, type: fallback, proxies: {members}, use: [provider]}}\n  - {{name: Selector, type: select, proxies: [A, C]}}\n  - {{name: Removed, type: select, proxies: [A]}}"
            );
            let updated = reconcile_groups_override(&overrides, &subscription).expect("failed to reconcile overrides");
            assert_eq!(updated.is_some(), changed);
            if let Some(updated) = updated {
                overrides = updated;
            }
            let seq: SeqMap = serde_yaml_ng::from_str(&overrides).expect("failed to reload group overrides");
            assert_eq!(seq.fallback_order["Subscription"], expected);
            assert_eq!(seq.fallback_order["Local"], ["C", "A"]);
            assert_eq!(seq.fallback_order["Selector"], ["C", "A"]);

            let config = serde_yaml_ng::from_str(&subscription).expect("failed to parse subscription");
            let config = use_seq(seq, config, "proxy-groups");
            let groups = config["proxy-groups"].as_sequence().expect("expected proxy groups");
            let names = |group: &Value| {
                group["proxies"]
                    .as_sequence()
                    .expect("expected proxy members")
                    .iter()
                    .filter_map(Value::as_str)
                    .map(str::to_owned)
                    .collect::<Vec<_>>()
            };

            assert_eq!(names(&groups[0]), ["A", "C"]);
            assert_eq!(names(&groups[1]), expected);
            assert_eq!(groups[1]["use"][0].as_str(), Some("provider"));
            assert_eq!(names(&groups[2]), ["A", "C"]);
            assert_eq!(groups[3]["name"].as_str(), Some("Backup"));
            assert_eq!(groups.len(), 4);
        }
    }

    #[test]
    fn groups_override_requires_a_fallback_order_mapping() {
        let legacy = "prepend: []\nappend: []\ndelete: []\n";
        assert!(serde_yaml_ng::from_str::<SeqMap>(legacy).is_ok());
        assert!(serde_yaml_ng::from_str::<SeqMap>(&format!("{legacy}fallback-order: []")).is_err());
        assert!(serde_yaml_ng::from_str::<SeqMap>(&format!("{legacy}fallback-order: {{Failover: A}}")).is_err());
    }
}
