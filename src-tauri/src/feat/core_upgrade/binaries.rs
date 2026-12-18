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

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Platforms {
    checksums: Option<String>,
    version_file: Option<String>,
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
    pub release_url: reqwest::Url,
    version_only: bool,
    pub clash_rs: bool,
    alpha: bool,
    pub asset: String,
    pub extension: &'static str,
}

fn sha256(hash: &str, name: &str) -> Result<String> {
    ensure!(
        hash.len() == 64 && hash.bytes().all(|b| b.is_ascii_hexdigit()),
        "invalid SHA256 for {name}"
    );
    Ok(hash.to_ascii_lowercase())
}

fn checksums(body: &str) -> impl Iterator<Item = (&str, &str)> {
    body.lines().filter_map(|line| {
        let (hash, file) = line.split_once(char::is_whitespace)?;
        let file = file.trim_start();
        let file = file.strip_prefix('*').unwrap_or(file);
        Some((file.strip_prefix("./").unwrap_or(file), hash))
    })
}

fn digest(body: &str, name: &str) -> Result<String> {
    let mut matches = checksums(body).filter(|(file, _)| *file == name);
    let (_, hash) = matches
        .next()
        .with_context(|| format!("missing {name} in SHA256SUMS"))?;
    ensure!(matches.next().is_none(), "duplicate {name} in SHA256SUMS");
    sha256(hash, name)
}

fn stable_version(version: &str) -> bool {
    version
        .strip_prefix('v')
        .is_some_and(|v| v.starts_with(|c: char| c.is_ascii_digit()))
        && is_plain_token(version)
}

impl Binary {
    pub fn parse_archive(&self, body: &str) -> Result<Release> {
        if self.version_only {
            let version = body.trim();
            ensure!(stable_version(version), "invalid stable version in version.txt");
            return Ok(Release {
                tag: version.to_owned(),
                version: version.to_owned(),
                asset: format!("{}-{version}.{}", self.asset, self.extension),
                sha256: None,
                native: None,
            });
        }
        self.mihomo_release(checksums(body))
    }

    pub fn native_release(&self, sums: &str, bytes: &[u8]) -> Result<Release> {
        // The rolling release can change between requests. Hash the original bytes including the newline.
        super::verify_sha256(bytes, &digest(sums, "version.txt")?, "version.txt")?;
        let version = std::str::from_utf8(bytes)
            .context("invalid UTF-8 in version.txt")?
            .trim_end();
        let base = if self.alpha {
            let (base, sha) = version
                .split_once("-alpha+sha.")
                .context("expected a ClashRS Alpha version")?;
            ensure!(
                sha.len() == 7 && sha.bytes().all(|b| b.is_ascii_hexdigit()),
                "invalid ClashRS Alpha commit"
            );
            base
        } else {
            version
        };
        ensure!(
            base.split('.').count() == 3
                && base
                    .split('.')
                    .all(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit())),
            "invalid ClashRS version in version.txt: {version:?}"
        );
        let tag = if self.alpha {
            "latest".to_owned()
        } else {
            format!("v{version}")
        };
        ensure!(is_plain_token(&tag), "invalid ClashRS release tag");
        Ok(Release {
            tag,
            version: version.to_owned(),
            asset: self.asset.clone(),
            sha256: Some(digest(sums, &self.asset)?),
            native: Some(NativeLicense {
                sha256: digest(sums, "LICENSE")?,
                name: self.license_name(),
            }),
        })
    }

    fn mihomo_release<'a>(&self, entries: impl Iterator<Item = (&'a str, &'a str)>) -> Result<Release> {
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
            sha256: Some(sha256(hash, file)?),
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
        let parse_url = |source: &str| -> Result<reqwest::Url> {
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
            Ok(url)
        };
        for source in &group.sources {
            parse_url(source)?;
        }
        let (release_url, version_only) = match (platforms.checksums, platforms.version_file) {
            (Some(url), None) => (parse_url(&url)?, false),
            (None, Some(url)) if !clash_rs && !core.ends_with("-alpha") => (parse_url(&url)?, true),
            _ => anyhow::bail!("{key} requires checksums or, for stable Mihomo only, version_file"),
        };
        ensure!(
            !clash_rs || release_url.path().ends_with("/SHA256SUMS"),
            "{key} expected a SHA256SUMS URL for ClashRS"
        );
        let suffix = &group.targets[arch];
        ensure!(is_plain_token(suffix), "{key} invalid suffix for {arch}: {suffix:?}");
        let prefix = core.strip_suffix("-alpha").unwrap_or(core);
        Ok(Self {
            sources: group.sources,
            release_url,
            version_only,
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
    use super::{Binary, IVerge, MANIFEST};
    use anyhow::{Context as _, Result};

    const ABC: &str = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";

    fn native_sums(asset: &str, version: &[u8]) -> String {
        use sha2::{Digest as _, Sha256};
        format!(
            "{ABC}  {asset}\n{ABC} *LICENSE\n{}  ./version.txt\n",
            crate::utils::help::hex_encode(&Sha256::digest(version))
        )
    }

    #[test]
    fn native_assets_require_matching_channel_and_digests() -> Result<()> {
        let stable = Binary::lookup(MANIFEST, "clash-rs", "windows", "x86_64")?;
        let alpha = Binary::lookup(MANIFEST, "clash-rs-alpha", "windows", "x86_64")?;
        let version = b"0.13.0\n";
        let sums = native_sums(&stable.asset, version);
        let release = stable.native_release(&sums, version)?;
        assert_eq!(release.version, "0.13.0");
        assert_eq!(release.tag, "v0.13.0");
        let license = release.native.ok_or_else(|| anyhow::anyhow!("missing license"))?;
        for hash in [release.sha256.context("missing core digest")?, license.sha256] {
            verify_sha256(b"abc", &hash, "asset")?;
            assert!(verify_sha256(b"bad", &hash, "asset").is_err());
        }
        assert!(alpha.native_release(&sums, version).is_err());
        assert!(stable.native_release(&sums, b"0.13.0").is_err());
        for name in ["version.txt", "LICENSE", &stable.asset] {
            let entry = sums
                .lines()
                .find(|line| line.ends_with(name))
                .ok_or_else(|| anyhow::anyhow!("missing {name}"))?;
            for invalid in [
                sums.replace(name, "wrong"),
                format!("{sums}{ABC}  {name}\n"),
                sums.replace(entry, &format!("bad  {name}")),
            ] {
                assert!(stable.native_release(&invalid, version).is_err(), "{invalid}");
            }
        }
        let nightly = b"0.13.0-alpha+sha.62e1d0f\n";
        let sums = native_sums(&alpha.asset, nightly);
        let release = alpha.native_release(&sums, nightly)?;
        assert_eq!(release.tag, "latest");
        assert_eq!(release.version, "0.13.0-alpha+sha.62e1d0f");
        assert!(stable.native_release(&sums, nightly).is_err());
        assert!(alpha.native_release(&sums, b"0.13.0-alpha+sha.aaaaaaa\n").is_err());
        for invalid in [
            "v0.13.0",
            "0.13.0-alpha+sha.",
            "0.13.0-alpha+sha.abcdefg",
            "../bad",
            "0.13.0\n1.2.3",
        ] {
            let sums = native_sums(&stable.asset, invalid.as_bytes());
            for binary in [&stable, &alpha] {
                assert!(binary.native_release(&sums, invalid.as_bytes()).is_err());
            }
        }
        Ok(())
    }

    #[test]
    fn sumsfile_selects_one_exact_archive_and_requires_sha256() -> Result<()> {
        let binary = Binary::lookup(MANIFEST, "mihomo-alpha", "windows", "x86_64")?;
        let file = "mihomo-windows-amd64-v2-alpha-148bb6b.zip";
        let variant = format!("{ABC}  ./mihomo-windows-amd64-v2-go120-alpha-148bb6b.zip");
        let entry = format!("{ABC}  ./{file}");
        let release = binary.parse_archive(&format!("{variant}\r\n{entry}\r\n"))?;
        assert_eq!(release.asset, file);
        assert_eq!(release.version, "alpha-148bb6b");
        assert_eq!(release.sha256.as_deref(), Some(ABC));
        for invalid in [
            variant,
            format!("{entry}\n{entry}"),
            format!("bad  ./{file}"),
            format!("{ABC}  ../{file}"),
            format!("{ABC}  ./{file}.sig"),
        ] {
            assert!(binary.parse_archive(&invalid).is_err(), "{invalid}");
        }
        Ok(())
    }

    fn check_native_target(binary: Result<Binary>, native: &str, alpha: bool) -> Result<()> {
        if native.is_empty() {
            assert!(binary.is_err());
            return Ok(());
        }
        let binary = binary?;
        let endpoint = if alpha { "download/latest" } else { "latest/download" };
        let root = "https://github.com/oxi-proxy/clash-rs/releases";

        assert_eq!(binary.release_url.as_str(), format!("{root}/{endpoint}/SHA256SUMS"));
        assert_eq!(
            binary.release_url.join("version.txt")?.as_str(),
            format!("{root}/{endpoint}/version.txt")
        );
        assert_eq!(binary.sources[0], root);
        assert_eq!(binary.asset, format!("clash-rs-{native}"));
        let version = if alpha {
            "0.13.0-alpha+sha.62e1d0f\n"
        } else {
            "0.13.0\n"
        };
        let sums = native_sums(&binary.asset, version.as_bytes());
        let release = binary.native_release(&sums, version.as_bytes())?;
        assert_eq!(release.asset, binary.asset);
        assert_eq!(release.sha256.as_deref(), Some(ABC));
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
                    check_native_target(binary, native, alpha)?;
                } else {
                    let binary = binary?;
                    assert_eq!(binary.sources[0], root);
                    let ext = if os == "windows" { "zip" } else { "gz" };
                    let asset = format!("mihomo-{suffix}-{version}.{ext}");
                    let body = if alpha {
                        assert_eq!(
                            binary.release_url.as_str(),
                            format!("{root}/download/Prerelease-Alpha/checksums.txt")
                        );
                        format!("{ABC}  ./{asset}")
                    } else {
                        assert_eq!(
                            binary.release_url.as_str(),
                            format!("{root}/latest/download/version.txt")
                        );
                        format!("{version}\n")
                    };
                    let release = binary.parse_archive(&body)?;
                    assert_eq!(release.tag, tag);
                    assert_eq!(release.asset, asset);
                    assert_eq!(release.sha256.as_deref(), alpha.then_some(ABC));
                    assert!(release.native.is_none());
                }
            }
        }
        Ok(())
    }

    #[test]
    fn sources_are_scoped_to_the_os_and_architecture() -> Result<()> {
        let input = r#"[core.mihomo]
checksums = "https://release.example/checksums.txt"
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
    fn only_stable_mihomo_accepts_a_version_file_without_checksums() -> Result<()> {
        let stable = Binary::lookup(MANIFEST, "mihomo", "windows", "x86_64")?;
        let release = stable.parse_archive("v1.19.35\r\n")?;
        let target = std::path::Path::new("mihomo.exe");
        assert!(!release.needs_replacement(target, "v1.19.35", false)?);
        assert!(release.needs_replacement(target, "v1.19.35", true)?);
        assert!(release.needs_replacement(target, "v1.19.34", false)?);
        for invalid in ["", "<html>", "alpha-62e1d0f", "v1.2.3/other", "v1.2.3\nv2"] {
            assert!(stable.parse_archive(invalid).is_err());
        }
        let unverified = MANIFEST.replace("checksums =", "version_file =");
        for core in ["clash-rs", "clash-rs-alpha", "mihomo-alpha"] {
            assert!(Binary::lookup(&unverified, core, "windows", "x86_64").is_err());
        }
        let invalid = MANIFEST.replace("/SHA256SUMS", "/version.txt");
        assert!(Binary::lookup(&invalid, "clash-rs", "windows", "x86_64").is_err());
        Ok(())
    }

    #[test]
    fn manifest_requires_one_match_with_trusted_sources() -> Result<()> {
        let group = r#"[core.mihomo]
checksums = "https://release.example/checksums.txt"
[[core.mihomo.linux]]
sources = ["https://first.example", "https://second.example"]
targets.arm = "linux-armv7"
"#;
        let lookup = |input: &str| Binary::lookup(input, "mihomo", "linux", "arm");
        let binary = lookup(group)?;
        assert_eq!(binary.sources, ["https://first.example", "https://second.example"]);
        let release = binary.parse_archive(&format!("{ABC} *mihomo-linux-armv7-v1.19.35.gz"))?;
        assert_eq!(release.tag, "v1.19.35");
        assert!(
            binary
                .parse_archive(&format!("{ABC}  ./mihomo-linux-armv7-alpha-123abcd.gz"))
                .is_err()
        );
        for invalid in [
            group.replace(
                "checksums =",
                "version_file = \"https://release.example/version.txt\"\nchecksums =",
            ),
            group.replace("checksums = \"https://release.example/checksums.txt\"", ""),
            group.replace("checksums =", "unknown = true\nchecksums ="),
            group.replace("https://release.example", "http://release.example"),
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
