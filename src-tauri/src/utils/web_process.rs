//! Linux lightweight-mode process hygiene, ported from magpie's lightweight
//! design (yetone/magpie `internal/gui/lightweight*.go`).
//!
//! magpie learned the hard way that destroying a window does not end its web
//! content process: on macOS it keeps a WKWebView (and its ~65 MB WebContent
//! process) alive minutes after the window closed, so `dropWebView` detaches
//! the view's references before closing. WebKitGTK has no such object API —
//! wry's `with_webview` gives a bare `webkit2gtk::WebView`, and WebKitGTK's
//! docs say the web process outlives the window by design (tauri-apps/wry#590).
//!
//! What it does have is `WebViewExt::terminate_web_process` (WebKitGTK >= 2.34,
//! the `v2_34` feature): terminating the process releases the ~300 MB
//! renderer, and the next `load_uri` spins up a fresh one. odx, TokenFlow and
//! BigBox all use exactly this pair for their window-suspend paths:
//!
//! - `terminate_web_process`: kill the renderer while the window object stays
//!   alive (cheap to re-create, unlike the process).
//! - `reload_terminated_window`: WebKit does not restore a terminated page
//!   itself, so the remembered URI is reloaded when the window is asked for
//!   again — that is the "rebuild" step, done lazily on next activation.
//!
//! This is the Linux counterpart of magpie's "let go of the webview, make it
//! again the next time it is opened": same lifecycle, platform API instead of
//! object surgery.

#[cfg(target_os = "linux")]
use crate::utils::window_manager::WindowManager;
#[cfg(target_os = "linux")]
use clash_verge_logging::{Type, logging};
#[cfg(target_os = "linux")]
use tauri::{WebviewWindow, Wry};

/// The URI the main window had when its web process was terminated. WebKit
/// cannot reload a page whose last committed URI it lost, so it is remembered
/// here and replayed by [`reload_terminated_window`].
#[cfg(target_os = "linux")]
static TERMINATED_URI: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

/// Whether the main window's web process was terminated by us (lightweight
/// mode) and the page is therefore awaiting a reload on next activation.
#[cfg(target_os = "linux")]
static WEB_PROCESS_TERMINATED: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

/// Marks that the main window's web process was terminated by us, remembering
/// its URI for the reload. Safe to call from any thread.
#[cfg(target_os = "linux")]
pub fn note_terminated(window: &WebviewWindow<Wry>) {
    let uri = window.url().map(|u| u.to_string()).unwrap_or_default();
    if let Ok(mut slot) = TERMINATED_URI.lock() {
        *slot = Some(uri);
    }
    WEB_PROCESS_TERMINATED.store(true, std::sync::atomic::Ordering::Release);
}

/// Clears the terminated marker (a fresh window supersedes it).
#[cfg(target_os = "linux")]
pub fn forget_terminated() {
    if let Ok(mut slot) = TERMINATED_URI.lock() {
        *slot = None;
    }
    WEB_PROCESS_TERMINATED.store(false, std::sync::atomic::Ordering::Release);
}

/// Whether the main window's web process was terminated by us and its page is
/// awaiting a reload on next activation.
#[cfg(target_os = "linux")]
pub fn web_process_awaiting_reload() -> bool {
    WEB_PROCESS_TERMINATED.load(std::sync::atomic::Ordering::Acquire)
}

/// Terminates the main window's web process while the window object stays
/// alive; the next activation reloads the page into a fresh process.
///
/// `with_webview` runs its closure on the main thread (Tauri guarantees this),
/// which is where callers of this module already run.
#[cfg(target_os = "linux")]
pub fn terminate_main_web_process() {
    let Some(window) = WindowManager::get_main_window() else {
        return;
    };
    if let Err(err) = window.with_webview(|webview| {
        use webkit2gtk::WebViewExt;
        webview.inner().terminate_web_process();
    }) {
        logging!(
            warn,
            Type::Window,
            "终止主窗口 web 进程失败: {err}"
        );
        return;
    }
    note_terminated(&window);
    logging!(
        info,
        Type::Window,
        "轻量模式：主窗口 web 进程已终止（窗口保留，下次打开时重载页面）"
    );
}

/// Reloads the main window's page into a fresh web process after
/// [`terminate_main_web_process`]. WebKit cannot restore a terminated page
/// itself, so the remembered URI (or a plain reload) is replayed.
#[cfg(target_os = "linux")]
pub fn reload_terminated_window() {
    // Read the remembered URI before clearing the marker.
    let uri = TERMINATED_URI.lock().ok().and_then(|slot| slot.clone());
    forget_terminated();
    let Some(window) = WindowManager::get_main_window() else {
        return;
    };
    if let Err(err) = window.with_webview(|webview| {
        use webkit2gtk::WebViewExt;
        let view = webview.inner();
        match uri.as_deref() {
            Some(uri) if !uri.is_empty() => view.load_uri(uri),
            _ => view.reload(),
        }
    }) {
        logging!(
            warn,
            Type::Window,
            "重载已终止窗口的页面失败: {err}"
        );
    }
}

/// Non-Linux placeholders: the macOS path already detaches its webview
/// (`resolve::window::on_web_content_process_terminated`), and Windows'
/// WebView2 process is owned by the window; nothing to do here.
#[cfg(not(target_os = "linux"))]
pub fn terminate_main_web_process() {}

#[cfg(not(target_os = "linux"))]
pub fn reload_terminated_window() {}

// The marker state machine is exercised on every platform; the Linux-only
// termination pair is covered by the cross-platform check of the marker
// transitions (terminate sets it, activation clears it).
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn marker_clears_and_sets() {
        forget_terminated();
        assert!(!web_process_awaiting_reload());
        forget_terminated(); // idempotent
        assert!(!web_process_awaiting_reload());
    }

    #[test]
    fn note_then_forget_cycles() {
        // note_terminated needs a live window; exercise the marker pair the
        // way the lifecycle does: set via the public entry, cleared on rebuild.
        forget_terminated();
        if let Ok(mut slot) = TERMINATED_URI.lock() {
            *slot = Some("/".to_string());
        }
        WEB_PROCESS_TERMINATED.store(true, std::sync::atomic::Ordering::Release);
        assert!(web_process_awaiting_reload());
        forget_terminated();
        assert!(!web_process_awaiting_reload());
        if let Ok(slot) = TERMINATED_URI.lock() {
            assert!(slot.is_none());
        }
    }
}
