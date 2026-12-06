use crate::RuntimeBundleError;

pub const RELEASE_VERSION_URL: &str = "https://github.com/MetaCubeX/mihomo/releases/latest/download/version.txt";
pub const ALPHA_BASE_URL: &str = "https://github.com/MetaCubeX/mihomo/releases/download/Prerelease-Alpha";
pub const RELEASE_DOWNLOAD_URL: &str = "https://github.com/MetaCubeX/mihomo/releases/download";

/// Pins the package to the resolved version, so a release moving on mid-upgrade cannot 404.
pub fn package_url(alpha: bool, version: &str) -> Result<std::string::String, RuntimeBundleError> {
    let asset = asset_base_name(alpha)?;
    let extension = if cfg!(windows) { "zip" } else { "gz" };
    Ok(if alpha {
        format!("{ALPHA_BASE_URL}/{asset}-{version}.{extension}")
    } else {
        format!("{RELEASE_DOWNLOAD_URL}/{version}/{asset}-{version}.{extension}")
    })
}

/// Mirrors the asset map in `scripts/prebuild.mjs` so an upgrade keeps the build variant
/// the bundled sidecar was taken from.
fn asset_base_name(alpha: bool) -> Result<&'static str, RuntimeBundleError> {
    asset_base_name_for(std::env::consts::OS, std::env::consts::ARCH, alpha)
}

fn asset_base_name_for(os: &'static str, arch: &'static str, alpha: bool) -> Result<&'static str, RuntimeBundleError> {
    let unsupported = || RuntimeBundleError::UnsupportedPlatform { os, arch };

    let name = if os == "windows" {
        match arch {
            "x86_64" => "mihomo-windows-amd64-v2",
            "x86" => "mihomo-windows-386",
            "aarch64" => "mihomo-windows-arm64",
            _ => return Err(unsupported()),
        }
    } else if os == "macos" {
        match arch {
            "x86_64" if alpha => "mihomo-darwin-amd64-v1-go122",
            "x86_64" => "mihomo-darwin-amd64-v2-go122",
            "aarch64" => "mihomo-darwin-arm64-go122",
            _ => return Err(unsupported()),
        }
    } else {
        match arch {
            "x86_64" => "mihomo-linux-amd64-v2",
            "x86" => "mihomo-linux-386",
            "aarch64" => "mihomo-linux-arm64",
            "arm" => "mihomo-linux-armv7",
            "riscv64" => "mihomo-linux-riscv64",
            "loongarch64" => "mihomo-linux-loong64",
            _ => return Err(unsupported()),
        }
    };
    Ok(name)
}

/// Keeps error pages, and anything that could steer the package URL, out of the version.
pub fn is_usable_version(version: &str) -> bool {
    version.starts_with(|c: char| c.is_ascii_alphanumeric())
        && version.len() <= 64
        && version
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_'))
}

#[cfg(test)]
mod tests {
    use super::{asset_base_name_for, is_usable_version, package_url};

    #[test]
    fn only_plain_version_tokens_reach_the_package_url() {
        assert!(is_usable_version("v1.19.30"));
        assert!(is_usable_version("alpha-c0e43eb"));
        for rejected in [
            "",
            ".",
            "..",
            "/etc/passwd",
            "v1.19.30 extra",
            "<html>nope</html>",
            &"v".repeat(65),
        ] {
            assert!(!is_usable_version(rejected), "accepted {rejected:?}");
        }
    }

    #[test]
    fn package_urls_pin_the_resolved_version() {
        let release = package_url(false, "v1.19.30").unwrap();
        let alpha = package_url(true, "alpha-c0e43eb").unwrap();
        assert!(release.contains("/releases/download/v1.19.30/"), "{release}");
        let extension = if cfg!(windows) { "zip" } else { "gz" };
        assert!(release.ends_with(&format!("-v1.19.30.{extension}")), "{release}");
        assert!(alpha.contains("/Prerelease-Alpha/"), "{alpha}");
    }

    #[test]
    fn a_package_url_names_the_asset_of_this_platform() {
        for alpha in [false, true] {
            // A host without a release asset has no package to compare.
            let Ok(asset) = asset_base_name_for(std::env::consts::OS, std::env::consts::ARCH, alpha) else {
                return;
            };
            let package = package_url(alpha, "v1.19.30").unwrap();
            let extension = if cfg!(windows) { "zip" } else { "gz" };
            assert!(
                package.ends_with(&format!("/{asset}-v1.19.30.{extension}")),
                "{package}"
            );
        }
    }

    #[test]
    fn every_supported_platform_names_its_asset() {
        assert_eq!(
            asset_base_name_for("windows", "x86_64", false).unwrap(),
            "mihomo-windows-amd64-v2"
        );
        assert_eq!(
            asset_base_name_for("windows", "x86", true).unwrap(),
            "mihomo-windows-386"
        );
        assert_eq!(
            asset_base_name_for("windows", "aarch64", false).unwrap(),
            "mihomo-windows-arm64"
        );
        assert_eq!(
            asset_base_name_for("macos", "x86_64", true).unwrap(),
            "mihomo-darwin-amd64-v1-go122"
        );
        assert_eq!(
            asset_base_name_for("macos", "x86_64", false).unwrap(),
            "mihomo-darwin-amd64-v2-go122"
        );
        assert_eq!(
            asset_base_name_for("macos", "aarch64", true).unwrap(),
            "mihomo-darwin-arm64-go122"
        );
        for (arch, asset) in [
            ("x86_64", "mihomo-linux-amd64-v2"),
            ("x86", "mihomo-linux-386"),
            ("aarch64", "mihomo-linux-arm64"),
            ("arm", "mihomo-linux-armv7"),
            ("riscv64", "mihomo-linux-riscv64"),
            ("loongarch64", "mihomo-linux-loong64"),
        ] {
            assert_eq!(asset_base_name_for("linux", arch, false).unwrap(), asset, "{arch}");
        }
    }

    #[test]
    fn an_unsupported_platform_names_itself_in_the_error() {
        assert_eq!(
            asset_base_name_for("macos", "s390x", false).unwrap_err().to_string(),
            "no mihomo release asset for macos-s390x"
        );
    }

    #[test]
    fn any_other_os_uses_the_linux_table() {
        assert_eq!(
            asset_base_name_for("freebsd", "x86_64", false).unwrap(),
            "mihomo-linux-amd64-v2"
        );
        assert_eq!(
            asset_base_name_for("android", "aarch64", true).unwrap(),
            "mihomo-linux-arm64"
        );
    }

    #[test]
    fn every_table_reports_a_cpu_it_has_no_asset_for() {
        for os in ["windows", "macos", "linux"] {
            assert_eq!(
                asset_base_name_for(os, "s390x", false).unwrap_err().to_string(),
                format!("no mihomo release asset for {os}-s390x")
            );
        }
    }
}
