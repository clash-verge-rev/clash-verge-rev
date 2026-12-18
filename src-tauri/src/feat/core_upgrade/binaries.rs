use super::{NativeLicense, Release, is_plain_token};
use crate::config::IVerge;
use anyhow::{Context as _, Result, ensure};
use serde::Deserialize;
use std::collections::HashMap;

const MANIFEST: &str = include_str!("../../../binaries.toml");

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest {
    core: HashMap<String, Platforms>,
}

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
enum MetadataType {
    SumsFile,
    GithubApi,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Platforms {
    metadata: String,
    metadata_type: MetadataType,
    #[serde(default)]
    windows: Vec<ArchitectureGroup>,
    #[serde(default)]
    linux: Vec<ArchitectureGroup>,
    #[serde(default)]
    macos: Vec<ArchitectureGroup>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ArchitectureGroup {
    sources: Vec<String>,
    targets: HashMap<String, String>,
}

pub(super) struct Binary {
    pub sources: Vec<String>,
    pub metadata: String,
    pub clash_rs: bool,
    metadata_type: MetadataType,
    alpha: bool,
    pub asset: String,
    pub extension: &'static str,
}

#[derive(Deserialize)]
struct GithubRelease {
    tag_name: String,
    #[serde(default)]
    target_commitish: String,
    draft: bool,
    prerelease: bool,
    assets: Vec<GithubAsset>,
}

#[derive(Deserialize)]
struct GithubAsset {
    name: String,
    digest: Option<String>,
}

fn sha256(hash: Option<&str>, name: &str) -> Result<String> {
    hash.filter(|hash| hash.len() == 64 && hash.bytes().all(|b| b.is_ascii_hexdigit()))
        .map(str::to_ascii_lowercase)
        .with_context(|| format!("missing or invalid SHA256 for {name}"))
}

impl GithubAsset {
    fn sha256(&self) -> Option<&str> {
        self.digest.as_deref()?.strip_prefix("sha256:")
    }
}

impl GithubRelease {
    fn digest(&self, name: &str) -> Result<String> {
        let mut entries = self.assets.iter().filter(|asset| asset.name == name);
        let asset = entries
            .next()
            .with_context(|| format!("missing release asset: {name}"))?;
        ensure!(entries.next().is_none(), "duplicate release asset: {name}");
        sha256(asset.sha256(), name)
    }
}

fn stable_version(version: &str) -> bool {
    version
        .strip_prefix('v')
        .is_some_and(|v| v.starts_with(|c: char| c.is_ascii_digit()))
        && is_plain_token(version)
}

impl Binary {
    pub fn parse_release(&self, body: &str) -> Result<Release> {
        match self.metadata_type {
            MetadataType::SumsFile => self.mihomo_release(body.lines().filter_map(|line| {
                let (hash, file) = line.split_once(char::is_whitespace)?;
                let file = file.trim_start().trim_start_matches('*');
                Some((file.strip_prefix("./").unwrap_or(file), Some(hash)))
            })),
            MetadataType::GithubApi => {
                let release: GithubRelease = serde_json::from_str(body).context("invalid GitHub release metadata")?;
                ensure!(
                    !release.draft && release.prerelease == self.alpha,
                    "wrong release channel for {}",
                    self.asset
                );
                if self.clash_rs {
                    return self.native_release(&release);
                }
                let parsed =
                    self.mihomo_release(release.assets.iter().map(|asset| (asset.name.as_str(), asset.sha256())))?;
                ensure!(
                    parsed.tag == release.tag_name,
                    "Mihomo asset does not match tag {}",
                    release.tag_name
                );
                Ok(parsed)
            }
        }
    }

    fn native_release(&self, release: &GithubRelease) -> Result<Release> {
        let tag = &release.tag_name;
        let version = if self.alpha {
            let sha = &release.target_commitish;
            ensure!(
                tag == "latest" && sha.len() == 40 && sha.bytes().all(|b| b.is_ascii_hexdigit()),
                "expected the ClashRS latest prerelease with a commit SHA"
            );
            format!("alpha-{}", &sha[..7])
        } else {
            ensure!(stable_version(tag), "invalid ClashRS stable tag: {tag:?}");
            tag.clone()
        };
        Ok(Release {
            tag: tag.clone(),
            version,
            asset: self.asset.clone(),
            sha256: release.digest(&self.asset)?,
            native: Some(NativeLicense {
                sha256: release.digest("LICENSE")?,
                name: self.license_name(),
            }),
        })
    }

    fn mihomo_release<'a>(&self, entries: impl Iterator<Item = (&'a str, Option<&'a str>)>) -> Result<Release> {
        let prefix = format!("{}-", self.asset);
        let extension = format!(".{}", self.extension);
        let mut matches = entries.filter_map(|(file, hash)| {
            let version = file.strip_prefix(&prefix)?.strip_suffix(&extension)?;
            // A release can also contain e.g. amd64-v2-go120-alpha-... for the same OS and architecture.
            let valid = if self.alpha {
                is_plain_token(version) && version.strip_prefix("alpha-").is_some_and(is_plain_token)
            } else {
                stable_version(version)
            };
            valid.then_some((file, hash, version))
        });
        let (file, hash, version) = matches
            .next()
            .with_context(|| format!("missing Mihomo asset for {}{extension}", self.asset))?;
        ensure!(matches.next().is_none(), "ambiguous Mihomo assets for {}", self.asset);
        Ok(Release {
            tag: if self.alpha { "Prerelease-Alpha" } else { version }.to_owned(),
            version: version.to_owned(),
            asset: file.to_owned(),
            sha256: sha256(hash, file)?,
            native: None,
        })
    }

    pub fn current(core: &str) -> Result<Self> {
        Self::lookup(MANIFEST, core, std::env::consts::OS, std::env::consts::ARCH)
    }

    fn lookup(input: &str, core: &str, os: &str, arch: &str) -> Result<Self> {
        // The service and installed sidecars keep the verge- prefix.
        let core = core.strip_prefix("verge-").unwrap_or(core);
        let mut manifest: Manifest = toml::from_str(input).context("invalid binaries.toml")?;
        let key = format!("binaries.toml: core.{core}.{os}");
        let platforms = manifest
            .core
            .remove(core)
            .with_context(|| format!("binaries.toml: missing core.{core}"))?;
        let groups = match os {
            "windows" => platforms.windows,
            "linux" => platforms.linux,
            "macos" => platforms.macos,
            _ => anyhow::bail!("{key} is unsupported"),
        };
        ensure!(!groups.is_empty(), "missing {key}");
        let mut matches = groups.into_iter().filter(|group| group.targets.contains_key(arch));
        let group = matches
            .next()
            .with_context(|| format!("{key} has no asset for {arch}"))?;
        ensure!(matches.next().is_none(), "{key} has duplicate entries for {arch}");
        ensure!(!group.sources.is_empty(), "{key} has no sources for {arch}");
        let clash_rs = IVerge::is_clash_rs(core);
        ensure!(
            !clash_rs || platforms.metadata_type == MetadataType::GithubApi,
            "binaries.toml: core.{core}.metadata_type must be githubapi for ClashRS"
        );
        for source in group.sources.iter().chain(std::iter::once(&platforms.metadata)) {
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
        let suffix = &group.targets[arch];
        ensure!(is_plain_token(suffix), "{key} invalid suffix for {arch}: {suffix:?}");
        let prefix = core.strip_suffix("-alpha").unwrap_or(core);
        Ok(Self {
            sources: group.sources,
            metadata: platforms.metadata,
            metadata_type: platforms.metadata_type,
            clash_rs,
            alpha: core.ends_with("-alpha"),
            asset: format!("{prefix}-{suffix}"),
            extension: if os == "windows" { "zip" } else { "gz" },
        })
    }

    const fn license_name(&self) -> &'static str {
        if self.alpha {
            "ClashRS-Alpha-LICENSE.txt"
        } else {
            "ClashRS-LICENSE.txt"
        }
    }
}

#[cfg(test)]
mod tests {
    use super::super::verify_sha256;
    use super::{Binary, IVerge, MANIFEST, MetadataType};
    use anyhow::Result;

    const ABC: &str = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";

    #[test]
    fn native_assets_require_matching_channel_and_digests() -> Result<()> {
        let mut release = serde_json::json!({
            "tag_name":"v0.13.0", "target_commitish":"master", "draft":false, "prerelease":false,
            "assets":[{"name":"LICENSE", "digest":format!("sha256:{ABC}")},
                      {"name":"wrong", "digest":format!("sha256:{ABC}")}]
        });
        let stable = Binary::lookup(MANIFEST, "clash-rs", "windows", "x86_64")?;
        let alpha = Binary::lookup(MANIFEST, "clash-rs-alpha", "windows", "x86_64")?;
        assert!(stable.parse_release(&release.to_string()).is_err());
        release["assets"][1]["name"] = stable.asset.clone().into();
        let parsed = stable.parse_release(&release.to_string())?;
        assert_eq!(parsed.version, "v0.13.0");
        assert!(alpha.parse_release(&release.to_string()).is_err());
        let digests = parsed.native.ok_or_else(|| anyhow::anyhow!("missing digests"))?;
        for hash in [parsed.sha256, digests.sha256] {
            verify_sha256(b"abc", &hash, "asset")?;
            assert!(verify_sha256(b"bad", &hash, "asset").is_err());
        }
        release["tag_name"] = "latest".into();
        release["prerelease"] = true.into();
        assert!(alpha.parse_release(&release.to_string()).is_err());
        release["target_commitish"] = "62e1d0f306426e89cc8d64556529e7b195eb4d47".into();
        assert_eq!(alpha.parse_release(&release.to_string())?.version, "alpha-62e1d0f");
        assert!(stable.parse_release(&release.to_string()).is_err());
        release["assets"][0]["digest"] = serde_json::Value::Null;
        assert!(alpha.parse_release(&release.to_string()).is_err());
        Ok(())
    }

    #[test]
    fn sumsfile_selects_one_exact_archive_and_requires_sha256() -> Result<()> {
        let binary = Binary::lookup(MANIFEST, "mihomo-alpha", "windows", "x86_64")?;
        let file = "mihomo-windows-amd64-v2-alpha-148bb6b.zip";
        let variant = format!("{ABC}  ./mihomo-windows-amd64-v2-go120-alpha-148bb6b.zip");
        let entry = format!("{ABC}  ./{file}");
        let release = binary.parse_release(&format!("{variant}\r\n{entry}\r\n"))?;
        assert_eq!(release.asset, file);
        assert_eq!(release.version, "alpha-148bb6b");
        assert_eq!(release.sha256, ABC);
        for invalid in [
            variant,
            format!("{entry}\n{entry}"),
            format!("bad  ./{file}"),
            format!("{ABC}  ../{file}"),
            format!("{ABC}  ./{file}.sig"),
        ] {
            assert!(binary.parse_release(&invalid).is_err(), "{invalid}");
        }
        Ok(())
    }

    #[test]
    fn releases_cover_supported_targets_and_channels() -> Result<()> {
        for &core in IVerge::VALID_CLASH_CORES {
            let alpha = core.ends_with("-alpha");
            let version = if alpha { "alpha-62e1d0f" } else { "v0.13.0" };
            let tag = if alpha { "Prerelease-Alpha" } else { version };
            let root = "https://github.com/MetaCubeX/mihomo/releases";
            for (os, arch, suffix, native) in [
                (
                    "windows",
                    "x86_64",
                    "windows-amd64-v2",
                    "x86_64-pc-windows-msvc-static-crt.exe",
                ),
                ("windows", "x86", "windows-386", "i686-pc-windows-msvc-static-crt.exe"),
                (
                    "windows",
                    "aarch64",
                    "windows-arm64",
                    "aarch64-pc-windows-msvc-static-crt.exe",
                ),
                (
                    "macos",
                    "x86_64",
                    if alpha {
                        "darwin-amd64-v1-go122"
                    } else {
                        "darwin-amd64-v2-go122"
                    },
                    "x86_64-apple-darwin",
                ),
                ("macos", "aarch64", "darwin-arm64-go122", "aarch64-apple-darwin"),
                ("linux", "x86_64", "linux-amd64-v2", "x86_64-unknown-linux-gnu"),
                ("linux", "x86", "linux-386", "i686-unknown-linux-gnu"),
                ("linux", "aarch64", "linux-arm64", "aarch64-unknown-linux-gnu"),
                ("linux", "arm", "linux-armv7", "armv7-unknown-linux-gnueabihf"),
                ("linux", "riscv64", "linux-riscv64", "riscv64gc-unknown-linux-gnu"),
                ("linux", "loongarch64", "linux-loong64-abi2", ""),
            ] {
                let binary = Binary::lookup(MANIFEST, core, os, arch);
                if IVerge::is_clash_rs(core) {
                    if native.is_empty() {
                        assert!(binary.is_err());
                        continue;
                    }
                    let binary = binary?;
                    let endpoint = if alpha { "tags/latest" } else { "latest" };
                    assert_eq!(binary.metadata_type, MetadataType::GithubApi);
                    assert_eq!(
                        binary.metadata,
                        format!("https://api.github.com/repos/oxi-proxy/clash-rs/releases/{endpoint}")
                    );
                    assert_eq!(binary.sources[0], "https://github.com/oxi-proxy/clash-rs/releases");
                    assert_eq!(binary.asset, format!("clash-rs-{native}"));
                } else {
                    let binary = binary?;
                    assert_eq!(binary.sources[0], root);
                    let ext = if os == "windows" { "zip" } else { "gz" };
                    let asset = format!("mihomo-{suffix}-{version}.{ext}");
                    let body = if alpha {
                        assert_eq!(binary.metadata_type, MetadataType::SumsFile);
                        assert_eq!(
                            binary.metadata,
                            format!("{root}/download/Prerelease-Alpha/checksums.txt")
                        );
                        format!("{ABC}  ./{asset}")
                    } else {
                        assert_eq!(binary.metadata_type, MetadataType::GithubApi);
                        assert_eq!(
                            binary.metadata,
                            "https://api.github.com/repos/MetaCubeX/mihomo/releases/latest"
                        );
                        serde_json::json!({
                            "tag_name": tag, "draft": false, "prerelease": false,
                            "assets": [{"name": asset, "digest": format!("sha256:{ABC}")}]
                        })
                        .to_string()
                    };
                    let release = binary.parse_release(&body)?;
                    assert_eq!(release.tag, tag);
                    assert_eq!(release.asset, asset);
                    assert_eq!(release.sha256, ABC);
                    assert!(release.native.is_none());
                }
            }
        }
        Ok(())
    }

    #[test]
    fn sources_are_scoped_to_the_os_and_architecture() -> Result<()> {
        let input = r#"[core.mihomo]
metadata_type = "sumsfile"
metadata = "https://release.example/checksums.txt"
[[core.mihomo.windows]]
sources = ["https://windows.example"]
targets.x86_64 = "windows-amd64-v2"

[[core.mihomo.linux]]
sources = ["https://linux.example"]
targets.x86_64 = "linux-amd64-v2"

[[core.mihomo.linux]]
sources = ["https://arm.example"]
targets.aarch64 = "linux-arm64"
"#;
        let lookup = |os, arch| Binary::lookup(input, "mihomo", os, arch);
        assert_eq!(lookup("windows", "x86_64")?.sources, ["https://windows.example"]);
        assert_eq!(lookup("linux", "x86_64")?.sources, ["https://linux.example"]);
        assert_eq!(lookup("linux", "aarch64")?.sources, ["https://arm.example"]);
        assert!(lookup("windows", "aarch64").is_err());
        Ok(())
    }

    #[test]
    fn manifest_requires_one_match_with_trusted_sources() -> Result<()> {
        let group = r#"[core.mihomo]
metadata_type = "sumsfile"
metadata = "https://release.example/checksums.txt"
[[core.mihomo.linux]]
sources = ["https://first.example", "https://second.example"]
targets.arm = "linux-armv7"
"#;
        let lookup = |input: &str| Binary::lookup(input, "mihomo", "linux", "arm");
        let binary = lookup(group)?;
        assert_eq!(binary.sources, ["https://first.example", "https://second.example"]);
        let release = binary.parse_release(&format!("{ABC} *mihomo-linux-armv7-v1.19.35.gz"))?;
        assert_eq!(release.tag, "v1.19.35");
        assert!(
            binary
                .parse_release(&format!("{ABC}  ./mihomo-linux-armv7-alpha-123abcd.gz"))
                .is_err()
        );
        for invalid in [
            group.replace("sumsfile", "unsupported"),
            group.replace("metadata_type", "unknown"),
            group.replace("metadata =", "missing ="),
            format!(
                "{group}[[core.mihomo.linux]]\nsources = [\"https://other.example\"]\ntargets.arm = \"linux-armv7\""
            ),
            group.replace(".linux]]", ".windows]]"),
            group.replace(".linux]]", ".platform]]"),
            group.replace("targets.arm", "targets.x86"),
            group.replace("https:", "http:"),
            group.replace("sources", "source"),
            group.replace("linux-armv7", "../bad"),
            group.replace("[\"https://first.example\", \"https://second.example\"]", "[]"),
        ] {
            assert!(lookup(&invalid).is_err(), "{invalid}");
        }
        Ok(())
    }
}
