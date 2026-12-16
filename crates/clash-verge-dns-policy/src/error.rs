#[derive(Debug, thiserror::Error)]
#[error(transparent)]
pub struct DnsPolicyError(#[from] serde_json::Error);
