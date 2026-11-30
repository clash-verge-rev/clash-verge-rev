mod deep_link;
mod error;

pub use deep_link::{SubscriptionLink, decode_subscription_link};
pub use error::SubscriptionError;

use http::HeaderMap;
use percent_encoding::percent_decode_str;
use serde_yaml_ng::Mapping;
use url::Url;

pub struct SubscriptionDocument<'a> {
    pub body: &'a str,
    pub filename: Option<String>,
    pub usage: Option<SubscriptionUsage>,
    pub update_interval_minutes: Option<u64>,
    pub home: Option<String>,
}

pub struct SubscriptionUsage {
    pub upload: u64,
    pub download: u64,
    pub total: u64,
    pub expire: u64,
}

pub fn decode_subscription<'a>(
    url: &Url,
    headers: &HeaderMap,
    body: &'a str,
) -> Result<SubscriptionDocument<'a>, SubscriptionError> {
    let body = body.trim_start_matches('\u{feff}');
    let yaml = serde_yaml_ng::from_str::<Mapping>(body).map_err(SubscriptionError::InvalidYaml)?;

    if !yaml.contains_key("proxies") && !yaml.contains_key("proxy-providers") {
        return Err(SubscriptionError::MissingProviders);
    }

    let usage = headers.iter().find_map(|(name, value)| {
        let prefix = name.as_str().strip_suffix("subscription-userinfo")?;
        if !prefix.is_empty() && !prefix.ends_with('-') {
            return None;
        }

        let value = value.to_str().unwrap_or("");
        Some(SubscriptionUsage {
            upload: find_field(value, "upload", |field| field.parse().ok()).unwrap_or(0),
            download: find_field(value, "download", |field| field.parse().ok()).unwrap_or(0),
            total: find_field(value, "total", |field| field.parse().ok()).unwrap_or(0),
            expire: find_field(value, "expire", |field| field.parse().ok()).unwrap_or(0),
        })
    });
    let update_interval_minutes = headers.get("profile-update-interval").and_then(|value| {
        let hours = value.to_str().ok()?.parse::<u64>().ok()?;
        hours.checked_mul(60)
    });
    let home = headers
        .get("profile-web-page-url")
        .and_then(|value| value.to_str().ok())
        .and_then(normalize_profile_home_url);

    Ok(SubscriptionDocument {
        body,
        filename: subscription_filename(url, headers),
        usage,
        update_interval_minutes,
        home,
    })
}

fn subscription_filename(url: &Url, headers: &HeaderMap) -> Option<String> {
    if let Some(value) = headers.get("content-disposition") {
        let disposition = format!("{value:?}");
        let disposition = disposition.trim_matches('"');
        if let Some(encoded) = find_field(disposition, "filename*", Some)
            && let Ok(decoded) = percent_decode_str(encoded).decode_utf8()
            && let Some(filename) = decoded.split("''").last()
            && !filename.trim().is_empty()
        {
            return Some(filename.to_owned());
        }
        if let Some(filename) = find_field(disposition, "filename", Some).map(|name| name.trim_matches('"'))
            && !filename.trim().is_empty()
        {
            return Some(filename.to_owned());
        }
    }

    let url = url.as_str();
    let path = url.split_once('?').map_or(url, |(path, _)| path);
    let filename = path.rsplit_once('/').map_or(path, |(_, filename)| filename);
    let filename = percent_decode_str(filename).decode_utf8_lossy();
    if filename.trim().is_empty() {
        return None;
    }
    Some(filename.into_owned())
}

pub fn normalize_profile_home_url(raw: &str) -> Option<String> {
    let url = Url::parse(raw.trim()).ok()?;

    if !matches!(url.scheme(), "http" | "https") {
        return None;
    }

    url.host_str()?;
    Some(url.as_str().into())
}

fn find_field<'a, T>(target: &'a str, key: &str, mut parse: impl FnMut(&'a str) -> Option<T>) -> Option<T> {
    target.split(';').map(str::trim).find_map(|s| {
        let (name, value) = s.split_once('=')?;
        if name != key {
            return None;
        }

        parse(value)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use http::HeaderValue;

    #[test]
    fn decodes_metadata_and_preserves_provider_only_yaml() -> Result<(), Box<dyn std::error::Error>> {
        let url = Url::parse("https://example.com/fallback.yaml")?;
        let mut headers = HeaderMap::new();
        headers.insert(
            "content-disposition",
            HeaderValue::from_static("attachment; filename*=UTF-8''My%20Profile.yaml; filename=fallback.yaml"),
        );
        headers.insert(
            "x-amz-meta-subscription-userinfo",
            HeaderValue::from_static("upload=1; download=2; total=3; expire=4"),
        );
        headers.insert("profile-update-interval", HeaderValue::from_static("2"));
        headers.insert(
            "profile-web-page-url",
            HeaderValue::from_static(" https://example.com "),
        );
        let yaml = "# keep this comment\nproxy-providers: {}\n";
        let body = format!("\u{feff}{yaml}");

        let document = decode_subscription(&url, &headers, &body)?;
        assert_eq!(document.body, yaml);
        assert_eq!(document.filename.as_deref(), Some("My Profile.yaml"));
        assert_eq!(document.update_interval_minutes, Some(120));
        assert_eq!(document.home.as_deref(), Some("https://example.com/"));
        let usage = document.usage.ok_or("missing subscription usage")?;
        assert_eq!((usage.upload, usage.download, usage.total, usage.expire), (1, 2, 3, 4));
        Ok(())
    }

    #[test]
    fn falls_back_when_suggested_filename_is_invalid_or_empty() -> Result<(), Box<dyn std::error::Error>> {
        let url = Url::parse("https://example.com/url.yaml?token=value")?;
        let root_url = Url::parse("https://example.com/")?;
        for (disposition, url, expected) in [
            (
                "attachment; filename*=UTF-8''%FF; filename=valid.yaml",
                &url,
                Some("valid.yaml"),
            ),
            (
                "attachment; filename*=UTF-8''; filename=valid.yaml",
                &url,
                Some("valid.yaml"),
            ),
            ("attachment; filename*=UTF-8''%FF", &url, Some("url.yaml")),
            ("attachment; filename=", &root_url, None),
        ] {
            let mut headers = HeaderMap::new();
            headers.insert("content-disposition", HeaderValue::from_static(disposition));
            let document = decode_subscription(url, &headers, "proxies: []")?;
            assert_eq!(document.filename.as_deref(), expected);
        }
        Ok(())
    }

    #[test]
    fn ignores_overflowing_server_interval() -> Result<(), Box<dyn std::error::Error>> {
        let url = Url::parse("https://example.com/My%20Profile.yaml?token=value")?;
        let mut headers = HeaderMap::new();
        headers.insert("profile-update-interval", HeaderValue::from_str(&u64::MAX.to_string())?);

        let document = decode_subscription(&url, &headers, "proxies: []")?;
        assert_eq!(document.update_interval_minutes, None);
        assert_eq!(document.filename.as_deref(), Some("My Profile.yaml"));
        Ok(())
    }
}
