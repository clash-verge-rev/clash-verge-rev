use super::is_plain_token;
use anyhow::{Context as _, Result, anyhow, bail, ensure};
use regex::Regex;
use serde::Deserialize;
use std::{collections::HashMap, num::NonZeroUsize};

const MANIFEST: &str = include_str!("../../../binaries.toml");

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest {
    core: HashMap<String, Core>,
}

impl Manifest {
    fn take_core(mut self, core: &str) -> Result<Core> {
        self.core
            .remove(core)
            .with_context(|| format!("binaries.toml: missing core.{core}"))
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Core {
    asset: String,
    version_pattern: String,
    tag: String,
    probe: VersionProbe,
    version_file: Option<String>,
    checksums: Option<String>,
    version_asset: Option<String>,
    license: Option<LicenseSpec>,
    #[serde(default)]
    compare_sha256: bool,
    #[serde(default)]
    windows: Vec<ArchitectureGroup>,
    #[serde(default)]
    linux: Vec<ArchitectureGroup>,
    #[serde(default)]
    macos: Vec<ArchitectureGroup>,
}

impl Core {
    fn select_group(&mut self, os: &str, arch: &str, key: &str) -> Result<SelectedGroup> {
        let groups = match os {
            "windows" => std::mem::take(&mut self.windows),
            "linux" => std::mem::take(&mut self.linux),
            "macos" => std::mem::take(&mut self.macos),
            _ => bail!("{key} is unsupported"),
        };
        ensure!(!groups.is_empty(), "missing {key}");
        let mut group = exactly_one(
            groups.into_iter().filter(|group| group.targets.contains_key(arch)),
            || format!("{key} has no asset for {arch}"),
            || format!("{key} has duplicate entries for {arch}"),
        )?;
        ensure!(!group.sources.is_empty(), "{key} has no sources for {arch}");
        let target = group
            .targets
            .remove(arch)
            .with_context(|| format!("{key} has no asset for {arch}"))?;
        ensure!(is_plain_token(&target), "{key} invalid target for {arch}: {target:?}");
        Ok(SelectedGroup {
            archive: group.archive,
            sources: group.sources,
            target,
        })
    }
}

struct SelectedGroup {
    archive: Archive,
    sources: Vec<String>,
    target: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ArchitectureGroup {
    archive: Archive,
    sources: Vec<String>,
    targets: HashMap<String, String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LicenseSpec {
    asset: String,
    file: String,
}

impl LicenseSpec {
    fn validate(self, key: &str) -> Result<Self> {
        ensure!(
            is_plain_token(&self.asset) && is_plain_token(&self.file),
            "{key} invalid license configuration"
        );
        Ok(self)
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct VersionProbe {
    pub arg: String,
    field: NonZeroUsize,
    prefix: Option<String>,
    fields: Option<NonZeroUsize>,
}

impl VersionProbe {
    fn validate(self, key: &str) -> Result<Self> {
        ensure!(!self.arg.is_empty(), "{key} missing probe argument");
        if let Some(fields) = self.fields {
            ensure!(self.field <= fields, "{key} probe.field exceeds probe.fields");
        }
        Ok(self)
    }

    pub fn parse<'a>(&self, stdout: &'a str) -> Option<&'a str> {
        let mut selected = None;
        let mut count = 0usize;
        for (index, token) in stdout.split_whitespace().enumerate() {
            if index == 0
                && let Some(prefix) = &self.prefix
                && token != prefix
            {
                return None;
            }
            if index + 1 == self.field.get() {
                selected = Some(token);
            }
            count += 1;
        }
        if let Some(expected) = self.fields
            && count != expected.get()
        {
            return None;
        }
        selected
    }
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum Archive {
    Zip,
    Gz,
    Raw,
}

impl Archive {
    const fn extension(self) -> &'static str {
        match self {
            Self::Zip => "zip",
            Self::Gz => "gz",
            Self::Raw => "",
        }
    }
}

enum MetadataSource {
    VersionFile(reqwest::Url),
    Checksums(reqwest::Url),
    ChecksumsWithVersionFile {
        checksums: reqwest::Url,
        version_asset: String,
    },
}

impl MetadataSource {
    fn from_config(
        checksums: Option<String>,
        version_file: Option<String>,
        version_asset: Option<String>,
        key: &str,
    ) -> Result<Self> {
        match (checksums, version_file, version_asset) {
            (Some(url), None, None) => Ok(Self::Checksums(parse_https_url(&url, key)?)),
            (Some(url), None, Some(asset)) => {
                ensure!(is_plain_token(&asset), "{key} invalid version_asset {asset:?}");
                Ok(Self::ChecksumsWithVersionFile {
                    checksums: parse_https_url(&url, key)?,
                    version_asset: asset,
                })
            }
            (None, Some(url), None) => Ok(Self::VersionFile(parse_https_url(&url, key)?)),
            (None, Some(_), Some(_)) => bail!("{key} version_asset requires checksums"),
            _ => bail!("{key} requires exactly one of checksums or version_file"),
        }
    }

    const fn url(&self) -> &reqwest::Url {
        match self {
            Self::VersionFile(url) | Self::Checksums(url) | Self::ChecksumsWithVersionFile { checksums: url, .. } => {
                url
            }
        }
    }

    const fn version_asset(&self) -> Option<&str> {
        match self {
            Self::ChecksumsWithVersionFile { version_asset, .. } => Some(version_asset.as_str()),
            Self::VersionFile(_) | Self::Checksums(_) => None,
        }
    }

    const fn has_checksums(&self) -> bool {
        !matches!(self, Self::VersionFile(_))
    }
}

enum AssetTemplate {
    Templated { prefix: String, suffix: String },
    Fixed(String),
}

impl AssetTemplate {
    fn parse(raw: &str, target: &str, archive: Archive, allow_fixed: bool, key: &str) -> Result<Self> {
        let expanded = raw
            .replace("{target}", target)
            .replace("{archive}", archive.extension());
        if let Some((prefix, suffix)) = expanded.split_once("{version}") {
            ensure!(
                is_plain_token(&format!("{prefix}0{suffix}")),
                "{key} invalid asset template {expanded:?}"
            );
            Ok(Self::Templated {
                prefix: prefix.to_owned(),
                suffix: suffix.to_owned(),
            })
        } else {
            ensure!(
                allow_fixed,
                "{key} asset must contain {{version}} unless version_asset is set"
            );
            ensure!(is_plain_token(&expanded), "{key} invalid asset template {expanded:?}");
            Ok(Self::Fixed(expanded))
        }
    }

    fn render(&self, version: &str) -> Result<String> {
        let asset = match self {
            Self::Templated { prefix, suffix } => format!("{prefix}{version}{suffix}"),
            Self::Fixed(name) => name.clone(),
        };
        ensure!(is_plain_token(&asset), "invalid release asset {asset:?}");
        Ok(asset)
    }
}

struct TagTemplate(String);

impl TagTemplate {
    fn parse(raw: String, key: &str) -> Result<Self> {
        ensure!(
            is_plain_token(&raw.replace("{version}", "0")),
            "{key} invalid tag template"
        );
        Ok(Self(raw))
    }

    fn render(&self, version: &str) -> Result<String> {
        let tag = self.0.replace("{version}", version);
        ensure!(is_plain_token(&tag), "invalid release tag {tag:?}");
        Ok(tag)
    }
}

struct VersionPattern(Regex);

impl VersionPattern {
    fn compile(raw: &str, key: &str) -> Result<Self> {
        let regex = Regex::new(&format!(r"\A(?:{raw})\z")).with_context(|| format!("{key} invalid version_pattern"))?;
        ensure!(!regex.is_match(""), "{key} version_pattern must require a version");
        Ok(Self(regex))
    }

    fn matches(&self, version: &str) -> bool {
        self.0.is_match(version)
    }

    fn matches_token(&self, version: &str) -> bool {
        is_plain_token(version) && self.0.is_match(version)
    }
}

fn parse_https_url(raw: &str, key: &str) -> Result<reqwest::Url> {
    let url = reqwest::Url::parse(raw).with_context(|| format!("{key} invalid source {raw:?}"))?;
    ensure!(
        raw.starts_with("https://")
            && !raw.contains(char::is_whitespace)
            && url.has_host()
            && url.query().is_none()
            && url.fragment().is_none()
            && url.username().is_empty()
            && url.password().is_none(),
        "{key} expected an HTTPS URL, got {raw:?}"
    );
    Ok(url)
}

fn parse_sha256(raw: &str, name: &str) -> Result<String> {
    ensure!(
        raw.len() == 64 && raw.bytes().all(|b| b.is_ascii_hexdigit()),
        "invalid SHA256 for {name}"
    );
    Ok(raw.to_ascii_lowercase())
}

fn parse_checksum_line(line: &str) -> Option<(&str, &str)> {
    let (hash, file) = line.split_once(char::is_whitespace)?;
    let file = file.trim();
    let file = file.strip_prefix('*').unwrap_or(file);
    let file = file.strip_prefix("./").unwrap_or(file);
    Some((file, hash))
}

fn exact_digest(body: &str, name: &str) -> Result<String> {
    let (_, hash) = exactly_one(
        body.lines()
            .filter_map(parse_checksum_line)
            .filter(|(file, _)| *file == name),
        || format!("missing {name} in checksums"),
        || format!("duplicate {name} in checksums"),
    )?;
    parse_sha256(hash, name)
}

fn exactly_one<T>(
    mut iter: impl Iterator<Item = T>,
    missing: impl FnOnce() -> String,
    ambiguous: impl FnOnce() -> String,
) -> Result<T> {
    let item = iter.next().ok_or_else(|| anyhow!(missing()))?;
    ensure!(iter.next().is_none(), "{}", ambiguous());
    Ok(item)
}

pub(super) struct Binary {
    pub sources: Vec<reqwest::Url>,
    metadata: MetadataSource,
    license: Option<LicenseSpec>,
    pub compare_sha256: bool,
    pub archive: Archive,
    pub probe: VersionProbe,
    asset: AssetTemplate,
    version_pattern: VersionPattern,
    tag: TagTemplate,
}

pub(super) struct ReleaseLicense {
    pub asset: String,
    pub file: String,
    pub sha256: String,
}

pub(super) struct Release {
    pub tag: String,
    pub version: String,
    pub asset: String,
    pub sha256: Option<String>,
    pub license: Option<ReleaseLicense>,
}

impl Binary {
    pub fn current(core: &str) -> Result<Self> {
        Self::lookup(MANIFEST, core, std::env::consts::OS, std::env::consts::ARCH)
    }

    pub const fn release_url(&self) -> &reqwest::Url {
        self.metadata.url()
    }

    pub const fn version_asset(&self) -> Option<&str> {
        self.metadata.version_asset()
    }

    pub fn parse_release(&self, body: &str) -> Result<Release> {
        match &self.metadata {
            MetadataSource::VersionFile(_) => self.parse_version_file(body),
            MetadataSource::Checksums(_) => self.parse_checksums(body),
            MetadataSource::ChecksumsWithVersionFile { .. } => {
                bail!("version_asset bytes are required to parse this release")
            }
        }
    }

    pub fn parse_release_with_version(&self, sums: &str, version_bytes: &[u8]) -> Result<Release> {
        let MetadataSource::ChecksumsWithVersionFile { version_asset, .. } = &self.metadata else {
            bail!("version_asset is not configured");
        };
        let version_hash = exact_digest(sums, version_asset)?;
        super::verify_sha256(version_bytes, &version_hash, version_asset)?;
        let version = std::str::from_utf8(version_bytes)
            .with_context(|| format!("invalid UTF-8 in {version_asset}"))?
            .trim_end();
        ensure!(
            self.version_pattern.matches(version),
            "invalid core version in {version_asset}: {version:?}"
        );
        let asset = self.asset.render(version)?;
        let sha256 = exact_digest(sums, &asset)?;
        let license = self.resolve_license(sums)?;
        self.build_release(version, Some(sha256), license)
    }

    fn parse_version_file(&self, body: &str) -> Result<Release> {
        let version = body.trim();
        ensure!(
            self.version_pattern.matches_token(version),
            "invalid core version in version file"
        );
        self.build_release(version, None, None)
    }

    fn parse_checksums(&self, body: &str) -> Result<Release> {
        let AssetTemplate::Templated { prefix, suffix } = &self.asset else {
            bail!("version_asset is required for fixed release assets");
        };
        let matches = body.lines().filter_map(|line| {
            let (file, hash) = parse_checksum_line(line)?;
            let version = file.strip_prefix(prefix)?.strip_suffix(suffix)?;
            self.version_pattern
                .matches_token(version)
                .then_some((file, hash, version))
        });
        let (file, hash, version) = exactly_one(
            matches,
            || format!("missing release asset matching {prefix}{{version}}{suffix}"),
            || format!("ambiguous release assets matching {prefix}{{version}}{suffix}"),
        )?;
        let sha256 = parse_sha256(hash, file)?;
        let license = self.resolve_license(body)?;
        self.build_release(version, Some(sha256), license)
    }

    fn resolve_license(&self, sums: &str) -> Result<Option<ReleaseLicense>> {
        self.license
            .as_ref()
            .map(|spec| {
                Ok(ReleaseLicense {
                    asset: spec.asset.clone(),
                    file: spec.file.clone(),
                    sha256: exact_digest(sums, &spec.asset)?,
                })
            })
            .transpose()
    }

    fn build_release(&self, version: &str, sha256: Option<String>, license: Option<ReleaseLicense>) -> Result<Release> {
        Ok(Release {
            tag: self.tag.render(version)?,
            version: version.to_owned(),
            asset: self.asset.render(version)?,
            sha256,
            license,
        })
    }

    fn lookup(input: &str, core: &str, os: &str, arch: &str) -> Result<Self> {
        let core = core.strip_prefix("verge-").unwrap_or(core);
        let key = format!("binaries.toml: core.{core}.{os}");
        let manifest: Manifest = toml::from_str(input).context("invalid binaries.toml")?;
        let mut config = manifest.take_core(core)?;
        let group = config.select_group(os, arch, &key)?;

        let metadata = MetadataSource::from_config(config.checksums, config.version_file, config.version_asset, &key)?;
        if !metadata.has_checksums() {
            ensure!(config.license.is_none(), "{key} license requires checksums");
            ensure!(!config.compare_sha256, "{key} compare_sha256 requires checksums");
        }
        let license = config.license.map(|spec| spec.validate(&key)).transpose()?;
        let sources = group
            .sources
            .iter()
            .map(|source| parse_https_url(source, &key))
            .collect::<Result<Vec<_>>>()?;
        let asset = AssetTemplate::parse(
            &config.asset,
            &group.target,
            group.archive,
            metadata.version_asset().is_some(),
            &key,
        )?;
        let tag = TagTemplate::parse(config.tag, &key)?;
        let version_pattern = VersionPattern::compile(&config.version_pattern, &key)?;
        let probe = config.probe.validate(&key)?;

        Ok(Self {
            sources,
            metadata,
            license,
            compare_sha256: config.compare_sha256,
            archive: group.archive,
            probe,
            asset,
            version_pattern,
            tag,
        })
    }
}
