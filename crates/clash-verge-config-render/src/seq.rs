use serde::{Deserialize, Serialize};
use serde_yaml_ng::{Mapping, Sequence, Value};
use std::collections::{HashMap, HashSet};
use tristr::TriStr;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SeqMap {
    pub prepend: Sequence,
    pub append: Sequence,
    pub delete: Vec<String>,
}

#[derive(Default)]
struct Occurrences {
    prepended: usize,
    ordinary: usize,
    surviving: usize,
}

#[derive(Default)]
pub(super) struct PrependedRules(HashMap<Value, Occurrences>);

impl PrependedRules {
    pub(super) fn capture(config: &Mapping, prepend: &[Value]) -> Self {
        let mut counts = Self::default();
        if let Some(rules) = config.get("rules").and_then(Value::as_sequence)
            && !prepend.is_empty()
        {
            for rule in prepend {
                counts.0.entry(rule.clone()).or_default().prepended += 1;
            }
            for rule in &rules[prepend.len()..] {
                if let Some(count) = counts.0.get_mut(rule) {
                    count.ordinary += 1;
                }
            }
        }
        counts
    }

    pub(super) fn prioritize(mut self, config: &mut Mapping) -> usize {
        let Some(rules) = config.get_mut("rules").and_then(Value::as_sequence_mut) else {
            return 0;
        };
        if self.0.is_empty() {
            return 0;
        }
        // Scripts return plain strings. Reserve ordinary copies first so deleting
        // a prepend never promotes an identical subscription rule (including MATCH).
        for rule in rules.iter() {
            if let Some(count) = self.0.get_mut(rule) {
                count.surviving += 1;
            }
        }
        let priority: Sequence = rules
            .extract_if(.., |rule| {
                let Some(count) = self.0.get_mut(&*rule) else {
                    return false;
                };
                if count.prepended == 0 || count.surviving <= count.ordinary {
                    return false;
                }
                count.prepended -= 1;
                count.surviving -= 1;
                true
            })
            .collect();
        let len = priority.len();
        rules.splice(..0, priority);
        len
    }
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
            name.is_none_or(|name| !delete.contains(name))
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
                if !delete.is_empty() {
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
    fn script_edits_preserve_surviving_prepend_without_recreating_deleted_rules() {
        let deny = Value::from("IP-CIDR,100.90.8.20/32,REJECT,no-resolve");
        let allow = Value::from("DOMAIN,private.example,DIRECT");
        let script = Value::from("DOMAIN,example.org,DIRECT");
        let prepend = [
            deny.clone(),
            Value::from("DOMAIN,removed.example,REJECT"),
            allow.clone(),
        ];
        let mut config = Mapping::new();
        config.insert("rules".into(), prepend.to_vec().into());
        let priority = PrependedRules::capture(&config, &prepend);
        config.insert(
            "rules".into(),
            vec![script.clone(), allow.clone(), deny.clone(), deny.clone()].into(),
        );
        assert_eq!(priority.prioritize(&mut config), 2);
        assert_eq!(config["rules"], Value::from(vec![allow, deny.clone(), script, deny]));
    }

    #[test]
    fn deleting_a_prepend_does_not_promote_the_subscription_catchall() {
        let fallback = Value::from("MATCH,DIRECT");
        let deny = Value::from("DOMAIN,blocked.example,REJECT");
        let mut config = Mapping::new();
        config.insert(
            "rules".into(),
            vec![fallback.clone(), deny.clone(), fallback.clone()].into(),
        );
        let priority = PrependedRules::capture(&config, std::slice::from_ref(&fallback));
        let after = Value::from(vec![deny, fallback]);
        config.insert("rules".into(), after.clone());
        assert_eq!(priority.prioritize(&mut config), 0);
        assert_eq!(config["rules"], after);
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
