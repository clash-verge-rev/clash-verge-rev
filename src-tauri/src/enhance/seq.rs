use serde::{Deserialize, Deserializer, Serialize, de};
use serde_yaml_ng::{Mapping, Sequence, Value};
use std::borrow::Cow;
use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SeqMap {
    pub prepend: Sequence,
    pub append: Sequence,
    pub delete: Vec<String>,
    #[serde(
        default,
        rename = "fallback-order",
        deserialize_with = "deserialize_fallback_order",
        skip_serializing_if = "HashMap::is_empty"
    )]
    pub fallback_order: HashMap<String, Vec<String>>,
}

fn member_name(value: &Value) -> Option<Cow<'_, str>> {
    match value {
        Value::String(name) => Some(Cow::Borrowed(name)),
        Value::Number(number) => Some(Cow::Owned(number.to_string())),
        _ => None,
    }
}

fn deserialize_fallback_order<'de, D>(deserializer: D) -> Result<HashMap<String, Vec<String>>, D::Error>
where
    D: Deserializer<'de>,
{
    HashMap::<String, Sequence>::deserialize(deserializer)?
        .into_iter()
        .map(|(group, members)| {
            let members = members
                .iter()
                .map(|member| {
                    member_name(member)
                        .map(Cow::into_owned)
                        .ok_or_else(|| de::Error::custom("fallback priority members must be strings or numbers"))
                })
                .collect::<Result<_, _>>()?;
            Ok((group, members))
        })
        .collect()
}

fn parse_merged_yaml(yaml: &str) -> serde_yaml_ng::Result<Value> {
    let mut value = Value::Mapping(serde_yaml_ng::from_str(yaml)?);
    value.apply_merge()?;
    Ok(value)
}

pub(crate) fn parse_groups_override(yaml: &str) -> serde_yaml_ng::Result<SeqMap> {
    let mut seq: SeqMap = serde_yaml_ng::from_str(yaml)?;
    for group in seq.prepend.iter_mut().chain(&mut seq.append) {
        group.apply_merge()?;
    }
    Ok(seq)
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

fn normalize_group_members(groups: &mut Sequence) {
    for group in groups {
        if fallback_group_name(group).is_some()
            && let Some(members) = group.get_mut("proxies").and_then(Value::as_sequence_mut)
        {
            for member in members {
                if let Some(Cow::Owned(name)) = member_name(member) {
                    *member = Value::String(name);
                }
            }
        }
    }
}

pub(crate) fn groups_editor_subscription(yaml: &str) -> serde_yaml_ng::Result<Mapping> {
    let mut config = parse_merged_yaml(yaml)?;
    let mut editor = Mapping::new();
    if let Some(config) = config.as_mapping_mut() {
        if let Some(Value::Sequence(mut groups)) = config.remove("proxy-groups") {
            normalize_group_members(&mut groups);
            editor.insert("proxy-groups".into(), Value::Sequence(groups));
        }
        if let Some(Value::Sequence(proxies)) = config.remove("proxies") {
            let names = proxies.iter().filter_map(|proxy| {
                member_name(proxy.get("name").unwrap_or(proxy)).map(|name| Value::String(name.into_owned()))
            });
            editor.insert("proxies".into(), Value::Sequence(names.collect()));
        }
        if let Some(Value::Mapping(providers)) = config.remove("proxy-providers") {
            let names = providers
                .keys()
                .filter_map(member_name)
                .map(|name| Value::String(name.into_owned()));
            editor.insert("proxy-providers".into(), Value::Sequence(names.collect()));
        }
    }
    Ok(editor)
}

pub(crate) fn groups_editor_override(yaml: &str) -> serde_yaml_ng::Result<SeqMap> {
    let mut seq = if yaml.trim().is_empty() {
        SeqMap::default()
    } else {
        parse_groups_override(yaml)?
    };
    normalize_group_members(&mut seq.prepend);
    normalize_group_members(&mut seq.append);
    Ok(seq)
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
        member_name(member)
            .and_then(|name| ranks.get(name.as_ref()).copied())
            .unwrap_or(usize::MAX)
    });
}

pub(crate) fn reconcile_groups_override(
    overrides: &str,
    subscription: &str,
) -> Result<Option<String>, serde_yaml_ng::Error> {
    // Existing overrides that the enhancement loader cannot read remain editable.
    let Ok(mut seq) = parse_groups_override(overrides) else {
        return Ok(None);
    };
    if seq.fallback_order.is_empty() {
        return Ok(None);
    }

    let mut config = parse_merged_yaml(subscription)?;
    let Some(groups) = config.get_mut("proxy-groups").and_then(Value::as_sequence_mut) else {
        return Ok(None);
    };

    let mut changed = false;
    for group in groups {
        let Some(order) = fallback_group_name(group).and_then(|name| seq.fallback_order.get_mut(name)) else {
            continue;
        };
        let reconciled = match group.get_mut("proxies") {
            Some(Value::Sequence(members)) => {
                sort_fallback_members(members, order);
                members.iter().filter_map(member_name).map(Cow::into_owned).collect()
            }
            Some(_) => continue,
            None => Vec::new(),
        };
        if *order != reconciled {
            *order = reconciled;
            changed = true;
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
        assert!(parse_groups_override(legacy).is_ok());
        assert!(parse_groups_override(&format!("{legacy}fallback-order: []")).is_err());
        assert!(parse_groups_override(&format!("{legacy}fallback-order: {{Failover: A}}")).is_err());
    }

    #[test]
    #[allow(clippy::expect_used)]
    fn fallback_priority_ranks_numeric_members_in_merged_groups() {
        let overrides =
            "prepend: []\nappend: []\ndelete: []\nfallback-order: {Failover: [222, 111, 1.0, '001', 9007199254740993]}";
        let subscription = r"
strategy: &strategy {type: fallback}
members: &members {proxies: [111, 222, 9007199254740993, 001, 1.0]}
proxy-groups:
  - name: Failover
    <<: [*strategy, *members]
";
        let expected = ["222", "111", "1.0", "001", "9007199254740993"];
        let seq = groups_editor_override(overrides).expect("expected a numeric fallback order");
        assert_eq!(seq.fallback_order["Failover"], expected);
        let editor = groups_editor_subscription(subscription).expect("expected merged subscription for the editor");
        let editor_members = editor["proxy-groups"][0]["proxies"]
            .as_sequence()
            .expect("expected proxies in editor");
        assert_eq!(
            editor_members.iter().filter_map(Value::as_str).collect::<Vec<_>>(),
            ["111", "222", "9007199254740993", "001", "1.0"]
        );
        let config = parse_merged_yaml(subscription)
            .expect("expected merged subscription")
            .as_mapping()
            .cloned()
            .expect("expected a mapping");
        let runtime = use_seq(seq, config, "proxy-groups");
        let members = runtime["proxy-groups"][0]["proxies"]
            .as_sequence()
            .expect("expected proxies");
        assert_eq!(members.iter().filter_map(member_name).collect::<Vec<_>>(), expected);

        let refreshed = subscription.replace("[111, 222,", "[333, 111, 222,");
        let updated = reconcile_groups_override(overrides, &refreshed)
            .expect("expected reconciliation to succeed")
            .expect("expected a new order");
        assert_eq!(
            parse_groups_override(&updated)
                .expect("expected saved priorities")
                .fallback_order["Failover"],
            ["222", "111", "1.0", "001", "9007199254740993", "333"]
        );
    }

    #[test]
    #[allow(clippy::expect_used)]
    fn fallback_priority_drops_explicit_members_when_switching_to_providers() {
        let overrides = "prepend: []\nappend: []\ndelete: []\nfallback-order: {Failover: [C, A, B]}";
        let providers_only = "proxy-groups: [{name: Failover, type: fallback, use: [provider]}]";
        let updated = reconcile_groups_override(overrides, providers_only)
            .expect("expected reconciliation to succeed")
            .expect("expected the explicit order to be cleared");
        assert!(
            parse_groups_override(&updated)
                .expect("expected saved priorities")
                .fallback_order["Failover"]
                .is_empty()
        );

        let explicit_members_return = "proxy-groups: [{name: Failover, type: fallback, proxies: [B, A, C]}]";
        let updated = reconcile_groups_override(&updated, explicit_members_return)
            .expect("expected reconciliation to succeed")
            .expect("expected explicit members to be recorded again");
        assert_eq!(
            parse_groups_override(&updated)
                .expect("expected saved priorities")
                .fallback_order["Failover"],
            ["B", "A", "C"]
        );
    }
}
