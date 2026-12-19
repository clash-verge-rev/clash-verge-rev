mod error;

pub use error::DnsPolicyError;
use serde::{Deserialize, Serialize};
use serde_yaml_ng::{Mapping, Value};
use sha2::{Digest as _, Sha256};
use tristr::alias::String;

const PROVIDER_DNS_FIELDS: [&str; 3] = [
    "proxy-server-nameserver",
    "proxy-server-nameserver-policy",
    "nameserver-policy",
];

pub fn dns_override_source(profile_uid: &str, config: &Mapping) -> Result<Option<String>, DnsPolicyError> {
    let Some(dns) = config.get("dns").and_then(Value::as_mapping) else {
        return Ok(None);
    };
    let mut fields = serde_json::Map::new();
    for key in PROVIDER_DNS_FIELDS {
        let Some(value) = dns.get(key) else { continue };
        let nonempty = match value {
            Value::Sequence(values) => !values.is_empty(),
            Value::Mapping(values) => !values.is_empty(),
            Value::String(value) => !value.trim().is_empty(),
            _ => false,
        };
        if nonempty {
            fields.insert(key.into(), serde_json::to_value(value)?);
        }
    }
    if fields.is_empty() {
        return Ok(None);
    }

    // Persisted confirmations depend on this exact byte sequence.
    let mut canonical = serde_json::Value::Object(fields);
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

#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize, Serialize, specta::Type)]
pub struct ProfileDnsSettings {
    pub enabled: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub confirmation: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SettingsOrigin {
    Explicit,
    Inherited,
}

#[derive(Debug)]
pub struct ConfirmationRequired {
    pub source: String,
}

fn unconfirmed<'a>(source: Option<&'a String>, confirmation: Option<&String>) -> Option<&'a String> {
    source.filter(|source| Some(*source) != confirmation)
}

impl ProfileDnsSettings {
    pub fn request(
        enabled: bool,
        source: Option<String>,
        confirmation: Option<String>,
    ) -> Result<Self, ConfirmationRequired> {
        if !enabled {
            return Ok(Self::default());
        }
        if let Some(source) = unconfirmed(source.as_ref(), confirmation.as_ref()) {
            return Err(ConfirmationRequired { source: source.clone() });
        }
        Ok(Self {
            enabled,
            confirmation: source,
        })
    }
}

#[derive(Debug, Clone)]
pub struct DnsOverrideState {
    profile_uid: String,
    source: Option<String>,
    requested: ProfileDnsSettings,
}

impl DnsOverrideState {
    pub fn new(profile_uid: &str, source: Option<String>, requested: ProfileDnsSettings) -> Self {
        Self {
            profile_uid: profile_uid.into(),
            source,
            requested,
        }
    }

    pub fn profile_uid(&self) -> &str {
        &self.profile_uid
    }

    pub fn into_source(self) -> Option<String> {
        self.source
    }

    pub fn enabled(&self) -> bool {
        self.requested.enabled && !self.auto_disabled()
    }

    pub fn auto_disabled(&self) -> bool {
        self.requested.enabled && unconfirmed(self.source.as_ref(), self.requested.confirmation.as_ref()).is_some()
    }

    pub fn reconcile(&self, current: &ProfileDnsSettings, origin: SettingsOrigin) -> Option<ProfileDnsSettings> {
        // A later settings write must not be overwritten by an earlier runtime generation.
        if self.profile_uid.is_empty() || current != &self.requested {
            return None;
        }
        let clear_confirmation = current.confirmation.is_some() && self.source != current.confirmation;
        if origin == SettingsOrigin::Explicit && !self.auto_disabled() && !clear_confirmation {
            return None;
        }
        Some(ProfileDnsSettings {
            enabled: self.enabled(),
            confirmation: if clear_confirmation {
                None
            } else {
                current.confirmation.clone()
            },
        })
    }
}

#[cfg(test)]
#[allow(clippy::expect_used, clippy::unwrap_used, reason = "tests assert by panicking")]
mod tests;
