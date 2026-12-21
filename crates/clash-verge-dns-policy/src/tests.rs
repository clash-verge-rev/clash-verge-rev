use super::{DnsOverrideState, ProfileDnsSettings, SettingsOrigin, dns_override_source};
use serde_yaml_ng::Mapping;

fn mapping(yaml: &str) -> Mapping {
    serde_yaml_ng::from_str(yaml).expect("valid fixture")
}

#[test]
fn dns_override_detects_each_original_field_but_not_empty_placeholders() {
    for field in [
        "proxy-server-nameserver: [https://doh.pub/dns-query]",
        "proxy-server-nameserver: 1.1.1.1",
        "proxy-server-nameserver-policy: {'www.yournode.com': '114.114.114.114'}",
        "nameserver-policy: {'+.quandao.com': ['https://doh.dohcore.com:2096/dns-query/#skip-cert-verify=true']}",
    ] {
        assert!(
            dns_override_source("profile", &mapping(&format!("dns: {{{field}}}")))
                .unwrap()
                .is_some()
        );
        assert!(dns_override_source("profile", &mapping(field)).unwrap().is_none());
    }
    for yaml in [
        "{}",
        "dns: {nameserver: [1.1.1.1]}",
        "dns: {proxy-server-nameserver: '   '}",
        "dns: {proxy-server-nameserver: [], proxy-server-nameserver-policy: null, nameserver-policy: {}}",
    ] {
        assert!(dns_override_source("profile", &mapping(yaml)).unwrap().is_none());
    }
}

#[test]
fn dns_override_confirmation_survives_formatting_but_not_a_different_source() {
    let original = mapping("dns: {nameserver-policy: {a.example: 1.1.1.1, b.example: [8.8.8.8]}}");
    let source = dns_override_source("one", &original).unwrap();
    assert_eq!(
        source.as_deref(),
        Some("8ef58598d6cf78da069e4eabed6fbf435ba5427718d3b54551db1ae8d0c9182c")
    );
    let reordered = mapping("dns:\n  nameserver-policy:\n    b.example: [8.8.8.8]\n    a.example: 1.1.1.1\nport: 7890");
    assert_eq!(source, dns_override_source("one", &reordered).unwrap());
    let saved = ProfileDnsSettings::request(true, source.clone(), source.clone()).unwrap();
    assert!(DnsOverrideState::new("one", source, saved.clone()).enabled());
    assert!(!DnsOverrideState::new("two", dns_override_source("two", &original).unwrap(), saved.clone()).enabled());
    let changed = mapping("dns: {nameserver-policy: {a.example: 9.9.9.9, b.example: [8.8.8.8]}}");
    assert!(!DnsOverrideState::new("one", dns_override_source("one", &changed).unwrap(), saved).enabled());
}

#[test]
fn source_change_during_validation_requires_new_confirmation_but_cannot_undo_a_later_edit() {
    let saved = ProfileDnsSettings::request(true, Some("old".into()), Some("old".into())).unwrap();
    let previous = DnsOverrideState::new("one", Some("old".into()), saved.clone());
    assert_eq!(previous.reconcile(&saved, SettingsOrigin::Explicit), None);
    let state = DnsOverrideState::new("one", Some("new".into()), saved.clone());
    assert_eq!(state.profile_uid(), "one");
    assert!(!state.enabled());
    assert_eq!(
        state.reconcile(&saved, SettingsOrigin::Explicit),
        Some(ProfileDnsSettings::default())
    );
    let edited = ProfileDnsSettings::request(true, Some("new".into()), Some("new".into())).unwrap();
    assert_eq!(state.reconcile(&edited, SettingsOrigin::Explicit), None);
    assert_eq!(state.into_source().as_deref(), Some("new"));
    assert_eq!(
        ProfileDnsSettings::request(true, Some("new".into()), saved.confirmation)
            .unwrap_err()
            .source,
        "new"
    );
}

#[test]
fn inherited_preference_is_saved_once_only_for_a_named_profile() {
    let inherited = ProfileDnsSettings::request(true, None, None).unwrap();
    let anonymous = DnsOverrideState::new("", None, inherited.clone());
    assert_eq!(anonymous.reconcile(&inherited, SettingsOrigin::Inherited), None);
    let state = DnsOverrideState::new("one", None, inherited.clone());
    let explicit = state.reconcile(&inherited, SettingsOrigin::Inherited).unwrap();
    assert_eq!(explicit, inherited);
    assert_eq!(state.reconcile(&explicit, SettingsOrigin::Explicit), None);
}
