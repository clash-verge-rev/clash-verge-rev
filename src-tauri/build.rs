#![deny(clippy::expect_used, clippy::unwrap_used)]

fn main() -> Result<(), Box<dyn std::error::Error>> {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows")
        && std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc")
        && cfg!(feature = "headless")
    {
        // Headless builds skip Tauri's resources but still need Common Controls v6.
        let out_dir = std::env::var_os("OUT_DIR").ok_or_else(|| std::io::Error::other("OUT_DIR is not set"))?;
        let manifest_path = std::path::PathBuf::from(out_dir).join("windows-test-manifest.xml");
        std::fs::write(
            &manifest_path,
            r#"<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <dependency>
    <dependentAssembly>
      <assemblyIdentity
        type="win32"
        name="Microsoft.Windows.Common-Controls"
        version="6.0.0.0"
        processorArchitecture="*"
        publicKeyToken="6595b64144ccf1df"
        language="*"
      />
    </dependentAssembly>
  </dependency>
</assembly>
"#,
        )?;
        let manifest_display = manifest_path.display();
        println!("cargo:rustc-link-arg=/MANIFEST:EMBED");
        println!("cargo:rustc-link-arg=/MANIFESTINPUT:{manifest_display}");
    }

    if !cfg!(feature = "headless") {
        let mut windows = tauri_build::WindowsAttributes::new();
        for (id, path) in [
            (33001, "icons/tray-icon.ico"),
            (33002, "icons/tray-icon-sys.ico"),
            (33003, "icons/tray-icon-tun.ico"),
        ] {
            println!("cargo:rerun-if-changed={path}");
            windows = windows.append_rc_content(format!(r#"{id} ICON "{path}""#));
        }
        tauri_build::try_build(tauri_build::Attributes::new().windows_attributes(windows))?;
    }

    Ok(())
}
