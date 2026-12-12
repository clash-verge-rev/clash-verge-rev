#[derive(Debug, thiserror::Error)]
pub enum SubscriptionError {
    #[error("the remote profile data is invalid yaml")]
    InvalidYaml(#[source] serde_yaml_ng::Error),
    #[error("profile does not contain `proxies` or `proxy-providers`")]
    MissingProviders,
    // Deliberately not an error source: callers print the anyhow chain with `{:#}`, which would append the
    // parse error's display and change the message that `an_unparsable_url_is_reported_masked` pins.
    #[error("failed to parse subscription URL: {parse_error:?}, input: {masked_input}")]
    InvalidSubscriptionUrl {
        parse_error: url::ParseError,
        masked_input: String,
    },
}
