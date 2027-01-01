use serde::Serialize;
use serde_yaml_ng::{Mapping, Result, Value};

pub use serde_yaml_ng::to_string as serialize;

pub struct ParsedProfile {
    value: Value,
    pub short_id_fallback: bool,
}

impl ParsedProfile {
    pub fn into_mapping(mut self) -> Result<Option<Mapping>> {
        self.value.apply_merge()?;
        Ok(match self.value {
            Value::Mapping(map) => Some(map),
            _ => None,
        })
    }
}

/// A float like `1234e123` loses its hex text, so retry with short-ids quoted and keep that only if nothing else changed.
pub fn parse_profile(yaml: &str) -> Result<ParsedProfile> {
    let mut value = serde_yaml_ng::from_str::<Value>(yaml)?;
    let mut short_id_fallback = false;
    if has_numeric_short_id(&value) {
        match serde_yaml_ng::from_str::<Value>(&quote_short_ids(yaml)) {
            Ok(quoted) if !has_numeric_short_id(&quoted) && same_except_short_id(&value, &quoted) => value = quoted,
            _ => short_id_fallback = true,
        }
    }
    Ok(ParsedProfile {
        value,
        short_id_fallback,
    })
}

fn quote_short_ids(yaml: &str) -> String {
    let mut quoted = String::with_capacity(yaml.len());
    let mut rest = yaml;
    while let Some((head, tail)) = rest.split_once("short-id") {
        quoted.push_str(head);
        quoted.push_str("short-id");
        // Support plain (`short-id:`), double-quoted (`"short-id":`), and single-quoted (`'short-id':`) keys.
        let mut after_key = tail;
        if let Some(quote) = head.as_bytes().last().copied().filter(|&b| b == b'"' || b == b'\'')
            && let Some(stripped) = after_key.strip_prefix(quote as char)
        {
            quoted.push(quote as char);
            after_key = stripped;
        }
        let ws_before_colon = after_key.len() - after_key.trim_start_matches([' ', '\t']).len();
        let Some(after_colon) = after_key[ws_before_colon..].strip_prefix(':') else {
            rest = after_key;
            continue;
        };
        quoted.push_str(&after_key[..ws_before_colon]);
        quoted.push(':');
        let (gap, value) = after_colon.split_at(after_colon.len() - after_colon.trim_start_matches([' ', '\t']).len());
        let (id, after) = value.split_at(value.bytes().take_while(u8::is_ascii_hexdigit).count());
        quoted.push_str(gap);
        if !id.is_empty() && (after.is_empty() || after.starts_with([' ', '\t', '\r', '\n', ',', '}'])) {
            quoted.push('"');
            quoted.push_str(id);
            quoted.push('"');
        } else {
            quoted.push_str(id);
        }
        rest = after;
    }
    quoted.push_str(rest);
    quoted
}

fn has_numeric_short_id(value: &Value) -> bool {
    match value {
        Value::Mapping(map) => map
            .iter()
            .any(|(key, value)| (is_short_id(key) && matches!(value, Value::Number(_))) || has_numeric_short_id(value)),
        Value::Sequence(seq) => seq.iter().any(has_numeric_short_id),
        _ => false,
    }
}

fn same_except_short_id(old: &Value, new: &Value) -> bool {
    match (old, new) {
        (Value::Mapping(old), Value::Mapping(new)) => {
            old.len() == new.len()
                && old.iter().zip(new).all(|((key, old), (new_key, new))| {
                    key == new_key
                        && (same_except_short_id(old, new)
                            || (is_short_id(key) && matches!((old, new), (Value::Number(_), Value::String(_)))))
                })
        }
        (Value::Sequence(old), Value::Sequence(new)) => {
            old.len() == new.len() && old.iter().zip(new).all(|(old, new)| same_except_short_id(old, new))
        }
        _ => old == new,
    }
}

fn is_short_id(key: &Value) -> bool {
    key.as_str() == Some("short-id")
}

pub fn serialize_for_export<T: Serialize>(data: &T) -> Result<String> {
    Ok(quote_fake_ip_filter_wildcards(&serialize(data)?))
}

fn quote_fake_ip_filter_wildcards(yaml: &str) -> String {
    let mut result = String::with_capacity(yaml.len());
    let mut in_fake_ip_filter = false;
    let mut fake_ip_filter_indent = 0;

    for line in yaml.lines() {
        let indent = line.len() - line.trim_start_matches(' ').len();
        let trimmed = &line[indent..];

        if in_fake_ip_filter && indent <= fake_ip_filter_indent && !trimmed.starts_with("- ") {
            in_fake_ip_filter = false;
        }

        if !in_fake_ip_filter && trimmed == "fake-ip-filter:" {
            in_fake_ip_filter = true;
            fake_ip_filter_indent = indent;
        }

        if in_fake_ip_filter
            && indent >= fake_ip_filter_indent
            && let Some(item) = trimmed.strip_prefix("- ")
            && needs_quotes(item)
        {
            result.push_str(&line[..indent + 2]);
            push_quoted(&mut result, item);
        } else {
            result.push_str(line);
        }
        result.push('\n');
    }

    result
}

fn needs_quotes(item: &str) -> bool {
    !item.starts_with(['"', '\'']) && (item.contains('*') || item.starts_with(['+', '.']))
}

fn push_quoted(output: &mut String, item: &str) {
    output.push('\'');
    for (index, part) in item.split('\'').enumerate() {
        if index != 0 {
            output.push_str("''");
        }
        output.push_str(part);
    }
    output.push('\'');
}

#[cfg(test)]
#[allow(clippy::expect_used)]
mod tests {
    use super::{parse_profile, serialize_for_export};

    #[test]
    fn plain_short_id_stays_text_after_merge() {
        let profile = "\
base: &base {public-key: k}
proxies:
  - name: a
    reality-opts:
      <<: *base
      short-id:  1234e123
  - {name: b, reality-opts: {short-id: 0e5}}
note: |
  short-id: face-value
";
        let parsed = parse_profile(profile).expect("profile should parse");
        assert!(!parsed.short_id_fallback);
        let mapping = parsed.into_mapping().expect("merge").expect("mapping");
        assert_eq!(mapping["proxies"][0]["reality-opts"]["public-key"], "k");
        assert_eq!(mapping["proxies"][0]["reality-opts"]["short-id"], "1234e123");
        assert_eq!(mapping["proxies"][1]["reality-opts"]["short-id"], "0e5");
    }

    #[test]
    fn short_id_quoting_changing_other_values_is_dropped() {
        let profile = "short-id: 1234e123\nnote: |\n  short-id: 1234e123\n";
        let parsed = parse_profile(profile).expect("profile should parse");
        assert!(parsed.short_id_fallback);
        let mapping = parsed.into_mapping().expect("merge").expect("mapping");
        assert!(mapping["short-id"].is_number());
        assert_eq!(mapping["note"], "short-id: 1234e123\n");
    }

    #[test]
    fn a_similarly_named_key_neither_triggers_nor_accepts_quoting() {
        for (profile, fallback) in [
            ("proxies: [{x-short-id: 42}]", false),
            ("proxies: [{x-short-id: 42, short-id: 0e5}]", true),
        ] {
            let parsed = parse_profile(profile).expect("profile should parse");
            assert_eq!(parsed.short_id_fallback, fallback);
            let mapping = parsed.into_mapping().expect("merge").expect("mapping");
            assert_eq!(mapping["proxies"][0]["x-short-id"], 42);
        }
    }

    #[test]
    fn syntax_merge_and_non_mapping_failures_are_distinct() {
        assert!(parse_profile("[").is_err());
        let parsed = parse_profile("<<: 42").expect("valid syntax");
        assert!(parsed.into_mapping().is_err());
        let parsed = parse_profile("[]").expect("valid syntax");
        assert!(parsed.into_mapping().expect("merge").is_none());
    }

    fn roundtrip(input: &str) {
        let value: serde_yaml_ng::Value = serde_yaml_ng::from_str(input).expect("input yaml should parse");
        let output = serialize_for_export(&value).expect("yaml should serialize");
        let reparsed: serde_yaml_ng::Value = serde_yaml_ng::from_str(&output).expect("serialized yaml should parse");

        assert_eq!(reparsed, value);
    }

    #[test]
    fn quotes_fake_ip_filter_wildcards_without_changing_values() {
        let input = r#"
dns:
  fake-ip-filter:
    - "*.lan"
    - "+.market.xiaomi.com"
    - ".example.com"
    - "time.*.com"
    - "plain.example.com"
"#;

        roundtrip(input);

        let value: serde_yaml_ng::Value = serde_yaml_ng::from_str(input).expect("input yaml should parse");
        let output = serialize_for_export(&value).expect("yaml should serialize");

        assert!(output.contains("- '*.lan'"));
        assert!(output.contains("- '+.market.xiaomi.com'"));
        assert!(output.contains("- '.example.com'"));
        assert!(output.contains("- 'time.*.com'"));
        assert!(output.contains("- plain.example.com"));
    }

    #[test]
    fn nested_multiline_strings_roundtrip() {
        roundtrip(
            r"
items:
  - name: demo
    desc: |
      line1
      line2
",
        );
    }

    #[test]
    fn quoted_key_short_id_in_flow_style_stays_text() {
        let profile = r#"proxies:
  - {"name": "a", "type": "vless", "reality-opts": {"public-key": "k", "short-id": 1234e123}}
  - {'name': 'b', 'type': 'vless', 'reality-opts': {'public-key': 'k', 'short-id': 0e5}}
  - {"name": "c", "type": "vless", "reality-opts": {"short-id":1234e500}}
"#;
        let parsed = parse_profile(profile).expect("profile should parse");
        assert!(!parsed.short_id_fallback);
        let mapping = parsed.into_mapping().expect("merge").expect("mapping");
        assert_eq!(mapping["proxies"][0]["reality-opts"]["short-id"], "1234e123");
        assert_eq!(mapping["proxies"][1]["reality-opts"]["short-id"], "0e5");
        assert_eq!(mapping["proxies"][2]["reality-opts"]["short-id"], "1234e500");
    }

    #[test]
    fn unquoted_numeric_short_id_marks_fallback() {
        let profile = "proxies: [{reality-opts: {short-id: 1e+5}}]";
        let parsed = parse_profile(profile).expect("profile should parse");
        assert!(parsed.short_id_fallback);
    }
}
