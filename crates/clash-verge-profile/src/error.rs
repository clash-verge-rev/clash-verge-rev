#[derive(Debug, thiserror::Error)]
#[error("failed to get the profile item \"uid:{uid}\"")]
pub struct ProfileNotFound {
    pub(super) uid: String,
}

#[derive(Debug, thiserror::Error)]
pub enum ProfilePatchError {
    #[error("profile file must be a single filename")]
    InvalidFile,
    #[error("failed to find the profile item \"uid:{0}\"")]
    NotFound(String),
}

#[derive(Debug, thiserror::Error)]
#[error("failed to get the profile item url")]
pub struct MissingProfileUrl;

#[derive(Debug, thiserror::Error)]
#[error("profile source changed during refresh")]
pub struct ProfileSourceChanged;
