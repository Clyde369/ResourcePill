import AppKit
import Observation
import SwiftUI

/// The notch window: where it sits, when it opens and closes, and what the mouse and keys do.
/// Nothing here polls: everything starts from an event.
@MainActor final class NotchShell {
    private let model: AppModel
    let state: NotchState
    let panel = NotchPanel()
    private let relay = NotchPanel()
    /// Lies under the closed notch and notices the pointer, so nothing has to follow it elsewhere.
    private let door = NotchPanel()
    private var follower: [Any] = []
    private var monitors: [Any] = []
    private var hotKey: HotKey?

    private var hoverTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var alertTask: Task<Void, Never>?
    private var tidy: Task<Void, Never>?
    /// After an explicit close the pointer has to leave before hovering opens it again.
    private var armed = true
    /// Opened by the keyboard: the pointer being elsewhere is no reason to close yet.
    private var visited = false
    private var menusOpen = 0
    private var asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
    private var screenNumber: Int?
    private var gesture = Gesture()

    init(model: AppModel) {
        self.model = model
        state = NotchState(model: model)
        let host = NotchHost(rootView: NotchRoot(state: state, actions: Actions(
            pin: { [weak self] in self?.togglePin() },
            openAlert: { [weak self] in self?.openAlert() },
            dismissAlert: { [weak self] in self?.dismissAlert() },
            close: { [weak self] in self?.close() }
        )))
        host.safeAreaRegions = [] // the window lies under the hardware notch on purpose
        host.onMouse = { [weak self] in self?.pointerMoved() }
        panel.contentView = host
        place()
        let sill = NotchHost(rootView: Color.clear)
        sill.onMouse = { [weak self] in self?.pointerMoved() }
        door.contentView = sill
        door.backgroundColor = .black.withAlphaComponent(0.01) // black on black; fully clear would not be hit
        door.ignoresMouseEvents = false
        door.mayBeKey = false
        door.orderFrontRegardless()
        panel.orderFrontRegardless()
        listen()
        follow()
    }

    // MARK: where

    /// Centred on the top edge of the chosen screen.
    func place() {
        guard let s = screen() else { return }
        screenNumber = s.number
        let f = s.frame
        var notch = CGSize(width: 180, height: min(max(f.maxY - s.visibleFrame.maxY, 24), 40))
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            notch = CGSize(width: f.width - l.width - r.width, height: s.safeAreaInsets.top)
        }
        if state.notch != notch { state.notch = notch }
        model.menuBar.place(screen: s, notch: notch)
        let size = NotchMetrics.canvas(notch: notch)
        let shift = LiveTest.offset
        let frame = CGRect(x: (f.midX - size.width / 2).rounded() + shift.width, y: f.maxY - size.height - shift.height, width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        placeDoor()
        pointerMoved()
    }

    private func placeDoor() {
        let m = state.metrics(for: .closed)
        let r = CGRect(x: panel.frame.midX - m.full.width / 2, y: panel.frame.maxY - m.height, width: m.full.width, height: m.height)
        if door.frame != r { door.setFrame(r, display: false) }
    }

    /// Follows the pointer everywhere, but only while that matters: open, dropping down, or at the notch.
    private func followPointer(_ on: Bool) {
        guard on == follower.isEmpty else { return }
        if on {
            NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseUp]) { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved() } }.map { follower.append($0) }
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in MainActor.assumeIsolated { self?.clickedElsewhere() } }.map { follower.append($0) }
        } else {
            follower.forEach { NSEvent.removeMonitor($0) }
            follower = []
        }
    }

    private func screen() -> NSScreen? {
        let all = NSScreen.screens, want = model.settings.screen
        switch want {
        case "auto": return all.first { $0.safeAreaInsets.top > 0 } ?? all.first
        case "main": return all.first
        case "pointer": return all.first { $0.frame.contains(NSEvent.mouseLocation) } ?? all.first
        default: return all.first { $0.localizedName == want } ?? all.first { $0.safeAreaInsets.top > 0 } ?? all.first
        }
    }

    // MARK: open and close

    func toggle() { state.phase == .open ? close() : open(key: true) }

    func open(_ tab: NotchTab? = nil, key: Bool = false) {
        if let tab { model.tab = tab }
        if !model.settings.tabs.contains(model.tab) { model.tab = model.settings.tabs.first ?? .home }
        cancelTimers()
        alertTask?.cancel()
        visited = !key
        if state.phase != .open, model.settings.haptics, !LiveTest.on {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        if let a = AlertCenter.shared.current, !a.sticky || a.tab == model.tab { AlertCenter.shared.clear(a.id) }
        state.set(.open)
        panel.acceptsMouseMovedEvents = true
        if key { panel.makeKey() }
        pointerMoved()
    }

    /// Esc, the shortcut, a swipe up: closes whatever holds it open.
    func close() {
        model.holdOpen = false
        if state.pinned { state.pinned = false }
        armed = false
        shut()
    }

    private func shut() {
        guard state.phase == .open else { return }
        cancelTimers()
        giveFocusBack()
        if let a = AlertCenter.shared.current { present(a) } else { state.set(.closed) }
        pointerMoved()
    }

    private func togglePin() {
        withAnimation(state.openAnimation) { state.pinned.toggle() }
        pointerMoved()
    }

    private func cancelTimers() {
        hoverTask?.cancel()
        closeTask?.cancel()
        (hoverTask, closeTask) = (nil, nil)
    }

    private var held: Bool {
        state.pinned || model.holdOpen || menusOpen > 0 || !(panel.childWindows ?? []).isEmpty || panel.attachedSheet != nil
            || (panel.isKeyWindow && panel.firstResponder is NSTextView)
    }

    /// The panel never activates the app, so the app in front stays in front; only the keyboard has to
    /// be handed back. A stand-in window takes it and goes away: the notch itself never blinks.
    private func giveFocusBack() {
        guard panel.isKeyWindow else { return }
        panel.makeFirstResponder(nil)
        panel.mayBeKey = false
        relay.setFrame(CGRect(origin: panel.frame.origin, size: CGSize(width: 1, height: 1)), display: false)
        relay.alphaValue = 0
        relay.makeKeyAndOrderFront(nil)
        relay.orderOut(nil)
        Task { panel.mayBeKey = true }
    }

    // MARK: the pointer

    /// From the middle of the window's top edge, y down.
    private var pointer: CGPoint {
        let p = NSEvent.mouseLocation, f = panel.frame
        return CGPoint(x: p.x - f.midX, y: f.maxY - p.y)
    }

    private func pointerMoved() {
        if NSEvent.pressedMouseButtons != 0 { return } // dragging a slider out of the notch is not leaving it
        if model.settings.screen == "pointer", state.phase == .closed, let n = screen()?.number, n != screenNumber { return place() }
        let p = pointer
        let on = state.metrics.contains(p)
        let through = !on
        if panel.ignoresMouseEvents != through { panel.ignoresMouseEvents = through }
        followPointer(on || state.phase != .closed || model.settings.screen == "pointer")

        switch state.phase {
        case .open:
            let near = on || state.metrics.contains(p, slack: 12)
            if near { visited = true }
            if near || !visited || held {
                closeTask?.cancel()
                closeTask = nil
            } else if closeTask == nil {
                closeTask = after(0.26) { [weak self] in
                    guard let self else { return }
                    closeTask = nil
                    if !held, !state.metrics.contains(pointer, slack: 12) { shut() }
                }
            }
        case .closed, .alert:
            // a drop-down does not open by being hovered, only the notch above it does
            let home = state.metrics(for: .closed).contains(p)
            if !home { armed = true }
            let hot = home && armed
            if state.phase == .closed { state.setPeek(hot) }
            if !hot || !model.settings.openOnHover {
                hoverTask?.cancel()
                hoverTask = nil
            } else if hoverTask == nil {
                hoverTask = after(model.settings.hoverDelay) { [weak self] in
                    guard let self else { return }
                    hoverTask = nil
                    if armed, state.phase != .open, state.metrics(for: .closed).contains(pointer), NSEvent.pressedMouseButtons == 0 { open() }
                }
            }
        }
    }

    private func clicked(_ e: NSEvent) -> NSEvent? {
        guard e.window === panel || e.window === door, state.phase != .open, state.metrics(for: .closed).contains(pointer) else { return e }
        armed = true
        open(key: false)
        return nil
    }

    private func clickedElsewhere() {
        guard state.phase == .open else { return }
        panel.makeFirstResponder(nil) // a text field lets go, and its page with it
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            if !held, !state.metrics.contains(pointer, slack: 4) { shut() }
        }
    }

    // MARK: alerts

    private func alertChanged() {
        guard let a = AlertCenter.shared.current else {
            if state.phase == .alert { state.set(.closed) }
            return pointerMoved()
        }
        guard state.phase != .open else {
            if a.chime == nil { state.badge(a.tab) }
            if !a.sticky || a.tab == model.tab { AlertCenter.shared.clear(a.id) }
            return
        }
        present(a)
    }

    private func present(_ a: NotchAlert) {
        state.show(a)
        pointerMoved()
        alertTask?.cancel()
        guard !a.sticky else { return }
        alertTask = after(4) { [weak self] in self?.alertExpired(a.id) }
    }

    private func alertExpired(_ id: UUID) {
        // not while it is being read
        if state.phase == .alert, state.metrics.contains(pointer) {
            alertTask = after(1) { [weak self] in self?.alertExpired(id) }
        } else {
            AlertCenter.shared.clear(id)
        }
    }

    private func openAlert() {
        guard let a = state.alert else { return }
        AlertCenter.shared.clear(a.id)
        open(a.tab)
    }

    private func dismissAlert() {
        guard let a = state.alert else { return }
        AlertCenter.shared.clear(a.id)
        armed = false
    }

    // MARK: keys

    private func key(_ e: NSEvent) -> NSEvent? {
        guard state.phase == .open, panel.isKeyWindow, e.window === panel else { return e }
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let text = panel.firstResponder as? NSTextView
        if e.keyCode == 53, mods.isEmpty {
            if let text {
                if text.hasMarkedText() { return e }
                panel.makeFirstResponder(nil)
            } else { close() }
            return nil
        }
        if mods == .command, let c = e.charactersIgnoringModifiers {
            if let n = Int(c), model.settings.tabs.indices.contains(n - 1) {
                state.select(model.settings.tabs[n - 1])
                return nil
            }
            if c == "," {
                state.select(.settings)
                return nil
            }
        }
        if text == nil, mods.isEmpty, e.keyCode == 123 || e.keyCode == 124 {
            state.step(e.keyCode == 123 ? -1 : 1)
            return nil
        }
        return e
    }

    // MARK: two fingers

    private struct Gesture {
        enum Axis { case none, across, up, page }
        var axis = Axis.none
        var x: CGFloat = 0, y: CGFloat = 0
        var done = false
    }

    private func scroll(_ e: NSEvent) -> NSEvent? {
        guard state.phase == .open, e.window === panel else { return e }
        let sign: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1 // now fingers left and up are negative
        let dx = e.scrollingDeltaX * sign, dy = e.scrollingDeltaY * sign
        if !e.hasPreciseScrollingDeltas { // a wheel with notches
            if scrolls(at: e.locationInWindow, vertically: true) { return e }
            gesture.y = e.scrollingDeltaY > 0 ? gesture.y + 1 : 0
            if gesture.y >= 3 {
                gesture = Gesture()
                close()
            }
            return nil
        }
        if e.phase.contains(.began) || e.phase.contains(.mayBegin) { gesture = Gesture() }
        if e.momentumPhase != [] { return gesture.axis == .page || gesture.axis == .none ? e : nil }
        if e.phase.contains(.ended) || e.phase.contains(.cancelled) {
            let mine = gesture.axis == .across || gesture.axis == .up
            if mine, !gesture.done { withAnimation(state.openAnimation) { (state.swipe, state.lift) = (0, 0) } }
            return mine ? nil : e
        }
        gesture.x += dx
        gesture.y += dy
        if gesture.axis == .none {
            guard max(abs(gesture.x), abs(gesture.y)) > 5 else { return e }
            let across = abs(gesture.x) > abs(gesture.y) * 1.2
            if across { gesture.axis = scrolls(at: e.locationInWindow, vertically: false) ? .page : .across }
            else { gesture.axis = gesture.y < 0 && !scrolls(at: e.locationInWindow, vertically: true) ? .up : .page }
        }
        switch gesture.axis {
        case .none, .page: return e
        case _ where gesture.done: return nil
        case .across:
            state.swipe = rubber(gesture.x, limit: 90)
            if abs(gesture.x) > 70 {
                gesture.done = true
                if !state.step(gesture.x < 0 ? 1 : -1) { withAnimation(state.openAnimation) { state.swipe = 0 } }
            }
        case .up:
            state.lift = rubber(max(-gesture.y, 0), limit: 60)
            if gesture.y < -60 {
                gesture.done = true
                close()
            }
        }
        return nil
    }

    /// Is there something under the pointer that scrolls this way by itself?
    private func scrolls(at p: NSPoint, vertically: Bool) -> Bool {
        var v = panel.contentView?.hitTest(p)
        while let view = v {
            if let s = view as? NSScrollView, let d = s.documentView {
                if vertically ? d.frame.height > s.contentView.bounds.height + 1 : d.frame.width > s.contentView.bounds.width + 1 { return true }
            }
            v = view.superview
        }
        return false
    }

    // MARK: events

    private func listen() {
        /// Monitors are always called on the main thread. The handler returns nil to keep the event.
        func local(_ m: NSEvent.EventTypeMask, _ f: @escaping @MainActor (NSEvent) -> NSEvent?) {
            NSEvent.addLocalMonitorForEvents(matching: m) { e in
                nonisolated(unsafe) let event = e
                return MainActor.assumeIsolated { f(event) == nil } ? nil : e
            }.map { monitors.append($0) }
        }
        local([.mouseMoved, .leftMouseUp, .mouseEntered, .mouseExited]) { [weak self] e in
            self?.pointerMoved()
            return e
        }
        local(.leftMouseDown) { [weak self] e in self == nil ? e : self?.clicked(e) }
        local(.keyDown) { [weak self] e in self == nil ? e : self?.key(e) }
        local(.scrollWheel) { [weak self] e in self == nil ? e : self?.scroll(e) }

        func on(_ c: NotificationCenter, _ n: Notification.Name, _ f: @escaping @MainActor () -> Void) {
            monitors.append(c.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { f() } })
        }
        let mine = NotificationCenter.default, work = NSWorkspace.shared.notificationCenter
        on(mine, NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.place() }
        on(mine, NSMenu.didBeginTrackingNotification) { [weak self] in self?.menusOpen += 1 }
        on(mine, NSMenu.didEndTrackingNotification) { [weak self] in
            guard let self else { return }
            menusOpen = max(0, menusOpen - 1)
            pointerMoved()
        }
        mine.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.panel.makeFirstResponder(nil) }
        }
        on(work, NSWorkspace.didWakeNotification) { [weak self] in self?.place() }
        on(work, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in self?.pointerMoved() }
        on(work, NSWorkspace.screensDidSleepNotification) { [weak self] in self?.sleep(true) }
        on(work, NSWorkspace.screensDidWakeNotification) { [weak self] in self?.sleep(false) }
        on(work, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { [weak self] in
            self?.state.systemReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
    }

    private func sleep(_ on: Bool) {
        asleep = on
        paceStats()
    }

    /// Reacts to settings and stores.
    private func follow() {
        track({ _ = AlertCenter.shared.current?.id }) { [weak self] in self?.alertChanged() }
        track({ [model] in _ = model.holdOpen }) { [weak self] in self?.pointerMoved() }
        track({ [model] in _ = model.tab }) { [weak self] in self?.state.seen() }
        track({ [model] in _ = model.settings.screen }) { [weak self] in self?.place() }
        track({ [model] in _ = model.settings.hotkey }) { [weak self] in self?.updateHotKey() }
        track({ [model] in _ = model.theme.light }) { [weak self] in self?.updateAppearance() }
        track({ [model, state] in _ = (state.phase, model.earKind, model.settings.clock, model.settings.loadStrip) }) { [weak self] in
            self?.paceStats()
            self?.placeDoor()
            self?.pointerMoved()
        }
        track({ [model, state] in _ = (state.phase == .open, model.settings.performance, model.paseo.answering, model.tab) }) { [weak self] in
            guard let self else { return }
            model.pace(open: state.phase == .open)
            // the pages are gone once it has closed: give their memory back
            tidy?.cancel()
            if state.phase != .open { tidy = after(2) { malloc_zone_pressure_relief(nil, 0) } }
        }
        updateHotKey()
        updateAppearance()
        paceStats()
        alertChanged()
    }

    private func updateHotKey() {
        hotKey?.stop()
        hotKey = model.settings.hotkey && !LiveTest.on ? HotKey { [weak self] in self?.toggle() } : nil
    }

    private func updateAppearance() {
        panel.appearance = NSAppearance(named: model.theme.light ? .aqua : .darkAqua)
    }

    private func paceStats() {
        model.stats.pace = asleep ? .off : state.phase == .open ? .live : model.earKind == .stats || model.settings.loadStrip ? .slow : .off
    }
}

/// Runs `change` after anything read in `read` changed, again and again.
@MainActor func track(_ read: @escaping @MainActor () -> Void, _ change: @escaping @MainActor () -> Void) {
    withObservationTracking(read) {
        Task { @MainActor in
            track(read, change)
            change()
        }
    }
}

@MainActor func after(_ seconds: Double, _ run: @escaping @MainActor () -> Void) -> Task<Void, Never> {
    Task {
        try? await Task.sleep(for: .seconds(seconds))
        if !Task.isCancelled { run() }
    }
}

/// Over the menu bar, on every Space and over full-screen apps; takes the keyboard without activating.
final class NotchPanel: NSPanel {
    var mayBeKey = true
    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        animationBehavior = .none
        allowsToolTipsWhenApplicationIsInactive = true
        title = "ResourcePill"
        setAccessibilityLabel("ResourcePill notch")
    }
    override var canBecomeKey: Bool { mayBeKey }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }
}

/// Clicks work at once even though the app is never active, and the pointer is followed while over it.
final class NotchHost<V: View>: NSHostingView<V> {
    var onMouse: () -> Void = {}
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas where a.owner === self && a.userInfo?["notch"] != nil { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self, userInfo: ["notch": true]))
    }
    override func mouseMoved(with e: NSEvent) {
        super.mouseMoved(with: e)
        onMouse()
    }
    override func mouseExited(with e: NSEvent) {
        super.mouseExited(with: e)
        onMouse()
    }
}

extension NSScreen {
    var number: Int { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int ?? 0 }
}
