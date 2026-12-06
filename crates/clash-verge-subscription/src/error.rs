#[derive(Debug, thiserror::Error)]
pub enum SubscriptionError {
    #[error("the remote profile data is invalid yaml")]
    InvalidYaml(#[source] serde_yaml_ng::Error),
    #[error("profile does not contain `proxies` or `proxy-providers`")]
    MissingProviders,
    // Not an error source on purpose: callers render this through anyhow's `{:#}`
    // chain, which must stay byte-identical to the legacy `anyhow!` message.
    #[error("failed to parse subscription URL: {parse_error:?}, input: {masked_input}")]
    InvalidSubscriptionUrl {
        parse_error: url::ParseError,
        masked_input: String,
    },
}
