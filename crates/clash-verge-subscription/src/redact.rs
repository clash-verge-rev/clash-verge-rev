/// Masks query values and token-like path segments for logging.
pub fn mask_url(url: &str) -> String {
    let (path_part, query_part) = match url.find('?') {
        Some(pos) => (&url[..pos], Some(&url[pos + 1..])),
        None => (url, None),
    };

    let host_end = path_part
        .find("://")
        .and_then(|scheme_end| {
            path_part[scheme_end + 3..]
                .find('/')
                .map(|slash| scheme_end + 3 + slash)
        })
        .unwrap_or(path_part.len());

    let scheme_and_host = &path_part[..host_end];
    let path = &path_part[host_end..]; // starts with '/' or empty

    let mut result = scheme_and_host.to_owned();

    if !path.is_empty() {
        let masked: Vec<&str> = path
            .split('/')
            .map(|seg| if seg.len() > 16 { "***" } else { seg })
            .collect();
        result.push_str(&masked.join("/"));
    }

    if let Some(query) = query_part {
        result.push('?');
        let masked_query: Vec<String> = query
            .split('&')
            .map(|param| match param.find('=') {
                Some(eq) => format!("{}=***", &param[..eq]),
                None => param.to_owned(),
            })
            .collect();
        result.push_str(&masked_query.join("&"));
    }

    result
}

/// Masks every HTTP(S) URL embedded in a log string while preserving surrounding text.
pub fn mask_err(err: &str) -> String {
    let mut result = String::with_capacity(err.len());
    let mut remaining = err;

    loop {
        let http = remaining.find("http://");
        let https = remaining.find("https://");
        let start = match (http, https) {
            (None, None) => {
                result.push_str(remaining);
                break;
            }
            (Some(a), None) | (None, Some(a)) => a,
            (Some(a), Some(b)) => a.min(b),
        };

        result.push_str(&remaining[..start]);
        remaining = &remaining[start..];

        let url_end = remaining
            .find(|c: char| c.is_whitespace() || matches!(c, ')' | ']' | '"' | '\''))
            .unwrap_or(remaining.len());

        result.push_str(&mask_url(&remaining[..url_end]));
        remaining = &remaining[url_end..];
    }

    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn query_values_and_token_like_path_segments_are_masked() {
        assert_eq!(
            mask_url("https://example.com/path/to/file?token=abc&flag"),
            "https://example.com/path/to/file?token=***&flag"
        );
        assert_eq!(
            mask_url("https://example.com/abcdefghijklmnop/?token=abc"),
            "https://example.com/abcdefghijklmnop/?token=***"
        );
        assert_eq!(
            mask_url("https://example.com/abcdefghijklmnopq?token=abc"),
            "https://example.com/***?token=***"
        );
    }

    #[test]
    fn a_scheme_less_url_keeps_its_path_but_masks_its_query() {
        assert_eq!(mask_url("https://example.com"), "https://example.com");
        assert_eq!(
            mask_url("example.com/abcdefghijklmnopqrs?token=abc"),
            "example.com/abcdefghijklmnopqrs?token=***"
        );
    }

    #[test]
    fn bare_and_empty_query_values_are_kept() {
        assert_eq!(
            mask_url("https://example.com/?a=1&b&c="),
            "https://example.com/?a=***&b&c=***"
        );
    }

    #[test]
    fn a_short_host_still_masks_the_first_path_segment() {
        assert_eq!(mask_url("https://ab/abcdefghijklmnopqrs"), "https://ab/***");
        assert_eq!(
            mask_url("://a.io/abcdefghijklmnopqrs?token=abc"),
            "://a.io/***?token=***"
        );
        assert_eq!(
            mask_url("https://abcdefghijklmnopqrst.example.com/x"),
            "https://abcdefghijklmnopqrst.example.com/x"
        );
    }

    #[test]
    fn every_embedded_url_is_masked_and_the_rest_is_kept() {
        assert_eq!(
            mask_err("download failed: https://example.com/abcdefghijklmnopqrs?token=abc (500)"),
            "download failed: https://example.com/***?token=*** (500)"
        );
        assert_eq!(
            mask_err("http://a.io/x then https://b.io/abcdefghijklmnopqrs]"),
            "http://a.io/x then https://b.io/***]"
        );
        assert_eq!(
            mask_err("got \"https://b.io/abcdefghijklmnopqrs?k=v\""),
            "got \"https://b.io/***?k=***\""
        );
    }

    #[test]
    fn an_http_url_followed_by_an_https_url_is_masked_too() {
        assert_eq!(
            mask_err("http://a.io/abcdefghijklmnopqrs then https://b.io/x"),
            "http://a.io/*** then https://b.io/x"
        );
        assert_eq!(
            mask_err("https://a.io/abcdefghijklmnopqrs then http://b.io/x"),
            "https://a.io/*** then http://b.io/x"
        );
    }

    #[test]
    fn text_without_a_url_is_returned_unchanged() {
        assert_eq!(mask_err("no url here"), "no url here");
    }
}
