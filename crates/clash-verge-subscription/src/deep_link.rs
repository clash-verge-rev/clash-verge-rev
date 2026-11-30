use percent_encoding::percent_decode_str;
use std::borrow::Cow;
use url::Url;

pub struct SubscriptionLink<'a> {
    pub url: Cow<'a, str>,
    pub name: Option<Cow<'a, str>>,
}

pub fn decode_subscription_link(link: &Url) -> Option<SubscriptionLink<'_>> {
    if !matches!(link.scheme(), "clash" | "clash-verge") {
        return None;
    }

    // The embedded URL can contain unescaped query separators of its own.
    let raw_url = link.query()?.split_once("url=")?.1.trim();
    let name = link.query_pairs().find(|(key, _)| key == "name").map(|(_, name)| name);
    Some(SubscriptionLink {
        url: decode_subscription_url(raw_url),
        name,
    })
}

fn decode_subscription_url(raw_url: &str) -> Cow<'_, str> {
    let mut candidate = Cow::Borrowed(raw_url);
    if Url::parse(raw_url).is_ok() {
        return candidate;
    }

    for _ in 0..2 {
        let decoded = percent_decode_str(&candidate).decode_utf8_lossy();
        if decoded == candidate {
            break;
        }
        candidate = Cow::Owned(decoded.into_owned());
        if Url::parse(&candidate).is_ok() {
            break;
        }
    }
    candidate
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preserves_nested_query_separators_and_decodes_wrapped_links() -> Result<(), url::ParseError> {
        let plain = Url::parse("clash://install-config?name=Work%20VPN&url=https://example.invalid/sub?a=1&b=2")?;
        let link = decode_subscription_link(&plain).expect("plain subscription link");
        assert_eq!(link.name.as_deref(), Some("Work VPN"));
        assert!(matches!(link.url, Cow::Borrowed("https://example.invalid/sub?a=1&b=2")));

        let encoded = Url::parse("clash-verge://install-config?url=https%253A%252F%252Fexample.invalid%252Fsub")?;
        let link = decode_subscription_link(&encoded).expect("double-encoded subscription link");
        assert_eq!(link.url, "https://example.invalid/sub");
        Ok(())
    }
}
