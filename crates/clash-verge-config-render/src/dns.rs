use serde_yaml_ng::{Mapping, Value};
use sha2::{Digest as _, Sha256};
use tristr::alias::String;

const PROVIDER_DNS_FIELDS: [&str; 3] = [
    "proxy-server-nameserver",
    "proxy-server-nameserver-policy",
    "nameserver-policy",
];

pub fn override_source(profile_uid: &str, config: &Mapping) -> Result<Option<String>, serde_json::Error> {
    let Some(dns) = config.get("dns").and_then(Value::as_mapping) else {
        return Ok(None);
    };
    let fields: Mapping = PROVIDER_DNS_FIELDS
        .iter()
        .filter_map(|key| {
            let value = dns.get(*key)?;
            let nonempty = match value {
                Value::Sequence(values) => !values.is_empty(),
                Value::Mapping(values) => !values.is_empty(),
                Value::String(value) => !value.trim().is_empty(),
                _ => false,
            };
            nonempty.then(|| (Value::from(*key), value.clone()))
        })
        .collect();
    if fields.is_empty() {
        return Ok(None);
    }

    let mut canonical = serde_json::to_value(fields)?;
    canonical.sort_all_objects();
    let mut digest = Sha256::new();
    digest.update(profile_uid.as_bytes());
    digest.update([0]);
    digest.update(serde_json::to_vec(&canonical)?);
    Ok(Some(hex_encode(&digest.finalize()).into()))
}

fn hex_encode(bytes: &[u8]) -> std::string::String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = std::string::String::with_capacity(bytes.len() * 2);
    for &byte in bytes {
        out.push(HEX[usize::from(byte >> 4)] as char);
        out.push(HEX[usize::from(byte & 0x0f)] as char);
    }
    out
}

// Without the placeholder, a LAN resolver is reached outside TUN and fake-ip is bypassed.
pub fn needs_public_dns(config: &Mapping) -> bool {
    let section = |name: &str| config.get(name).and_then(Value::as_mapping);
    let enabled = |name: &str| {
        section(name)
            .and_then(|map| map.get("enable"))
            .and_then(Value::as_bool)
            .unwrap_or(false)
    };
    enabled("tun")
        && enabled("dns")
        && section("dns")
            .and_then(|dns| dns.get("enhanced-mode"))
            .and_then(Value::as_str)
            == Some("fake-ip")
}

#[cfg(test)]
#[allow(clippy::expect_used)]
mod tests {
    use super::{needs_public_dns, override_source};
    use serde_yaml_ng::Mapping;

    fn mapping(yaml: &str) -> Mapping {
        serde_yaml_ng::from_str(yaml).expect("valid fixture")
    }

    #[test]
    fn override_source_detects_each_original_field_but_not_empty_placeholders() -> Result<(), serde_json::Error> {
        for field in [
            "proxy-server-nameserver: [https://doh.pub/dns-query]",
            "proxy-server-nameserver-policy: {'www.yournode.com': '114.114.114.114'}",
            "nameserver-policy: {'+.quandao.com': ['https://doh.dohcore.com:2096/dns-query/#skip-cert-verify=true']}",
        ] {
            assert!(override_source("profile", &mapping(&format!("dns: {{{field}}}")))?.is_some());
            assert!(override_source("profile", &mapping(field))?.is_none());
        }
        for yaml in [
            "{}",
            "dns: {nameserver: [1.1.1.1]}",
            "dns: {proxy-server-nameserver: [], proxy-server-nameserver-policy: null, nameserver-policy: {}}",
        ] {
            assert!(override_source("profile", &mapping(yaml))?.is_none());
        }
        Ok(())
    }

    #[test]
    fn override_source_ignores_order_and_key_order_but_not_the_profile() -> Result<(), serde_json::Error> {
        let a = mapping("dns:\n  nameserver-policy:\n    a.example: 1.1.1.1\n    b.example: [8.8.8.8]\n");
        let b = mapping("dns:\n  nameserver-policy:\n    b.example: [8.8.8.8]\n    a.example: 1.1.1.1\n  port: 7890\n");
        assert_eq!(override_source("one", &a)?, override_source("one", &b)?);
        assert_ne!(override_source("one", &a)?, override_source("two", &a)?);
        assert!(override_source("one", &a)?.is_some());
        Ok(())
    }

    #[test]
    fn fake_ip_under_tun_with_dns_needs_public_dns() {
        assert!(needs_public_dns(&mapping(
            "tun: {enable: true}\ndns: {enable: true, enhanced-mode: fake-ip}"
        )));
        assert!(!needs_public_dns(&mapping(
            "tun: {enable: true}\ndns: {enable: true, enhanced-mode: redir-host}"
        )));
        assert!(!needs_public_dns(&mapping(
            "dns: {enable: true, enhanced-mode: fake-ip}"
        )));
        assert!(!needs_public_dns(&mapping(
            "tun: {enable: true}\ndns: {enable: false, enhanced-mode: fake-ip}"
        )));
    }

    #[test]
    fn override_source_accepts_a_string_field_only_when_it_has_content() -> Result<(), serde_json::Error> {
        let config = mapping("dns: {proxy-server-nameserver: '  1.1.1.1  '}");
        assert!(override_source("profile", &config)?.is_some());
        let config = mapping("dns: {nameserver-policy: '  '}");
        assert!(override_source("profile", &config)?.is_none());
        Ok(())
    }
}
