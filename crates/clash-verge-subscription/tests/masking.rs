use clash_verge_subscription::{mask_err, mask_url};

#[test]
fn masks_legacy_path_and_query_boundaries() {
    assert_eq!(
        mask_url("https://example.invalid/abcdefghijklmnop/abcdefghijklmnopq?x=1&&x&=a=b#frag"),
        "https://example.invalid/abcdefghijklmnop/***?x=***&&x&=***"
    );
    assert_eq!(mask_url("relative/abcdefghijklmnopq?"), "relative/abcdefghijklmnopq?");
    assert_eq!(mask_url("x://host/abcdefghijklmnopq"), "x://host/***");
    assert_eq!(mask_url("https://host/éééééééé/ééééééééé"), "https://host/éééééééé/***");
}

#[test]
fn masks_embedded_lowercase_urls_without_changing_delimiters() {
    assert_eq!(
        mask_err("oops https://a/abcdefghijklmnopq?x=1) and http://b/p?k=v] HTTP://c/?z=1"),
        "oops https://a/***?x=***) and http://b/p?k=***] HTTP://c/?z=1"
    );
}
