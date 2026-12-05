use anyhow::{Result, anyhow};
use clash_verge_logging::{Type, logging};
use clash_verge_profile_store::RECOVERY_JOURNAL_NAME;
use parking_lot::Mutex;
use tokio::sync::{RwLock, RwLockReadGuard, RwLockWriteGuard};

static PROFILE_IO: RwLock<()> = RwLock::const_new(());
static BLOCKED: Mutex<Option<StorageBlock>> = Mutex::new(None);

enum StorageBlock {
    Transaction(RecoveryRequired),
    Restore(String),
}

#[derive(Clone, Debug)]
pub(crate) struct RecoveryRequired(Option<String>);

impl std::fmt::Display for RecoveryRequired {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&match self.0.as_deref() {
            Some(name) => clash_verge_i18n::t!("profileRecovery.named", name = name),
            None => clash_verge_i18n::t!("profileRecovery.unknown"),
        })
    }
}

impl std::error::Error for RecoveryRequired {}

pub(crate) fn check() -> Result<()> {
    match BLOCKED.lock().as_ref() {
        Some(StorageBlock::Transaction(recovery)) => Err(recovery.clone().into()),
        Some(StorageBlock::Restore(reason)) => Err(anyhow!("Profile storage requires recovery before use: {reason}")),
        None => Ok(()),
    }
}

pub(crate) fn block(name: Option<&str>, error: &anyhow::Error) -> anyhow::Error {
    logging!(error, Type::Config, "Profile recovery required: {error:#}");
    let mut blocked = BLOCKED.lock();
    if let Some(StorageBlock::Transaction(recovery)) = blocked.as_ref() {
        return recovery.clone().into();
    }
    let recovery = RecoveryRequired(name.filter(|name| !name.trim().is_empty()).map(str::to_owned));
    *blocked = Some(StorageBlock::Transaction(recovery.clone()));
    drop(blocked);
    recovery.into()
}

#[cfg(any(unix, all(windows, feature = "profile-store-windows")))]
fn block_store(error: clash_verge_profile_store::StoreError) -> anyhow::Error {
    match error {
        clash_verge_profile_store::StoreError::NamedRecovery { name, source } => {
            block(Some(&name), &anyhow::Error::from(*source))
        }
        error => block(None, &error.into()),
    }
}

pub(crate) fn block_restore(error: &anyhow::Error) {
    let mut blocked = BLOCKED.lock();
    if !matches!(*blocked, Some(StorageBlock::Transaction(_))) {
        *blocked = Some(StorageBlock::Restore(format!("{error:#}")));
    }
}

pub(crate) async fn write_for_restore() -> Result<(RwLockWriteGuard<'static, ()>, bool)> {
    let guard = PROFILE_IO.write().await;
    let retry = match BLOCKED.lock().as_ref() {
        Some(StorageBlock::Transaction(reason)) => {
            return Err(reason.clone().into());
        }
        Some(StorageBlock::Restore(_)) => true,
        None => false,
    };
    Ok((guard, retry))
}

pub(crate) fn finish_restore(_guard: &RwLockWriteGuard<'_, ()>) {
    let mut blocked = BLOCKED.lock();
    if matches!(*blocked, Some(StorageBlock::Restore(_))) {
        *blocked = None;
    }
}

pub(crate) async fn read() -> Result<RwLockReadGuard<'static, ()>> {
    let guard = PROFILE_IO.read().await;
    check()?;
    Ok(guard)
}

pub(crate) async fn write() -> Result<RwLockWriteGuard<'static, ()>> {
    let guard = PROFILE_IO.write().await;
    check()?;
    Ok(guard)
}

pub(crate) async fn recover_at_startup() -> Result<()> {
    let _guard = write().await?;
    let root = crate::utils::dirs::app_home_dir().map_err(|error| block(None, &error))?;
    if !journal_exists(&root).await.map_err(|error| block(None, &error))? {
        return Ok(());
    }
    tokio::task::spawn_blocking(move || {
        #[cfg(any(unix, all(windows, feature = "profile-store-windows")))]
        return clash_verge_profile_store::recover_pending(&root).map_err(block_store);
        #[cfg(all(windows, not(feature = "profile-store-windows")))]
        return Err(block(
            clash_verge_profile_store::pending_refresh_name(&root).as_deref(),
            &anyhow!("restore the pending profile transaction with redo support enabled"),
        ));
    })
    .await
    .map_err(|error| block(None, &error.into()))?
}

async fn journal_exists(root: &std::path::Path) -> Result<bool> {
    match tokio::fs::symlink_metadata(root.join(RECOVERY_JOURNAL_NAME)).await {
        Ok(_) => Ok(true),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(error) => Err(error.into()),
    }
}

pub(super) async fn commit_refresh(
    uid: String,
    candidate: super::IProfiles,
    body: tristr::alias::String,
) -> Result<super::IProfiles> {
    #[cfg(any(unix, all(windows, feature = "profile-store-windows")))]
    let mut candidate = commit_recoverable_refresh(uid, candidate, body).await?;
    #[cfg(not(any(unix, all(windows, feature = "profile-store-windows"))))]
    let mut candidate = {
        write_legacy_refresh(&crate::utils::dirs::app_home_dir()?, &uid, &candidate, body.as_bytes()).await?;
        candidate
    };
    for item in candidate.items.iter_mut().flatten() {
        item.file_data = None;
    }
    Ok(candidate)
}

#[cfg(any(not(unix), test))]
async fn write_legacy_refresh(
    root: &std::path::Path,
    uid: &str,
    candidate: &super::IProfiles,
    body: &[u8],
) -> Result<()> {
    use anyhow::Context as _;

    let file = candidate
        .get_item(uid)?
        .file
        .as_deref()
        .context("missing profile filename")?;
    let path = root.join(crate::utils::dirs::PROFILES_DIR).join(file);
    let mut target = tokio::fs::File::create(path)
        .await
        .with_context(|| format!("failed to write to file \"{file}\""))?;
    use tokio::io::AsyncWriteExt as _;
    async {
        target.write_all(body).await?;
        target.flush().await
    }
    .await
    .with_context(|| format!("profile body {file} may be incomplete; the index was not updated"))?;
    drop(target);
    let mut created = Vec::new();
    let result: Result<()> = async {
        for item in candidate.items.iter().flatten() {
            let Some(data) = &item.file_data else { continue };
            let name = item.file.as_deref().context("missing companion filename")?;
            super::profiles::validate_profile_file(name)?;
            let path = root.join(crate::utils::dirs::PROFILES_DIR).join(name);
            let mut options = tokio::fs::OpenOptions::new();
            options.create_new(true).write(true);
            #[cfg(windows)]
            {
                use windows_sys::Win32::Storage::FileSystem::{DELETE, FILE_GENERIC_WRITE, FILE_SHARE_READ};
                options
                    .access_mode(FILE_GENERIC_WRITE | DELETE)
                    .share_mode(FILE_SHARE_READ);
            }
            let mut file = options.open(&path).await?;
            let written = async {
                file.write_all(data.as_bytes()).await?;
                file.flush().await
            }
            .await;
            created.push((path, file));
            written?;
        }
        super::profiles::save_profile_index(&root.join(crate::utils::dirs::PROFILE_YAML), candidate).await
    }
    .await;
    if let Err(error) = result {
        let mut error = error;
        for (path, file) in created {
            #[cfg(windows)]
            let cleanup = {
                use std::os::windows::io::AsRawHandle as _;
                use windows_sys::Win32::Storage::FileSystem::{
                    FILE_DISPOSITION_INFO, FileDispositionInfo, SetFileInformationByHandle,
                };
                let disposition = FILE_DISPOSITION_INFO { DeleteFile: 1 };
                // Remove only the file this refresh created, even if its parent has been renamed.
                let deleted = unsafe {
                    SetFileInformationByHandle(
                        file.as_raw_handle(),
                        FileDispositionInfo,
                        (&raw const disposition).cast(),
                        std::mem::size_of::<FILE_DISPOSITION_INFO>() as u32,
                    )
                };
                if deleted == 0 {
                    Err(std::io::Error::last_os_error())
                } else {
                    Ok(())
                }
            };
            #[cfg(not(windows))]
            let cleanup = {
                drop(file);
                tokio::fs::remove_file(&path).await
            };
            if let Err(cleanup) = cleanup {
                error = error.context(format!("failed to clean up {}: {cleanup}", path.display()));
            }
        }
        return Err(error)
            .with_context(|| format!("profile body was written to {file}, but the index was not updated"));
    }
    Ok(())
}

#[cfg(any(unix, all(windows, feature = "profile-store-windows")))]
async fn commit_recoverable_refresh(
    uid: String,
    candidate: super::IProfiles,
    body: tristr::alias::String,
) -> Result<super::IProfiles> {
    use clash_verge_profile_store::{CommitOutcome, Session};

    let root = crate::utils::dirs::app_home_dir()?;
    #[cfg(windows)]
    {
        let probe_root = root.clone();
        let supported =
            tokio::task::spawn_blocking(move || clash_verge_profile_store::supports_redo(&probe_root)).await??;
        if !supported {
            if journal_exists(&root).await? {
                let error = anyhow!("Profile refresh journal requires a supported NTFS volume");
                return Err(block(
                    clash_verge_profile_store::pending_refresh_name(&root).as_deref(),
                    &error,
                ));
            }
            write_legacy_refresh(&root, &uid, &candidate, body.as_bytes()).await?;
            return Ok(candidate);
        }
    }
    let result = tokio::task::spawn_blocking(move || {
        let session = Session::open(&root).map_err(|error| {
            match std::fs::symlink_metadata(root.join(RECOVERY_JOURNAL_NAME)) {
                Err(status) if status.kind() == std::io::ErrorKind::NotFound => error.into(),
                _ => block_store(error),
            }
        })?;
        let item = candidate.get_item(&uid)?;
        if let Some(file) = item.file.as_deref()
            && !file.contains(['/', '\\', '\0'])
            && (!cfg!(windows) || !file.contains(':'))
            && !matches!(file, "" | "." | "..")
        {
            let path = root.join("profiles").join(file);
            match std::fs::symlink_metadata(&path) {
                Ok(metadata) if metadata.is_file() => {
                    std::fs::OpenOptions::new().write(true).open(&path)?;
                }
                Ok(_) => {}
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                Err(error) => return Err(error.into()),
            }
        }
        match session.commit_refresh(&uid, &candidate, body.as_bytes()) {
            CommitOutcome::Committed => Ok(candidate),
            CommitOutcome::CommittedCleanupPending(error) => {
                let _ = block(item.name.as_deref(), &error.into());
                Ok(candidate)
            }
            CommitOutcome::Retryable(error) => {
                Err(anyhow::Error::from(error).context("profile refresh stopped before commit"))
            }
            CommitOutcome::RetryCleanupFailed(error) => {
                let error = anyhow::Error::from(error);
                Err(block(item.name.as_deref(), &error).context("failed to discard the incomplete profile refresh"))
            }
            CommitOutcome::NeedsRecovery(error) => {
                let error = anyhow::Error::from(error);
                Err(block(item.name.as_deref(), &error))
            }
        }
    })
    .await;
    match result {
        Ok(result) => result,
        Err(error) => {
            let error = anyhow::Error::from(error).context("profile storage worker stopped unexpectedly");
            Err(block(None, &error))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recovery_message_identifies_the_subscription_in_the_active_language() {
        let named = RecoveryRequired(Some("工作线路".into())).to_string();
        assert!(named.contains("工作线路"));
        let unknown = RecoveryRequired(None).to_string();
        assert!(!unknown.contains("工作线路"));
        assert_ne!(unknown, "profileRecovery.unknown");
    }

    #[tokio::test]
    async fn legacy_refresh_reports_a_written_body_when_index_replace_fails() -> Result<()> {
        let home = tempfile::tempdir()?;
        let root = home.path();
        std::fs::create_dir(root.join("profiles"))?;
        std::fs::create_dir(root.join("profiles.yaml"))?;
        let mut profiles: super::super::IProfiles =
            serde_yaml_ng::from_str("items: [{uid: r, file: old.yaml}, {uid: s, type: script, file: s.js}]")?;
        profiles.get_item_mut("s")?.file_data = Some("template".into());
        let result = write_legacy_refresh(root, "r", &profiles, b"new body").await;
        assert_eq!(std::fs::read(root.join("profiles/old.yaml"))?, b"new body");
        assert!(result.unwrap_err().to_string().contains("body was written"));
        assert!(!root.join("profiles/s.js").exists());
        Ok(())
    }
}
