#[derive(Debug, thiserror::Error)]
#[error("failed to get the profile item \"uid:{uid}\"")]
pub struct ProfileNotFound {
    pub(super) uid: String,
}
