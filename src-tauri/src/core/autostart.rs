use crate::{config::Config, core::handle::Handle};
use anyhow::Result;
use clash_verge_logging::{Type, logging};

pub async fn update_launch() -> Result<()> {
    let enable_auto_launch = { Config::verge().await.latest_arc().enable_auto_launch };
    let is_enable = enable_auto_launch.unwrap_or(false);
    logging!(info, Type::System, "Setting auto-launch enabled state to: {is_enable}");

    use clash_verge_logging::logging_error;
    use tauri_plugin_autostart::ManagerExt as _;

    let app_handle = Handle::app_handle();
    let autostart_manager = app_handle.autolaunch();
    if is_enable {
        logging_error!(Type::System, "{:?}", autostart_manager.enable());
    } else {
        logging_error!(Type::System, "{:?}", autostart_manager.disable());
    }

    Ok(())
}
