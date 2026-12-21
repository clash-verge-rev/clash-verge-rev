use anyhow::{Context as _, Result, ensure};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use ipnet::IpNet;
use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};

pub(crate) const OUTBOUND: &str = "verge-tailscale";
const DEVICE_RANGES: [&str; 2] = ["100.64.0.0/10", "fd7a:115c:a1e0::/48"];

#[derive(Clone, Copy, Default, Deserialize, Serialize, PartialEq, Eq, specta::Type)]
#[serde(rename_all = "lowercase")]
pub enum TailscaleExitMode {
    #[default]
    Off,
    Fallback,
    All,
}

const fn allow_lan_by_default() -> bool {
    true
}

#[derive(Clone, Default, Deserialize, Serialize, specta::Type)]
#[serde(default)]
pub struct TailscaleSettings {
    pub enabled: bool,
    pub hostname: String,
    pub control_url: String,
    pub magic_dns: String,
    pub default_ranges: bool,
    pub routes: Vec<String>,
    pub accept_routes: bool,
    pub exit_node_mode: TailscaleExitMode,
    pub exit_node: String,
    #[serde(default = "allow_lan_by_default")]
    pub exit_node_allow_lan_access: bool,
    // Enrollment is a write-only operation. Subsequent starts use tsnet's state.
    #[serde(skip_serializing)]
    pub auth_key: Option<String>,
    // Scope Mihomo log messages to a save without changing the tsnet identity.
    #[serde(skip_serializing)]
    pub session_id: Option<u32>,
}

impl std::fmt::Debug for TailscaleSettings {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TailscaleSettings")
            .field("enabled", &self.enabled)
            .finish_non_exhaustive()
    }
}

fn valid_label(label: &str) -> bool {
    (1..=63).contains(&label.len())
        && !label.starts_with('-')
        && !label.ends_with('-')
        && label.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
}

impl TailscaleSettings {
    pub(crate) fn outbound(&self) -> String {
        self.session_id
            .map_or_else(|| OUTBOUND.to_owned(), |id| format!("{OUTBOUND}-{id}"))
    }

    pub(crate) fn enrollment_key(&self) -> Option<&str> {
        self.auth_key.as_deref().filter(|key| self.enabled && !key.is_empty())
    }

    pub(crate) fn enrollment_yaml(&self, mut config: serde_yaml_ng::Value) -> Result<String> {
        let key = self.enrollment_key().context("Missing Tailscale auth key")?;
        let outbound = self.outbound();
        let Some(proxy) = config
            .get_mut("proxies")
            .and_then(serde_yaml_ng::Value::as_sequence_mut)
            .and_then(|proxies| {
                proxies
                    .iter_mut()
                    .find(|p| p.get("name").and_then(serde_yaml_ng::Value::as_str) == Some(outbound.as_str()))
            })
            .and_then(serde_yaml_ng::Value::as_mapping_mut)
            .filter(|proxy| {
                proxy.get("state-dir").and_then(serde_yaml_ng::Value::as_str) == Some(self.state_dir().as_str())
            })
        else {
            anyhow::bail!("Missing Tailscale enrollment target");
        };
        proxy.insert("auth-key".into(), key.into());
        Ok(super::mihomo_yaml::serialize(&config)?)
    }

    pub(crate) fn networks(&self) -> Result<Vec<IpNet>> {
        ensure!(valid_label(&self.hostname), "Invalid Tailscale device name");
        if self.exit_node_mode != TailscaleExitMode::Off {
            ensure!(
                self.exit_node == "auto:any"
                    || self
                        .exit_node
                        .parse::<std::net::IpAddr>()
                        .is_ok_and(|ip| { !ip.is_unspecified() && !ip.is_loopback() && !ip.is_multicast() }),
                "Enter an exit node IP address or auto:any"
            );
        }
        if !self.control_url.is_empty() {
            let url = reqwest::Url::parse(&self.control_url)?;
            ensure!(
                matches!(url.scheme(), "https" | "http")
                    && url.has_host()
                    && url.username().is_empty()
                    && url.password().is_none()
                    && url.query().is_none()
                    && url.fragment().is_none(),
                "Invalid Tailscale control URL"
            );
        }
        let domain = &self.magic_dns;
        ensure!(
            domain.is_empty()
                || (domain.len() <= 253
                    && domain.contains('.')
                    && domain.split('.').all(valid_label)
                    && !domain.eq_ignore_ascii_case("ts.net")
                    && domain.parse::<std::net::IpAddr>().is_err()),
            "Enter the full MagicDNS suffix of your own network"
        );
        let mut networks = Vec::new();
        for route in DEVICE_RANGES
            .into_iter()
            .filter(|_| self.default_ranges)
            .chain(self.routes.iter().map(String::as_str))
        {
            let net: IpNet = route.parse()?;
            ensure!(
                net.prefix_len() != 0 && net.network() == net.addr(),
                "Invalid Tailscale network: {route}"
            );
            if !networks.contains(&net) {
                networks.push(net);
            }
        }
        ensure!(
            !networks.is_empty() || !domain.is_empty() || self.exit_node_mode != TailscaleExitMode::Off,
            "Specify a Tailscale network or MagicDNS suffix"
        );
        Ok(networks)
    }

    pub(crate) fn state_dir(&self) -> String {
        // Do not share a node identity between different control servers.
        let identity = Sha256::digest(format!("{}\n{}", self.control_url.trim_end_matches('/'), self.hostname));
        format!("./verge-tailscale/{}", URL_SAFE_NO_PAD.encode(identity))
    }
}
