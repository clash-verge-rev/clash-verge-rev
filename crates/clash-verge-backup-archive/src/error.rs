#[derive(Debug, thiserror::Error)]
pub enum ArchiveError {
    #[error(transparent)]
    Zip(#[from] zip::result::ZipError),
    #[error(transparent)]
    Io(#[from] std::io::Error),
    #[error("backup contains a symbolic link")]
    Symlink,
    #[error("backup contains an invalid path")]
    InvalidPath,
    #[error("archive contains profile recovery data")]
    ReservedEntry,
    #[error("backup entry length differs from its declared size")]
    SizeMismatch,
}
