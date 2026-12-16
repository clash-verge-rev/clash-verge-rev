use std::collections::{BTreeMap, HashMap};

use serde_yaml_ng::{Mapping, Value};
use tristr::alias::String;

use crate::GroupScope;

fn group_entries(config: &Mapping) -> &[Value] {
    config
        .get("proxy-groups")
        .and_then(Value::as_sequence)
        .map_or(&[], Vec::as_slice)
}

fn named_groups(groups: &[Value]) -> impl Iterator<Item = (&str, &Mapping)> {
    groups.iter().filter_map(|group| {
        let group = group.as_mapping()?;
        Some((group.get("name")?.as_str()?, group))
    })
}

/// The first occurrence sets display order, but the last supplies the provider scope.
pub fn runtime_groups(config: Option<&Mapping>) -> (Vec<String>, BTreeMap<String, GroupScope>) {
    let Some(config) = config else {
        return Default::default();
    };
    let groups = group_entries(config);
    let mut order = Vec::with_capacity(groups.len());
    let mut scopes = BTreeMap::new();
    let mut all_providers = None;
    let flag = |group: &Mapping, key: &str| group.get(key).and_then(Value::as_bool) == Some(true);

    for (name, group) in named_groups(groups) {
        let name = String::from(name);
        // Mihomo sorts all providers when either flag replaces the explicit use list.
        let providers = if flag(group, "include-all") || flag(group, "include-all-providers") {
            all_providers
                .get_or_insert_with(|| {
                    let mut names = config
                        .get("proxy-providers")
                        .and_then(Value::as_mapping)
                        .into_iter()
                        .flat_map(Mapping::keys)
                        .filter_map(Value::as_str)
                        .map(String::from)
                        .collect::<Vec<_>>();
                    names.sort();
                    names
                })
                .clone()
        } else {
            group
                .get("use")
                .and_then(Value::as_sequence)
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .map(String::from)
                .collect()
        };
        let exclude_types = group
            .get("exclude-type")
            .and_then(Value::as_str)
            .filter(|types| !types.is_empty())
            .map_or_default(|types| types.split('|').map(String::from).collect());
        let scope = GroupScope {
            providers,
            exclude_types,
        };
        if scopes.insert(name.clone(), scope).is_none() && !name.is_empty() && name != "GLOBAL" {
            order.push(name);
        }
    }
    (order, scopes)
}

/// Tray positions count every named group, including duplicates, empty names and GLOBAL.
pub fn tray_group_order(config: &Mapping) -> HashMap<String, usize> {
    let groups = group_entries(config);
    let mut order = HashMap::with_capacity(groups.len());
    for (index, (name, _)) in named_groups(groups).enumerate() {
        order.insert(name.into(), index);
    }
    order
}

/// First non-GLOBAL `select` group in config order that lists `group_name`.
pub fn parent_selector<'a>(config: &'a Mapping, group_name: &str) -> Option<&'a str> {
    group_entries(config)
        .iter()
        .filter(|group| group.get("type").and_then(Value::as_str) == Some("select"))
        .filter(|group| {
            group
                .get("proxies")
                .and_then(Value::as_sequence)
                .is_some_and(|members| members.iter().any(|member| member.as_str() == Some(group_name)))
        })
        .filter_map(|group| group.get("name")?.as_str())
        .find(|name| *name != "GLOBAL")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn view_keeps_first_position_and_last_scope_but_tray_uses_last_position() -> Result<(), serde_yaml_ng::Error> {
        let config = serde_yaml_ng::from_str(
            "
proxy-providers: {z: {}, a: {}}
proxy-groups:
- {name: B, use: [old]}
- {name: 42}
- {name: GLOBAL, use: [z, a]}
- {name: '', include-all: true}
- {name: A, include-all: false, include-all-providers: false, use: [z, z, a], exclude-type: 'Direct|Reject'}
- {name: B, include-all-providers: true, use: [old]}
",
        )?;

        let (order, scopes) = runtime_groups(Some(&config));
        assert_eq!(order, ["B", "A"]);
        assert_eq!(scopes["B"].providers, ["a", "z"]);
        assert_eq!(scopes["GLOBAL"].providers, ["z", "a"]);
        assert_eq!(scopes[""].providers, ["a", "z"]);
        assert_eq!(scopes["A"].providers, ["z", "z", "a"]);
        assert_eq!(scopes["A"].exclude_types, ["Direct", "Reject"]);

        let tray = tray_group_order(&config);
        assert_eq!(tray["GLOBAL"], 1);
        assert_eq!(tray[""], 2);
        assert_eq!(tray["A"], 3);
        assert_eq!(tray["B"], 4);
        Ok(())
    }

    #[test]
    fn only_the_first_select_group_follows_a_group() -> Result<(), serde_yaml_ng::Error> {
        let config = serde_yaml_ng::from_str(
            "
proxy-groups:
- { name: GLOBAL, type: select, proxies: [Auto, Proxy, Direct] }
- { name: Auto, type: url-test, proxies: [Node] }
- { name: Proxy, type: select, proxies: [Auto, Node] }
- { name: Direct, type: select, proxies: [DIRECT, Auto] }
- { name: '', type: select, proxies: [Other] }
",
        )?;

        assert_eq!(parent_selector(&config, "Auto"), Some("Proxy"));
        assert_eq!(parent_selector(&config, "Proxy"), None);
        assert_eq!(parent_selector(&config, "Node"), Some("Proxy"));
        assert_eq!(parent_selector(&config, "Other"), Some(""));
        Ok(())
    }
}
