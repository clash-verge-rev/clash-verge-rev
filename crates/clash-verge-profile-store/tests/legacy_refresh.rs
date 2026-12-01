#![cfg(any(unix, windows))]

use clash_verge_profile_store::{CommitOutcome, Session};
use std::fs;

#[test]
fn refresh_creates_missing_body_for_legacy_index() -> Result<(), clash_verge_profile_store::StoreError> {
    let dir = tempfile::tempdir()?;
    let root = dir.path();
    fs::create_dir(root.join("profiles"))?;
    fs::write(
        root.join("profiles.yaml"),
        "items:\n- {type: remote, url: 'https://example.invalid/sub'}\n",
    )?;
    let candidate = serde_yaml_ng::from_str(
        "items:\n- {uid: assigned, type: remote, url: 'https://example.invalid/sub', file: 'Rnew.yaml', updated: 42}\n",
    )?;
    let body = b"# preserve comments\nproxies: []\n";
    let outcome = Session::open(root)?.commit_refresh("assigned", &candidate, body);
    assert!(matches!(outcome, CommitOutcome::Committed), "{outcome:?}");

    let (index, stored_body) = Session::open(root)?.snapshot("assigned")?;
    assert_eq!(index.get_item("assigned")?.updated, Some(42));
    assert_eq!(index.get_item("assigned")?.file.as_deref(), Some("Rnew.yaml"));
    assert_eq!(stored_body, body);
    Ok(())
}
