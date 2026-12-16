use std::path::PathBuf;

#[derive(Debug, thiserror::Error)]
pub enum RuntimeBundleError {
    #[error(transparent)]
    Io(#[from] std::io::Error),
    #[error("failed to read runtime config {path:?}")]
    ReadConfig {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("failed to parse runtime config {path:?}")]
    ParseConfig {
        path: PathBuf,
        #[source]
        source: serde_yaml_ng::Error,
    },
    #[error("runtime config has no parent directory")]
    MissingConfigDirectory,
    #[error("runtime provider destination {0:?} is declared for two different sources")]
    DifferentSources(String),
    #[error("runtime provider destination {0:?} is claimed more than once")]
    DuplicateDestination(String),
    #[error("local runtime provider is unavailable: {path:?}")]
    LocalProviderUnavailable {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("local runtime provider is outside the config root: {0:?}")]
    LocalProviderOutsideRoot(PathBuf),
    #[error("runtime provider destination traverses outside the runtime")]
    DestinationOutsideRuntime,
    #[error("runtime provider path has no existing ancestor: {0:?}")]
    MissingAncestor(PathBuf),
    #[error("runtime provider path is outside the config root: {0:?}")]
    ProviderOutsideRoot(PathBuf),
    #[error("local runtime provider destination traverses outside the runtime")]
    LocalDestinationOutsideRuntime,
    #[error("local runtime provider destination is empty")]
    EmptyDestination,
    #[error("no mihomo release asset for {os}-{arch}")]
    UnsupportedPlatform { os: &'static str, arch: &'static str },
}
