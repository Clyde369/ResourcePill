//! The macOS-only parts: sitting on the notch, letting clicks through, the menu, staying awake.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use eframe::egui::{self, Pos2, Vec2, pos2, vec2};
use objc2::MainThreadMarker;
use objc2::rc::Retained;
use objc2::runtime::{NSObjectProtocol, ProtocolObject};
use objc2_app_kit::*;
use objc2_foundation::{NSActivityOptions, NSPoint, NSProcessInfo, NSRect, NSSize, NSString};
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use tray_icon::menu::{ContextMenu, Menu};

pub struct Notch {
    view: Retained<NSView>,
    win: Retained<NSWindow>,
    mtm: MainThreadMarker,
    hot: Arc<Mutex<NSRect>>, // where the mouse wakes us, in screen coordinates
    size: Vec2,              // of the window
    through: bool,
}

impl Notch {
    pub fn new(window: &impl HasWindowHandle, ctx: &egui::Context, size: Vec2) -> Option<Notch> {
        let mtm = MainThreadMarker::new()?;
        let RawWindowHandle::AppKit(h) = window.window_handle().ok()?.as_raw() else { return None };
        // SAFETY: eframe hands out its live NSView, and we are on the main thread
        let view = unsafe { Retained::retain(h.ns_view.as_ptr().cast::<NSView>()) }?;
        let win = view.window()?;
        NSApplication::sharedApplication(mtm).setActivationPolicy(NSApplicationActivationPolicy::Accessory); // no Dock icon
        win.setCollectionBehavior(
            NSWindowCollectionBehavior::CanJoinAllSpaces | NSWindowCollectionBehavior::FullScreenAuxiliary | NSWindowCollectionBehavior::Stationary | NSWindowCollectionBehavior::IgnoresCycle,
        );
        win.setHasShadow(false);
        win.setIgnoresMouseEvents(true);
        let hot = Arc::new(Mutex::new(NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(0.0, 0.0))));
        // The window ignores the mouse while closed, so it is not told about it: look 15 times a second.
        // ponytail: polling; global + local event monitors would save the wake-ups
        let (zone, ctx) = (hot.clone(), ctx.clone());
        std::thread::spawn(move || {
            loop {
                std::thread::sleep(Duration::from_millis(66));
                let (p, r) = (NSEvent::mouseLocation(), *zone.lock().unwrap());
                if p.x >= r.origin.x && p.x <= r.origin.x + r.size.width && p.y >= r.origin.y && p.y <= r.origin.y + r.size.height {
                    ctx.request_repaint();
                }
            }
        });
        Some(Notch { view, win, mtm, hot, size, through: true })
    }

    /// Keep the window centred on the top edge of the screen that has the notch (else the main
    /// screen), and return the notch's size. On a screen without one: a notch as tall as the menu bar.
    pub fn place(&self) -> Option<Vec2> {
        let screens = NSScreen::screens(self.mtm);
        let notched = screens.iter().find(|s| s.safeAreaInsets().top > 0.0);
        let has = notched.is_some();
        let s = notched.or_else(|| NSScreen::mainScreen(self.mtm))?;
        let f = s.frame();
        let top = f.origin.y + f.size.height;
        let notch = if has {
            let sides = s.auxiliaryTopLeftArea().size.width + s.auxiliaryTopRightArea().size.width;
            vec2((f.size.width - sides) as f32, s.safeAreaInsets().top as f32)
        } else {
            let v = s.visibleFrame();
            vec2(180.0, ((top - v.origin.y - v.size.height) as f32).clamp(24.0, 40.0))
        };
        let x = f.origin.x + ((f.size.width - self.size.x as f64) / 2.0).round();
        let now = self.win.frame();
        if (now.origin.x - x).abs() > 0.5 || (now.origin.y + now.size.height - top).abs() > 0.5 {
            self.win.setFrameTopLeftPoint(NSPoint::new(x, top));
        }
        let level = NSStatusWindowLevel + 1; // over the menu bar
        if self.win.level() != level {
            self.win.setLevel(level);
        }
        Some(notch)
    }

    /// The closed notch's size: the mouse entering it wakes the window.
    pub fn set_hot(&self, size: Vec2) {
        let f = self.win.frame();
        let (w, h) = (size.x as f64, size.y as f64);
        // one point above the screen too: the mouse can rest exactly on its top edge
        *self.hot.lock().unwrap() = NSRect::new(NSPoint::new(f.origin.x + (f.size.width - w) / 2.0, f.origin.y + f.size.height - h), NSSize::new(w, h + 1.0));
    }

    /// The mouse in window coordinates.
    pub fn mouse(&self) -> Pos2 {
        let (p, f) = (NSEvent::mouseLocation(), self.win.frame());
        pos2((p.x - f.origin.x) as f32, (f.origin.y + f.size.height - p.y) as f32)
    }

    /// Clicks go to whatever is underneath.
    pub fn click_through(&mut self, on: bool) {
        if self.through != on {
            self.through = on;
            self.win.setIgnoresMouseEvents(on);
        }
    }

    pub fn menu(&self, menu: &Menu) {
        // SAFETY: the view is alive (retained)
        unsafe { menu.show_context_menu_for_nsview(Retained::as_ptr(&self.view).cast(), None) };
    }
}

pub fn reduce_motion() -> bool {
    NSWorkspace::sharedWorkspace().accessibilityDisplayShouldReduceMotion()
}

/// The little trackpad tap when the notch opens.
pub fn tap() {
    NSHapticFeedbackManager::defaultPerformer().performFeedbackPattern_performanceTime(NSHapticFeedbackPattern::Alignment, NSHapticFeedbackPerformanceTime::Now);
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
