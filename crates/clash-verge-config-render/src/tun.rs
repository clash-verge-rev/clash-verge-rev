use serde_yaml_ng::{Mapping, Value};

pub(crate) fn use_tun(mut config: Mapping, enable: bool) -> Mapping {
    let mut tun_val = super::take_mapping(&mut config, "tun");

    if enable {
        let mut dns_val = super::take_mapping(&mut config, "dns");

        if dns_val
            .get("enhanced-mode")
            .and_then(Value::as_str)
            .is_none_or(super::is_fake_ip)
        {
            let ipv6 = config.get("ipv6").and_then(Value::as_bool).unwrap_or(false);
            dns_val.insert("enable".into(), true.into());
            dns_val.insert("ipv6".into(), ipv6.into());
            dns_val
                .entry("enhanced-mode".into())
                .or_insert_with(|| "fake-ip".into());
            dns_val
                .entry("fake-ip-range".into())
                .or_insert_with(|| "198.18.0.1/16".into());
            super::ensure_fake_ip_range6(&mut dns_val);
        }

        config.insert("dns".into(), Value::Mapping(dns_val));
    }

    tun_val.insert("enable".into(), enable.into());
    config.insert("tun".into(), Value::Mapping(tun_val));

    config
}

#[cfg(target_os = "macos")]
pub(super) fn apply_native_dns_default(config: &mut Mapping) {
    if let Some(dns) = config.get("dns")
        && dns.get("enable").and_then(Value::as_bool) == Some(true)
        && dns
            .get("enhanced-mode")
            .and_then(Value::as_str)
            .is_some_and(super::is_fake_ip)
        && let Some(Value::Mapping(tun)) = config.get_mut("tun")
        && tun.get("enable").and_then(Value::as_bool) == Some(true)
        && tun.get("dns-mode").is_none_or(|mode| mode.as_str() == Some(""))
    {
        tun.insert("dns-mode".into(), "native".into());
    }
}

pub(super) const DEFAULT_MTU: u16 = 1500;

/// Saved dialog fields; `enable` belongs to the verge switch.
pub(super) const GUI_KEYS: &[&str] = &[
    "stack",
    "device",
    "auto-route",
    "route-exclude-address",
    #[cfg(target_os = "linux")]
    "auto-redirect",
    "auto-detect-interface",
    "dns-hijack",
    "dns-mode",
    "strict-route",
    "mtu",
];
