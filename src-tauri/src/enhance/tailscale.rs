use crate::config::tailscale::{OUTBOUND, TailscaleExitMode, TailscaleSettings};
use anyhow::{Result, ensure};
use serde_yaml_ng::{Mapping, Value};

fn take_list(config: &mut Mapping, key: &str) -> Result<Vec<Value>> {
    match config.remove(key) {
        None | Some(Value::Null) => Ok(Vec::new()),
        Some(Value::Sequence(list)) => Ok(list),
        _ => anyhow::bail!("Expected a list for {key}"),
    }
}

// Mihomo uses the first matching policy, and common geosite entries already cover ts.net.
fn prefer_nameserver(dns: &mut Mapping, domain: &str, server: &str) -> Result<()> {
    let policy = dns.entry("nameserver-policy".into()).or_insert(Value::Null);
    let existing = match std::mem::take(policy) {
        Value::Null => Mapping::new(),
        Value::Mapping(existing) => existing,
        _ => anyhow::bail!("Expected a mapping for nameserver-policy"),
    };
    let key = Value::from(domain);
    let mut preferred = Mapping::new();
    preferred.insert(key.clone(), server.into());
    preferred.extend(existing.into_iter().filter(|(name, _)| *name != key));
    *policy = preferred.into();
    Ok(())
}

fn apply_exit_rules(rules: &mut Vec<Value>, start: usize, settings: &TailscaleSettings, outbound: &str) {
    let end = match settings.exit_node_mode {
        TailscaleExitMode::Off => return,
        TailscaleExitMode::All => start,
        TailscaleExitMode::Fallback => rules[start..]
            .iter()
            .position(|rule| {
                rule.as_str()
                    .and_then(|line| line.split_once(','))
                    .is_some_and(|(kind, _)| {
                        kind.trim().eq_ignore_ascii_case("MATCH") || kind.trim().eq_ignore_ascii_case("FINAL")
                    })
            })
            .map_or(rules.len(), |offset| start + offset),
    };
    rules.truncate(end);
    // tsnet cannot route a local destination back through the host's LAN.
    // Keep these bypasses behind explicit tailnet routes and ahead of the exit.
    if settings.exit_node_allow_lan_access {
        rules.extend(
            [
                "DOMAIN,localhost,DIRECT",
                "DOMAIN-SUFFIX,local,DIRECT",
                "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
                "IP-CIDR,169.254.0.0/16,DIRECT,no-resolve",
                "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
                "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve",
                "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
                "IP-CIDR6,::1/128,DIRECT,no-resolve",
                "IP-CIDR6,fe80::/10,DIRECT,no-resolve",
                "IP-CIDR6,fc00::/7,DIRECT,no-resolve",
            ]
            .map(Value::from),
        );
    }
    rules.push(Value::from(format!("MATCH,{outbound}")));
}

pub(super) fn apply(config: &mut Mapping, settings: &TailscaleSettings, prepend_end: usize) -> Result<()> {
    let networks = settings.networks()?;
    let outbound = settings.outbound();
    let mut proxies = take_list(config, "proxies")?;
    let mut groups = take_list(config, "proxy-groups")?;
    ensure!(
        !proxies
            .iter()
            .chain(&groups)
            .filter_map(|item| item.get("name").and_then(Value::as_str))
            .any(|name| name == OUTBOUND || name == outbound),
        "The profile already defines a reserved Tailscale name"
    );
    super::proxy_chain::isolate_generated(&proxies, &mut groups, &format!("{outbound}$"));
    let mut proxy = Mapping::new();
    proxy.insert("name".into(), outbound.as_str().into());
    proxy.insert("type".into(), "tailscale".into());
    proxy.insert("hostname".into(), settings.hostname.as_str().into());
    proxy.insert("state-dir".into(), settings.state_dir().into());
    proxy.insert("udp".into(), true.into());
    proxy.insert("accept-routes".into(), settings.accept_routes.into());
    if settings.exit_node_mode != TailscaleExitMode::Off {
        proxy.insert("exit-node".into(), settings.exit_node.as_str().into());
        proxy.insert(
            "exit-node-allow-lan-access".into(),
            settings.exit_node_allow_lan_access.into(),
        );
    }
    if !settings.control_url.is_empty() {
        proxy.insert("control-url".into(), settings.control_url.as_str().into());
    }
    proxies.push(Value::Mapping(proxy));
    config.insert("proxies".into(), proxies.into());
    config.insert("proxy-groups".into(), groups.into());
    let mut managed = Vec::new();
    let domain = &settings.magic_dns;
    if !domain.is_empty() {
        if let Some(dns) = config.get_mut("dns").and_then(Value::as_mapping_mut)
            && dns.get("enable").and_then(Value::as_bool) == Some(true)
        {
            prefer_nameserver(dns, &format!("+.{domain}"), &format!("ts://{outbound}"))?;
        }
        managed.push(Value::from(format!("DOMAIN-SUFFIX,{domain},{outbound}")));
    }
    for network in networks {
        let kind = if network.addr().is_ipv4() {
            "IP-CIDR"
        } else {
            "IP-CIDR6"
        };
        managed.push(Value::from(format!("{kind},{network},{outbound},no-resolve")));
    }
    let mut rules = take_list(config, "rules")?;
    let exit_start = prepend_end + managed.len();
    rules.splice(prepend_end..prepend_end, managed);
    apply_exit_rules(&mut rules, exit_start, settings, &outbound);
    config.insert("rules".into(), rules.into());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use anyhow::Context as _;

    fn network() -> TailscaleSettings {
        TailscaleSettings {
            enabled: true,
            hostname: "verge-test".to_owned(),
            default_ranges: true,
            magic_dns: "home.example.ts.net".to_owned(),
            accept_routes: true,
            routes: vec!["192.168.42.0/24".to_owned()],
            ..Default::default()
        }
    }

    #[test]
    fn keeps_private_routes_ahead_of_lan_without_polluting_selectors() -> Result<()> {
        let mut config: Mapping = serde_yaml_ng::from_str(
            r"
proxies:
  - {name: ordinary, type: direct}
proxy-groups:
  - {name: Auto, type: select, include-all: true, filter: 'ordinary|verge'}
dns:
  enable: true
  nameserver-policy: {'geosite:private': 1.1.1.1, +.home.example.ts.net: 1.1.1.1}
rules:
  - DOMAIN,deny.home.example.ts.net,REJECT
  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
  - MATCH,Auto
",
        )?;
        let original = config["rules"].as_sequence().context("missing rules")?.clone();
        apply(&mut config, &network(), 1)?;
        let rules = config["rules"].as_sequence().context("missing rules")?;
        assert_eq!(rules[0], original[0]);
        assert_eq!(rules[1], "DOMAIN-SUFFIX,home.example.ts.net,verge-tailscale");
        assert_eq!(rules[2], "IP-CIDR,100.64.0.0/10,verge-tailscale,no-resolve");
        assert_eq!(rules[3], "IP-CIDR6,fd7a:115c:a1e0::/48,verge-tailscale,no-resolve");
        assert_eq!(rules[4], "IP-CIDR,192.168.42.0/24,verge-tailscale,no-resolve");
        assert_eq!(rules[5..], original[1..]);
        assert_eq!(
            config["proxy-groups"][0]["filter"],
            "^(?!verge-tailscale$).*(?:ordinary|verge)"
        );
        assert_eq!(
            config["proxy-groups"][1]["proxies"],
            Value::from(vec!["DIRECT", "REJECT", "ordinary", "Auto"])
        );
        assert_eq!(
            serde_yaml_ng::to_string(&config["dns"]["nameserver-policy"])?,
            "+.home.example.ts.net: ts://verge-tailscale\ngeosite:private: 1.1.1.1\n"
        );
        assert_eq!(config["proxies"][1]["udp"], true);
        assert_eq!(config["proxies"][1]["accept-routes"], true);
        assert!(config["proxies"][1].get("exit-node").is_none());
        assert!(config["proxies"][1].get("exit-node-allow-lan-access").is_none());
        Ok(())
    }

    #[test]
    fn magic_dns_preserves_missing_or_disabled_resolver() -> Result<()> {
        for yaml in ["{}", "dns: {enable: false, listen: ':53', nameserver: [1.1.1.1]}"] {
            let mut config: Mapping = serde_yaml_ng::from_str(yaml)?;
            let original = config.get("dns").cloned();
            apply(&mut config, &network(), 0)?;
            assert_eq!(config.get("dns"), original.as_ref());
            assert_eq!(config["rules"][0], "DOMAIN-SUFFIX,home.example.ts.net,verge-tailscale");
        }
        Ok(())
    }

    #[test]
    fn exit_scope_preserves_prepend_and_tailnet_before_lan_bypass() -> Result<()> {
        let mut settings = network();
        settings.exit_node = "100.64.0.2".to_owned();
        settings.exit_node_allow_lan_access = true;
        let priority = Value::from("IP-CIDR,100.90.8.20/32,REJECT,no-resolve");
        let original = Value::from("DOMAIN,keep.example,DIRECT");
        for mode in [TailscaleExitMode::Fallback, TailscaleExitMode::All] {
            settings.exit_node_mode = mode;
            let mut config = Mapping::new();
            config.insert(
                "rules".into(),
                vec![priority.clone(), original.clone(), Value::from("MATCH,Proxy")].into(),
            );
            apply(&mut config, &settings, 1)?;
            let rules = config["rules"].as_sequence().context("missing exit rules")?;
            assert_eq!(rules[0], priority);
            assert_eq!(rules[4], "IP-CIDR,192.168.42.0/24,verge-tailscale,no-resolve");
            assert_eq!(rules.contains(&original), mode == TailscaleExitMode::Fallback);
            assert!(rules[5..].contains(&Value::from("IP-CIDR,192.168.0.0/16,DIRECT,no-resolve")));
            assert!(!rules.contains(&Value::from("MATCH,Proxy")));
            assert_eq!(rules.last(), Some(&Value::from("MATCH,verge-tailscale")));
            assert_eq!(config["proxies"][0]["exit-node"], "100.64.0.2");
            assert_eq!(config["proxies"][0]["exit-node-allow-lan-access"], true);
        }
        Ok(())
    }

    #[test]
    fn exit_only_fallback_works_without_private_routes_or_a_catchall() -> Result<()> {
        let mut settings = TailscaleSettings {
            enabled: true,
            hostname: "exit-test".to_owned(),
            exit_node_mode: TailscaleExitMode::Fallback,
            exit_node: "auto:any".to_owned(),
            ..Default::default()
        };
        let mut config = Mapping::new();
        apply(&mut config, &settings, 0)?;
        assert_eq!(config["proxies"][0]["exit-node"], "auto:any");
        assert_eq!(config["proxies"][0]["exit-node-allow-lan-access"], false);
        assert_eq!(config["rules"], Value::from(vec!["MATCH,verge-tailscale"]));
        for invalid in ["", "auto:invalid", "127.0.0.1", "100.64.0.1/32", "host,DIRECT"] {
            settings.exit_node = invalid.to_owned();
            assert!(settings.networks().is_err());
        }
        Ok(())
    }

    #[test]
    fn standalone_enrollment_does_not_persist_the_key_or_change_identity_on_reload() -> Result<()> {
        let mut settings = network();
        settings.auth_key = Some("test-credential".to_owned());
        settings.session_id = Some(17);
        let mut config: Mapping = serde_yaml_ng::from_str("dns: {enable: true, nameserver-policy: }")?;
        apply(&mut config, &settings, 0)?;
        assert_eq!(config["proxies"][0]["name"], "verge-tailscale-17");
        assert_eq!(
            config["rules"][0],
            "DOMAIN-SUFFIX,home.example.ts.net,verge-tailscale-17"
        );
        assert_eq!(
            config["dns"]["nameserver-policy"]["+.home.example.ts.net"],
            "ts://verge-tailscale-17"
        );
        let serialized = serde_yaml_ng::to_string(&settings)?;
        assert!(!serialized.contains("test-credential"));
        assert!(!serde_yaml_ng::to_string(&config)?.contains("test-credential"));
        let mut other = settings.clone();
        other.session_id = Some(18);
        assert!(other.enrollment_yaml(config.clone().into()).is_err());
        other.session_id = settings.session_id;
        other.hostname = "different".to_owned();
        assert!(other.enrollment_yaml(config.clone().into()).is_err());
        let yaml = settings.enrollment_yaml(config.into())?;
        assert!(yaml.contains("auth-key: test-credential"));
        let mut restored: TailscaleSettings = serde_yaml_ng::from_str(&serialized)?;
        assert_eq!(settings.state_dir(), restored.state_dir());
        assert!(restored.session_id.is_none());
        assert!(restored.enrollment_key().is_none());
        restored.control_url = "https://headscale.example.org".to_owned();
        assert_ne!(settings.state_dir(), restored.state_dir());
        Ok(())
    }

    #[test]
    fn rejects_ambiguous_or_invalid_routes() {
        for domain in ["ts.net", "bad.example,DIRECT", "foo.example:53"] {
            let mut settings = network();
            settings.magic_dns = domain.to_owned();
            assert!(settings.networks().is_err());
        }
        for route in ["0.0.0.0/0", "::/0", "172.16.0.1/24", "1.2.3.4/32,DIRECT"] {
            let mut settings = network();
            settings.routes.push(route.to_owned());
            assert!(settings.networks().is_err());
        }
    }
}
