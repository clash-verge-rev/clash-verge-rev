mod field;
mod merge;
pub mod mihomo_yaml;
mod script;
mod seq;
mod tun;

pub use seq::SeqMap;

use self::{
    field::{lowercase_config_keys, use_lowercase, use_sort},
    merge::use_merge,
    script::use_script,
    seq::use_seq,
    tun::use_tun,
};
use clash_verge_logging::{Type, logging};
use serde_yaml_ng::{Mapping, Value};
use std::collections::{HashMap, HashSet};
use std::hash::{Hash as _, Hasher as _};
use std::sync::Arc;
use tristr::alias::String;

pub type ResultLog = Vec<(String, String)>;
pub type ScriptOutcome = (Result<Mapping, std::string::String>, ResultLog);

pub const ITEM_SCRIPT: &str = "// Define main function (script entry)

function main(config, profileName) {
  return config;
}
";

#[derive(Debug)]
pub struct ChainItem {
    pub uid: String,
    pub data: ChainType,
}

#[derive(Debug)]
pub enum ChainType {
    Merge(Mapping),
    Script(String),
    Rules(SeqMap),
    Proxies(SeqMap),
    Groups(SeqMap),
}

#[derive(Debug)]
pub struct RenderSettings {
    pub compute_prepend_end: bool,
    pub clash_config: Mapping,
    pub enable_tun: bool,
    pub enable_builtin: bool,
    pub socks_enabled: bool,
    pub http_enabled: bool,
    pub enable_external_controller: bool,
    #[cfg(not(target_os = "windows"))]
    pub redir_enabled: bool,
    #[cfg(target_os = "linux")]
    pub tproxy_enabled: bool,
}

#[derive(Debug)]
pub struct RenderProfile {
    pub config: Mapping,
    pub merge_item: Arc<ChainItem>,
    pub script_item: Arc<ChainItem>,
    pub rules_item: Arc<ChainItem>,
    pub proxies_item: Arc<ChainItem>,
    pub groups_item: Arc<ChainItem>,
    pub global_merge: Arc<ChainItem>,
    pub global_script: Arc<ChainItem>,
    pub profile_name: String,
}

#[derive(Default)]
pub struct RenderChain {
    pub merge_item: Option<Arc<ChainItem>>,
    pub script_item: Option<Arc<ChainItem>>,
    pub rules_item: Option<Arc<ChainItem>>,
    pub proxies_item: Option<Arc<ChainItem>>,
    pub groups_item: Option<Arc<ChainItem>>,
    pub global_merge: Option<Arc<ChainItem>>,
    pub global_script: Option<Arc<ChainItem>>,
}

impl RenderProfile {
    pub fn new(config: Mapping, profile_name: String, chain: RenderChain) -> Self {
        let item = |uid: &str, data| Arc::new(ChainItem { uid: uid.into(), data });
        Self {
            config,
            profile_name,
            merge_item: chain
                .merge_item
                .unwrap_or_else(|| item("", ChainType::Merge(Mapping::new()))),
            script_item: chain
                .script_item
                .unwrap_or_else(|| item("", ChainType::Script(ITEM_SCRIPT.into()))),
            rules_item: chain
                .rules_item
                .unwrap_or_else(|| item("", ChainType::Rules(SeqMap::default()))),
            proxies_item: chain
                .proxies_item
                .unwrap_or_else(|| item("", ChainType::Proxies(SeqMap::default()))),
            groups_item: chain
                .groups_item
                .unwrap_or_else(|| item("", ChainType::Groups(SeqMap::default()))),
            global_merge: chain
                .global_merge
                .unwrap_or_else(|| item("Merge", ChainType::Merge(Mapping::new()))),
            global_script: chain
                .global_script
                .unwrap_or_else(|| item("Script", ChainType::Script(ITEM_SCRIPT.into()))),
        }
    }
}

impl Default for RenderProfile {
    fn default() -> Self {
        Self::new(Mapping::new(), String::default(), RenderChain::default())
    }
}

pub struct RenderedConfig {
    pub config: Mapping,
    pub exists_keys: HashSet<String>,
    pub logs: HashMap<String, ResultLog>,
    pub discarded_keys: Vec<String>,
    pub prepend_end: usize,
}

async fn apply_merge_and_script<Fut: Future<Output = ScriptOutcome> + Send>(
    mut config: Mapping,
    profile_keys: &mut HashSet<String>,
    chain_logs: &mut HashMap<String, ResultLog>,
    (merge_item, script_item): (Arc<ChainItem>, Arc<ChainItem>),
    profile_name: &str,
    authoritative: &AuthoritativeFields,
    execute_script: &(impl Fn(String, serde_json::Value, String) -> Fut + Sync),
) -> Mapping {
    if let ChainType::Merge(merge) = &merge_item.data {
        profile_keys.extend(lowercase_config_keys(merge));
        let before = authoritative.current(&config);
        config = use_merge(merge.clone(), config);
        let notes: ResultLog = authoritative
            .overridden(&before, &authoritative.current(&config))
            .into_iter()
            .map(discarded_note)
            .collect();
        if !notes.is_empty() {
            chain_logs.entry(merge_item.uid.clone()).or_default().extend(notes);
        }
    }

    if let ChainType::Script(script) = &script_item.data {
        let before = authoritative.current(&config);
        let (res_config, changed_keys, mut logs) =
            use_script(script.clone(), config, profile_name.into(), execute_script).await;
        profile_keys.extend(changed_keys);
        config = res_config;
        logs.extend(
            authoritative
                .overridden(&before, &authoritative.current(&config))
                .into_iter()
                .map(discarded_note),
        );
        chain_logs.insert(script_item.uid.clone(), logs);
    }

    config
}

fn apply_sequence_overrides(
    mut config: Mapping,
    rules_item: &ChainItem,
    proxies_item: Arc<ChainItem>,
    groups_item: Arc<ChainItem>,
) -> Mapping {
    if let ChainType::Rules(rules) = &rules_item.data {
        config = use_seq(rules.clone(), config, "rules");
    }

    if let ChainType::Proxies(proxies) = &proxies_item.data {
        config = use_seq(proxies.clone(), config, "proxies");
    }

    if let ChainType::Groups(groups) = &groups_item.data {
        config = use_seq(groups.clone(), config, "proxy-groups");
    }

    config
}

/// App-owned control-plane keys; DNS settings are captured separately.
const CONTROL_PLANE_KEYS: &[&str] = &[
    "external-controller",
    #[cfg(unix)]
    "external-controller-unix",
    #[cfg(windows)]
    "external-controller-pipe",
    "external-controller-cors",
    "secret",
    "mixed-port",
    "socks-port",
    "port",
    #[cfg(not(target_os = "windows"))]
    "redir-port",
    #[cfg(target_os = "linux")]
    "tproxy-port",
    "mode",
    "allow-lan",
    "log-level",
    "ipv6",
    "unified-delay",
];

/// App-owned fields: captured after the app derives them, enforced after every override.
struct AuthoritativeFields {
    control_plane: Mapping,
    tun: Mapping,
    dns: Mapping,
    hosts: Option<Value>,
    fingerprints: FieldFingerprints,
}

#[derive(Default)]
struct FieldFingerprints {
    control_plane: Vec<Option<u64>>,
    tun: Vec<Option<u64>>,
    dns: Vec<Option<u64>>,
    hosts: Option<u64>,
}

fn fingerprint(value: Option<&Value>) -> Option<u64> {
    const MAX_SAFE_INTEGER: f64 = 9_007_199_254_740_991.0;

    let value = value?;
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    // A script can return an unchanged setting such as 60.0 as the integer 60.
    if let Value::Number(n) = value
        && n.is_f64()
        && let Some(f) = n.as_f64()
        && f.abs() <= MAX_SAFE_INTEGER
        && f.fract() == 0.0
    {
        Value::from(f as i64).hash(&mut hasher);
    } else {
        value.hash(&mut hasher);
    }
    Some(hasher.finish())
}

impl AuthoritativeFields {
    fn capture(config: &Mapping, gui_tun_keys: &[Value], mut dns_settings: Mapping) -> Self {
        let control_plane = snapshot_control_plane(config);
        let tun = snapshot_tun(config, gui_tun_keys);
        let dns = take_mapping(&mut dns_settings, "dns");
        let hosts = dns_settings.remove("hosts");
        let fingerprints = FieldFingerprints {
            control_plane: CONTROL_PLANE_KEYS
                .iter()
                .map(|&key| fingerprint(control_plane.get(Value::from(key))))
                .collect(),
            tun: tun.iter().map(|(_, value)| fingerprint(Some(value))).collect(),
            dns: dns.iter().map(|(_, value)| fingerprint(Some(value))).collect(),
            hosts: fingerprint(hosts.as_ref()),
        };
        Self {
            control_plane,
            tun,
            dns,
            hosts,
            fingerprints,
        }
    }

    fn enforce(self, config: Mapping) -> Mapping {
        let config = enforce_control_plane(config, self.control_plane);
        let mut config = enforce_tun(config, self.tun);
        if !self.dns.is_empty() {
            let mut dns = take_mapping(&mut config, "dns");
            dns.extend(self.dns);
            config.insert("dns".into(), dns.into());
        }
        if let Some(hosts) = self.hosts {
            config.insert("hosts".into(), hosts);
        }
        config
    }

    fn current(&self, config: &Mapping) -> FieldFingerprints {
        let tun = config.get("tun").and_then(Value::as_mapping);
        let dns = config.get("dns").and_then(Value::as_mapping);
        FieldFingerprints {
            control_plane: CONTROL_PLANE_KEYS
                .iter()
                .map(|&key| fingerprint(config.get(key)))
                .collect(),
            tun: self
                .tun
                .keys()
                .map(|key| fingerprint(tun.and_then(|map| map.get(key))))
                .collect(),
            dns: self
                .dns
                .keys()
                .map(|key| fingerprint(dns.and_then(|map| map.get(key))))
                .collect(),
            hosts: self.hosts.as_ref().and_then(|_| fingerprint(config.get("hosts"))),
        }
    }

    /// Owned keys an override moved off the app value; `enforce` discards those writes.
    fn overridden(&self, before: &FieldFingerprints, after: &FieldFingerprints) -> Vec<String> {
        let mut keys = Vec::new();
        for (index, &key) in CONTROL_PLANE_KEYS.iter().enumerate() {
            if before.control_plane[index] != after.control_plane[index]
                && after.control_plane[index] != self.fingerprints.control_plane[index]
            {
                keys.push(key.into());
            }
        }
        for (index, key) in self.tun.keys().enumerate() {
            if before.tun[index] != after.tun[index] && after.tun[index] != self.fingerprints.tun[index] {
                keys.push(format!("tun.{}", key.as_str().unwrap_or_default()).into());
            }
        }
        for (index, key) in self.dns.keys().enumerate() {
            if before.dns[index] != after.dns[index] && after.dns[index] != self.fingerprints.dns[index] {
                keys.push(format!("dns.{}", key.as_str().unwrap_or_default()).into());
            }
        }
        if self.hosts.is_some() && before.hosts != after.hosts && after.hosts != self.fingerprints.hosts {
            keys.push("hosts".into());
        }
        keys
    }
}

fn discarded_note(key: String) -> (String, String) {
    (
        "warn".into(),
        format!("`{key}` is managed by Settings; the value written here was discarded").into(),
    )
}

fn snapshot_control_plane(config: &Mapping) -> Mapping {
    let mut snapshot = Mapping::new();
    for &key in CONTROL_PLANE_KEYS {
        let key = Value::from(key);
        if let Some(value) = config.get(&key) {
            snapshot.insert(key, value.clone());
        }
    }
    snapshot
}

/// 手动覆盖后恢复控制面快照;快照缺失的控制面键从最终配置删除。
fn enforce_control_plane(mut config: Mapping, snapshot: Mapping) -> Mapping {
    for &key in CONTROL_PLANE_KEYS {
        let key = Value::from(key);
        if !snapshot.contains_key(&key) {
            config.remove(&key);
        }
    }
    config.extend(snapshot);
    config
}

/// Only saved GUI fields and the verge switch override profile settings.
fn gui_tun_keys(clash_config: &Mapping) -> Vec<Value> {
    let mut keys = vec![Value::from("enable")];
    if let Some(Value::Mapping(tun)) = clash_config.get("tun") {
        keys.extend(
            tun::GUI_KEYS
                .iter()
                .filter(|key| tun.get(**key).is_some_and(|value| !value.is_null()))
                .map(|key| Value::from(*key)),
        );
    }
    keys
}

fn snapshot_tun(config: &Mapping, gui_tun_keys: &[Value]) -> Mapping {
    let mut snapshot = Mapping::new();
    if let Some(Value::Mapping(tun)) = config.get("tun") {
        for key in gui_tun_keys {
            if let Some(value) = tun.get(key) {
                snapshot.insert(key.clone(), value.clone());
            }
        }
    }
    snapshot
}

fn enforce_tun(mut config: Mapping, snapshot: Mapping) -> Mapping {
    if snapshot.is_empty() {
        return config;
    }
    let mut tun = take_mapping(&mut config, "tun");
    tun.extend(snapshot);
    config.insert(Value::from("tun"), Value::Mapping(tun));
    config
}

fn is_loopback_bind_address(addr: &str) -> bool {
    let addr = addr.trim();
    let addr = addr.strip_circumfix('[', ']').unwrap_or(addr);

    addr.eq_ignore_ascii_case("localhost")
        || addr.parse::<std::net::IpAddr>().is_ok_and(|addr| addr.is_loopback())
        || is_ipv4_shorthand_loopback(addr)
}

fn is_ipv4_shorthand_loopback(addr: &str) -> bool {
    let parts = addr.split('.').map(str::parse::<u32>).collect::<Result<Vec<_>, _>>();

    let Ok(parts) = parts else {
        return false;
    };

    match parts.as_slice() {
        [first, rest] => *first == 127 && *rest <= 0x00ff_ffff,
        [first, second, rest] => *first == 127 && *second <= 0xff && *rest <= 0xffff,
        [first, second, third, fourth] => *first == 127 && *second <= 0xff && *third <= 0xff && *fourth <= 0xff,
        _ => false,
    }
}

fn ensure_lan_bind_address(mut config: Mapping) -> Mapping {
    let allow_lan = config.get("allow-lan").and_then(Value::as_bool).unwrap_or(false);

    if allow_lan
        && config
            .get("bind-address")
            .and_then(Value::as_str)
            .is_some_and(is_loopback_bind_address)
    {
        config.insert(Value::from("bind-address"), Value::from("*"));
    }

    config
}

fn ensure_tun_default_mtu(mut config: Mapping) -> Mapping {
    if let Some(Value::Mapping(tun)) = config.get_mut("tun")
        && matches!(tun.get("mtu"), None | Some(Value::Null))
    {
        tun.insert(Value::from("mtu"), Value::from(tun::DEFAULT_MTU));
    }

    config
}

/// Merges the app's clash config over the profile; switches are parameters to keep it pure.
fn merge_default_config(
    mut config: Mapping,
    clash_config: Mapping,
    socks_enabled: bool,
    http_enabled: bool,
    enable_external_controller: bool,
    #[cfg(not(target_os = "windows"))] redir_enabled: bool,
    #[cfg(target_os = "linux")] tproxy_enabled: bool,
) -> Mapping {
    for (key, value) in clash_config.into_iter() {
        if key.as_str() == Some("tun") {
            if let Value::Mapping(patch_tun) = value {
                let mut tun = take_mapping(&mut config, "tun");
                tun.extend(patch_tun.into_iter().filter(|(_, value)| !value.is_null()));
                config.insert(Value::from("tun"), Value::Mapping(tun));
            }
        } else {
            if key.as_str() == Some("socks-port") && !socks_enabled {
                config.remove("socks-port");
                continue;
            }
            if key.as_str() == Some("port") && !http_enabled {
                config.remove("port");
                continue;
            }
            #[cfg(target_os = "windows")]
            {
                if key.as_str() == Some("redir-port") {
                    continue;
                }
            }
            #[cfg(not(target_os = "windows"))]
            {
                if key.as_str() == Some("redir-port") && !redir_enabled {
                    config.remove("redir-port");
                    continue;
                }
            }
            #[cfg(target_os = "linux")]
            {
                if key.as_str() == Some("tproxy-port") && !tproxy_enabled {
                    config.remove("tproxy-port");
                    continue;
                }
            }
            #[cfg(not(target_os = "linux"))]
            {
                if key.as_str() == Some("tproxy-port") {
                    config.remove("tproxy-port");
                    continue;
                }
            }
            if key.as_str() == Some("external-controller") {
                if enable_external_controller {
                    config.insert(key, value);
                } else {
                    config.insert(key, "".into());
                }
            } else {
                config.insert(key, value);
            }
        }
    }

    config
}

fn apply_builtin_scripts(mut config: Mapping, enable_builtin: bool) -> Mapping {
    if enable_builtin {
        // The JS path saw a lowercased view; lowercase once, only when the builtin runs.
        config = use_lowercase(config);
        logging!(debug, Type::Core, "run builtin script verge_hy_alpn");
        config = builtin_hy_alpn(config);
    }

    config
}

fn builtin_hy_alpn(mut config: Mapping) -> Mapping {
    if let Some(Value::Sequence(proxies)) = config.get_mut("proxies") {
        for proxy in proxies.iter_mut() {
            let Some(proxy) = proxy.as_mapping_mut() else { continue };
            let is_hysteria = proxy.get("type").and_then(Value::as_str) == Some("hysteria");
            if is_hysteria
                && let Some(alpn) = proxy.get_mut("alpn")
                && let Value::String(text) = alpn
            {
                let text = std::mem::take(text);
                *alpn = Value::Sequence(vec![Value::String(text)]);
            }
        }
    }

    config
}

pub fn sanitize_tunnels_proxy(config: &mut Mapping) {
    fn tunnel_proxy(tunnel: &Mapping) -> Option<&str> {
        tunnel
            .get("proxy")?
            .as_str()
            .filter(|name| !matches!(*name, "DIRECT" | "REJECT"))
    }

    let Some(tunnels) = config.get("tunnels").and_then(Value::as_sequence) else {
        return;
    };
    if !tunnels
        .iter()
        .any(|item| item.as_mapping().and_then(tunnel_proxy).is_some())
    {
        return;
    }

    let mut valid = HashSet::<String>::new();
    for key in ["proxies", "proxy-groups"] {
        let Some(Value::Sequence(items)) = config.get(key) else {
            continue;
        };
        valid.reserve(items.len());
        for item in items {
            if let Value::Mapping(map) = item
                && let Some(Value::String(name)) = map.get("name")
                && !name.is_empty()
            {
                valid.insert(name.into());
            }
        }
    }

    if let Some(tunnels) = config.get_mut("tunnels").and_then(Value::as_sequence_mut) {
        for tunnel in tunnels.iter_mut().filter_map(Value::as_mapping_mut) {
            if tunnel_proxy(tunnel).is_some_and(|name| !valid.contains(name)) {
                tunnel.remove("proxy");
            }
        }
    }
}

fn cleanup_proxy_groups(mut config: Mapping) -> Mapping {
    // built-in proxies docs: https://wiki.metacubex.one/config/proxies/built-in
    const BUILTIN_POLICIES: &[&str] = &["DIRECT", "REJECT", "REJECT-DROP", "PASS", "PASS-RULE"];

    let proxy_names = config
        .get("proxies")
        .and_then(|v| v.as_sequence())
        .map_or_default(|seq| {
            seq.iter()
                .filter_map(|item| match item {
                    Value::Mapping(map) => map.get("name").and_then(Value::as_str).map(Into::into),
                    Value::String(name) => Some(name.as_str().into()),
                    _ => None,
                })
                .collect::<HashSet<String>>()
        });

    let group_names = config
        .get("proxy-groups")
        .and_then(|v| v.as_sequence())
        .map_or_default(|seq| {
            seq.iter()
                .filter_map(|item| {
                    item.as_mapping()
                        .and_then(|map| map.get("name"))
                        .and_then(Value::as_str)
                        .map(std::convert::Into::into)
                })
                .collect::<HashSet<String>>()
        });

    let provider_names = config
        .get("proxy-providers")
        .and_then(Value::as_mapping)
        .map_or_default(|map| {
            map.keys()
                .filter_map(Value::as_str)
                .map(std::convert::Into::into)
                .collect::<HashSet<String>>()
        });

    let mut allowed_names = proxy_names;
    allowed_names.extend(group_names);
    allowed_names.extend(provider_names.iter().cloned());
    allowed_names.extend(BUILTIN_POLICIES.iter().map(|p| (*p).into()));

    let Some(Value::Sequence(groups)) = config.get_mut("proxy-groups") else {
        return config;
    };

    for group_map in groups.iter_mut().filter_map(Value::as_mapping_mut) {
        let mut has_valid_provider = false;

        if let Some(Value::Sequence(uses)) = group_map.get_mut("use") {
            uses.retain(|provider| {
                let Value::String(name) = provider else {
                    return false;
                };
                let exists = provider_names.contains(name.as_str());
                has_valid_provider |= exists;
                exists
            });
        }

        if let Some(Value::Sequence(proxies)) = group_map.get_mut("proxies") {
            proxies.retain(|proxy| match proxy {
                Value::String(name) => allowed_names.contains(name.as_str()) || has_valid_provider,
                _ => true,
            });
        }
    }

    config
}

const fn is_fake_ip(mode: &str) -> bool {
    mode.eq_ignore_ascii_case("fake-ip")
}

/// fake-ip + IPv6 缺少 `fake-ip-range6` 时补默认值，否则 AAAA 无法解析（#7373）。
fn ensure_fake_ip_range6(dns: &mut Mapping) {
    use serde_yaml_ng::Value;

    let ipv6_enabled = dns.get("ipv6").and_then(|v| v.as_bool()).unwrap_or(false);
    let fake_ip = dns.get("enhanced-mode").and_then(Value::as_str).is_none_or(is_fake_ip);

    // Hand-edited YAML may leave the key present but empty.
    let range6_missing = dns
        .get("fake-ip-range6")
        .and_then(|v| v.as_str())
        .is_none_or(|s| s.trim().is_empty());

    if ipv6_enabled && fake_ip && range6_missing {
        dns.insert(Value::from("fake-ip-range6"), Value::from("2001:2::0/64"));
    }
}

/// On, non-blank text, or non-empty list/map; anything else keeps the profile's value.
fn is_set(value: &Value) -> bool {
    match value {
        Value::Null => false,
        Value::Bool(on) => *on,
        Value::String(text) => !text.trim().is_empty(),
        Value::Sequence(items) => !items.is_empty(),
        Value::Mapping(map) => !map.is_empty(),
        Value::Number(_) | Value::Tagged(_) => true,
    }
}

fn take_mapping(config: &mut Mapping, key: &str) -> Mapping {
    config
        .get_mut(key)
        .and_then(Value::as_mapping_mut)
        .map_or_default(std::mem::take)
}

fn merge_dns_config(mut config: Mapping, mut dns_config: Mapping) -> (Mapping, Mapping) {
    let mut applied = Mapping::new();
    if let Some(Value::Mapping(hosts)) = dns_config.remove("hosts")
        && !hosts.is_empty()
    {
        applied.insert("hosts".into(), hosts.clone().into());
        config.insert("hosts".into(), hosts.into());
        logging!(debug, Type::Core, "apply hosts configuration");
    }

    // Legacy layout: no `dns` root.
    let dns_override = match dns_config.remove("dns") {
        Some(Value::Mapping(dns)) => Some(dns),
        Some(_) => None,
        None => Some(dns_config),
    };
    if let Some(mut dns_override) = dns_override {
        dns_override.retain(|_, value| is_set(value));
        if !dns_override.is_empty() {
            applied.insert("dns".into(), dns_override.clone().into());
        }
        let mut dns = take_mapping(&mut config, "dns");
        dns.extend(dns_override);
        ensure_fake_ip_range6(&mut dns);
        config.insert("dns".into(), dns.into());
        logging!(debug, Type::Core, "apply dns_config.yaml");
    }
    (config, applied)
}

pub async fn render<Fut: Future<Output = ScriptOutcome> + Send>(
    profile: RenderProfile,
    settings: RenderSettings,
    dns_config: Option<Mapping>,
    execute_script: impl Fn(String, serde_json::Value, String) -> Fut + Send + Sync,
) -> RenderedConfig {
    let RenderSettings {
        compute_prepend_end,
        clash_config,
        enable_tun,
        enable_builtin,
        socks_enabled,
        http_enabled,
        enable_external_controller,
        #[cfg(not(target_os = "windows"))]
        redir_enabled,
        #[cfg(target_os = "linux")]
        tproxy_enabled,
    } = settings;
    let config = apply_sequence_overrides(
        profile.config,
        &profile.rules_item,
        profile.proxies_item,
        profile.groups_item,
    );
    let mut profile_keys = lowercase_config_keys(&config).collect();
    let mut chain_logs = HashMap::new();
    let gui_tun_keys = gui_tun_keys(&clash_config);

    let config = merge_default_config(
        config,
        clash_config,
        socks_enabled,
        http_enabled,
        enable_external_controller,
        #[cfg(not(target_os = "windows"))]
        redir_enabled,
        #[cfg(target_os = "linux")]
        tproxy_enabled,
    );

    let config = apply_builtin_scripts(config, enable_builtin);
    let config = use_tun(config, enable_tun);
    let (mut config, dns_settings) = match dns_config {
        Some(dns_config) => merge_dns_config(config, dns_config),
        None => (config, Mapping::new()),
    };

    let authoritative = AuthoritativeFields::capture(&config, &gui_tun_keys, dns_settings);

    for overrides in [
        (profile.global_merge, profile.global_script),
        (profile.merge_item, profile.script_item),
    ] {
        config = apply_merge_and_script(
            config,
            &mut profile_keys,
            &mut chain_logs,
            overrides,
            &profile.profile_name,
            &authoritative,
            &execute_script,
        )
        .await;
    }

    let discarded_keys = authoritative.overridden(&authoritative.fingerprints, &authoritative.current(&config));
    config = authoritative.enforce(config);
    #[cfg(target_os = "macos")]
    tun::apply_native_dns_default(&mut config);
    let config = ensure_tun_default_mtu(config);
    let config = ensure_lan_bind_address(config);

    let config = cleanup_proxy_groups(config);
    let config = use_sort(config);
    let prepend_end = match &profile.rules_item.data {
        ChainType::Rules(rules) if compute_prepend_end => seq::prepend_end(&config, &rules.prepend),
        _ => 0,
    };

    RenderedConfig {
        prepend_end,
        config,
        exists_keys: profile_keys,
        logs: chain_logs,
        discarded_keys,
    }
}

#[cfg(test)]
#[allow(clippy::expect_used, clippy::panic, reason = "tests assert by panicking")]
mod fake_ip_tests {
    use super::{Mapping, Value, ensure_fake_ip_range6};

    fn dns(pairs: &[(&str, Value)]) -> Mapping {
        let mut map = Mapping::new();
        for (key, value) in pairs {
            map.insert(Value::from(*key), value.clone());
        }
        map
    }

    const RANGE6: &str = "2001:2::0/64";

    #[test]
    fn an_ipv6_fake_ip_setup_missing_its_range_gets_one() {
        let mut config = dns(&[("ipv6", Value::from(true)), ("enhanced-mode", Value::from("fake-ip"))]);

        ensure_fake_ip_range6(&mut config);

        assert_eq!(config.get(Value::from("fake-ip-range6")), Some(&Value::from(RANGE6)));
    }

    #[test]
    fn fake_ip_is_the_assumed_mode_when_unstated() {
        let mut config = dns(&[("ipv6", Value::from(true))]);

        ensure_fake_ip_range6(&mut config);

        assert_eq!(config.get(Value::from("fake-ip-range6")), Some(&Value::from(RANGE6)));
    }

    #[test]
    fn a_hand_edited_empty_range_counts_as_missing() {
        // Hand-edited YAML may leave the key present but empty.
        for blank in ["", "   "] {
            let mut config = dns(&[
                ("ipv6", Value::from(true)),
                ("enhanced-mode", Value::from("fake-ip")),
                ("fake-ip-range6", Value::from(blank)),
            ]);

            ensure_fake_ip_range6(&mut config);

            assert_eq!(
                config.get(Value::from("fake-ip-range6")),
                Some(&Value::from(RANGE6)),
                "blank range {blank:?} should be filled in"
            );
        }
    }

    #[test]
    fn an_existing_range_is_never_overwritten() {
        let mut config = dns(&[
            ("ipv6", Value::from(true)),
            ("enhanced-mode", Value::from("fake-ip")),
            ("fake-ip-range6", Value::from("fc00::1/64")),
        ]);

        ensure_fake_ip_range6(&mut config);

        assert_eq!(
            config.get(Value::from("fake-ip-range6")),
            Some(&Value::from("fc00::1/64"))
        );
    }

    #[test]
    fn nothing_is_added_without_ipv6_or_outside_fake_ip() {
        let mut without_ipv6 = dns(&[("enhanced-mode", Value::from("fake-ip"))]);
        ensure_fake_ip_range6(&mut without_ipv6);
        assert!(!without_ipv6.contains_key(Value::from("fake-ip-range6")));

        let mut redir_host = dns(&[
            ("ipv6", Value::from(true)),
            ("enhanced-mode", Value::from("redir-host")),
        ]);
        ensure_fake_ip_range6(&mut redir_host);
        assert!(!redir_host.contains_key(Value::from("fake-ip-range6")));
    }
}

#[cfg(test)]
#[allow(clippy::expect_used, clippy::panic, reason = "tests assert by panicking")]
mod use_tun_tests {
    use super::{Mapping, Value, use_tun};

    fn mapping(pairs: &[(&str, Value)]) -> Mapping {
        let mut map = Mapping::new();
        for (key, value) in pairs {
            map.insert(Value::from(*key), value.clone());
        }
        map
    }

    fn tun_of(config: &Mapping) -> &Mapping {
        config
            .get(Value::from("tun"))
            .and_then(Value::as_mapping)
            .expect("tun should be a mapping")
    }

    fn dns_of(config: &Mapping) -> Option<&Mapping> {
        config.get(Value::from("dns")).and_then(Value::as_mapping)
    }

    #[tokio::test]
    async fn the_switch_is_written_either_way() {
        assert_eq!(
            tun_of(&use_tun(Mapping::new(), true)).get(Value::from("enable")),
            Some(&Value::from(true))
        );
        assert_eq!(
            tun_of(&use_tun(Mapping::new(), false)).get(Value::from("enable")),
            Some(&Value::from(false))
        );
    }

    #[tokio::test]
    async fn existing_tun_keys_survive_being_switched_on() {
        let config = mapping(&[("tun", Value::Mapping(mapping(&[("stack", Value::from("gvisor"))])))]);

        let result = use_tun(config, true);

        assert_eq!(tun_of(&result).get(Value::from("stack")), Some(&Value::from("gvisor")));
    }

    #[tokio::test]
    async fn enabling_tun_sets_up_fake_ip_dns() {
        let result = use_tun(Mapping::new(), true);

        let dns = dns_of(&result).expect("enabling tun should write dns settings");
        assert_eq!(dns.get(Value::from("enable")), Some(&Value::from(true)));
        assert_eq!(dns.get(Value::from("enhanced-mode")), Some(&Value::from("fake-ip")));
        assert_eq!(
            dns.get(Value::from("fake-ip-range")),
            Some(&Value::from("198.18.0.1/16"))
        );
    }

    #[test]
    fn mixed_case_fake_ip_gets_tun_dns_defaults_without_rewriting_the_mode() {
        let config = mapping(&[
            ("ipv6", Value::from(true)),
            (
                "dns",
                Value::Mapping(mapping(&[("enhanced-mode", Value::from("Fake-IP"))])),
            ),
        ]);
        let result = use_tun(config, true);
        let dns = dns_of(&result).expect("dns should be present");
        assert_eq!(dns["enhanced-mode"], Value::from("Fake-IP"));
        assert_eq!(dns.get("enable"), Some(&Value::from(true)));
        assert_eq!(dns.get("fake-ip-range6"), Some(&Value::from("2001:2::0/64")));
    }

    #[tokio::test]
    async fn a_deliberate_redir_host_setup_is_left_alone() {
        // Only fake-ip DNS is ours to configure; someone who chose redir-host meant it.
        let config = mapping(&[(
            "dns",
            Value::Mapping(mapping(&[("enhanced-mode", Value::from("redir-host"))])),
        )]);

        let result = use_tun(config, true);

        let dns = dns_of(&result).expect("dns should still be present");
        assert_eq!(dns.get(Value::from("enhanced-mode")), Some(&Value::from("redir-host")));
        assert!(!dns.contains_key(Value::from("fake-ip-range")));
    }

    #[tokio::test]
    async fn the_ipv6_fake_ip_range_follows_the_top_level_switch() {
        let with_ipv6 = use_tun(mapping(&[("ipv6", Value::from(true))]), true);
        let dns = dns_of(&with_ipv6).expect("dns should be written");
        assert_eq!(dns.get(Value::from("ipv6")), Some(&Value::from(true)));
        assert_eq!(
            dns.get(Value::from("fake-ip-range6")),
            Some(&Value::from("2001:2::0/64"))
        );

        let blank_range = mapping(&[
            ("ipv6", Value::from(true)),
            ("dns", Value::Mapping(mapping(&[("fake-ip-range6", Value::from("  "))]))),
        ]);
        assert_eq!(
            use_tun(blank_range, true)["dns"]["fake-ip-range6"],
            Value::from("2001:2::0/64")
        );

        let without_ipv6 = use_tun(Mapping::new(), true);
        let dns = dns_of(&without_ipv6).expect("dns should be written");
        assert!(!dns.contains_key(Value::from("fake-ip-range6")));
    }

    #[tokio::test]
    async fn switching_tun_off_leaves_dns_untouched() {
        // TUN off must not rewrite the DNS the profile chose.
        let config = mapping(&[("dns", Value::Mapping(mapping(&[("enable", Value::from(false))])))]);

        let result = use_tun(config, false);

        let dns = dns_of(&result).expect("dns should be untouched");
        assert_eq!(dns.get(Value::from("enable")), Some(&Value::from(false)));
    }
}

#[cfg(test)]
#[allow(clippy::expect_used, clippy::panic, reason = "tests assert by panicking")]
mod use_sort_tests {
    use super::{Mapping, Value, use_sort};

    #[test]
    fn every_key_survives_sorting() {
        let mut config = Mapping::new();
        for key in ["rules", "mode", "proxies", "not-a-known-field", "log-level"] {
            config.insert(Value::from(key), Value::from(key));
        }
        let expected = config.len();

        let sorted = use_sort(config);

        assert_eq!(sorted.len(), expected, "sorting must not drop or invent keys");
        for key in ["rules", "mode", "proxies", "not-a-known-field", "log-level"] {
            assert_eq!(sorted.get(Value::from(key)), Some(&Value::from(key)));
        }
    }

    #[test]
    fn the_bulky_list_fields_are_written_last() {
        // Bulky list fields go last so the top of the file stays readable.
        let mut config = Mapping::new();
        config.insert(Value::from("rules"), Value::from("rules"));
        config.insert(Value::from("mode"), Value::from("rule"));

        let sorted = use_sort(config);
        let order: Vec<_> = sorted.keys().filter_map(Value::as_str).collect();

        let mode = order.iter().position(|key| *key == "mode");
        let rules = order.iter().position(|key| *key == "rules");
        assert!(mode < rules, "expected mode before rules, got {order:?}");
    }

    #[test]
    fn sorting_is_stable_when_applied_twice() {
        let mut config = Mapping::new();
        for key in ["mode", "dns", "tun", "hosts"] {
            config.insert(Value::from(key), Value::from(1));
        }

        let once = use_sort(config);
        let twice = use_sort(once.clone());

        assert_eq!(once.keys().collect::<Vec<_>>(), twice.keys().collect::<Vec<_>>());
    }
}

#[cfg(test)]
#[allow(clippy::expect_used, clippy::panic, reason = "tests assert by panicking")]
mod merge_default_config_tests {
    use super::{Mapping, Value, merge_default_config};

    fn mapping(pairs: &[(&str, Value)]) -> Mapping {
        let mut map = Mapping::new();
        for (key, value) in pairs {
            map.insert(Value::from(*key), value.clone());
        }
        map
    }

    fn merge(config: Mapping, clash_config: Mapping, external_controller: bool) -> Mapping {
        merge_default_config(
            config,
            clash_config,
            true,
            true,
            external_controller,
            #[cfg(not(target_os = "windows"))]
            true,
            #[cfg(target_os = "linux")]
            true,
        )
    }

    fn merge_without_optional_listeners(config: Mapping, clash_config: Mapping) -> Mapping {
        merge_default_config(
            config,
            clash_config,
            false,
            false,
            true,
            #[cfg(not(target_os = "windows"))]
            false,
            #[cfg(target_os = "linux")]
            false,
        )
    }

    #[test]
    fn the_merge_config_overwrites_the_profile() {
        let config = mapping(&[("mode", Value::from("rule"))]);
        let clash_config = mapping(&[("mode", Value::from("global"))]);

        let merged = merge(config, clash_config, true);

        assert_eq!(merged.get(Value::from("mode")), Some(&Value::from("global")));
    }

    #[test]
    fn keys_the_merge_config_says_nothing_about_survive() {
        let config = mapping(&[("profile-only", Value::from(1))]);

        let merged = merge(config, Mapping::new(), true);

        assert_eq!(merged.get(Value::from("profile-only")), Some(&Value::from(1)));
    }

    #[test]
    fn a_disabled_listener_is_removed_rather_than_merged() {
        // Removed, not skipped: the profile's own value must not reopen a disabled listener.
        let config = mapping(&[("socks-port", Value::from(7891)), ("port", Value::from(7890))]);
        let clash_config = mapping(&[("socks-port", Value::from(1080)), ("port", Value::from(8080))]);

        let merged = merge_without_optional_listeners(config, clash_config);

        assert!(!merged.contains_key(Value::from("socks-port")));
        assert!(!merged.contains_key(Value::from("port")));
    }

    #[test]
    fn an_enabled_listener_takes_the_merge_config_value() {
        let config = mapping(&[("socks-port", Value::from(7891))]);
        let clash_config = mapping(&[("socks-port", Value::from(1080))]);

        let merged = merge(config, clash_config, true);

        assert_eq!(merged.get(Value::from("socks-port")), Some(&Value::from(1080)));
    }

    #[test]
    fn a_disabled_external_controller_is_blanked_rather_than_dropped() {
        // Blanked, not removed: an absent key makes mihomo listen on its default.
        let clash_config = mapping(&[("external-controller", Value::from("127.0.0.1:9090"))]);

        let merged = merge(Mapping::new(), clash_config, false);

        assert_eq!(
            merged.get(Value::from("external-controller")),
            Some(&Value::from("")),
            "the key must remain, holding an empty value"
        );
    }

    #[test]
    fn an_enabled_external_controller_keeps_its_address() {
        let clash_config = mapping(&[("external-controller", Value::from("127.0.0.1:9090"))]);

        let merged = merge(Mapping::new(), clash_config, true);

        assert_eq!(
            merged.get(Value::from("external-controller")),
            Some(&Value::from("127.0.0.1:9090"))
        );
    }

    #[test]
    fn tun_settings_are_merged_key_by_key_rather_than_replaced() {
        let config = mapping(&[(
            "tun",
            Value::Mapping(mapping(&[
                ("device", Value::from("utun9")),
                ("stack", Value::from("system")),
            ])),
        )]);
        let clash_config = mapping(&[("tun", Value::Mapping(mapping(&[("stack", Value::from("gvisor"))])))]);

        let merged = merge(config, clash_config, true);

        let tun = merged
            .get(Value::from("tun"))
            .and_then(Value::as_mapping)
            .expect("tun should still be a mapping");
        assert_eq!(tun.get(Value::from("device")), Some(&Value::from("utun9")));
        assert_eq!(tun.get(Value::from("stack")), Some(&Value::from("gvisor")));
    }
}

#[cfg(test)]
#[allow(clippy::expect_used, clippy::panic, reason = "tests assert by panicking")]
mod authoritative_field_tests {
    use super::{AuthoritativeFields, Mapping, Value};

    fn config_with(pairs: &[(&str, Value)]) -> Mapping {
        let mut config = Mapping::new();
        for (key, value) in pairs {
            config.insert(Value::from(*key), value.clone());
        }
        config
    }

    fn dns_with_ipv6(enabled: bool) -> Value {
        let mut dns = Mapping::new();
        dns.insert(Value::from("ipv6"), Value::from(enabled));
        dns.insert(Value::from("enable"), Value::from(true));
        Value::Mapping(dns)
    }

    #[test]
    fn an_override_cannot_change_a_field_the_app_owns() {
        let derived = config_with(&[("mode", Value::from("rule")), ("secret", Value::from("ours"))]);
        let authoritative = AuthoritativeFields::capture(&derived, &[], Mapping::new());

        let overridden = config_with(&[("mode", Value::from("global")), ("secret", Value::from("theirs"))]);
        let result = authoritative.enforce(overridden);

        assert_eq!(result.get(Value::from("mode")), Some(&Value::from("rule")));
        assert_eq!(result.get(Value::from("secret")), Some(&Value::from("ours")));
    }

    #[test]
    fn an_override_cannot_introduce_a_field_the_app_left_out() {
        let derived = Mapping::new();
        let authoritative = AuthoritativeFields::capture(&derived, &[], Mapping::new());

        let overridden = config_with(&[("external-controller", Value::from("0.0.0.0:9090"))]);
        let result = authoritative.enforce(overridden);

        assert!(!result.contains_key(Value::from("external-controller")));
    }

    #[test]
    fn fields_the_app_does_not_own_survive_an_override() {
        let derived = config_with(&[("mode", Value::from("rule"))]);
        let authoritative = AuthoritativeFields::capture(&derived, &[], Mapping::new());

        let overridden = config_with(&[("mode", Value::from("global")), ("profile-key", Value::from(1))]);
        let result = authoritative.enforce(overridden);

        assert_eq!(result.get(Value::from("profile-key")), Some(&Value::from(1)));
    }

    #[test]
    fn dns_ipv6_is_only_reclaimed_when_the_dns_page_owns_it() {
        let derived = config_with(&[("dns", dns_with_ipv6(true))]);

        let owned = AuthoritativeFields::capture(&derived, &[], derived.clone());
        let restored = owned.enforce(config_with(&[("dns", dns_with_ipv6(false))]));
        assert_eq!(
            restored.get(Value::from("dns")).and_then(|dns| dns.get("ipv6")),
            Some(&Value::from(true)),
            "with the DNS page on, the app's value wins"
        );

        let unowned = AuthoritativeFields::capture(&derived, &[], Mapping::new());
        let left_alone = unowned.enforce(config_with(&[("dns", dns_with_ipv6(false))]));
        assert_eq!(
            left_alone.get(Value::from("dns")).and_then(|dns| dns.get("ipv6")),
            Some(&Value::from(false)),
            "with the DNS page off, an override may set it"
        );
    }

    #[test]
    fn restoring_dns_settings_reinstates_a_removed_dns_block() {
        let derived = config_with(&[("dns", dns_with_ipv6(true))]);
        let authoritative = AuthoritativeFields::capture(&derived, &[], derived.clone());

        let result = authoritative.enforce(Mapping::new());

        assert_eq!(result["dns"], derived["dns"]);
    }
}

#[allow(clippy::expect_used)]
#[cfg(test)]
mod tests {
    use super::{
        AuthoritativeFields, ChainItem, ChainType, Mapping, ScriptOutcome, String, apply_merge_and_script,
        cleanup_proxy_groups, ensure_lan_bind_address, lowercase_config_keys,
    };
    use std::collections::{HashMap, HashSet};
    use std::future::{Ready, ready};
    use std::sync::Arc;

    fn mapping(yaml: &str) -> serde_yaml_ng::Mapping {
        serde_yaml_ng::from_str(yaml).expect("test config should be valid")
    }

    #[test]
    fn loaded_chain_items_keep_their_identity_and_missing_items_use_scoped_defaults() {
        let loaded = Arc::new(ChainItem {
            uid: "custom".into(),
            data: ChainType::Merge(mapping("mode: rule")),
        });
        let profile = super::RenderProfile::new(
            mapping("port: 42"),
            "demo".into(),
            super::RenderChain {
                merge_item: Some(Arc::clone(&loaded)),
                ..Default::default()
            },
        );
        assert!(Arc::ptr_eq(&profile.merge_item, &loaded));
        assert_eq!(profile.profile_name, "demo");
        assert_eq!(profile.config, mapping("port: 42"));
        assert!(profile.script_item.uid.is_empty());
        assert!(matches!(&profile.script_item.data, ChainType::Script(s) if s == super::ITEM_SCRIPT));
        assert_eq!(profile.global_merge.uid, "Merge");
        assert_eq!(profile.global_script.uid, "Script");
        assert!(matches!(profile.rules_item.data, ChainType::Rules(_)));
        assert!(matches!(profile.proxies_item.data, ChainType::Proxies(_)));
        assert!(matches!(profile.groups_item.data, ChainType::Groups(_)));
    }

    #[test]
    fn only_export_quotes_filter_entries_and_escapes_apostrophes() {
        let config = mapping("fake-ip-filter: [a'b.*]\nother: [a'b.*]");
        let runtime = super::mihomo_yaml::serialize(&config).expect("runtime yaml");
        assert_eq!(runtime, "fake-ip-filter:\n- a'b.*\nother:\n- a'b.*\n");
        let export = super::mihomo_yaml::serialize_for_export(&config).expect("export yaml");
        assert_eq!(export, runtime.replacen("a'b.*", "'a''b.*'", 1));
    }

    fn apply_script_fixture(script: String, input: serde_json::Value, _: String) -> Ready<ScriptOutcome> {
        let mut config: Mapping = serde_json::from_value(input).expect("script input should be a mapping");
        config.extend(mapping(script.as_str()));
        ready((Ok(config), vec![]))
    }

    #[tokio::test]
    async fn tun_dns_mode_follows_the_final_fake_ip_config() {
        let native_default = cfg!(target_os = "macos").then_some("native");
        for (enable_tun, saved, merged, expected) in [
            (true, "{}", "tun: {enable: false}", native_default),
            (true, "{}", "dns: {enhanced-mode: FAKE-IP}", native_default),
            (
                true,
                "tun: {dns-mode: ''}",
                "tun: {dns-mode: hijack}",
                native_default.or(Some("")),
            ),
            (true, "{}", "tun: {dns-mode: native}", Some("native")),
            (true, "{}", "tun: {dns-mode: disabled}", Some("disabled")),
            (true, "{}", "tun: {dns-mode: hijack}", Some("hijack")),
            (false, "{}", "tun: {enable: true}", None),
            (true, "{}", "dns: {enable: false}", None),
            (true, "{}", "dns: {enhanced-mode: redir-host}", None),
        ] {
            let profile = super::RenderProfile::new(
                mapping("dns: {enable: true, enhanced-mode: fake-ip}"),
                "dns-mode".into(),
                super::RenderChain {
                    merge_item: Some(Arc::new(ChainItem {
                        uid: "merge".into(),
                        data: ChainType::Merge(mapping(merged)),
                    })),
                    ..Default::default()
                },
            );
            let settings = super::RenderSettings {
                compute_prepend_end: false,
                clash_config: mapping(saved),
                enable_tun,
                enable_builtin: false,
                socks_enabled: false,
                http_enabled: false,
                enable_external_controller: false,
                #[cfg(not(target_os = "windows"))]
                redir_enabled: false,
                #[cfg(target_os = "linux")]
                tproxy_enabled: false,
            };
            let result = super::render(profile, settings, None, apply_script_fixture).await;
            assert_eq!(
                result.config["tun"].get("dns-mode"),
                expected.map(serde_yaml_ng::Value::from).as_ref(),
                "enable_tun={enable_tun}, saved={saved}, merged={merged}"
            );
        }
    }

    #[tokio::test]
    async fn dns_settings_override_only_filled_fields_after_merge_and_script() {
        let profile = mapping(
            "dns: {nameserver: [9.9.9.9], nameserver-policy: {profile.example: 9.9.9.9}}\n\
             hosts: {profile.example: 192.0.2.1}",
        );
        let settings = mapping(
            "dns: {ipv6: true, nameserver: [8.8.8.8], nameserver-policy: {settings.example: 8.8.8.8},\n\
             proxy-server-nameserver: [], fallback: null, listen: '  '}\n\
             hosts: {settings.example: 192.0.2.2}",
        );
        let merge = mapping(
            "dns: {ipv6: false, nameserver-policy: {merge.example: 1.1.1.1}}\n\
             hosts: {merge.example: 192.0.2.3}",
        );
        let script = r#"dns: {ipv6: false, nameserver: ["4.4.4.4"],
                             nameserver-policy: {script.example: "4.4.4.4"},
                             proxy-server-nameserver: ["4.4.4.4"], fallback: ["4.4.4.4"],
                             listen: "127.0.0.1:1053"}
hosts: {script.example: "192.0.2.4"}"#;

        for enabled in [false, true] {
            let (config, dns_settings) = if enabled {
                super::merge_dns_config(profile.clone(), settings.clone())
            } else {
                (profile.clone(), Mapping::new())
            };
            let authoritative = AuthoritativeFields::capture(&config, &[], dns_settings);
            let merge_item = |uid: &str| {
                Arc::new(ChainItem {
                    uid: uid.into(),
                    data: ChainType::Merge(merge.clone()),
                })
            };
            let profile_name = "test-profile";
            let mut keys = HashSet::new();
            let mut logs = HashMap::new();
            let config = apply_merge_and_script(
                config,
                &mut keys,
                &mut logs,
                (
                    merge_item("global-merge"),
                    Arc::new(ChainItem {
                        uid: "global-script".into(),
                        data: ChainType::Script(script.into()),
                    }),
                ),
                profile_name,
                &authoritative,
                &apply_script_fixture,
            )
            .await;
            let config = apply_merge_and_script(
                config,
                &mut keys,
                &mut logs,
                (
                    merge_item("profile-merge"),
                    Arc::new(ChainItem {
                        uid: "profile-script".into(),
                        data: ChainType::Script(script.into()),
                    }),
                ),
                profile_name,
                &authoritative,
                &apply_script_fixture,
            )
            .await;
            let manual = config.clone();
            let result = authoritative.enforce(config);

            let source = if enabled { &settings } else { &manual };
            assert_eq!(result["dns"]["nameserver-policy"], source["dns"]["nameserver-policy"]);
            assert_eq!(result["hosts"], source["hosts"]);
            assert_eq!(result["dns"]["nameserver"], source["dns"]["nameserver"]);
            assert_eq!(result["dns"]["ipv6"], serde_yaml_ng::Value::from(enabled));
            for key in ["proxy-server-nameserver", "fallback", "listen"] {
                assert_eq!(result["dns"][key], manual["dns"][key]);
            }
            if !enabled {
                continue;
            }
            for uid in ["global-merge", "global-script", "profile-merge", "profile-script"] {
                assert!(
                    logs[uid]
                        .iter()
                        .any(|(_, message)| message.contains("dns.nameserver-policy"))
                );
            }
        }
    }

    #[tokio::test]
    async fn manual_overrides_follow_expected_priority() {
        let mut config = mapping(
            r"{global-merge-wins: other, global-script-wins: other, profile-merge-wins: other,
               profile-script-wins: other, nested: {winner: other}, dns: {enable: true}, tun: {enable: true}}",
        );
        let mut exists_keys = lowercase_config_keys(&config).collect();
        config.insert("application-only".into(), true.into());

        let global_merge = Arc::new(ChainItem {
            uid: "Merge".into(),
            data: ChainType::Merge(mapping(
                r"{global-merge-wins: global-merge, global-script-wins: global-merge,
                   profile-merge-wins: global-merge, profile-script-wins: global-merge,
                   nested: {winner: global-merge}, dns: {enable: false}, tun: {enable: false}}",
            )),
        });
        let global_script = Arc::new(ChainItem {
            uid: "Script".into(),
            data: ChainType::Script(
                r"{global-script-wins: global-script, profile-merge-wins: global-script,
                   profile-script-wins: global-script, nested: {winner: global-script}}"
                    .into(),
            ),
        });
        let profile_merge = Arc::new(ChainItem {
            uid: "profile-merge".into(),
            data: ChainType::Merge(mapping(
                r"{profile-merge-wins: profile-merge, profile-script-wins: profile-merge,
                   nested: {winner: profile-merge}}",
            )),
        });
        let profile_script = Arc::new(ChainItem {
            uid: "profile-script".into(),
            data: ChainType::Script(r"{profile-script-wins: profile-script, nested: {winner: profile-script}}".into()),
        });

        let profile_name = "test-profile";
        let authoritative = AuthoritativeFields::capture(&config, &[], Mapping::new());
        let mut logs = HashMap::new();
        let config = apply_merge_and_script(
            config,
            &mut exists_keys,
            &mut logs,
            (global_merge, global_script),
            profile_name,
            &authoritative,
            &apply_script_fixture,
        )
        .await;
        let config = apply_merge_and_script(
            config,
            &mut exists_keys,
            &mut logs,
            (profile_merge, profile_script),
            profile_name,
            &authoritative,
            &apply_script_fixture,
        )
        .await;

        let string_value = |key| config.get(key).and_then(serde_yaml_ng::Value::as_str);
        assert_eq!(string_value("global-merge-wins"), Some("global-merge"));
        assert_eq!(string_value("global-script-wins"), Some("global-script"));
        assert_eq!(string_value("profile-merge-wins"), Some("profile-merge"));
        assert_eq!(string_value("profile-script-wins"), Some("profile-script"));
        assert_eq!(
            config
                .get("nested")
                .and_then(|value| value.get("winner"))
                .and_then(serde_yaml_ng::Value::as_str),
            Some("profile-script")
        );
        assert!(!exists_keys.contains("application-only"));
    }

    #[test]
    fn control_plane_survives_manual_overrides() {
        let app_config = mapping(
            r#"{external-controller: "",
                external-controller-cors: {allow-origins: ["app-only"]},
                mixed-port: 7890, socks-port: 7891, secret: "app-secret", mode: rule, allow-lan: false,
                log-level: info, ipv6: false, unified-delay: true,
                dns: {proxy-server-nameserver: ["1.1.1.1"]}}"#,
        );
        let snapshot = super::snapshot_control_plane(&app_config);

        let hijacked = mapping(
            r#"{external-controller: "0.0.0.0:9090",
                external-controller-cors: {allow-origins: ["*"]},
                mixed-port: 1080, socks-port: 1080, secret: "hijacked", mode: global, allow-lan: true,
                log-level: debug, ipv6: true, unified-delay: false,
                dns: {proxy-server-nameserver: ["8.8.8.8"]}}"#,
        );

        let result = super::enforce_control_plane(hijacked, snapshot);

        let as_str = |key| result.get(key).and_then(serde_yaml_ng::Value::as_str);
        assert_eq!(as_str("external-controller"), Some(""));
        assert_eq!(
            result.get("mixed-port").and_then(serde_yaml_ng::Value::as_u64),
            Some(7890)
        );
        assert_eq!(
            result.get("socks-port").and_then(serde_yaml_ng::Value::as_u64),
            Some(7891)
        );
        assert_eq!(
            result
                .get("external-controller-cors")
                .and_then(|value| value.get("allow-origins"))
                .and_then(serde_yaml_ng::Value::as_sequence)
                .and_then(|seq| seq.first())
                .and_then(serde_yaml_ng::Value::as_str),
            Some("app-only")
        );
        assert_eq!(as_str("secret"), Some("app-secret"));
        assert_eq!(as_str("mode"), Some("rule"));
        assert_eq!(
            result.get("allow-lan").and_then(serde_yaml_ng::Value::as_bool),
            Some(false)
        );
        assert_eq!(as_str("log-level"), Some("info"));
        assert_eq!(result.get("ipv6").and_then(serde_yaml_ng::Value::as_bool), Some(false));
        assert_eq!(
            result.get("unified-delay").and_then(serde_yaml_ng::Value::as_bool),
            Some(true)
        );

        assert_eq!(
            result
                .get("dns")
                .and_then(|value| value.get("proxy-server-nameserver"))
                .and_then(serde_yaml_ng::Value::as_sequence)
                .and_then(|seq| seq.first())
                .and_then(serde_yaml_ng::Value::as_str),
            Some("8.8.8.8")
        );
    }

    #[test]
    fn lan_bind_address_loopback_is_widened() {
        for bind_address in [
            "localhost",
            "127.0.0.1",
            "127.0.0.2",
            "127.1",
            "::1",
            "[::1]",
            "0:0:0:0:0:0:0:1",
        ] {
            let result = ensure_lan_bind_address(mapping(&format!(
                r#"{{allow-lan: true, bind-address: "{bind_address}"}}"#
            )));

            assert_eq!(
                result.get("bind-address").and_then(serde_yaml_ng::Value::as_str),
                Some("*"),
                "bind-address {bind_address} should be widened"
            );
        }
    }

    #[test]
    fn lan_bind_address_preserves_custom_or_disabled() {
        let custom = ensure_lan_bind_address(mapping(r#"{allow-lan: true, bind-address: "192.168.1.2"}"#));
        assert_eq!(
            custom.get("bind-address").and_then(serde_yaml_ng::Value::as_str),
            Some("192.168.1.2")
        );

        let disabled = ensure_lan_bind_address(mapping(r#"{allow-lan: false, bind-address: "127.0.0.1"}"#));
        assert_eq!(
            disabled.get("bind-address").and_then(serde_yaml_ng::Value::as_str),
            Some("127.0.0.1")
        );
    }

    #[test]
    fn control_plane_removes_reenabled_disabled_port() {
        let app_config = mapping(r"{mixed-port: 7890, mode: rule}");
        let snapshot = super::snapshot_control_plane(&app_config);

        let hijacked = mapping(r"{mixed-port: 7890, mode: rule, socks-port: 1080}");
        let result = super::enforce_control_plane(hijacked, snapshot);

        assert!(!result.contains_key("socks-port"));
        assert_eq!(
            result.get("mixed-port").and_then(serde_yaml_ng::Value::as_u64),
            Some(7890)
        );
    }

    #[test]
    fn empty_dns_settings_leave_inherited_fields_overridable() {
        let app_config = mapping(r#"{dns: {ipv6: false, proxy-server-nameserver: ["1.1.1.1"]}}"#);
        let (config, dns_settings) =
            super::merge_dns_config(app_config, mapping("dns: {ipv6: false, proxy-server-nameserver: []}"));
        let authoritative = AuthoritativeFields::capture(&config, &[], dns_settings);

        let hijacked = mapping(r#"{dns: {ipv6: true, proxy-server-nameserver: ["8.8.8.8"]}}"#);
        let result = authoritative.enforce(hijacked);

        assert_eq!(
            result
                .get("dns")
                .and_then(|value| value.get("ipv6"))
                .and_then(serde_yaml_ng::Value::as_bool),
            Some(true)
        );
        assert_eq!(
            result
                .get("dns")
                .and_then(|value| value.get("proxy-server-nameserver"))
                .and_then(serde_yaml_ng::Value::as_sequence)
                .and_then(|seq| seq.first())
                .and_then(serde_yaml_ng::Value::as_str),
            Some("8.8.8.8")
        );
    }

    #[test]
    fn snapshot_control_plane_skips_absent_keys() {
        let app_config = mapping(r"{mode: rule, mixed-port: 7890}");
        let snapshot = super::snapshot_control_plane(&app_config);
        assert!(snapshot.contains_key("mode"));
        assert!(snapshot.contains_key("mixed-port"));
        assert!(!snapshot.contains_key("secret"));
        assert!(!snapshot.contains_key("allow-lan"));
    }

    #[test]
    fn tunnels_only_resolve_named_proxies_groups_and_two_builtins() {
        let mut config = mapping(
            "proxies: [{name: node}, scalar]\n\
             proxy-groups: [{name: group}]\n\
             tunnels: [{proxy: PASS, port: 123, network: tcp}, {proxy: group}, {proxy: scalar},\n\
                       {proxy: node}, {proxy: DIRECT}, {proxy: REJECT}, {proxy: 5}]",
        );
        super::sanitize_tunnels_proxy(&mut config);
        let tunnels = &config["tunnels"];
        assert_eq!(
            serde_yaml_ng::to_string(&tunnels[0]).expect("tunnel"),
            "network: tcp\nport: 123\n"
        );
        assert_eq!(tunnels[1]["proxy"], "group");
        assert!(tunnels[2].get("proxy").is_none());
        assert_eq!(tunnels[3]["proxy"], "node");
        assert_eq!(tunnels[4]["proxy"], "DIRECT");
        assert_eq!(tunnels[5]["proxy"], "REJECT");
        assert_eq!(tunnels[6]["proxy"], 5);
    }

    #[test]
    fn remove_missing_proxies_from_groups() {
        let config_str = r#"
proxies:
  - name: "alive-node"
    type: ss
proxy-groups:
  - name: "manual"
    type: select
    proxies:
      - "alive-node"
      - "missing-node"
      - "DIRECT"
  - name: "nested"
    type: select
    proxies:
      - "manual"
      - "ghost"
"#;

        let mut config: serde_yaml_ng::Mapping =
            serde_yaml_ng::from_str(config_str).expect("Failed to parse test yaml");
        config = cleanup_proxy_groups(config);

        let groups = config
            .get("proxy-groups")
            .and_then(|v| v.as_sequence())
            .cloned()
            .expect("proxy-groups should be a sequence");

        let manual_group = groups
            .iter()
            .find(|group| group.get("name").and_then(serde_yaml_ng::Value::as_str) == Some("manual"))
            .and_then(|group| group.as_mapping())
            .expect("manual group should exist");

        let manual_proxies = manual_group
            .get("proxies")
            .and_then(|v| v.as_sequence())
            .expect("manual proxies should be a sequence");

        assert_eq!(manual_proxies.len(), 2);
        assert!(manual_proxies.iter().any(|p| p.as_str() == Some("alive-node")));
        assert!(manual_proxies.iter().any(|p| p.as_str() == Some("DIRECT")));

        let nested_group = groups
            .iter()
            .find(|group| group.get("name").and_then(serde_yaml_ng::Value::as_str) == Some("nested"))
            .and_then(|group| group.as_mapping())
            .expect("nested group should exist");

        let nested_proxies = nested_group
            .get("proxies")
            .and_then(|v| v.as_sequence())
            .expect("nested proxies should be a sequence");

        assert_eq!(nested_proxies.len(), 1);
        assert_eq!(nested_proxies[0].as_str(), Some("manual"));
    }

    #[test]
    fn keep_provider_backed_groups_intact() {
        let config_str = r#"
proxy-providers:
  providerA:
    type: http
    url: https://example.com
    path: ./providerA.yaml
proxies: []
proxy-groups:
  - name: "manual"
    type: select
    use:
      - "providerA"
      - "ghostProvider"
    proxies:
      - "dynamic-node"
      - "DIRECT"
"#;

        let mut config: serde_yaml_ng::Mapping =
            serde_yaml_ng::from_str(config_str).expect("Failed to parse test yaml");
        config = cleanup_proxy_groups(config);

        let groups = config
            .get("proxy-groups")
            .and_then(|v| v.as_sequence())
            .cloned()
            .expect("proxy-groups should be a sequence");

        let manual_group = groups
            .iter()
            .find(|group| group.get("name").and_then(serde_yaml_ng::Value::as_str) == Some("manual"))
            .and_then(|group| group.as_mapping())
            .expect("manual group should exist");

        let uses = manual_group
            .get("use")
            .and_then(|v| v.as_sequence())
            .expect("use should be a sequence");
        assert_eq!(uses.len(), 1);
        assert_eq!(uses[0].as_str(), Some("providerA"));

        let proxies = manual_group
            .get("proxies")
            .and_then(|v| v.as_sequence())
            .expect("proxies should be a sequence");
        assert_eq!(proxies.len(), 2);
        assert!(proxies.iter().any(|p| p.as_str() == Some("dynamic-node")));
        assert!(proxies.iter().any(|p| p.as_str() == Some("DIRECT")));
    }

    #[test]
    fn prune_invalid_provider_and_proxies_without_provider() {
        let config_str = r#"
proxy-groups:
  - name: "manual"
    type: select
    use:
      - "ghost-provider"
    proxies:
      - "ghost-node"
      - "DIRECT"
"#;

        let mut config: serde_yaml_ng::Mapping =
            serde_yaml_ng::from_str(config_str).expect("Failed to parse test yaml");
        config = cleanup_proxy_groups(config);

        let groups = config
            .get("proxy-groups")
            .and_then(|v| v.as_sequence())
            .cloned()
            .expect("proxy-groups should be a sequence");

        let manual_group = groups
            .iter()
            .find(|group| group.get("name").and_then(serde_yaml_ng::Value::as_str) == Some("manual"))
            .and_then(|group| group.as_mapping())
            .expect("manual group should exist");

        let uses = manual_group
            .get("use")
            .and_then(|v| v.as_sequence())
            .expect("use should be a sequence");
        assert_eq!(uses.len(), 0);

        let proxies = manual_group
            .get("proxies")
            .and_then(|v| v.as_sequence())
            .expect("proxies should be a sequence");
        assert_eq!(proxies.len(), 1);
        assert_eq!(proxies[0].as_str(), Some("DIRECT"));
    }
}
