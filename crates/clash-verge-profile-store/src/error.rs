use std::{io, path::PathBuf};

#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error("could not recover subscription “{name}”: {source}")]
    NamedRecovery { name: String, source: Box<Self> },
    #[error(transparent)]
    Io(#[from] io::Error),
    #[error("{operation} {}", path.display())]
    PathIo {
        operation: &'static str,
        path: PathBuf,
        #[source]
        source: io::Error,
    },
    #[error(transparent)]
    IndexYaml(#[from] serde_yaml_ng::Error),
    #[error(transparent)]
    SerializeDecision(#[from] serde_json::Error),
    #[error("invalid refresh decision")]
    InvalidDecision(#[source] serde_json::Error),
    #[error(transparent)]
    ProfileNotFound(#[from] clash_verge_profile::ProfileNotFound),
    #[error("index and body must share a filesystem")]
    DifferentVolumes,
    #[cfg(windows)]
    #[error("profile recovery requires a supported NTFS volume")]
    UnsupportedVolume,
    #[error("profile UID is shared")]
    SharedUid,
    #[error("profile is missing from the on-disk index")]
    ProfileMissingFromDisk,
    #[error("profile source is ambiguous")]
    AmbiguousProfile,
    #[error("profile must be remote")]
    NotRemote,
    #[error("body filename changed")]
    FilenameChanged,
    #[error("body filename is shared")]
    SharedFilename,
    #[error("new body path already exists")]
    ExistingBodyPath,
    #[error("decision is oversized")]
    OversizedDecision,
    #[error("unknown refresh decision version")]
    UnknownDecisionVersion,
    #[error("refresh decision target does not match the staged index")]
    DecisionTargetMismatch,
    #[error("staged content checksum mismatch")]
    StagedChecksumMismatch,
    #[error("refresh marker is missing for an inconsistent pair")]
    InconsistentUnmarkedPair,
    #[error("journal is not a directory")]
    InvalidJournal,
    #[error("decision is not a regular file")]
    InvalidDecisionFile,
    #[error("invalid profile filename")]
    InvalidFilename,
    #[cfg(windows)]
    #[error("invalid Windows profile filename")]
    InvalidWindowsFilename,
    #[error("missing profile filename")]
    MissingFilename,
    #[error("UID or filename is shared")]
    SharedUidOrFilename,
    #[error("profile body is hard linked")]
    HardLinkedBody,
    #[error("profile file has a filesystem alias")]
    AliasedBody,
    #[error("live content changed outside the refresh transaction: {}", .0.display())]
    LiveContentChanged(PathBuf),
    #[error("expected directory {}", .0.display())]
    ExpectedDirectory(PathBuf),
    #[error("expected regular file {}", .0.display())]
    ExpectedRegularFile(PathBuf),
    #[error("missing {}", .0.display())]
    MissingFile(PathBuf),
}
