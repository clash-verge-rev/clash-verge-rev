#[derive(Debug, thiserror::Error)]
#[error("failed to get the profile item \"uid:{uid}\"")]
pub struct ProfileNotFound {
    pub(super) uid: String,
}

#[derive(Debug, thiserror::Error)]
#[error("profile file must be a single filename")]
pub struct InvalidProfileFile;
