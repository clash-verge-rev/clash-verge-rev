// Copyright 2022-2022 Tauri Programme within The Commons Conservancy
// SPDX-License-Identifier: Apache-2.0
// SPDX-License-Identifier: MIT

mod icon;
use std::cell::{Cell, RefCell};

use objc2::rc::Retained;
use objc2::{define_class, msg_send, AllocAnyThread, DeclaredClass, Message};
use objc2_app_kit::{
    NSCellImagePosition, NSEvent, NSEventModifierFlags, NSImage, NSMenu, NSStatusBar, NSStatusItem,
    NSTrackingArea, NSTrackingAreaOptions, NSVariableStatusItemLength, NSView, NSWindow,
};
use objc2_core_foundation::{CGPoint, CGRect, CGSize};
use objc2_core_graphics::{CGDisplayPixelsHigh, CGMainDisplayID};
use objc2_foundation::{MainThreadMarker, NSCopying, NSSize, NSString};

pub(crate) use self::icon::PlatformIcon;
use crate::Error;
use crate::{
    icon::IconType, menu, MouseButton, MouseButtonState, NativeIcon, Rect, TrayIconAttributes,
    TrayIconEvent, TrayIconId,
};

pub struct TrayIcon {
    ns_status_item: Option<Retained<NSStatusItem>>,
    tray_target: Option<Retained<TrayTarget>>,
    id: TrayIconId,
    icon: Option<IconType>,
    attrs: TrayIconAttributes,
    mtm: MainThreadMarker,
}

/// What [`TrayIcon::show_menu`] needs, detached from the tray icon.
pub struct MenuRequest {
    ns_status_item: Option<Retained<NSStatusItem>>,
    menu: Option<Retained<NSMenu>>,
}

impl TrayIcon {
    pub fn new(id: TrayIconId, mut attrs: TrayIconAttributes) -> crate::Result<Self> {
        let mtm = MainThreadMarker::new().ok_or(Error::NotMainThread)?;
        let icon = match (attrs.icon.take(), attrs.native_icon.take()) {
            (Some(icon), _) => Some(IconType::Custom(icon)),
            (None, icon) => icon.map(IconType::Native),
        };
        let (ns_status_item, tray_target) = Self::create(&id, &attrs, icon.as_ref(), mtm)?;

        let tray_icon = Self {
            ns_status_item: Some(ns_status_item),
            tray_target: Some(tray_target),
            id,
            icon,
            attrs,
            mtm,
        };

        Ok(tray_icon)
    }

    fn create(
        id: &TrayIconId,
        attrs: &TrayIconAttributes,
        icon: Option<&IconType>,
        mtm: MainThreadMarker,
    ) -> crate::Result<(Retained<NSStatusItem>, Retained<TrayTarget>)> {
        let ns_status_item =
            NSStatusBar::systemStatusBar().statusItemWithLength(NSVariableStatusItemLength);

        // AppKit saves the item's position either way, under a name generated from the
        // creation order when we supply none. An explicit name is what keeps the saved
        // position attached to this icon rather than to its index.
        if let Some(name) = attrs.autosave_name.as_deref() {
            ns_status_item.setAutosaveName(Some(&NSString::from_str(name)));
        }

        set_icon_for_ns_status_item_button(&ns_status_item, icon, attrs.icon_is_template, mtm)?;

        Self::set_tooltip_inner(&ns_status_item, attrs.tooltip.as_deref(), mtm)?;
        Self::set_title_inner(&ns_status_item, attrs.title.as_deref(), mtm);

        let tray_target = unsafe {
            let button = ns_status_item.button(mtm).unwrap();

            let frame = button.frame();

            let target = mtm.alloc().set_ivars(TrayTargetIvars {
                id: NSString::from_str(&id.0),
                menu: RefCell::new(
                    attrs
                        .menu
                        .as_deref()
                        .and_then(|menu| Retained::retain(menu.ns_menu().cast::<NSMenu>())),
                ),
                status_item: ns_status_item.retain(),
                menu_on_left_click: Cell::new(attrs.menu_on_left_click),
                menu_on_right_click: Cell::new(attrs.menu_on_right_click),
            });
            let tray_target: Retained<TrayTarget> = msg_send![super(target), initWithFrame: frame];
            tray_target.setWantsLayer(true);

            button.addSubview(&tray_target);

            tray_target
        };

        Ok((ns_status_item, tray_target))
    }

    fn remove(&mut self) {
        if let (Some(ns_status_item), Some(tray_target)) = (&self.ns_status_item, &self.tray_target)
        {
            NSStatusBar::systemStatusBar().removeStatusItem(ns_status_item);
            tray_target.removeFromSuperview();
        }

        self.ns_status_item = None;
        self.tray_target = None;
    }

    pub fn set_icon(&mut self, icon: Option<IconType>) -> crate::Result<()> {
        self.set_icon_inner(icon, false)
    }

    pub fn set_icon_templated(&mut self, icon: Option<IconType>) -> crate::Result<()> {
        self.set_icon_inner(icon, true)
    }

    pub fn icon_is_template(&self) -> bool {
        self.attrs.icon_is_template
    }

    // TODO: Remove when tauri v3 drops its own deprecated tray APIs
    /// Flips the template flag of the icon already in the menu bar, for the deprecated
    /// `TrayIcon::set_icon_as_template`.
    pub fn set_icon_as_template(&mut self, is_template: bool) {
        self.attrs.icon_is_template = is_template;

        // A native icon is the instance `imageNamed:` shares with the whole process, and it
        // already carries the template flag the system picked for it, so leave it alone.
        if matches!(self.icon, Some(IconType::Native(_))) {
            return;
        }

        if let Some(ns_status_item) = &self.ns_status_item {
            let button = ns_status_item.button(self.mtm).unwrap();
            if let Some(nsimage) = button.image() {
                nsimage.setTemplate(is_template);
                button.setImage(Some(&nsimage));
            }
        }
    }

    fn set_icon_inner(&mut self, icon: Option<IconType>, is_template: bool) -> crate::Result<()> {
        self.attrs.icon_is_template = is_template;

        if let (Some(ns_status_item), Some(tray_target)) = (&self.ns_status_item, &self.tray_target)
        {
            set_icon_for_ns_status_item_button(
                ns_status_item,
                icon.as_ref(),
                is_template,
                self.mtm,
            )?;
            tray_target.update_dimensions();
        }
        self.icon = icon;
        Ok(())
    }

    pub fn set_menu(&mut self, menu: Option<Box<dyn menu::ContextMenu>>) {
        if let Some(tray_target) = &self.tray_target {
            unsafe {
                let menu = menu
                    .as_ref()
                    .and_then(|m| m.ns_menu().cast::<NSMenu>().as_ref())
                    .map(|menu| menu.retain());

                *tray_target.ivars().menu.borrow_mut() = menu;
            }
        }
        self.attrs.menu = menu;
    }

    pub fn set_tooltip<S: AsRef<str>>(&mut self, tooltip: Option<S>) -> crate::Result<()> {
        let tooltip = tooltip.map(|s| s.as_ref().to_string());
        if let (Some(ns_status_item), Some(tray_target)) = (&self.ns_status_item, &self.tray_target)
        {
            Self::set_tooltip_inner(ns_status_item, tooltip.as_deref(), self.mtm)?;
            tray_target.update_dimensions();
        }
        self.attrs.tooltip = tooltip;
        Ok(())
    }

    fn set_tooltip_inner<S: AsRef<str>>(
        ns_status_item: &NSStatusItem,
        tooltip: Option<S>,
        mtm: MainThreadMarker,
    ) -> crate::Result<()> {
        let tooltip = tooltip.map(|tooltip| NSString::from_str(tooltip.as_ref()));
        if let Some(button) = ns_status_item.button(mtm) {
            button.setToolTip(tooltip.as_deref());
        }
        Ok(())
    }

    pub fn set_title<S: AsRef<str>>(&mut self, title: Option<S>) {
        let title = title.map(|s| s.as_ref().to_string());
        if let (Some(ns_status_item), Some(tray_target)) = (&self.ns_status_item, &self.tray_target)
        {
            Self::set_title_inner(ns_status_item, title.as_deref(), self.mtm);
            tray_target.update_dimensions();
        }
        self.attrs.title = title;
    }

    fn set_title_inner<S: AsRef<str>>(
        ns_status_item: &NSStatusItem,
        title: Option<S>,
        mtm: MainThreadMarker,
    ) {
        if let Some(button) = ns_status_item.button(mtm) {
            let title = title
                .map(|title| NSString::from_str(title.as_ref()))
                .unwrap_or_default();
            button.setTitle(&title);
        }
    }

    pub fn set_visible(&mut self, visible: bool) -> crate::Result<()> {
        if visible {
            if self.ns_status_item.is_none() {
                let (ns_status_item, tray_target) =
                    Self::create(&self.id, &self.attrs, self.icon.as_ref(), self.mtm)?;
                self.ns_status_item = Some(ns_status_item);
                self.tray_target = Some(tray_target);
            }
        } else {
            self.remove();
        }

        Ok(())
    }

    pub fn set_show_menu_on_left_click(&mut self, enable: bool) {
        if let Some(tray_target) = &self.tray_target {
            tray_target.ivars().menu_on_left_click.set(enable);
        }
        self.attrs.menu_on_left_click = enable;
    }

    pub fn set_show_menu_on_right_click(&mut self, enable: bool) {
        if let Some(tray_target) = &self.tray_target {
            tray_target.ivars().menu_on_right_click.set(enable);
        }
        self.attrs.menu_on_right_click = enable;
    }

    pub fn menu_request(&self) -> MenuRequest {
        MenuRequest {
            ns_status_item: self.ns_status_item.clone(),
            menu: self
                .tray_target
                .as_ref()
                .and_then(|target| target.ivars().menu.borrow().clone()),
        }
    }

    // `popUpStatusItemMenu` is deprecated, but `performClick(None)` lacks the NSEvent context
    // AppKit needs to resolve the active Space (#9063).
    /// Doesn't take `self`, so it can't be called through a borrow: the menu's event loop runs
    /// until the menu closes.
    #[allow(deprecated)]
    pub fn show_menu(request: MenuRequest) {
        let (Some(ns_status_item), Some(menu)) = (request.ns_status_item, request.menu) else {
            return;
        };
        if menu.numberOfItems() > 0 {
            ns_status_item.popUpStatusItemMenu(&menu);
        }
    }

    pub fn rect(&self) -> Option<Rect> {
        let ns_status_item = self.ns_status_item.as_deref()?;
        let button = ns_status_item.button(self.mtm).unwrap();
        let window = button.window();
        window.map(|window| get_tray_rect(&window))
    }

    pub fn ns_status_item(&self) -> Option<&Retained<NSStatusItem>> {
        self.ns_status_item.as_ref()
    }
}

impl Drop for TrayIcon {
    fn drop(&mut self) {
        self.remove()
    }
}

/// The tallest a tray icon may be drawn without growing the status item past the menu bar.
/// Matches `NSStatusBar.system.thickness` and the maximum the macOS Human Interface Guidelines
/// allow for a menu bar extra, which suggest artwork nearer 16pt so it carries the same visual
/// weight as the system's own items. Picking a size below this cap is up to the caller.
const MAX_ICON_HEIGHT: f64 = 22.0;

fn set_icon_for_ns_status_item_button(
    ns_status_item: &NSStatusItem,
    icon: Option<&IconType>,
    icon_is_template: bool,
    mtm: MainThreadMarker,
) -> crate::Result<()> {
    let button = ns_status_item.button(mtm).unwrap();

    let nsimage = match icon {
        Some(IconType::Custom(icon)) => {
            let nsimage = icon
                .inner
                .to_nsimage(icon.scale_factor, Some(MAX_ICON_HEIGHT))?;
            nsimage.setTemplate(icon_is_template);
            Some(nsimage)
        }
        Some(IconType::Native(icon)) => Some(native_nsimage(icon)?),
        None => None,
    };

    button.setImage(nsimage.as_deref());
    if nsimage.is_some() {
        // The image is to the right of the title
        button.setImagePosition(NSCellImagePosition::ImageLeft);
    }

    Ok(())
}

/// Resolves a native icon to the [`NSImage`] to show in the menu bar.
///
/// `imageNamed:` hands back the one instance shared with the whole process, so we can't change
/// its size or its `isTemplate`, as either would follow every other use of it. Only the icons
/// too tall for the menu bar are resized, on a copy, keeping their aspect ratio.
fn native_nsimage(icon: &NativeIcon) -> crate::Result<Retained<NSImage>> {
    let name = NSString::from_str(&icon.appkit_name());
    let nsimage = NSImage::imageNamed(&name).ok_or_else(|| {
        std::io::Error::new(
            std::io::ErrorKind::NotFound,
            format!("no AppKit image named {name}"),
        )
    })?;

    let size = nsimage.size();
    if size.height <= MAX_ICON_HEIGHT {
        return Ok(nsimage);
    }

    let resized = nsimage.copy();
    let width = size.width / (size.height / MAX_ICON_HEIGHT);
    resized.setSize(NSSize::new(width, MAX_ICON_HEIGHT));
    Ok(resized)
}

#[derive(Debug)]
struct TrayTargetIvars {
    id: Retained<NSString>,
    menu: RefCell<Option<Retained<NSMenu>>>,
    status_item: Retained<NSStatusItem>,
    menu_on_left_click: Cell<bool>,
    menu_on_right_click: Cell<bool>,
}

define_class!(
    #[unsafe(super(NSView))]
    #[name = "TaoTrayTarget"]
    #[ivars = TrayTargetIvars]
    struct TrayTarget;

    /// Mouse events on NSResponder
    impl TrayTarget {
        #[unsafe(method(mouseDown:))]
        fn on_mouse_down(&self, event: &NSEvent) {
            send_mouse_event(
                self,
                event,
                MouseEventType::Click,
                Some(MouseClickEvent {
                    button: MouseButton::Left,
                    state: MouseButtonState::Down,
                }),
            );

            // AppKit treats Control-left-down as a request for a contextual menu.
            // https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/MenuList/Articles/DisplayContextMenu.html
            let menu_button = if event
                .modifierFlags()
                .contains(NSEventModifierFlags::Control)
            {
                MouseButton::Right
            } else {
                MouseButton::Left
            };
            on_tray_click(self, menu_button);
        }

        #[unsafe(method(mouseUp:))]
        fn on_mouse_up(&self, event: &NSEvent) {
            let mtm = MainThreadMarker::from(self);
            let button = self.ivars().status_item.button(mtm).unwrap();
            button.highlight(false);
            send_mouse_event(
                self,
                event,
                MouseEventType::Click,
                Some(MouseClickEvent {
                    button: MouseButton::Left,
                    state: MouseButtonState::Up,
                }),
            );
        }

        #[unsafe(method(rightMouseDown:))]
        fn on_right_mouse_down(&self, event: &NSEvent) {
            send_mouse_event(
                self,
                event,
                MouseEventType::Click,
                Some(MouseClickEvent {
                    button: MouseButton::Right,
                    state: MouseButtonState::Down,
                }),
            );
            on_tray_click(self, MouseButton::Right);
        }

        #[unsafe(method(rightMouseUp:))]
        fn on_right_mouse_up(&self, event: &NSEvent) {
            send_mouse_event(
                self,
                event,
                MouseEventType::Click,
                Some(MouseClickEvent {
                    button: MouseButton::Right,
                    state: MouseButtonState::Up,
                }),
            );
        }

        #[unsafe(method(otherMouseDown:))]
        fn on_other_mouse_down(&self, event: &NSEvent) {
            let button_number = event.buttonNumber();
            if button_number == 2 {
                send_mouse_event(
                    self,
                    event,
                    MouseEventType::Click,
                    Some(MouseClickEvent {
                        button: MouseButton::Middle,
                        state: MouseButtonState::Down,
                    }),
                );
            }
        }

        #[unsafe(method(otherMouseUp:))]
        fn on_other_mouse_up(&self, event: &NSEvent) {
            let button_number = event.buttonNumber();
            if button_number == 2 {
                send_mouse_event(
                    self,
                    event,
                    MouseEventType::Click,
                    Some(MouseClickEvent {
                        button: MouseButton::Middle,
                        state: MouseButtonState::Up,
                    }),
                );
            }
        }

        #[unsafe(method(mouseEntered:))]
        fn on_mouse_entered(&self, event: &NSEvent) {
            send_mouse_event(self, event, MouseEventType::Enter, None);
        }

        #[unsafe(method(mouseExited:))]
        fn on_mouse_exited(&self, event: &NSEvent) {
            send_mouse_event(self, event, MouseEventType::Leave, None);
        }

        #[unsafe(method(mouseMoved:))]
        fn on_mouse_moved(&self, event: &NSEvent) {
            send_mouse_event(self, event, MouseEventType::Move, None);
        }
    }

    /// Tracking mouse enter/exit/move events
    impl TrayTarget {
        #[unsafe(method(updateTrackingAreas))]
        fn update_tracking_areas(&self) {
            unsafe {
                let areas = self.trackingAreas();
                for area in areas {
                    self.removeTrackingArea(&area);
                }

                let _: () = msg_send![super(self), updateTrackingAreas];

                let options = NSTrackingAreaOptions::MouseEnteredAndExited
                    | NSTrackingAreaOptions::MouseMoved
                    | NSTrackingAreaOptions::ActiveAlways
                    | NSTrackingAreaOptions::InVisibleRect;
                let rect = CGRect {
                    origin: CGPoint { x: 0.0, y: 0.0 },
                    size: CGSize {
                        width: 0.0,
                        height: 0.0,
                    },
                };
                let area = NSTrackingArea::initWithRect_options_owner_userInfo(
                    NSTrackingArea::alloc(),
                    rect,
                    options,
                    Some(self),
                    None,
                );
                self.addTrackingArea(&area);
            }
        }
    }
);

impl TrayTarget {
    fn update_dimensions(&self) {
        let mtm = MainThreadMarker::from(self);
        let button = self.ivars().status_item.button(mtm).unwrap();
        self.setFrame(button.frame());
    }
}

// `popUpStatusItemMenu` is deprecated, but `performClick(None)` lacks the
// NSEvent context AppKit needs to resolve the active Space (#9063).
// The popup is modal and can re-enter `set_menu`, so retain the menu after
// dropping the `RefCell` borrow.
#[allow(deprecated)]
fn on_tray_click(this: &TrayTarget, button: MouseButton) {
    let mtm = MainThreadMarker::from(this);
    let ns_button = this.ivars().status_item.button(mtm).unwrap();

    let menu_on_left_click = this.ivars().menu_on_left_click.get();
    let menu_on_right_click = this.ivars().menu_on_right_click.get();
    if (menu_on_right_click && button == MouseButton::Right)
        || (menu_on_left_click && button == MouseButton::Left)
    {
        let menu = this.ivars().menu.borrow().clone();
        if let Some(menu) = menu {
            if menu.numberOfItems() > 0 {
                ns_button.highlight(true);
                this.ivars().status_item.popUpStatusItemMenu(&menu);
                ns_button.highlight(false);
                return;
            }
        }
        ns_button.highlight(true);
    } else {
        ns_button.highlight(true);
    }
}

fn get_tray_rect(window: &NSWindow) -> Rect {
    let frame = window.frame();
    let scale_factor = window.backingScaleFactor();

    Rect {
        size: crate::dpi::LogicalSize::new(frame.size.width, frame.size.height)
            .to_physical(scale_factor),
        position: crate::dpi::LogicalPosition::new(
            frame.origin.x,
            flip_window_screen_coordinates(frame.origin.y) - frame.size.height,
        )
        .to_physical(scale_factor),
    }
}

fn send_mouse_event(
    this: &TrayTarget,
    event: &NSEvent,
    mouse_event_type: MouseEventType,
    click_event: Option<MouseClickEvent>,
) {
    let mtm = MainThreadMarker::from(this);
    let tray_id = TrayIconId(this.ivars().id.to_string());

    // icon position & size
    let window = event.window(mtm).unwrap();
    let icon_rect = get_tray_rect(&window);

    // cursor position
    let mouse_location = NSEvent::mouseLocation();
    let scale_factor = window.backingScaleFactor();
    let cursor_position = crate::dpi::LogicalPosition::new(
        mouse_location.x,
        flip_window_screen_coordinates(mouse_location.y),
    )
    .to_physical(scale_factor);

    let event = match mouse_event_type {
        MouseEventType::Click => {
            let click_event = click_event.unwrap();
            TrayIconEvent::Click {
                id: tray_id,
                position: cursor_position,
                rect: icon_rect,
                button: click_event.button,
                button_state: click_event.state,
            }
        }
        MouseEventType::Enter => TrayIconEvent::Enter {
            id: tray_id,
            position: cursor_position,
            rect: icon_rect,
        },
        MouseEventType::Leave => TrayIconEvent::Leave {
            id: tray_id,
            position: cursor_position,
            rect: icon_rect,
        },
        MouseEventType::Move => TrayIconEvent::Move {
            id: tray_id,
            position: cursor_position,
            rect: icon_rect,
        },
    };

    TrayIconEvent::send(event);
}

#[derive(Debug)]
enum MouseEventType {
    Click,
    Enter,
    Leave,
    Move,
}

#[derive(Debug)]
struct MouseClickEvent {
    button: MouseButton,
    state: MouseButtonState,
}

/// Core graphics screen coordinates are relative to the top-left corner of
/// the so-called "main" display, with y increasing downwards - which is
/// exactly what we want in Winit.
///
/// However, `NSWindow` and `NSScreen` changes these coordinates to:
/// 1. Be relative to the bottom-left corner of the "main" screen.
/// 2. Be relative to the bottom-left corner of the window/screen itself.
/// 3. Have y increasing upwards.
///
/// This conversion happens to be symmetric, so we only need this one function
/// to convert between the two coordinate systems.
fn flip_window_screen_coordinates(y: f64) -> f64 {
    CGDisplayPixelsHigh(CGMainDisplayID()) as f64 - y
}
