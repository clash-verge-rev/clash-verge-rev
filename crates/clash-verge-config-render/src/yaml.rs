use clash_verge_logging::{Type, logging};
use serde::Serialize;
use serde_yaml_ng::Value;
use std::path::Path;

/// A float like `1234e123` loses its hex text, so retry with short-ids quoted and keep that only if nothing else changed.
pub fn parse_short_id_safe(yaml: &str, path: &Path) -> serde_yaml_ng::Result<Value> {
    let value = serde_yaml_ng::from_str::<Value>(yaml)?;
    if !has_numeric_short_id(&value) {
        return Ok(value);
    }
    match serde_yaml_ng::from_str::<Value>(&quote_short_ids(yaml)) {
        Ok(quoted) if same_except_short_id(&value, &quoted) => Ok(quoted),
        _ => {
            logging!(warn, Type::Config, "kept numeric short-id in {}", path.display());
            Ok(value)
        }
    }
}

fn quote_short_ids(yaml: &str) -> String {
    let mut quoted = String::with_capacity(yaml.len());
    let mut rest = yaml;
    while let Some((head, tail)) = rest.split_once("short-id:") {
        let (gap, value) = tail.split_at(tail.len() - tail.trim_start_matches([' ', '\t']).len());
        let (id, after) = value.split_at(value.bytes().take_while(u8::is_ascii_hexdigit).count());
        quoted.push_str(head);
        quoted.push_str("short-id:");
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

pub fn serialize_for_export<T: Serialize>(data: &T) -> serde_yaml_ng::Result<String> {
    Ok(quote_fake_ip_filter_wildcards(&serde_yaml_ng::to_string(data)?))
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
    use super::{parse_short_id_safe, serialize_for_export};
    use serde_yaml_ng::Value;
    use std::path::Path;

    fn roundtrip(input: &str) -> Value {
        let value: Value = serde_yaml_ng::from_str(input).expect("input yaml should parse");
        let output = serialize_for_export(&value).expect("yaml should serialize");
        let reparsed: Value = serde_yaml_ng::from_str(&output).expect("serialized yaml should parse");

        assert_eq!(reparsed, value);
        reparsed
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

        let value: Value = serde_yaml_ng::from_str(input).expect("input yaml should parse");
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
    fn short_id_quoting_changing_other_values_is_dropped() {
        let profile = "\
proxies:
  - name: a
    reality-opts:
      short-id: 1234e123
note: |
  short-id: 1234e123
";
        let today = serde_yaml_ng::from_str::<Value>(profile).expect("profile should parse");
        let value = parse_short_id_safe(profile, Path::new("profile.yaml")).expect("profile should parse");
        assert_eq!(value, today);
    }

    #[test]
    fn quoting_a_key_that_only_ends_in_short_id_is_dropped() {
        let profile = "\
proxies:
  - name: a
    short-id: 1234e123
    other-short-id: 1
";
        let today = serde_yaml_ng::from_str::<Value>(profile).expect("profile should parse");
        let value = parse_short_id_safe(profile, Path::new("profile.yaml")).expect("profile should parse");
        assert_eq!(value, today);
    }

    #[test]
    fn numeric_short_ids_parse_as_text() {
        let value =
            parse_short_id_safe("tunnels: [{short-id: 1234e123}, {short-id: 0e5}]", Path::new("p.yaml")).expect("yaml");
        let tunnels = value["tunnels"].as_sequence().expect("sequence");
        assert_eq!(tunnels[0]["short-id"], Value::String("1234e123".into()));
        assert_eq!(tunnels[1]["short-id"], Value::String("0e5".into()));
    }

    #[test]
    fn already_quoted_short_ids_are_left_alone() {
        let yaml = "tunnels: [{short-id: \"1234e123\"}]";
        assert_eq!(
            parse_short_id_safe(yaml, Path::new("p.yaml")).expect("yaml"),
            serde_yaml_ng::from_str::<Value>(yaml).expect("yaml")
        );
    }

    #[test]
    fn crlf_yaml_still_gets_quoted_wildcards_and_roundtrips() {
        let yaml =
            "dns:\r\n  fake-ip-filter:\r\n    - '*.lan'\r\n    - +.market.xiaomi.com\r\n    - plain.example.com\r\n";
        let out = serialize_for_export(&serde_yaml_ng::from_str::<Value>(yaml).expect("yaml")).expect("yaml");
        assert_eq!(roundtrip(&out), roundtrip(yaml));
        assert!(out.contains("'+.market.xiaomi.com'"));
    }

    #[test]
    fn unchanged_scalars_beside_a_numeric_short_id_keep_the_quoted_result() {
        let value = parse_short_id_safe(
            "proxies:\n  - name: a\n    reality-opts:\n      short-id: 1234e123\n",
            Path::new("profile.yaml"),
        )
        .expect("profile should parse");
        let proxy = &value["proxies"].as_sequence().expect("sequence")[0];
        assert_eq!(proxy["name"], Value::String("a".into()));
        assert_eq!(proxy["reality-opts"]["short-id"], Value::String("1234e123".into()));
    }

    #[test]
    fn wider_whitespace_and_empty_short_ids_do_not_disturb_the_quoting() {
        let value = parse_short_id_safe(
            "tunnels:\n  - short-id:   1234e123\n  - short-id:\t\n  - short-id: 0e5\n",
            Path::new("p.yaml"),
        )
        .expect("yaml");
        let tunnels = value["tunnels"].as_sequence().expect("sequence");
        assert_eq!(tunnels[0]["short-id"], Value::String("1234e123".into()));
        assert_eq!(tunnels[1]["short-id"], Value::Null);
        assert_eq!(tunnels[2]["short-id"], Value::String("0e5".into()));
    }

    #[test]
    fn wildcards_outside_fake_ip_filter_are_left_alone() {
        let yaml = "\ndns:\n  fake-ip-filter:\n    - .example.com\n  fake-ip-filter-mode: blacklist\nsniffer:\n  skip-domain:\n    - +.push.apple.com\n";
        let out = serialize_for_export(&serde_yaml_ng::from_str::<Value>(yaml).expect("yaml")).expect("yaml");
        assert_eq!(roundtrip(&out), roundtrip(yaml));
        assert!(out.contains("  - '.example.com'\n"), "{out}");
        assert!(out.contains("  - +.push.apple.com\n"), "{out}");
    }

    #[test]
    fn quoting_follows_the_block_indentation() {
        let yaml = "\nwrap:\n  dns:\n    fake-ip-filter:\n      - +.market.xiaomi.com\n";
        let out = serialize_for_export(&serde_yaml_ng::from_str::<Value>(yaml).expect("yaml")).expect("yaml");
        assert!(out.contains("    - '+.market.xiaomi.com'\n"), "{out}");
    }
}
