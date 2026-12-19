use super::is_plain_token;
use anyhow::{Context as _, Result, ensure};
use regex::Regex;
use serde::Deserialize;
use std::{collections::HashMap, num::NonZeroUsize};

const MANIFEST: &str = include_str!("../../../binaries.toml");

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest {
    core: HashMap<String, Core>,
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
    #[serde(default)]
    windows: Vec<ArchitectureGroup>,
    #[serde(default)]
    linux: Vec<ArchitectureGroup>,
    #[serde(default)]
    macos: Vec<ArchitectureGroup>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct VersionProbe {
    pub arg: String,
    field: NonZeroUsize,
}

impl VersionProbe {
    pub fn parse<'a>(&self, stdout: &'a str) -> Option<&'a str> {
        stdout.split_whitespace().nth(self.field.get() - 1)
    }
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum Archive {
    Zip,
    Gz,
}

impl Archive {
    const fn extension(self) -> &'static str {
        match self {
            Self::Zip => "zip",
            Self::Gz => "gz",
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ArchitectureGroup {
    archive: Archive,
    sources: Vec<String>,
    targets: HashMap<String, String>,
}

pub(super) struct Binary {
    pub sources: Vec<String>,
    pub release_url: String,
    version_only: bool,
    pub archive: Archive,
    pub probe: VersionProbe,
    prefix: String,
    suffix: String,
    version_pattern: Regex,
    tag: String,
}

pub(super) struct Release {
    pub tag: String,
    pub version: String,
    pub asset: String,
    pub sha256: Option<String>,
}

impl Binary {
    fn matches_version(&self, version: &str) -> bool {
        is_plain_token(version) && self.version_pattern.is_match(version)
    }

    pub fn parse_release(&self, body: &str) -> Result<Release> {
        if self.version_only {
            let version = body.trim();
            ensure!(self.matches_version(version), "invalid core version in version file");
            return self.release(version, None);
        }

        let mut matches = body.lines().filter_map(|line| {
            let (hash, file) = line.split_once(char::is_whitespace)?;
            let file = file.trim_start();
            let file = file.strip_prefix('*').unwrap_or(file);
            let file = file.strip_prefix("./").unwrap_or(file);
            let version = file.strip_prefix(&self.prefix)?.strip_suffix(&self.suffix)?;
            self.matches_version(version).then_some((file, hash, version))
        });
        let (file, hash, version) = matches.next().with_context(|| {
            format!(
                "missing release asset matching {}{{version}}{}",
                self.prefix, self.suffix
            )
        })?;
        ensure!(
            matches.next().is_none(),
            "ambiguous release assets matching {}{{version}}{}",
            self.prefix,
            self.suffix
        );
        ensure!(
            hash.len() == 64 && hash.bytes().all(|b| b.is_ascii_hexdigit()),
            "invalid SHA256 for {file}"
        );
        self.release(version, Some(hash.to_ascii_lowercase()))
    }

    fn release(&self, version: &str, sha256: Option<String>) -> Result<Release> {
        let tag = self.tag.replace("{version}", version);
        ensure!(is_plain_token(&tag), "invalid release tag {tag:?}");
        Ok(Release {
            tag,
            version: version.to_owned(),
            asset: format!("{}{version}{}", self.prefix, self.suffix),
            sha256,
        })
    }

    pub fn current(core: &str) -> Result<Self> {
        Self::lookup(MANIFEST, core, std::env::consts::OS, std::env::consts::ARCH)
    }

    fn lookup(input: &str, core: &str, os: &str, arch: &str) -> Result<Self> {
        // Installed sidecars keep the verge- prefix.
        let core = core.strip_prefix("verge-").unwrap_or(core);
        let mut manifest: Manifest = toml::from_str(input).context("invalid binaries.toml")?;
        let key = format!("binaries.toml: core.{core}.{os}");
        let config = manifest
            .core
            .remove(core)
            .with_context(|| format!("binaries.toml: missing core.{core}"))?;
        let groups = match os {
            "windows" => config.windows,
            "linux" => config.linux,
            "macos" => config.macos,
            _ => anyhow::bail!("{key} is unsupported"),
        };
        ensure!(!groups.is_empty(), "missing {key}");
        let mut matches = groups.into_iter().filter(|group| group.targets.contains_key(arch));
        let group = matches
            .next()
            .with_context(|| format!("{key} has no asset for {arch}"))?;
        ensure!(matches.next().is_none(), "{key} has duplicate entries for {arch}");
        ensure!(!group.sources.is_empty(), "{key} has no sources for {arch}");
        let (release_url, version_only) = match (config.checksums, config.version_file) {
            (Some(url), None) => (url, false),
            (None, Some(url)) => (url, true),
            _ => anyhow::bail!("{key} requires exactly one of checksums or version_file"),
        };
        for source in group.sources.iter().chain([&release_url]) {
            let url = reqwest::Url::parse(source).with_context(|| format!("{key} invalid source {source:?}"))?;
            ensure!(
                source.starts_with("https://")
                    && !source.contains(char::is_whitespace)
                    && url.has_host()
                    && url.query().is_none()
                    && url.fragment().is_none()
                    && url.username().is_empty()
                    && url.password().is_none(),
                "{key} expected an HTTPS URL, got {source:?}"
            );
        }
        let target = &group.targets[arch];
        ensure!(is_plain_token(target), "{key} invalid target for {arch}: {target:?}");
        let asset = config
            .asset
            .replace("{target}", target)
            .replace("{archive}", group.archive.extension());
        let (prefix, suffix) = asset
            .split_once("{version}")
            .with_context(|| format!("{key} asset must contain {{version}}"))?;
        ensure!(
            is_plain_token(&format!("{prefix}0{suffix}")),
            "{key} invalid asset template {asset:?}"
        );
        ensure!(
            is_plain_token(&config.tag.replace("{version}", "0")),
            "{key} invalid tag template"
        );
        ensure!(!config.probe.arg.is_empty(), "{key} missing probe argument");
        let version_pattern = Regex::new(&format!(r"\A(?:{})\z", config.version_pattern))
            .with_context(|| format!("{key} invalid version_pattern"))?;
        ensure!(
            !version_pattern.is_match(""),
            "{key} version_pattern must require a version"
        );
        Ok(Self {
            sources: group.sources,
            release_url,
            version_only,
            archive: group.archive,
            probe: config.probe,
            prefix: prefix.to_owned(),
            suffix: suffix.to_owned(),
            version_pattern,
            tag: config.tag,
        })
    }
}
