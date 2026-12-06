use serde_yaml_ng::{Mapping, Value};
use std::collections::HashSet;
use tristr::alias::String;

pub fn sanitize_tunnels_proxy(config: &mut Mapping) {
    if !config
        .get("tunnels")
        .and_then(|v| v.as_sequence())
        .is_some_and(|t| tunnels_need_validation(t))
    {
        return;
    }

    let mut valid: HashSet<String> = HashSet::with_capacity(64);
    collect_names(config, "proxies", &mut valid);
    collect_names(config, "proxy-groups", &mut valid);

    valid.insert("DIRECT".into());
    valid.insert("REJECT".into());

    let Some(tunnels) = config.get_mut("tunnels").and_then(|v| v.as_sequence_mut()) else {
        return;
    };

    for item in tunnels {
        let Some(tunnel) = item.as_mapping_mut() else { continue };

        let Some(proxy_name) = tunnel.get("proxy").and_then(|v| v.as_str()) else {
            continue;
        };

        if proxy_name == "DIRECT" || proxy_name == "REJECT" {
            continue;
        }

        if !valid.contains(proxy_name) {
            tunnel.remove("proxy");
        }
    }
}

fn tunnels_need_validation(tunnels: &[Value]) -> bool {
    tunnels.iter().any(|item| {
        item.as_mapping()
            .and_then(|t| t.get("proxy"))
            .and_then(|p| p.as_str())
            .is_some_and(|name| name != "DIRECT" && name != "REJECT")
    })
}

fn collect_names(config: &Mapping, list_key: &str, out: &mut HashSet<String>) {
    let Some(Value::Sequence(seq)) = config.get(list_key) else {
        return;
    };

    for item in seq {
        let Value::Mapping(map) = item else {
            continue;
        };
        if let Some(Value::String(n)) = map.get("name")
            && !n.is_empty()
        {
            out.insert(n.into());
        }
    }
}

#[cfg(test)]
#[allow(clippy::expect_used)]
mod tests {
    use super::sanitize_tunnels_proxy;
    use serde_yaml_ng::Mapping;

    fn mapping(yaml: &str) -> Mapping {
        serde_yaml_ng::from_str(yaml).expect("valid fixture")
    }

    #[test]
    fn tunnels_reference_only_existing_proxies_or_builtin_names() {
        let mut config = mapping(
            "proxies: [{name: a}]\nproxy-groups: [{name: b}]\ntunnels: [{proxy: a}, {proxy: b}, {proxy: DIRECT}, {proxy: REJECT}, {proxy: missing}]",
        );
        sanitize_tunnels_proxy(&mut config);
        let tunnels = config["tunnels"].as_sequence().expect("sequence");
        assert_eq!(tunnels[0]["proxy"], "a");
        assert_eq!(tunnels[1]["proxy"], "b");
        assert_eq!(tunnels[3]["proxy"], "REJECT");
        assert!(tunnels[4].get("proxy").is_none());
    }

    #[test]
    fn non_string_proxy_fields_are_left_alone() {
        let mut config = mapping("proxies: [{name: a}]\ntunnels: [{proxy: 1}, {proxy: true}, {proxy: [a]}]");
        sanitize_tunnels_proxy(&mut config);
        assert_eq!(config["tunnels"][0]["proxy"], 1);
        assert_eq!(config["tunnels"][1]["proxy"], true);
        assert!(config["tunnels"][2]["proxy"].is_sequence());
    }

    #[test]
    fn tunnels_without_named_proxies_are_left_alone() {
        let mut config = mapping("proxies: [{name: a}]\ntunnels: [{proxy: DIRECT}, {network: [tcp]}]");
        sanitize_tunnels_proxy(&mut config);
        assert_eq!(
            config["tunnels"],
            mapping("tunnels: [{proxy: DIRECT}, {network: [tcp]}]")["tunnels"]
        );
    }

    #[test]
    fn names_come_only_from_mapping_items_with_non_empty_string_name() {
        let mut config = mapping(
            "proxies: [{name: ''}, 7, {name: a}]\nproxy-groups: not-a-list\ntunnels: [7, {proxy: a}, {proxy: ''}]",
        );
        sanitize_tunnels_proxy(&mut config);
        assert_eq!(config["tunnels"][0], 7);
        assert_eq!(config["tunnels"][1]["proxy"], "a");
        assert!(config["tunnels"][2].get("proxy").is_none());
    }
}
