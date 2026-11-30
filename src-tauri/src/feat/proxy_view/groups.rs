use clash_verge_proxy_view::GroupScope;
use serde_yaml_ng::Mapping;
use std::collections::{BTreeMap, HashSet};
use tristr::alias::String as ViewString;

fn runtime_group_order(config: Option<&Mapping>) -> Vec<ViewString> {
    let mut seen = HashSet::new();

    config
        .and_then(|config| config.get("proxy-groups"))
        .and_then(|groups| groups.as_sequence())
        .into_iter()
        .flatten()
        .filter_map(|group| group.get("name"))
        .filter_map(|name| name.as_str())
        .filter(|name| !name.is_empty() && *name != "GLOBAL")
        .filter(|name| seen.insert(*name))
        .map(ViewString::from)
        .collect()
}

/// Mirrors Mihomo: `include-all`/`include-all-providers` replace `use` with every provider, sorted.
fn runtime_group_scopes(config: Option<&Mapping>) -> BTreeMap<ViewString, GroupScope> {
    let Some(config) = config else {
        return BTreeMap::new();
    };
    let mut all_providers = None;
    let flag = |group: &Mapping, key: &str| group.get(key).and_then(|value| value.as_bool()) == Some(true);

    config
        .get("proxy-groups")
        .and_then(|groups| groups.as_sequence())
        .into_iter()
        .flatten()
        .filter_map(|group| group.as_mapping())
        .filter_map(|group| {
            let name = ViewString::from(group.get("name")?.as_str()?);
            let providers = if flag(group, "include-all") || flag(group, "include-all-providers") {
                all_providers
                    .get_or_insert_with(|| {
                        let mut names = config
                            .get("proxy-providers")
                            .and_then(|providers| providers.as_mapping())
                            .into_iter()
                            .flat_map(|providers| providers.keys())
                            .filter_map(|name| name.as_str())
                            .map(ViewString::from)
                            .collect::<Vec<_>>();
                        names.sort();
                        names
                    })
                    .clone()
            } else {
                group
                    .get("use")
                    .and_then(|providers| providers.as_sequence())
                    .into_iter()
                    .flatten()
                    .filter_map(|provider| provider.as_str())
                    .map(ViewString::from)
                    .collect()
            };
            let exclude_types = group
                .get("exclude-type")
                .and_then(|types| types.as_str())
                .filter(|types| !types.is_empty())
                .map_or_default(|types| types.split('|').map(ViewString::from).collect());
            Some((
                name,
                GroupScope {
                    providers,
                    exclude_types,
                },
            ))
        })
        .collect()
}

pub(super) fn runtime_groups(config: Option<&Mapping>) -> (Vec<ViewString>, BTreeMap<ViewString, GroupScope>) {
    (runtime_group_order(config), runtime_group_scopes(config))
}
