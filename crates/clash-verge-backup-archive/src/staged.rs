use cap_fs_ext::{MetadataExt as _, OpenOptionsFollowExt as _, OpenOptionsMaybeDirExt as _, OpenOptionsSyncExt as _};
use cap_primitives::fs as cap;
use std::{
    collections::BTreeMap,
    fs::{self, File},
    io::{self, ErrorKind},
    path::{Component, Path, PathBuf},
};

pub(super) struct Entry {
    pub path: PathBuf,
    pub directory: bool,
    pub mode: Option<u32>,
}

#[derive(Debug, thiserror::Error)]
#[error("{source}")]
pub struct InstallError {
    pub live_changed: bool,
    #[source]
    source: io::Error,
}

pub struct StagedBackup {
    pub(super) files: tempfile::TempDir,
    pub(super) entries: Vec<Entry>,
}

impl StagedBackup {
    pub fn path(&self) -> &Path {
        self.files.path()
    }

    pub fn install(self, destination: &Path) -> Result<(), InstallError> {
        let mut live_changed = false;
        self.install_files(destination, &mut live_changed)
            .map_err(|source| InstallError { live_changed, source })
    }

    fn install_files(&self, destination: &Path, changed: &mut bool) -> io::Result<()> {
        let destination = destination.canonicalize()?;
        let staging = self.path().canonicalize()?;
        let staged_dir = cap::open_ambient_dir(&staging, cap_primitives::ambient_authority())?;
        let staged_dir = cap::Metadata::from_file(&staged_dir)?;
        let root = cap::open_ambient_dir(&destination, cap_primitives::ambient_authority())?;
        let mut modes = BTreeMap::new();
        for entry in &self.entries {
            if entry.path.as_os_str().is_empty() {
                continue;
            }
            let relative = resolve(&destination, &entry.path, &staging, &mut 40, true)?;
            if relative.as_os_str().is_empty() {
                return Err(invalid_target());
            }
            let parent = open_dirs(
                &root,
                relative.parent().ok_or_else(invalid_target)?,
                &staged_dir,
                changed,
            )?;
            let name = Path::new(relative.file_name().ok_or_else(invalid_target)?);
            if entry.directory {
                open_child_dir(&parent.dir, name, &staged_dir, changed)?;
            } else {
                let source = staging.join(&entry.path);
                copy_file(&staging, &source, &parent.dir, name, entry.mode, changed)?;
            }
            #[cfg(windows)]
            let mode = fs::metadata(staging.join(&entry.path))?
                .permissions()
                .readonly()
                .then_some(0o444);
            #[cfg(not(windows))]
            let mode = entry.mode;
            if let Some(mode) = mode {
                modes.insert(relative, mode);
            } else if !entry.directory {
                modes.remove(&relative);
            }
        }
        for (path, mode) in modes.into_iter().rev() {
            let parent = open_dirs(&root, path.parent().ok_or_else(invalid_target)?, &staged_dir, changed)?;
            let name = Path::new(path.file_name().ok_or_else(invalid_target)?);
            set_mode(&parent.dir, name, mode)?;
            *changed = true;
        }
        Ok(())
    }
}

fn invalid_target() -> io::Error {
    io::Error::new(ErrorKind::PermissionDenied, "invalid backup installation target")
}

fn relative_link<'a>(home: &Path, target: &'a Path) -> io::Result<&'a Path> {
    if let Ok(relative) = target.strip_prefix(home) {
        return Ok(relative);
    }
    #[cfg(windows)]
    {
        use std::path::Prefix;
        let volume = |prefix| match prefix {
            Prefix::Disk(drive) | Prefix::VerbatimDisk(drive) => Prefix::Disk(drive.to_ascii_uppercase()),
            Prefix::VerbatimUNC(server, share) => Prefix::UNC(server, share),
            other => other,
        };
        let mut home = home.components();
        let mut target = target.components();
        if let (Some(Component::Prefix(base)), Some(Component::Prefix(link))) = (home.next(), target.next())
            && volume(base.kind()) == volume(link.kind())
        {
            return target
                .as_path()
                .strip_prefix(home.as_path())
                .map_err(|_| invalid_target());
        }
    }
    Err(invalid_target())
}

// Resolve existing links within the home, then reopen the resolved components without following links.
// A file entry replaces its leaf link only after its target has passed the same containment check.
fn resolve(home: &Path, path: &Path, staging: &Path, hops: &mut u8, keep_leaf: bool) -> io::Result<PathBuf> {
    let mut out = PathBuf::new();
    let mut components = path.components().peekable();
    let mut missing = false;
    while let Some(component) = components.next() {
        match component {
            Component::Normal(name) => out.push(name),
            Component::CurDir => continue,
            Component::ParentDir if !missing && out.pop() => continue,
            _ => return Err(invalid_target()),
        }
        let full = home.join(&out);
        if full.starts_with(staging) {
            return Err(invalid_target());
        }
        match fs::symlink_metadata(&full) {
            Ok(meta) if meta.is_symlink() => {
                *hops = hops.checked_sub(1).ok_or_else(invalid_target)?;
                let link = fs::read_link(&full)?;
                let target = if link.is_absolute() {
                    relative_link(home, &link)?.to_owned()
                } else {
                    out.parent().ok_or_else(invalid_target)?.join(link)
                };
                let checked = resolve(home, &target, staging, hops, false)?;
                if !keep_leaf || components.peek().is_some() {
                    missing |= !home.join(&checked).try_exists()?;
                    out = checked;
                }
            }
            Ok(_) => {}
            Err(err) if err.kind() == ErrorKind::NotFound => missing = true,
            Err(err) => return Err(err),
        }
    }
    Ok(out)
}

struct PinnedDir {
    dir: File,
    #[cfg(windows)]
    ancestors: Vec<File>,
}

fn is_staging_directory(dir: &File, staging: &cap::Metadata) -> io::Result<bool> {
    let meta = cap::Metadata::from_file(dir)?;
    Ok(meta.dev() == staging.dev() && meta.ino() == staging.ino())
}

fn open_dirs(root: &File, path: &Path, staging: &cap::Metadata, changed: &mut bool) -> io::Result<PinnedDir> {
    let mut parent = PinnedDir {
        dir: root.try_clone()?,
        #[cfg(windows)]
        ancestors: Vec::new(),
    };
    for component in path.components() {
        let Component::Normal(name) = component else {
            return Err(invalid_target());
        };
        let child = open_child_dir(&parent.dir, Path::new(name), staging, changed)?;
        #[cfg(windows)]
        parent.ancestors.push(parent.dir);
        parent.dir = child;
    }
    Ok(parent)
}

fn open_child_dir(parent: &File, name: &Path, staging: &cap::Metadata, changed: &mut bool) -> io::Result<File> {
    #[cfg(unix)]
    let options = cap::DirBuilderExt::mode(&mut cap::DirOptions::new(), 0o700).clone();
    #[cfg(not(unix))]
    let options = cap::DirOptions::new();
    match cap::create_dir(parent, name, &options) {
        Ok(()) => *changed = true,
        Err(error) if error.kind() == ErrorKind::AlreadyExists => {}
        #[cfg(windows)]
        Err(error)
            if error.kind() == ErrorKind::PermissionDenied
                && cap::stat(parent, name, cap::FollowSymlinks::No).is_ok() => {}
        Err(error) => return Err(error),
    }
    #[cfg(windows)]
    {
        use cap::OpenOptionsExt as _;
        use windows_sys::Win32::Storage::FileSystem::FILE_SHARE_READ;
        let mut opts = cap::OpenOptions::new();
        opts.read(true)
            .maybe_dir(true)
            .follow(cap::FollowSymlinks::No)
            .share_mode(FILE_SHARE_READ);
        let dir = cap::open(parent, name, &opts)?;
        let meta = dir.metadata()?;
        check_storage_filter(&dir)?;
        if !meta.is_dir() || is_staging_directory(&dir, staging)? {
            return Err(invalid_target());
        }
        Ok(dir)
    }
    #[cfg(not(windows))]
    {
        let dir = cap::open_dir_nofollow(parent, name)?;
        if is_staging_directory(&dir, staging)? {
            return Err(invalid_target());
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt as _;
            let mode = dir.metadata()?.permissions().mode();
            if mode & 0o700 != 0o700 {
                cap::set_permissions(&dir, Path::new("."), cap::PermissionsExt::from_mode(mode | 0o700))?;
                *changed = true;
            }
        }
        Ok(dir)
    }
}

fn open_source(staging: &Path, source: &Path) -> io::Result<File> {
    match File::open(source) {
        #[cfg(unix)]
        Err(error) if error.kind() == ErrorKind::PermissionDenied => {
            use std::os::unix::fs::PermissionsExt as _;
            // Staging has the final archive modes, including unreadable files and directories.
            let mut path = staging.to_owned();
            for component in source.strip_prefix(staging).map_err(|_| invalid_target())?.components() {
                path.push(component);
                let meta = path.symlink_metadata()?;
                let needed = if meta.is_dir() { 0o700 } else { 0o400 };
                let mode = meta.permissions().mode();
                if mode & needed != needed {
                    fs::set_permissions(&path, fs::Permissions::from_mode(mode | needed))?;
                }
            }
            File::open(source)
        }
        result => {
            let _ = staging;
            result
        }
    }
}

fn copy_file(
    staging: &Path,
    source: &Path,
    parent: &File,
    name: &Path,
    mode: Option<u32>,
    changed: &mut bool,
) -> io::Result<()> {
    let mut input = open_source(staging, source)?;

    let mut options = cap::OpenOptions::new();
    options.write(true).follow(cap::FollowSymlinks::No).nonblock(true);
    #[cfg(windows)]
    cap::OpenOptionsExt::share_mode(&mut options, windows_sys::Win32::Storage::FileSystem::FILE_SHARE_READ);
    #[cfg(unix)]
    cap::OpenOptionsExt::mode(&mut options, if mode.is_some() { 0o600 } else { 0o666 });
    #[cfg(not(unix))]
    let _ = mode;
    match cap::stat(parent, name, cap::FollowSymlinks::No) {
        Ok(metadata) => {
            let replace = metadata.is_symlink() || metadata.is_file() && metadata.nlink() > 1;
            #[cfg(windows)]
            let replace = {
                let mut replace = replace;
                use windows_sys::Win32::Storage::FileSystem::{
                    FILE_ATTRIBUTE_OFFLINE, FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS, FILE_ATTRIBUTE_RECALL_ON_OPEN,
                    FILE_ATTRIBUTE_REPARSE_POINT, FILE_READ_ATTRIBUTES,
                };
                let attrs = cap::MetadataExt::file_attributes(&metadata);
                if !metadata.is_symlink() && attrs & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
                    let mut query = cap::OpenOptions::new();
                    cap::OpenOptionsExt::access_mode(&mut query, FILE_READ_ATTRIBUTES);
                    let pinned = cap::open(parent, name, query.follow(cap::FollowSymlinks::No))?;
                    check_storage_filter(&pinned)?;
                    replace |= attrs
                        & (FILE_ATTRIBUTE_OFFLINE
                            | FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS
                            | FILE_ATTRIBUTE_RECALL_ON_OPEN)
                        != 0;
                }
                replace
            };
            if replace {
                #[cfg(windows)]
                if cap::MetadataExt::file_attributes(&metadata)
                    & windows_sys::Win32::Storage::FileSystem::FILE_ATTRIBUTE_DIRECTORY
                    != 0
                {
                    cap::remove_dir(parent, name)?;
                } else {
                    cap::remove_file(parent, name)?;
                }
                #[cfg(not(windows))]
                cap::remove_file(parent, name)?;
                *changed = true;
            } else if !metadata.is_file() {
                return Err(invalid_target());
            }
        }
        Err(error) if error.kind() == ErrorKind::NotFound => {}
        Err(error) => return Err(error),
    }
    let mut output = match cap::open(parent, name, &options) {
        Err(error) if error.kind() == ErrorKind::NotFound => {
            let file = cap::open(parent, name, options.create_new(true))?;
            *changed = true;
            file
        }
        result => result?,
    };
    let meta = cap::Metadata::from_file(&output)?;
    if !meta.is_file() || meta.nlink() != 1 {
        return Err(invalid_target());
    }
    #[cfg(windows)]
    check_storage_filter(&output)?;
    output.set_len(0)?;
    *changed = true;
    io::copy(&mut input, &mut output)?;
    output.set_modified(input.metadata()?.modified()?)?;
    Ok(())
}

fn set_mode(parent: &File, name: &Path, mode: u32) -> io::Result<()> {
    let mut options = cap::OpenOptions::new();
    options
        .read(true)
        .follow(cap::FollowSymlinks::No)
        .maybe_dir(true)
        .nonblock(true);
    #[cfg(windows)]
    {
        use windows_sys::Win32::Storage::FileSystem::{FILE_READ_ATTRIBUTES, FILE_SHARE_READ, FILE_WRITE_ATTRIBUTES};
        cap::OpenOptionsExt::access_mode(&mut options, FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES);
        cap::OpenOptionsExt::share_mode(&mut options, FILE_SHARE_READ);
    }
    let file = match cap::open(parent, name, &options) {
        #[cfg(unix)]
        Err(error) if error.kind() == ErrorKind::PermissionDenied => {
            cap::open(parent, name, options.read(false).write(true))?
        }
        result => result?,
    };
    let meta = cap::Metadata::from_file(&file)?;
    if !(meta.is_dir() || meta.is_file() && meta.nlink() == 1) {
        return Err(invalid_target());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;
        file.set_permissions(fs::Permissions::from_mode(mode))
    }
    #[cfg(windows)]
    {
        check_storage_filter(&file)?;
        let mut permissions = file.metadata()?.permissions();
        permissions.set_readonly(mode & 0o222 == 0);
        file.set_permissions(permissions)
    }
}

#[cfg(windows)]
fn check_storage_filter(file: &File) -> io::Result<()> {
    use std::os::windows::{fs::MetadataExt as _, io::AsRawHandle as _};
    use windows_sys::Win32::{
        Storage::FileSystem::{
            FILE_ATTRIBUTE_REPARSE_POINT, FILE_ATTRIBUTE_TAG_INFO, FileAttributeTagInfo, GetFileInformationByHandleEx,
        },
        System::SystemServices::{
            IO_REPARSE_TAG_CLOUD, IO_REPARSE_TAG_CLOUD_MASK, IO_REPARSE_TAG_DEDUP, IO_REPARSE_TAG_FILE_PLACEHOLDER,
            IO_REPARSE_TAG_HSM, IO_REPARSE_TAG_HSM2, IO_REPARSE_TAG_ONEDRIVE, IO_REPARSE_TAG_SIS,
            IO_REPARSE_TAG_STORAGE_SYNC, IO_REPARSE_TAG_WOF,
        },
    };

    if file.metadata()?.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0 {
        return Ok(());
    }
    let mut info = FILE_ATTRIBUTE_TAG_INFO::default();
    // Inspect the pinned object, so a pathname swap cannot change which filter is classified.
    if unsafe {
        GetFileInformationByHandleEx(
            file.as_raw_handle(),
            FileAttributeTagInfo,
            (&raw mut info).cast(),
            size_of::<FILE_ATTRIBUTE_TAG_INFO>() as u32,
        )
    } == 0
    {
        return Err(io::Error::last_os_error());
    }
    let tag = info.ReparseTag;
    if tag & !IO_REPARSE_TAG_CLOUD_MASK == IO_REPARSE_TAG_CLOUD
        || matches!(
            tag,
            IO_REPARSE_TAG_ONEDRIVE
                | IO_REPARSE_TAG_FILE_PLACEHOLDER
                | IO_REPARSE_TAG_WOF
                | IO_REPARSE_TAG_DEDUP
                | IO_REPARSE_TAG_STORAGE_SYNC
                | 0x9000_0027
                | IO_REPARSE_TAG_HSM2
                | IO_REPARSE_TAG_HSM
                | IO_REPARSE_TAG_SIS
                | 0xC000_0014
        )
    {
        Ok(())
    } else {
        Err(invalid_target())
    }
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;

    #[test]
    fn absolute_links_may_use_an_ordinary_prefix_for_the_same_home() {
        let drive = Path::new(r"\\?\C:\home");
        let share = Path::new(r"\\?\UNC\server\share\home");
        assert_eq!(
            relative_link(drive, Path::new(r"c:\home\data")).ok(),
            Some(Path::new("data"))
        );
        assert_eq!(
            relative_link(share, Path::new(r"\\server\share\home\data")).ok(),
            Some(Path::new("data"))
        );
        assert!(relative_link(drive, Path::new(r"D:\home\data")).is_err());
        assert!(relative_link(share, Path::new(r"\\server\other\home\data")).is_err());
        assert!(relative_link(drive, Path::new(r"C:\home-other\data")).is_err());
    }
}
