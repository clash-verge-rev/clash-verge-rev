mod error;

pub use error::ArchiveError;

use std::io::{Seek, Write};
use zip::{CompressionMethod, ZipWriter, write::SimpleFileOptions};

pub struct BackupWriter<W: Write + Seek> {
    zip: ZipWriter<W>,
    options: SimpleFileOptions,
}

impl<W: Write + Seek> BackupWriter<W> {
    pub fn new(target: W) -> Result<Self, ArchiveError> {
        let mut zip = ZipWriter::new(target);
        zip.add_directory("profiles/", SimpleFileOptions::default())?;
        let options = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
        Ok(Self { zip, options })
    }

    pub fn start_profile<'a>(&'a mut self, filename: &str) -> Result<impl Write + use<'a, W>, ArchiveError> {
        self.start_file(&format!("profiles/{filename}"))
    }

    pub fn start_file<'a>(&'a mut self, name: &str) -> Result<impl Write + use<'a, W>, ArchiveError> {
        self.zip.start_file_with_options(self.options.name(name.as_bytes()))?;
        Ok(&mut self.zip)
    }

    pub fn finish(self) -> Result<W, ArchiveError> {
        Ok(self.zip.finish()?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Cursor, Read as _};
    use zip::ZipArchive;

    #[test]
    fn writes_the_backup_layout() -> Result<(), ArchiveError> {
        let mut writer = BackupWriter::new(Cursor::new(Vec::new()))?;
        writer.start_profile("example.yaml")?.write_all(b"proxies: []\n")?;
        writer.start_file("profiles.yaml")?.write_all(b"items: []\n")?;
        let source = writer.finish()?;

        let mut zip = ZipArchive::new(source)?;
        assert_eq!(zip.len(), 3);
        assert_eq!(zip.by_index(0)?.name()?, "profiles/");
        let profile_time = {
            let mut entry = zip.by_index(1)?;
            assert_eq!(entry.name()?, "profiles/example.yaml");
            assert_eq!(entry.compression(), CompressionMethod::Stored);
            let mut contents = Vec::new();
            entry.read_to_end(&mut contents)?;
            assert_eq!(contents, b"proxies: []\n");
            entry.last_modified()
        };
        let index = zip.by_index(2)?;
        assert_eq!(index.name()?, "profiles.yaml");
        assert_eq!(index.last_modified(), profile_time);
        Ok(())
    }
}
