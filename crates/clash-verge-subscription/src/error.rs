#[derive(Debug, thiserror::Error)]
pub enum SubscriptionError {
    #[error("the remote profile data is invalid yaml")]
    InvalidYaml(#[source] serde_yaml_ng::Error),
    #[error("profile does not contain `proxies` or `proxy-providers`")]
    MissingProviders,
}
