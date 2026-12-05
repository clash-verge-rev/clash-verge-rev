#![cfg(any(unix, windows))]

use clash_verge_profile::IProfiles;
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

    let index: IProfiles = serde_yaml_ng::from_slice(&fs::read(root.join("profiles.yaml"))?)?;
    let stored_body = fs::read(root.join("profiles/Rnew.yaml"))?;
    assert_eq!(index.get_item("assigned")?.updated, Some(42));
    assert_eq!(index.get_item("assigned")?.file.as_deref(), Some("Rnew.yaml"));
    assert_eq!(stored_body, body);
    Ok(())
}

#[cfg(unix)]
#[test]
fn refresh_preserves_native_unix_filenames() -> Result<(), clash_verge_profile_store::StoreError> {
    let dir = tempfile::tempdir()?;
    let root = dir.path();
    fs::create_dir(root.join("profiles"))?;
    fs::write(root.join("profiles/remote:old.yaml"), b"old")?;
    fs::write(root.join("profiles/office:old.yaml"), b"local")?;
    let old = "items:\n- {uid: r, type: remote, file: 'remote:old.yaml', updated: 1}\n- {uid: l, type: local, file: 'office:old.yaml'}\n";
    fs::write(root.join("profiles.yaml"), old)?;
    let candidate = serde_yaml_ng::from_str(&old.replace("updated: 1", "updated: 2"))?;

    let outcome = Session::open(root)?.commit_refresh("r", &candidate, b"new");
    assert!(matches!(outcome, CommitOutcome::Committed), "{outcome:?}");
    assert_eq!(fs::read(root.join("profiles/remote:old.yaml"))?, b"new");
    assert_eq!(fs::read(root.join("profiles/office:old.yaml"))?, b"local");
    Ok(())
}

#[test]
fn refresh_rejects_legacy_path_alias_before_creating_body() -> Result<(), clash_verge_profile_store::StoreError> {
    let dir = tempfile::tempdir()?;
    let root = dir.path();
    fs::create_dir(root.join("profiles"))?;
    let old = "items:\n- {uid: r, type: remote, file: r.yaml, updated: 1}\n- {uid: l, type: local, file: './r.yaml'}\n";
    fs::write(root.join("profiles.yaml"), old)?;
    let candidate = serde_yaml_ng::from_str(&old.replace("updated: 1", "updated: 2"))?;

    let outcome = Session::open(root)?.commit_refresh("r", &candidate, b"new");
    assert!(matches!(
        outcome,
        CommitOutcome::Retryable(clash_verge_profile_store::StoreError::InvalidFilename)
    ));
    assert!(!root.join("profiles/r.yaml").exists());
    assert!(!root.join(clash_verge_profile_store::RECOVERY_JOURNAL_NAME).exists());
    assert_eq!(fs::read_to_string(root.join("profiles.yaml"))?, old);
    Ok(())
}

#[cfg(all(unix, feature = "test-support"))]
#[test]
fn interrupted_creation_reverts_an_aliased_body() -> Result<(), clash_verge_profile_store::StoreError> {
    let dir = tempfile::tempdir()?;
    let root = dir.path();
    fs::create_dir(root.join("profiles"))?;
    std::os::unix::fs::symlink("r.yaml", root.join("profiles/alias.yaml"))?;
    let old = "items:\n- {uid: r, type: remote, file: r.yaml, updated: 1}\n- {uid: l, type: local, file: alias.yaml}\n";
    fs::write(root.join("profiles.yaml"), old)?;
    let candidate = serde_yaml_ng::from_str(&old.replace("updated: 1", "updated: 2"))?;
    let outcome = Session::open(root)?.commit_observed("r", &candidate, b"new", &mut |phase| {
        if phase == "body-replaced" {
            return Err(std::io::Error::other("interrupted after body replacement").into());
        }
        Ok(())
    });
    assert!(matches!(outcome, CommitOutcome::NeedsRecovery(_)), "{outcome:?}");
    assert_eq!(fs::read(root.join("profiles/r.yaml"))?, b"new");
    let session = Session::open(root)?;
    assert!(!root.join("profiles/r.yaml").exists());
    assert!(!root.join(clash_verge_profile_store::RECOVERY_JOURNAL_NAME).exists());
    assert_eq!(fs::read_to_string(root.join("profiles.yaml"))?, old);
    let outcome = session.commit_refresh("r", &candidate, b"new");
    assert!(matches!(
        outcome,
        CommitOutcome::Retryable(clash_verge_profile_store::StoreError::AliasedBody)
    ));
    Ok(())
}

#[cfg(feature = "test-support")]
#[test]
fn recovery_identifies_the_interrupted_subscription_from_its_verified_index()
-> Result<(), clash_verge_profile_store::StoreError> {
    use clash_verge_profile_store::{StoreError, recover_pending};

    let home = tempfile::tempdir()?;
    let root = home.path();
    fs::create_dir(root.join("profiles"))?;
    let index = "current: other\nitems:\n- {uid: other, name: Home, type: remote, file: other.yaml}\n- {uid: opaque, name: 工作线路, type: remote, file: target.yaml}\n";
    fs::write(root.join("profiles.yaml"), index)?;
    let candidate = serde_yaml_ng::from_str(index)?;
    let outcome = Session::open(root)?.commit_observed("opaque", &candidate, b"new", &mut |phase| {
        if phase == "decision-created" {
            return Err(std::io::Error::other("interrupted").into());
        }
        Ok(())
    });
    assert!(matches!(outcome, CommitOutcome::NeedsRecovery(_)));
    fs::write(root.join("profiles/target.yaml"), b"changed outside the refresh")?;
    let error = recover_pending(root).unwrap_err();
    assert!(
        matches!(error, StoreError::NamedRecovery { name, source } if name == "工作线路" && matches!(*source, StoreError::LiveContentChanged(_)))
    );
    let journal = root.join(clash_verge_profile_store::RECOVERY_JOURNAL_NAME);
    fs::write(journal.join("index.next"), index.replace("工作线路", "Wrong"))?;
    assert!(matches!(recover_pending(root), Err(StoreError::StagedChecksumMismatch)));
    Ok(())
}

#[cfg(feature = "test-support")]
#[test]
fn legacy_companions_follow_the_refresh_decision() -> Result<(), clash_verge_profile_store::StoreError> {
    for phase in ["prepared", "companion-installed", "decision-removed"] {
        let home = tempfile::tempdir()?;
        let root = home.path();
        let profiles = root.join("profiles");
        fs::create_dir(&profiles)?;
        let old = "items: [{uid: r, type: remote, file: r.yaml}]";
        fs::write(root.join("profiles.yaml"), old)?;
        fs::write(profiles.join("r.yaml"), b"old")?;
        let mut candidate: IProfiles = serde_yaml_ng::from_str(
            "items: [{uid: r, type: remote, file: r.yaml, option: {script: s}}, {uid: s, type: script, file: s.js}]",
        )?;
        candidate.get_item_mut("s")?.file_data = Some("template".into());
        let result = Session::open(root)?.commit_observed("r", &candidate, b"new", &mut |checkpoint| {
            if checkpoint == phase {
                return Err(std::io::Error::other("interrupted").into());
            }
            Ok(())
        });
        if phase == "decision-removed" {
            assert!(matches!(result, CommitOutcome::CommittedCleanupPending(_)));
            fs::write(profiles.join("s.js"), b"edited")?;
            assert!(clash_verge_profile_store::recover_pending(root).is_err());
            assert_eq!(fs::read(profiles.join("s.js"))?, b"edited");
            assert!(root.join(clash_verge_profile_store::RECOVERY_JOURNAL_NAME).exists());
            continue;
        }
        assert_eq!(fs::read_to_string(root.join("profiles.yaml"))?, old);
        if phase == "prepared" {
            assert!(matches!(result, CommitOutcome::Retryable(_)));
            clash_verge_profile_store::recover_pending(root)?;
            assert!(!profiles.join("s.js").exists());
            assert_eq!(fs::read(profiles.join("r.yaml"))?, b"old");
        } else {
            assert!(matches!(result, CommitOutcome::NeedsRecovery(_)));
            clash_verge_profile_store::recover_pending(root)?;
            let stored: IProfiles = serde_yaml_ng::from_slice(&fs::read(root.join("profiles.yaml"))?)?;
            assert_eq!(stored.get_item("s")?.file.as_deref(), Some("s.js"));
            assert_eq!(fs::read(profiles.join("r.yaml"))?, b"new");
            assert_eq!(fs::read(profiles.join("s.js"))?, b"template");
        }
    }
    Ok(())
}
