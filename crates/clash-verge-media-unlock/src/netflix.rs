use std::time::Duration;

use reqwest::{Client, Response, StatusCode, Url};
use serde::Deserialize;

use clash_verge_logging::{Type, logging};

use crate::utils::extract_quoted_field;

use super::UnlockItem;

pub(crate) const NETFLIX_NAME: &str = "Netflix";

const TIMEOUT: Duration = Duration::from_secs(30);

#[derive(Deserialize)]
struct FastResponse {
    client: Option<FastClient>,
    #[serde(default)]
    targets: Vec<FastTarget>,
}

#[derive(Deserialize)]
struct FastClient {
    location: FastLocation,
}

#[derive(Deserialize)]
struct FastTarget {
    location: FastLocation,
}

#[derive(Deserialize)]
struct FastLocation {
    country: String,
}

fn item(status: impl Into<String>) -> UnlockItem {
    UnlockItem::checked(NETFLIX_NAME, status, None)
}

pub(super) async fn check_netflix(client: &Client) -> UnlockItem {
    let (r1, r2) = tokio::join!(check_title(client, "81280792"), check_title(client, "70143836"));

    let (Ok((status1, region1)), Ok((status2, region2))) = (r1, r2) else {
        return check_netflix_cdn(client).await;
    };

    if status1 == StatusCode::NOT_FOUND && status2 == StatusCode::NOT_FOUND {
        return item("Originals Only");
    }

    if status1 == StatusCode::FORBIDDEN || status2 == StatusCode::FORBIDDEN {
        let cdn = check_netflix_cdn(client).await;
        if cdn.status.starts_with("No") {
            return cdn;
        }
        return item("No");
    }

    if [status1, status2]
        .iter()
        .any(|s| matches!(*s, StatusCode::OK | StatusCode::MOVED_PERMANENTLY))
    {
        if let Some(region) = region1.or(region2) {
            return UnlockItem::checked_region(NETFLIX_NAME, "Yes", &region);
        }
        return check_region(client).await;
    }

    item(format!("Failed (状态码: {status1}_{status2})"))
}

async fn check_title(client: &Client, id: &str) -> reqwest::Result<(StatusCode, Option<String>)> {
    client
        .get(format!("https://www.netflix.com/title/{id}"))
        .timeout(TIMEOUT)
        .send()
        .await
        .map(|res| {
            let status = res.status();
            let region = matches!(status, StatusCode::OK | StatusCode::MOVED_PERMANENTLY)
                .then(|| extract_region_from_response(&res))
                .flatten();
            (status, region)
        })
}

async fn check_region(client: &Client) -> UnlockItem {
    let response = match client
        .get("https://www.netflix.com/title/80018499")
        .timeout(TIMEOUT)
        .send()
        .await
    {
        Ok(res) => res,
        Err(e) => {
            logging!(error, Type::Network, "获取 Netflix 区域信息失败: {e}");
            return item("Yes (但无法获取区域)");
        }
    };

    if let Some(region) = extract_region_from_response(&response) {
        return UnlockItem::checked_region(NETFLIX_NAME, "Yes", &region);
    }

    let body = response.text().await.unwrap_or_default();
    let region = extract_region_from_body(&body).unwrap_or_else(|| "US".to_string());

    UnlockItem::checked_region(NETFLIX_NAME, "Yes", &region)
}

fn extract_region_from_response(response: &Response) -> Option<String> {
    response
        .headers()
        .get("location")
        .and_then(|v| v.to_str().ok())
        .and_then(extract_region_from_location)
        .or_else(|| extract_region_from_url(response.url()))
}

fn extract_region_from_location(location: &str) -> Option<String> {
    if let Ok(url) = Url::parse(location) {
        return extract_region_from_url(&url);
    }

    let mut segments = location.trim_start_matches('/').split('/');
    let first = segments.next()?;
    if segments.next() != Some("title") {
        return None;
    }

    parse_locale_country(first)
}

fn extract_region_from_url(url: &Url) -> Option<String> {
    let mut segments = url.path_segments()?;
    let first = segments.next()?;
    if segments.next() != Some("title") {
        return None;
    }

    parse_locale_country(first)
}

fn extract_region_from_body(body: &str) -> Option<String> {
    let (_, rest) = body.split_once(r#""requestCountry""#)?;
    let code = extract_quoted_field(rest, "id")?.to_ascii_uppercase();
    rust_iso3166::from_alpha2(&code).map(|_| code)
}

fn parse_locale_country(segment: &str) -> Option<String> {
    let code = segment.split('-').next()?.to_ascii_uppercase();
    rust_iso3166::from_alpha2(&code).map(|_| code)
}

fn extract_fast_country(data: &FastResponse) -> Option<&str> {
    if data.targets.is_empty() {
        return None;
    }

    data.client
        .as_ref()
        .map(|client| client.location.country.as_str())
        .filter(|country| !country.is_empty())
        .or_else(|| {
            data.targets
                .first()
                .map(|target| target.location.country.as_str())
                .filter(|country| !country.is_empty())
        })
}

async fn check_netflix_cdn(client: &Client) -> UnlockItem {
    let response = match client
        .get("https://api.fast.com/netflix/speedtest/v2?https=true&token=YXNkZmFzZGxmbnNkYWZoYXNkZmhrYWxm&urlCount=5")
        .timeout(TIMEOUT)
        .send()
        .await
    {
        Ok(res) => res,
        Err(e) => {
            logging!(error, Type::Network, "Fast.com API 请求失败: {e}");
            return item("Failed (CDN API)");
        }
    };

    if response.status() == StatusCode::FORBIDDEN {
        return item("No (IP Banned By Netflix)");
    }

    match response.json::<FastResponse>().await {
        Ok(data) => extract_fast_country(&data).map_or_else(
            || item("Unknown"),
            |country| UnlockItem::checked_region(NETFLIX_NAME, "Yes", country),
        ),
        Err(e) => {
            logging!(error, Type::Network, "解析 Fast.com API 响应失败: {e}");
            item("Failed (解析错误)")
        }
    }
}

#[cfg(test)]
mod tests {
    use reqwest::Url;

    use super::{FastResponse, extract_fast_country, extract_region_from_body, extract_region_from_url};

    #[test]
    fn prefers_fast_client_country_over_first_target() -> Result<(), serde_json::Error> {
        let payload = r#"{
            "client": { "location": { "country": "SG" } },
            "targets": [
                { "location": { "country": "PH" } },
                { "location": { "country": "SG" } }
            ]
        }"#;
        let parsed: FastResponse = serde_json::from_str(payload)?;
        assert_eq!(extract_fast_country(&parsed), Some("SG"));
        Ok(())
    }

    #[test]
    fn extracts_region_from_redirected_title_urls() -> Result<(), Box<dyn std::error::Error>> {
        let sg = Url::parse("https://www.netflix.com/sg/title/81280792")?;
        let hk_locale = Url::parse("https://www.netflix.com/hk-zh/title/81280792")?;
        let us_root = Url::parse("https://www.netflix.com/title/81280792")?;

        assert_eq!(extract_region_from_url(&sg).as_deref(), Some("SG"));
        assert_eq!(extract_region_from_url(&hk_locale).as_deref(), Some("HK"));
        assert_eq!(extract_region_from_url(&us_root), None);
        Ok(())
    }

    #[test]
    fn extracts_request_country_from_html_payload() {
        let html = r#"<script>netflix.reactContext = {"models":{"signupContext":{"data":{"requestCountry":{"supportedLocales":["en","es"],"id":"US","status":"ALLOW"}}}}};</script>"#;
        assert_eq!(extract_region_from_body(html).as_deref(), Some("US"));
    }
}
