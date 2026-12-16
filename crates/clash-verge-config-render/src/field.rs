use serde_yaml_ng::{Mapping, Value};
use tristr::alias::String;

const HANDLE_FIELDS: [&str; 12] = [
    "mode",
    "redir-port",
    "tproxy-port",
    "mixed-port",
    "socks-port",
    "port",
    "allow-lan",
    "log-level",
    "ipv6",
    "external-controller",
    "secret",
    "unified-delay",
];

const DEFAULT_FIELDS: [&str; 5] = ["proxies", "proxy-providers", "proxy-groups", "rule-providers", "rules"];

pub(crate) fn use_lowercase(config: Mapping) -> Mapping {
    let mut lowercased = Mapping::new();

    for (mut key, value) in config {
        if let Value::String(name) = &mut key {
            name.make_ascii_lowercase();
        }
        lowercased.insert(key, value);
    }
    lowercased
}

pub(crate) fn use_sort(mut config: Mapping) -> Mapping {
    let mut sorted = Mapping::new();
    HANDLE_FIELDS.into_iter().for_each(|key| {
        let key = Value::from(key);
        if let Some(value) = config.shift_remove(&key) {
            sorted.insert(key, value);
        }
    });

    let mut default_field_values = Mapping::new();
    for (key, value) in config {
        // Value::as_str() strips tags, but the plain-key lookup below cannot retrieve tagged entries.
        if matches!(&key, Value::String(name) if DEFAULT_FIELDS.contains(&name.as_str())) {
            default_field_values.insert(key, value);
        } else {
            sorted.insert(key, value);
        }
    }

    DEFAULT_FIELDS.into_iter().for_each(|key| {
        let key = Value::from(key);
        if let Some(value) = default_field_values.remove(&key) {
            sorted.insert(key, value);
        }
    });

    sorted
}

#[inline]
pub(super) fn lowercase_config_keys(config: &Mapping) -> impl Iterator<Item = String> {
    config.keys().filter_map(Value::as_str).map(|s: &str| {
        let mut s: String = s.into();
        s.make_ascii_lowercase();
        s
    })
}
