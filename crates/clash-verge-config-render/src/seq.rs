use serde::{Deserialize, Serialize};
use serde_yaml_ng::{Mapping, Sequence, Value};
use std::collections::HashSet;
use tristr::TriStr;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SeqMap {
    pub prepend: Sequence,
    pub append: Sequence,
    pub delete: Vec<String>,
}

/// Index just past the last surviving prepended rule, since scripts may move or remove them.
pub(super) fn prepend_end(config: &Mapping, prepend: &[Value]) -> usize {
    let Some(rules) = config.get("rules").and_then(Value::as_sequence) else {
        return 0;
    };
    prepend
        .iter()
        .filter_map(|rule| rules.iter().position(|item| item == rule))
        .max()
        .map_or(0, |index| index + 1)
}

fn proxy_name(proxy: &Value) -> Option<&str> {
    match proxy {
        Value::Mapping(proxy) => proxy.get("name").and_then(Value::as_str),
        Value::String(name) => Some(name),
        _ => None,
    }
}

fn is_selector_group(group_map: &Mapping) -> bool {
    group_map.get("type").and_then(Value::as_str).is_some_and(|value| {
        let value = value.to_ascii_lowercase();
        value == "select" || value == "selector"
    })
}

pub(crate) fn use_seq(seq: SeqMap, mut config: Mapping, field: &str) -> Mapping {
    let SeqMap {
        prepend,
        append,
        delete,
    } = seq;

    let added_proxy_names = if field == "proxies" {
        prepend
            .iter()
            .chain(&append)
            .filter_map(proxy_name)
            .map(TriStr::from)
            .collect::<Vec<_>>()
    } else {
        Vec::new()
    };

    const DELETE_INDEX_THRESHOLD: usize = 8;
    let delete_index = (delete.len() >= DELETE_INDEX_THRESHOLD).then(|| delete.iter().collect::<HashSet<_>>());
    let mut updated_items = match config.remove(field) {
        Some(Value::Sequence(items)) => items,
        _ => Sequence::new(),
    };
    if !delete.is_empty() {
        updated_items.retain(|item| {
            let name = match item {
                Value::String(name) => Some(name),
                Value::Mapping(mapping) => match mapping.get("name") {
                    Some(Value::String(name)) => Some(name),
                    _ => None,
                },
                _ => None,
            };
            name.is_none_or(|name| match &delete_index {
                Some(index) => !index.contains(name),
                None => !delete.contains(name),
            })
        });
    }
    updated_items.splice(..0, prepend);
    updated_items.extend(append);
    config.insert(Value::String(field.into()), Value::Sequence(updated_items));

    if field != "proxies" {
        return config;
    }

    let Some(proxy_groups_value) = config.remove("proxy-groups") else {
        return config;
    };

    let Value::Sequence(mut proxy_groups) = proxy_groups_value else {
        config.insert(Value::String("proxy-groups".into()), proxy_groups_value);
        return config;
    };

    let mut appended_to_selector = false;
    for group in &mut proxy_groups {
        let Value::Mapping(group_map) = group else {
            continue;
        };
        let mut group_proxies = match group_map.remove("proxies") {
            Some(Value::Sequence(mut proxies)) => {
                if let Some(index) = &delete_index {
                    proxies.retain(|member| !matches!(member, Value::String(name) if index.contains(name)));
                } else if !delete.is_empty() {
                    proxies.retain(|member| !matches!(member, Value::String(name) if delete.contains(name)));
                }
                Some(proxies)
            }
            Some(value) => {
                group_map.insert(Value::String("proxies".into()), value);
                None
            }
            None => None,
        };

        if !appended_to_selector && !added_proxy_names.is_empty() && is_selector_group(group_map) {
            let base_group_proxies = group_proxies.unwrap_or_else(Sequence::new);
            let mut merged_proxies = Sequence::new();
            let mut seen_proxy_names = HashSet::new();
            for name in &added_proxy_names {
                if seen_proxy_names.insert(name.clone()) {
                    merged_proxies.push(Value::String(name.as_str().to_owned()));
                }
            }
            for value in base_group_proxies {
                if let Value::String(name) = &value
                    && !seen_proxy_names.insert(TriStr::from(name.as_str()))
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
    }
    config.insert(Value::String("proxy-groups".into()), Value::Sequence(proxy_groups));

    config
}

#[cfg(test)]
mod tests {
    use super::*;
    #[allow(unused_imports)]
    use serde_yaml_ng::Value;

    #[test]
    fn prepend_end_follows_surviving_rules_past_script_insertions() {
        let deny = Value::from("IP-CIDR,100.90.8.20/32,REJECT,no-resolve");
        let removed = Value::from("DOMAIN,removed.example,REJECT");
        let script = Value::from("DOMAIN,example.org,DIRECT");
        let fallback = Value::from("MATCH,DIRECT");
        let mut config = Mapping::new();
        // The subscription repeats the prepended rule.
        config.insert(
            "rules".into(),
            vec![script, deny.clone(), deny.clone(), fallback].into(),
        );
        assert_eq!(prepend_end(&config, &[deny, removed.clone()]), 2);
        assert_eq!(prepend_end(&config, &[removed]), 0);
    }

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
        };

        config = use_seq(seq, config, "proxies");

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
        };

        config = use_seq(seq, config, "proxies");

        assert_eq!(config.get("proxy-groups").and_then(Value::as_str), Some("invalid"));
    }
}
