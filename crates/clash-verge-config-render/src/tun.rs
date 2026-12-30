use serde_yaml_ng::{Mapping, Value};

macro_rules! revise {
    ($map: expr, $key: expr, $val: expr) => {
        let ret_key = Value::String($key.into());
        $map.insert(ret_key, Value::from($val));
    };
}

pub(crate) fn use_tun(mut config: Mapping, enable: bool) -> Mapping {
    let mut tun_val = super::take_mapping(&mut config, "tun");

    if enable {
        let mut dns_val = super::take_mapping(&mut config, "dns");
        let ipv6_key = Value::from("ipv6");
        let ipv6_val = config.get(&ipv6_key).and_then(|v| v.as_bool()).unwrap_or(false);

        let current_mode = dns_val
            .get(Value::from("enhanced-mode"))
            .and_then(|v| v.as_str())
            .unwrap_or("fake-ip");

        if current_mode == "fake-ip" {
            revise!(dns_val, "enable", true);
            revise!(dns_val, "ipv6", ipv6_val);

            if !dns_val.contains_key(Value::from("enhanced-mode")) {
                revise!(dns_val, "enhanced-mode", "fake-ip");
            }

            if !dns_val.contains_key(Value::from("fake-ip-range")) {
                revise!(dns_val, "fake-ip-range", "198.18.0.1/16");
            }

            super::ensure_fake_ip_range6(&mut dns_val);
        }

        revise!(config, "dns", dns_val);
    }

    revise!(tun_val, "enable", enable);
    revise!(config, "tun", tun_val);

    config
}

#[cfg(target_os = "macos")]
pub(super) fn apply_native_dns_default(config: &mut Mapping) {
    if let Some(dns) = config.get("dns")
        && dns.get("enable").and_then(Value::as_bool) == Some(true)
        && dns.get("enhanced-mode").and_then(Value::as_str) == Some("fake-ip")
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
