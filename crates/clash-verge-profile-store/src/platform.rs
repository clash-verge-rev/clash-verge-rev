#[cfg(windows)]
pub(crate) use native::supports_redo;
pub(crate) use native::{create_dir, create_new, file_identity, is_reparse, open_lock, sync_dir, sync_file, volume};
pub(crate) use std::fs::rename as replace;

pub(crate) struct FileIdentity {
    volume: u64,
    id: u64,
    pub(crate) links: u64,
}

impl PartialEq for FileIdentity {
    fn eq(&self, other: &Self) -> bool {
        self.volume == other.volume && self.id == other.id
    }
}

#[cfg(unix)]
mod native {
    use super::FileIdentity;
    use std::{
        fs::{DirBuilder, File, Metadata, OpenOptions},
        io,
        os::unix::fs::{DirBuilderExt as _, MetadataExt as _, OpenOptionsExt as _},
        path::Path,
    };

    #[expect(clippy::unnecessary_wraps, reason = "The corresponding Windows operation can fail")]
    pub(crate) fn volume(_: &Path, metadata: &Metadata) -> io::Result<u64> {
        Ok(metadata.dev())
    }

    #[expect(clippy::unnecessary_wraps, reason = "The corresponding Windows operation can fail")]
    pub(crate) fn file_identity(_: &Path, metadata: &Metadata) -> io::Result<FileIdentity> {
        Ok(FileIdentity {
            volume: metadata.dev(),
            id: metadata.ino(),
            links: metadata.nlink(),
        })
    }

    pub(crate) const fn is_reparse(_: &Metadata) -> bool {
        false
    }

    pub(crate) fn create_dir(path: &Path) -> io::Result<()> {
        DirBuilder::new().mode(0o700).create(path)
    }

    pub(crate) fn open_lock(path: &Path) -> io::Result<File> {
        OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .mode(0o600)
            .open(path)
    }

    pub(crate) fn create_new(path: &Path) -> io::Result<File> {
        OpenOptions::new().write(true).create_new(true).mode(0o600).open(path)
    }

    pub(crate) fn sync_dir(path: &Path) -> io::Result<()> {
        File::open(path)?.sync_all()
    }

    pub(crate) fn sync_file(path: &Path) -> io::Result<()> {
        File::open(path)?.sync_all()
    }
}

#[cfg(windows)]
mod native {
    use super::FileIdentity;
    use std::{
        fs::{self, File, Metadata, OpenOptions},
        io,
        os::windows::{
            ffi::OsStrExt as _,
            fs::{MetadataExt as _, OpenOptionsExt as _},
            io::AsRawHandle as _,
        },
        path::Path,
    };
    use windows_sys::Win32::{
        Storage::FileSystem::{
            BY_HANDLE_FILE_INFORMATION, FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_BACKUP_SEMANTICS,
            FILE_FLAG_OPEN_REPARSE_POINT, FILE_READ_ATTRIBUTES, GetDriveTypeW, GetFileInformationByHandle,
            GetVolumeInformationByHandleW, GetVolumePathNameW,
        },
        System::WindowsProgramming::DRIVE_FIXED,
    };

    fn path_wide(path: &Path) -> io::Result<Vec<u16>> {
        let mut wide: Vec<_> = path.as_os_str().encode_wide().collect();
        if wide.contains(&0) {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "path contains a NUL"));
        }
        wide.push(0);
        Ok(wide)
    }

    fn open_attributes(path: &Path) -> io::Result<File> {
        // Follow a named alias for identity checks. Managed paths are separately checked with symlink_metadata.
        OpenOptions::new()
            .access_mode(FILE_READ_ATTRIBUTES)
            .custom_flags(FILE_FLAG_BACKUP_SEMANTICS)
            .open(path)
    }

    fn file_info(path: &Path) -> io::Result<BY_HANDLE_FILE_INFORMATION> {
        let file = open_attributes(path)?;
        let mut info = BY_HANDLE_FILE_INFORMATION::default();
        // The output buffer and file handle remain valid for the call.
        let ok = unsafe { GetFileInformationByHandle(file.as_raw_handle(), &raw mut info) };
        if ok == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(info)
    }

    pub(crate) fn volume(path: &Path, _: &Metadata) -> io::Result<u64> {
        Ok(u64::from(file_info(path)?.dwVolumeSerialNumber))
    }

    pub(crate) fn file_identity(path: &Path, _: &Metadata) -> io::Result<FileIdentity> {
        let info = file_info(path)?;
        // The full NTFS file ID fits in 64 bits. ReFS is excluded by supports_redo.
        Ok(FileIdentity {
            volume: u64::from(info.dwVolumeSerialNumber),
            id: (u64::from(info.nFileIndexHigh) << 32) | u64::from(info.nFileIndexLow),
            links: u64::from(info.nNumberOfLinks),
        })
    }

    pub(crate) fn is_reparse(metadata: &Metadata) -> bool {
        metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
    }

    pub(crate) fn supports_redo(root: &Path) -> io::Result<bool> {
        let path = path_wide(root)?;
        let mut volume = vec![0u16; 32_768];
        // The input is NUL-terminated and the output buffer is writable for the stated length.
        let ok = unsafe { GetVolumePathNameW(path.as_ptr(), volume.as_mut_ptr(), volume.len() as u32) };
        if ok == 0 {
            return Err(io::Error::last_os_error());
        }
        // GetVolumePathNameW returned a NUL-terminated volume root.
        if unsafe { GetDriveTypeW(volume.as_ptr()) } != DRIVE_FIXED {
            return Ok(false);
        }

        let file = open_attributes(root)?;
        let mut filesystem = [0u16; 16];
        // The handle remains live. Optional outputs are omitted, except for the writable filesystem buffer.
        let ok = unsafe {
            GetVolumeInformationByHandleW(
                file.as_raw_handle(),
                std::ptr::null_mut(),
                0,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                filesystem.as_mut_ptr(),
                filesystem.len() as u32,
            )
        };
        if ok == 0 {
            return Err(io::Error::last_os_error());
        }
        // MS-FSA 2.1.5.7 documents directory persistence on NTFS. Other filesystems can silently succeed.
        Ok(filesystem.starts_with(&[u16::from(b'N'), u16::from(b'T'), u16::from(b'F'), u16::from(b'S'), 0]))
    }

    pub(crate) fn create_dir(path: &Path) -> io::Result<()> {
        fs::create_dir(path)
    }

    pub(crate) fn open_lock(path: &Path) -> io::Result<File> {
        OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .open(path)
    }

    pub(crate) fn create_new(path: &Path) -> io::Result<File> {
        OpenOptions::new().write(true).create_new(true).open(path)
    }

    pub(crate) fn sync_dir(path: &Path) -> io::Result<()> {
        OpenOptions::new()
            .write(true)
            .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            .open(path)?
            .sync_all()
    }

    pub(crate) fn sync_file(path: &Path) -> io::Result<()> {
        OpenOptions::new()
            .write(true)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .open(path)?
            .sync_all()
    }
}
