//! Recoverable replacement of one subscription body and the profile index.
#![cfg(any(unix, windows))]

mod error;
mod platform;

pub use error::StoreError;

use clash_verge_profile::IProfiles;
use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};
use std::{
    fs::{self, File, Permissions},
    io::{self, Write as _},
    path::{Path, PathBuf},
};

pub const RECOVERY_JOURNAL_NAME: &str = ".profile-refresh";
pub const RECOVERY_ENTRY_NAMES: &[&str] = &[RECOVERY_JOURNAL_NAME, RECOVERY_LOCK_NAME];

const RECOVERY_LOCK_NAME: &str = ".profile-refresh.lock";
const DECISION: &str = "decision";
const MAX_DECISION_BYTES: u64 = 4096;
const PROFILES: &str = "profiles";
const INDEX: &str = "profiles.yaml";
const BODY_NEXT: &str = "body.next";
const INDEX_NEXT: &str = "index.next";
const DECISION_NEXT: &str = "decision.next";
const DECISION_BUILDING: &str = "decision.building";
const APPLY: &str = "body.apply";

type Result<T> = std::result::Result<T, StoreError>;

type Checkpoint<'a> = dyn FnMut(&'static str) -> Result<()> + 'a;

#[derive(Debug)]
pub enum CommitOutcome {
    Committed,
    CommittedCleanupPending(StoreError),
    Retryable(StoreError),
    RetryCleanupFailed(StoreError),
    NeedsRecovery(StoreError),
}

enum InstallOutcome {
    Installed,
    Reverted(StoreError),
}

pub struct Session {
    root: PathBuf,
    _lock: File,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Decision {
    version: u32,
    uid: String,
    file: String,
    old_body_digest: Option<[u8; 32]>,
    old_index_digest: [u8; 32],
    body_digest: [u8; 32],
    index_digest: [u8; 32],
}

impl Session {
    pub fn open(root: &Path) -> Result<Self> {
        Self::open_with_checkpoint(root, &mut |_| Ok(()))
    }

    #[cfg(feature = "test-support")]
    #[doc(hidden)]
    pub fn open_observed(root: &Path, checkpoint: &mut Checkpoint<'_>) -> Result<Self> {
        Self::open_with_checkpoint(root, checkpoint)
    }

    fn open_with_checkpoint(root: &Path, checkpoint: &mut Checkpoint<'_>) -> Result<Self> {
        let root = root.canonicalize()?;
        let root_metadata = directory(&root)?;
        let profiles = root.join(PROFILES);
        let profile_metadata = directory(&profiles)?;
        if platform::volume(&root, &root_metadata)? != platform::volume(&profiles, &profile_metadata)? {
            return Err(StoreError::DifferentVolumes);
        }
        #[cfg(windows)]
        if !platform::supports_redo(&root)? {
            let source = StoreError::UnsupportedVolume;
            return Err(match pending_refresh_name(&root) {
                Some(name) => StoreError::NamedRecovery {
                    name,
                    source: Box::new(source),
                },
                None => source,
            });
        }
        let lock = platform::open_lock(&root.join(RECOVERY_LOCK_NAME))?;
        lock.lock()?;
        let session = Self { root, _lock: lock };
        session
            .recover(checkpoint)
            .map_err(|error| match refresh_name(&session.root) {
                Some(name) => StoreError::NamedRecovery {
                    name,
                    source: Box::new(error),
                },
                None => error,
            })?;
        Ok(session)
    }

    fn journal(&self) -> PathBuf {
        self.root.join(RECOVERY_JOURNAL_NAME)
    }

    #[cfg(feature = "test-support")]
    #[doc(hidden)]
    pub fn snapshot(&self, uid: &str) -> Result<(IProfiles, Vec<u8>)> {
        let profiles = serde_yaml_ng::from_slice(&fs::read(self.root.join(INDEX))?)?;
        let file = body_filename(&profiles, uid)?;
        let body = fs::read(self.root.join(PROFILES).join(file))?;
        Ok((profiles, body))
    }

    pub fn commit_refresh(self, uid: &str, candidate: &IProfiles, body: &[u8]) -> CommitOutcome {
        let outcome = self.commit_with_checkpoint(uid, candidate, body, &mut |_| Ok(()));
        self.finish_commit(outcome)
    }

    fn finish_commit(&self, outcome: CommitOutcome) -> CommitOutcome {
        match outcome {
            CommitOutcome::Retryable(error) => match self.recover(&mut |_| Ok(())) {
                Ok(()) => CommitOutcome::Retryable(error),
                Err(cleanup) => CommitOutcome::RetryCleanupFailed(cleanup),
            },
            CommitOutcome::CommittedCleanupPending(error) => match self.recover(&mut |_| Ok(())) {
                Ok(()) => CommitOutcome::Committed,
                Err(_) => CommitOutcome::CommittedCleanupPending(error),
            },
            outcome => outcome,
        }
    }

    #[cfg(feature = "test-support")]
    #[doc(hidden)]
    pub fn commit_observed(
        self,
        uid: &str,
        candidate: &IProfiles,
        body: &[u8],
        checkpoint: &mut Checkpoint<'_>,
    ) -> CommitOutcome {
        self.commit_with_checkpoint(uid, candidate, body, checkpoint)
    }

    fn commit_with_checkpoint(
        &self,
        uid: &str,
        candidate: &IProfiles,
        body: &[u8],
        checkpoint: &mut Checkpoint<'_>,
    ) -> CommitOutcome {
        let before = self.prepare(uid, candidate, body, checkpoint);
        if let Err(error) = before {
            return CommitOutcome::Retryable(error);
        }
        let journal = self.journal();
        if let Err(error) = fs::hard_link(journal.join(DECISION_NEXT), journal.join(DECISION)) {
            return CommitOutcome::Retryable(error.into());
        }
        let published = (|| {
            checkpoint("decision-created")?;
            platform::sync_dir(&journal)?;
            checkpoint("decision-synced")?;
            self.install(checkpoint)
        })();
        let installed = match published {
            Ok(installed) => installed,
            Err(error) => return CommitOutcome::NeedsRecovery(error),
        };
        match (installed, self.disarm_and_clean(checkpoint)) {
            (InstallOutcome::Installed, Ok(())) => CommitOutcome::Committed,
            (InstallOutcome::Installed, Err(error)) => CommitOutcome::CommittedCleanupPending(error),
            (InstallOutcome::Reverted(rejection), Ok(())) => CommitOutcome::Retryable(rejection),
            (InstallOutcome::Reverted(_), Err(error)) => CommitOutcome::NeedsRecovery(error),
        }
    }

    fn prepare(&self, uid: &str, candidate: &IProfiles, body: &[u8], checkpoint: &mut Checkpoint<'_>) -> Result<()> {
        // Check directory flush access before creating a Windows journal.
        #[cfg(windows)]
        {
            platform::sync_dir(&self.root)?;
            platform::sync_dir(&self.root.join(PROFILES))?;
        }
        let index_path = self.root.join(INDEX);
        let old_index = fs::read(&index_path)?;
        let current: IProfiles = serde_yaml_ng::from_slice(&old_index)?;
        let file = body_filename(candidate, uid)?;
        let mut exact = current
            .items
            .iter()
            .flatten()
            .filter(|item| item.uid.as_deref() == Some(uid));
        let old_item = if let Some(item) = exact.next() {
            if exact.next().is_some() {
                return Err(StoreError::SharedUid);
            }
            item
        } else {
            // Loading an old index may assign a UID without rewriting the file.
            let new_item = candidate.get_item(uid)?;
            let mut legacy = current.items.iter().flatten().filter(|item| {
                item.uid.is_none()
                    && item.itype.as_deref() == Some("remote")
                    && item.url == new_item.url
                    && item.file.as_deref().is_none_or(|old| old == file)
            });
            let item = legacy.next().ok_or(StoreError::ProfileMissingFromDisk)?;
            if legacy.next().is_some() {
                return Err(StoreError::AmbiguousProfile);
            }
            item
        };
        if old_item.itype.as_deref() != Some("remote") {
            return Err(StoreError::NotRemote);
        }
        if let Some(old_file) = old_item.file.as_deref()
            && old_file != file
        {
            return Err(StoreError::FilenameChanged);
        }
        if !current
            .items
            .iter()
            .flatten()
            .all(|item| std::ptr::eq(item, old_item) || item.file.as_deref() != Some(file))
        {
            return Err(StoreError::SharedFilename);
        }
        let profiles_dir = self.root.join(PROFILES);
        let metadata = unshared_body(&profiles_dir, &current, file)?;
        unshared_body(&profiles_dir, candidate, file)?;
        let index_permissions = regular(&index_path)?.permissions();
        let old_body_digest = optional_file_digest(&profiles_dir.join(file))?;
        if old_item.file.is_none() && old_body_digest.is_some() {
            return Err(StoreError::ExistingBodyPath);
        }
        let mut index = b"# Profiles Config for Clash Verge\n\n".to_vec();
        serde_yaml_ng::to_writer(&mut index, candidate)?;
        let decision = Decision {
            version: 1,
            uid: uid.into(),
            file: file.into(),
            old_body_digest,
            old_index_digest: Sha256::digest(&old_index).into(),
            body_digest: Sha256::digest(body).into(),
            index_digest: Sha256::digest(&index).into(),
        };

        let decision = serde_json::to_vec(&decision)?;
        if decision.len() as u64 > MAX_DECISION_BYTES {
            return Err(StoreError::OversizedDecision);
        }
        let journal = self.journal();
        platform::create_dir(&journal)?;
        platform::sync_dir(&self.root)?;
        checkpoint("journal-created")?;
        write_new(&journal.join(BODY_NEXT), body, metadata.map(|meta| meta.permissions()))?;
        checkpoint("body-staged")?;
        write_new(&journal.join(INDEX_NEXT), &index, Some(index_permissions))?;
        checkpoint("index-staged")?;
        write_new(&journal.join(DECISION_BUILDING), &decision, None)?;
        platform::replace(journal.join(DECISION_BUILDING), journal.join(DECISION_NEXT))?;
        // A decision that survives interruption must only reference already-synced inputs.
        platform::sync_dir(&journal)?;
        checkpoint("prepared")
    }

    fn install(&self, checkpoint: &mut Checkpoint<'_>) -> Result<InstallOutcome> {
        let journal = self.journal();
        let decision = read_decision(&journal.join(DECISION))?;
        let index_next = journal.join(INDEX_NEXT);
        let (index, index_permissions) = verified(&index_next, decision.index_digest)?;
        let candidate: IProfiles = serde_yaml_ng::from_slice(&index)?;
        if body_filename(&candidate, &decision.uid)? != decision.file {
            return Err(StoreError::DecisionTargetMismatch);
        }

        let profiles_dir = self.root.join(PROFILES);
        let body_path = profiles_dir.join(&decision.file);
        let index_path = self.root.join(INDEX);
        let apply = journal.join(APPLY);
        let body_installed = verify_live(&body_path, decision.old_body_digest, decision.body_digest)?;
        let index_installed = verify_live(&index_path, Some(decision.old_index_digest), decision.index_digest)?;
        let can_revert_new_body = decision.old_body_digest.is_none()
            && (!index_installed || decision.old_index_digest == decision.index_digest);
        if !can_revert_new_body {
            unshared_body(&profiles_dir, &candidate, &decision.file)?;
        }

        let body_next = journal.join(BODY_NEXT);
        if body_installed {
            if file_digest(&body_next)? != decision.body_digest {
                return Err(StoreError::StagedChecksumMismatch);
            }
            // Equality alone does not establish durability of a prior in-place edit.
            platform::sync_file(&body_path)?;
        } else {
            remove_file_if_exists(&apply)?;
            copy_verified(&body_next, &apply, decision.body_digest)?;
            platform::replace(&apply, &body_path).map_err(|source| StoreError::PathIo {
                operation: "replace",
                path: body_path.clone(),
                source,
            })?;
        }
        checkpoint("body-replaced")?;
        if can_revert_new_body {
            // Native aliases of a missing file only resolve once the file exists.
            let check = (|| {
                unshared_body(&profiles_dir, &candidate, &decision.file)?;
                if !index_installed {
                    let (index, _) = verified(&index_path, decision.old_index_digest)?;
                    let current = serde_yaml_ng::from_slice(&index)?;
                    unshared_body(&profiles_dir, &current, &decision.file)?;
                }
                Ok(())
            })();
            if let Err(error) = check {
                match error {
                    StoreError::AliasedBody | StoreError::InvalidFilename => {}
                    #[cfg(windows)]
                    StoreError::InvalidWindowsFilename => {}
                    _ => return Err(error),
                }
                fs::remove_file(&body_path)?;
                platform::sync_dir(&profiles_dir)?;
                return Ok(InstallOutcome::Reverted(error));
            }
        }
        if index_installed {
            platform::sync_file(&index_path)?;
        } else {
            // The body rename consumed the scratch file. Replay can discard it at either step.
            remove_file_if_exists(&apply)?;
            write_new(&apply, &index, Some(index_permissions))?;
            platform::replace(&apply, &index_path).map_err(|source| StoreError::PathIo {
                operation: "replace",
                path: index_path,
                source,
            })?;
        }
        checkpoint("index-replaced")?;
        platform::sync_dir(&profiles_dir)?;
        checkpoint("body-synced")?;
        platform::sync_dir(&self.root)?;
        checkpoint("index-synced")?;
        Ok(InstallOutcome::Installed)
    }

    fn disarm_and_clean(&self, checkpoint: &mut Checkpoint<'_>) -> Result<()> {
        let journal = self.journal();
        fs::remove_file(journal.join(DECISION))?;
        checkpoint("decision-removed")?;
        platform::sync_dir(&journal)?;
        checkpoint("disarmed")?;
        self.remove_journal()?;
        checkpoint("journal-removed")
    }

    fn remove_journal(&self) -> Result<()> {
        let journal = self.journal();
        for name in [
            DECISION_NEXT,
            DECISION_BUILDING,
            BODY_NEXT,
            INDEX_NEXT,
            APPLY,
            "index.apply", // Older v1 journals used a separate scratch file for the index.
        ] {
            remove_file_if_exists(&journal.join(name))?;
        }
        fs::remove_dir(&journal)?;
        Ok(platform::sync_dir(&self.root)?)
    }

    fn check_unmarked_pair(&self, intent: &Decision) -> Result<()> {
        let body = optional_file_digest(&self.root.join(PROFILES).join(&intent.file))?;
        let index = file_digest(&self.root.join(INDEX))?;
        let old_pair = body == intent.old_body_digest && index == intent.old_index_digest;
        let new_pair = body == Some(intent.body_digest) && index == intent.index_digest;
        if !old_pair && !new_pair {
            return Err(StoreError::InconsistentUnmarkedPair);
        }
        Ok(())
    }

    fn recover(&self, checkpoint: &mut Checkpoint<'_>) -> Result<()> {
        let journal = self.journal();
        match fs::symlink_metadata(&journal) {
            Ok(metadata) => {
                if !metadata.is_dir() || platform::is_reparse(&metadata) {
                    return Err(StoreError::InvalidJournal);
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
            Err(error) => return Err(error.into()),
        }
        match fs::symlink_metadata(journal.join(DECISION)) {
            Ok(metadata) => {
                if !metadata.is_file() || platform::is_reparse(&metadata) {
                    return Err(StoreError::InvalidDecisionFile);
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                // A previous process may have unlinked the decision before its directory sync.
                platform::sync_dir(&journal)?;
                let intent = journal.join(DECISION_NEXT);
                match fs::symlink_metadata(&intent) {
                    Ok(_) => self.check_unmarked_pair(&read_decision(&intent)?)?,
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => (),
                    Err(error) => return Err(error.into()),
                }
                return self.remove_journal();
            }
            Err(error) => return Err(error.into()),
        }
        // A visible decision may have survived a process interruption before its directory sync.
        platform::sync_dir(&journal)?;
        self.install(checkpoint)?;
        self.disarm_and_clean(checkpoint)
    }
}

fn read_decision(path: &Path) -> Result<Decision> {
    if regular(path)?.len() > MAX_DECISION_BYTES {
        return Err(StoreError::OversizedDecision);
    }
    let decision: Decision = serde_json::from_slice(&fs::read(path)?).map_err(StoreError::InvalidDecision)?;
    if decision.version != 1 {
        return Err(StoreError::UnknownDecisionVersion);
    }
    validate_filename(&decision.file)?;
    Ok(decision)
}

fn validate_filename(file: &str) -> Result<()> {
    if file.is_empty()
        || matches!(file, "." | "..")
        || file.contains(['/', '\\', '\0'])
        || (cfg!(windows) && file.contains(':'))
    {
        return Err(StoreError::InvalidFilename);
    }
    #[cfg(windows)]
    {
        let stem = file
            .split('.')
            .next()
            .unwrap_or_default()
            .trim_end_matches(' ')
            .to_ascii_uppercase();
        let is_port_device = ["COM", "LPT"].iter().any(|prefix| {
            stem.strip_prefix(prefix).is_some_and(|suffix| {
                matches!(
                    suffix,
                    "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
                )
            })
        });
        if file.ends_with([' ', '.'])
            || file.contains(['<', '>', '"', '|', '?', '*'])
            || file.bytes().any(|byte| byte < 32)
            || matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$")
            || is_port_device
        {
            return Err(StoreError::InvalidWindowsFilename);
        }
    }
    Ok(())
}

fn body_filename<'a>(profiles: &'a IProfiles, uid: &str) -> Result<&'a str> {
    let item = profiles.get_item(uid)?;
    if item.itype.as_deref() != Some("remote") {
        return Err(StoreError::NotRemote);
    }
    let file = item.file.as_deref().ok_or(StoreError::MissingFilename)?;
    validate_filename(file)?;
    let owners = profiles
        .items
        .iter()
        .flatten()
        .filter(|item| item.uid.as_deref() == Some(uid) || item.file.as_deref() == Some(file))
        .count();
    if owners != 1 {
        return Err(StoreError::SharedUidOrFilename);
    }
    Ok(file)
}

fn unshared_body(dir: &Path, profiles: &IProfiles, file: &str) -> Result<Option<fs::Metadata>> {
    let mut path = dir.join(file);
    let target = optional_regular(&path)?;
    let identity = target
        .as_ref()
        .map(|metadata| platform::file_identity(&path, metadata))
        .transpose()?;
    if identity.as_ref().is_some_and(|identity| identity.links != 1) {
        return Err(StoreError::HardLinkedBody);
    }
    for other in profiles.items.iter().flatten().filter_map(|item| item.file.as_deref()) {
        if other == file {
            continue;
        }
        // Other entries may use native filenames, but they must stay in this directory.
        let mut components = Path::new(other).components();
        if !matches!(
            (components.next(), components.next()),
            (Some(std::path::Component::Normal(name)), None) if name == other
        ) || other.contains('\0')
        {
            return Err(StoreError::InvalidFilename);
        }
        #[cfg(windows)]
        validate_filename(other)?;
        path.set_file_name(other);
        match fs::metadata(&path) {
            Ok(metadata) => {
                if let Some(identity) = &identity
                    && platform::file_identity(&path, &metadata)? == *identity
                {
                    return Err(StoreError::AliasedBody);
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => (),
            Err(error) => return Err(error.into()),
        }
    }
    Ok(target)
}

fn file_digest(path: &Path) -> Result<[u8; 32]> {
    regular(path)?;
    transfer_digest(File::open(path)?, io::sink())
}

fn optional_file_digest(path: &Path) -> Result<Option<[u8; 32]>> {
    optional_regular(path)?
        .map(|_| transfer_digest(File::open(path)?, io::sink()))
        .transpose()
}

fn transfer_digest(mut input: impl io::Read, mut output: impl io::Write) -> Result<[u8; 32]> {
    let mut digest = Sha256::new();
    let mut buffer = [0; 16 * 1024];
    loop {
        let len = match input.read(&mut buffer) {
            Ok(0) => return Ok(digest.finalize().into()),
            Ok(len) => len,
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error.into()),
        };
        digest.update(&buffer[..len]);
        output.write_all(&buffer[..len])?;
    }
}

fn copy_verified(from: &Path, to: &Path, expected: [u8; 32]) -> Result<()> {
    let permissions = regular(from)?.permissions();
    let mut output = platform::create_new(to)?;
    let actual = transfer_digest(File::open(from)?, &mut output)?;
    if actual != expected {
        return Err(StoreError::StagedChecksumMismatch);
    }
    output.set_permissions(permissions)?;
    output.sync_all()?;
    Ok(())
}

fn verify_live(path: &Path, old: Option<[u8; 32]>, new: [u8; 32]) -> Result<bool> {
    let actual = optional_file_digest(path)?;
    if actual != old && actual != Some(new) {
        return Err(StoreError::LiveContentChanged(path.to_owned()));
    }
    Ok(actual == Some(new))
}

fn verified(path: &Path, digest: [u8; 32]) -> Result<(Vec<u8>, Permissions)> {
    let permissions = regular(path)?.permissions();
    let bytes = fs::read(path)?;
    let actual: [u8; 32] = Sha256::digest(&bytes).into();
    if actual != digest {
        return Err(StoreError::StagedChecksumMismatch);
    }
    Ok((bytes, permissions))
}

fn directory(path: &Path) -> Result<fs::Metadata> {
    let metadata = fs::symlink_metadata(path).map_err(|source| StoreError::PathIo {
        operation: "inspect",
        path: path.to_owned(),
        source,
    })?;
    if !metadata.is_dir() || platform::is_reparse(&metadata) {
        return Err(StoreError::ExpectedDirectory(path.to_owned()));
    }
    Ok(metadata)
}

fn regular(path: &Path) -> Result<fs::Metadata> {
    optional_regular(path)?.ok_or_else(|| StoreError::MissingFile(path.to_owned()))
}

fn optional_regular(path: &Path) -> Result<Option<fs::Metadata>> {
    match fs::symlink_metadata(path) {
        Ok(metadata) => {
            if !metadata.is_file() || platform::is_reparse(&metadata) {
                return Err(StoreError::ExpectedRegularFile(path.to_owned()));
            }
            Ok(Some(metadata))
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(source) => Err(StoreError::PathIo {
            operation: "inspect",
            path: path.to_owned(),
            source,
        }),
    }
}

fn write_new(path: &Path, bytes: &[u8], permissions: Option<Permissions>) -> Result<()> {
    let mut file = platform::create_new(path).map_err(|source| StoreError::PathIo {
        operation: "create",
        path: path.to_owned(),
        source,
    })?;
    file.write_all(bytes)?;
    if let Some(permissions) = permissions {
        file.set_permissions(permissions)?;
    }
    file.sync_all()?;
    Ok(())
}

fn remove_file_if_exists(path: &Path) -> Result<()> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error.into()),
    }
}

fn refresh_name(root: &Path) -> Option<String> {
    let journal = root.join(RECOVERY_JOURNAL_NAME);
    directory(&journal).ok()?;
    let marker = match optional_regular(&journal.join(DECISION)).ok()? {
        Some(_) => DECISION,
        None => DECISION_NEXT,
    };
    let decision = read_decision(&journal.join(marker)).ok()?;
    let (index, _) = verified(&journal.join(INDEX_NEXT), decision.index_digest).ok()?;
    let profiles: IProfiles = serde_yaml_ng::from_slice(&index).ok()?;
    if body_filename(&profiles, &decision.uid).ok()? != decision.file {
        return None;
    }
    let item = profiles.get_item(&decision.uid).ok()?;
    item.name
        .as_deref()
        .filter(|name| !name.trim().is_empty())
        .map(str::to_owned)
}

/// Identifies a pending transaction when this build or volume cannot replay it.
#[cfg(windows)]
pub fn pending_refresh_name(root: &Path) -> Option<String> {
    let lock = File::open(root.join(RECOVERY_LOCK_NAME)).ok()?;
    lock.try_lock_shared().ok()?;
    refresh_name(root)
}

/// Replays a saved decision before the application creates or loads its index.
pub fn recover_pending(root: &Path) -> Result<()> {
    match fs::symlink_metadata(root.join(RECOVERY_JOURNAL_NAME)) {
        Ok(_) => Session::open(root).map(drop),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error.into()),
    }
}

#[cfg(windows)]
pub fn supports_redo(root: &Path) -> Result<bool> {
    Ok(platform::supports_redo(root)?)
}
