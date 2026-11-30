//! The macOS-only parts: frosted glass, floating on every Space, the context menu, staying awake.

use eframe::egui::Vec2;
use objc2::rc::Retained;
use objc2::runtime::{NSObjectProtocol, ProtocolObject};
use objc2::{MainThreadMarker, MainThreadOnly};
use objc2_app_kit::*;
use objc2_foundation::{NSActivityOptions, NSPoint, NSProcessInfo, NSRect, NSSize, NSString};
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use tray_icon::menu::{ContextMenu, Menu};

pub struct Glass {
    view: Retained<NSView>,
    strip: Retained<NSVisualEffectView>,
}

fn effect(mtm: MainThreadMarker, rect: NSRect, radius: f64) -> Retained<NSVisualEffectView> {
    let v = NSVisualEffectView::initWithFrame(NSVisualEffectView::alloc(mtm), rect);
    v.setMaterial(NSVisualEffectMaterial::HUDWindow);
    v.setBlendingMode(NSVisualEffectBlendingMode::BehindWindow);
    v.setState(NSVisualEffectState::Active); // stay frosted when another app is in front
    v.setWantsLayer(true);
    if let Some(l) = v.layer() {
        l.setCornerRadius(radius);
        l.setMasksToBounds(true);
    }
    v
}

impl Glass {
    /// `pill` sits at the top of the window, `strip` at the bottom.
    pub fn new(window: &impl HasWindowHandle, pill: Vec2, strip: Vec2, radius: f32) -> Option<Glass> {
        let mtm = MainThreadMarker::new()?;
        let RawWindowHandle::AppKit(h) = window.window_handle().ok()?.as_raw() else { return None };
        // SAFETY: eframe hands out its live NSView, and we are on the main thread
        let view = unsafe { Retained::retain(h.ns_view.as_ptr().cast::<NSView>()) }?;
        let win = view.window()?;
        NSApplication::sharedApplication(mtm).setActivationPolicy(NSApplicationActivationPolicy::Accessory); // no Dock icon
        win.setCollectionBehavior(NSWindowCollectionBehavior::CanJoinAllSpaces | NSWindowCollectionBehavior::FullScreenAuxiliary | NSWindowCollectionBehavior::Stationary);
        // white text on dark glass, whatever the system theme
        win.setAppearance(NSAppearance::appearanceNamed(unsafe { NSAppearanceNameDarkAqua }).as_deref());
        // the glass goes behind the content view, so it can never cover what we draw
        let frame = unsafe { win.contentView()?.superview() }?;
        let size = |v: Vec2| NSSize::new(v.x as f64, v.y as f64);
        let top = frame.bounds().size.height - pill.y as f64;
        let p = effect(mtm, NSRect::new(NSPoint::new(0.0, top), size(pill)), radius as f64);
        p.setAutoresizingMask(NSAutoresizingMaskOptions::ViewMinYMargin);
        let s = effect(mtm, NSRect::new(NSPoint::new(0.0, 0.0), size(strip)), radius as f64);
        s.setHidden(true);
        for v in [&p, &s] {
            frame.addSubview_positioned_relativeTo(v, NSWindowOrderingMode::Below, None);
        }
        Some(Glass { view, strip: s })
    }

    pub fn show_strip(&self, on: bool) {
        self.strip.setHidden(!on);
        if let Some(w) = self.view.window() {
            w.invalidateShadow();
        }
    }

    pub fn menu(&self, menu: &Menu) {
        // SAFETY: the view is alive (retained)
        unsafe { menu.show_context_menu_for_nsview(Retained::as_ptr(&self.view).cast(), None) };
    }
}

/// Keep the Mac awake, and this app out of App Nap, while recording.
pub struct Awake(Retained<ProtocolObject<dyn NSObjectProtocol>>);

impl Awake {
    pub fn new() -> Awake {
        Awake(NSProcessInfo::processInfo().beginActivityWithOptions_reason(NSActivityOptions::UserInitiated, &NSString::from_str("Recording a meeting")))
    }
}

impl Drop for Awake {
    fn drop(&mut self) {
        // SAFETY: the token came from beginActivity and is ended once
        unsafe { NSProcessInfo::processInfo().endActivity(&self.0) };
    }
}
