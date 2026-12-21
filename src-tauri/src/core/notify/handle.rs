use super::NoticeStatus;
use crate::{APP_HANDLE, singleton};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use tauri::AppHandle;
use tauri_plugin_mihomo::{Mihomo, MihomoExt as _};
#[cfg(target_os = "macos")]
use tristr::alias::String;

use super::notification::{FrontendEvent, NotificationSystem};
#[cfg(target_os = "macos")]
use crate::process::AsyncHandler;

/// Time for the next app to take over the menu bar after this one hides.
#[cfg(target_os = "macos")]
const MENU_BAR_HANDOVER: std::time::Duration = std::time::Duration::from_millis(300);

/// Counts returns to the Dock, so reopening the window cancels a pending `leave_dock`.
#[cfg(target_os = "macos")]
static DOCK_SHOWS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

#[derive(Debug)]
pub struct Handle {
    is_exiting: AtomicBool,
}

impl Default for Handle {
    fn default() -> Self {
        Self {
            is_exiting: AtomicBool::new(false),
        }
    }
}

singleton!(Handle, HANDLE);

impl Handle {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn app_handle() -> &'static AppHandle {
        #[allow(clippy::expect_used)]
        APP_HANDLE.get().expect("App handle not initialized")
    }

    pub fn mihomo() -> &'static Mihomo {
        Self::app_handle().mihomo()
    }

    pub fn refresh_clash() {
        super::announce(super::Refresh::Clash);
    }

    pub fn refresh_verge() {
        super::announce(super::Refresh::Verge);
    }

    /// Push a Run State snapshot to the frontend.
    ///
    /// Sent on every transition, so the frontend does not have to poll to notice that the Core
    /// stopped or that the Service came back.
    pub fn notify_run_state(state: &crate::core::runstate::RunStateView) {
        Self::send_event(FrontendEvent::RunStateChanged { state: state.clone() });
    }

    pub fn notify_profile_changed(profile_id: &str) {
        Self::send_event(FrontendEvent::ProfileChanged {
            current_profile_id: profile_id,
        });
    }

    pub fn notify_timer_updated(profile_index: &str) {
        Self::send_event(FrontendEvent::TimerUpdated { profile_index });
    }

    pub fn notify_profile_update_started(uid: &str) {
        Self::send_event(FrontendEvent::ProfileUpdateStarted { uid });
    }

    pub fn notify_profile_update_completed(uid: &str) {
        Self::send_event(FrontendEvent::ProfileUpdateCompleted { uid });
    }

    pub fn notice(status: NoticeStatus, message: impl Into<Arc<str>>) {
        Self::send_event(FrontendEvent::NoticeMessage {
            status,
            message: message.into(),
        });
    }

    pub fn set_is_exiting(&self) {
        self.is_exiting.store(true, Ordering::Release);
    }

    pub fn clear_is_exiting(&self) {
        self.is_exiting.store(false, Ordering::Release);
    }

    pub fn is_exiting(&self) -> bool {
        self.is_exiting.load(Ordering::Acquire)
    }

    pub(super) fn send_event(event: FrontendEvent) {
        let handle = Self::global();
        if handle.is_exiting() {
            return;
        }

        NotificationSystem::send_event(Self::app_handle().clone(), event);
    }
}

#[cfg(target_os = "macos")]
impl Handle {
    pub fn set_activation_policy(&self, policy: tauri::ActivationPolicy) -> Result<(), String> {
        Self::app_handle()
            .set_activation_policy(policy)
            .map_err(|e| e.to_string().into())
    }

    pub fn set_activation_policy_regular(&self) {
        DOCK_SHOWS.fetch_add(1, Ordering::SeqCst);
        let _ = self.set_activation_policy(tauri::ActivationPolicy::Regular);
        // Undo `leave_dock`: windows of a hidden app can be neither shown nor focused.
        let _ = Self::app_handle().show();
    }

    pub fn set_activation_policy_accessory(&self) {
        let _ = self.set_activation_policy(tauri::ActivationPolicy::Accessory);
    }

    /// Drops the Dock icon after the main window is gone. Switching to Accessory while the app
    /// still owns the menu bar makes macOS slide the menu bar out and back in.
    pub fn leave_dock(&self) {
        let shows = DOCK_SHOWS.load(Ordering::SeqCst);
        let _ = Self::app_handle().hide();
        AsyncHandler::spawn(move || async move {
            tokio::time::sleep(MENU_BAR_HANDOVER).await;
            // Checked on the main thread, where a concurrent reopen applies its Regular policy.
            let _ = Self::app_handle().run_on_main_thread(move || {
                if DOCK_SHOWS.load(Ordering::SeqCst) == shows {
                    Self::global().set_activation_policy_accessory();
                }
            });
        });
    }
}
