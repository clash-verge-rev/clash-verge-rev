#![deny(clippy::expect_used, clippy::unwrap_used)]

fn main() -> Result<(), Box<dyn std::error::Error>> {
    if !cfg!(feature = "headless") {
        tauri_build::build();
    }

    Ok(())
}
