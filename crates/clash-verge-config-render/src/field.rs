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

    for (key, value) in config {
        let mut key = match key {
            Value::String(key) => key,
            key => {
                let Some(key) = key.as_str() else {
                    continue;
                };
                key.to_owned()
            }
        };
        key.make_ascii_lowercase();
        lowercased.insert(Value::String(key), value);
    }
    lowercased
}

pub(crate) fn use_sort(mut config: Mapping) -> Mapping {
    let first = HANDLE_FIELDS.map(|key| config.shift_remove_entry(key));
    let last = DEFAULT_FIELDS.map(|key| config.shift_remove_entry(key));
    let remaining = config.into_iter().filter(|(key, _)| {
        key.as_str()
            .is_some_and(|key| !HANDLE_FIELDS.contains(&key) && !DEFAULT_FIELDS.contains(&key))
    });
    first
        .into_iter()
        .flatten()
        .chain(remaining)
        .chain(last.into_iter().flatten())
        .collect()
}

#[inline]
pub(super) fn lowercase_config_keys(config: &Mapping) -> impl Iterator<Item = String> {
    config.keys().filter_map(Value::as_str).map(|s: &str| {
        let mut s: String = s.into();
        s.make_ascii_lowercase();
        s
    })
}
