use crate::{core::handle, utils::window_manager::WindowState};
use clash_verge_i18n;
use tauri_plugin_notification::NotificationExt as _;

pub enum NotificationEvent<'a> {
    DashboardToggled,
    ClashModeChanged {
        mode: &'a str,
    },
    SystemProxyToggled(bool),
    /// A proxy change failed while no window could report it.
    SystemProxyFailed,
    SystemProxyGuardStopped,
    TunModeToggled(bool),
    LightweightModeEntered,
    ProfilesReactivated,
    AppQuit,
}

pub const fn needs_system_notification(state: WindowState) -> bool {
    match state {
        WindowState::Hidden | WindowState::Minimized | WindowState::NotExist => true,
        WindowState::VisibleFocused | WindowState::VisibleUnfocused => false,
    }
}

pub async fn notify_event<'a>(event: NotificationEvent<'a>) {
    let (title, body) = match event {
        NotificationEvent::DashboardToggled => (
            clash_verge_i18n::t!("notifications.dashboardToggled.title"),
            clash_verge_i18n::t!("notifications.dashboardToggled.body"),
        ),
        NotificationEvent::ClashModeChanged { mode } => {
            let title = clash_verge_i18n::t!("notifications.clashModeChanged.title");
            let body = clash_verge_i18n::t!("notifications.clashModeChanged.body");
            let body = if body.contains("{mode}") {
                body.replace("{mode}", mode).into()
            } else {
                body
            };
            (title, body)
        }
        NotificationEvent::SystemProxyToggled(enabled) => (
            clash_verge_i18n::t!("notifications.systemProxyToggled.title"),
            if enabled {
                clash_verge_i18n::t!("notifications.systemProxyToggled.on")
            } else {
                clash_verge_i18n::t!("notifications.systemProxyToggled.off")
            },
        ),
        NotificationEvent::SystemProxyFailed => (
            clash_verge_i18n::t!("notifications.systemProxyFailed.title"),
            clash_verge_i18n::t!("notifications.systemProxyFailed.body"),
        ),
        NotificationEvent::SystemProxyGuardStopped => (
            clash_verge_i18n::t!("notifications.systemProxyGuardStopped.title"),
            clash_verge_i18n::t!("notifications.systemProxyGuardStopped.body"),
        ),
        NotificationEvent::TunModeToggled(enabled) => (
            clash_verge_i18n::t!("notifications.tunModeToggled.title"),
            if enabled {
                clash_verge_i18n::t!("notifications.tunModeToggled.on")
            } else {
                clash_verge_i18n::t!("notifications.tunModeToggled.off")
            },
        ),
        NotificationEvent::LightweightModeEntered => (
            clash_verge_i18n::t!("notifications.lightweightModeEntered.title"),
            clash_verge_i18n::t!("notifications.lightweightModeEntered.body"),
        ),
        NotificationEvent::ProfilesReactivated => (
            clash_verge_i18n::t!("notifications.profilesReactivated.title"),
            clash_verge_i18n::t!("notifications.profilesReactivated.body"),
        ),
        NotificationEvent::AppQuit => (
            clash_verge_i18n::t!("notifications.appQuit.title"),
            clash_verge_i18n::t!("notifications.appQuit.body"),
        ),
    };

    let app_handle = handle::Handle::app_handle();
    app_handle.notification().builder().title(title).body(body).show().ok();
}
