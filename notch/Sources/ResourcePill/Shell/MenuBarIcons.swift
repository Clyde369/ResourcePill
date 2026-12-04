import AppKit
import ApplicationServices
import Observation
import SwiftUI

/// Other apps' menu bar icons: where they are, so the pill never grows over them, and a way to
/// open them from inside the pill. Reads positions through Accessibility; touches nothing else.
@MainActor @Observable final class MenuBarIcons {
    struct Icon: Identifiable, @unchecked Sendable {
        let id: String
        let pid: pid_t
        let name: String
        let x: CGFloat, width: CGFloat
        let element: AXUIElement
        var apple = false
        var image: NSImage? { NSRunningApplication(processIdentifier: pid)?.icon }
    }
    private(set) var icons: [Icon] = []
    /// Free space beside the notch, each side; nil when it can't be measured.
    private(set) var roomRight: CGFloat?
    private(set) var roomLeft: CGFloat?
    private(set) var trusted = AXIsProcessTrusted()

    @ObservationIgnored private var midX: CGFloat = 0
    @ObservationIgnored private var notchWidth: CGFloat = 0
    @ObservationIgnored private var screenTop: CGFloat = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watching: [NSObjectProtocol] = []
    @ObservationIgnored private var previewing = false

    func start() {
        guard timer == nil, !LiveTest.on else { return }
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didActivateApplicationNotification] {
            // apps put their icon up a moment after they start
            watching.append(ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.soon() } })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        timer?.tolerance = 5
        look()
        // ask once, by itself; after that only from Settings or the header
        if !trusted, !UserDefaults.standard.bool(forKey: "askedAccessibility") {
            UserDefaults.standard.set(true, forKey: "askedAccessibility")
            askPermission()
        }
    }
    func stop() {
        timer?.invalidate(); timer = nil
        watching.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        watching = []
    }

    /// Where the notch is, from the panel's placement.
    func place(screen: NSScreen, notch: CGSize) {
        midX = screen.frame.midX
        notchWidth = notch.width
        // Accessibility counts from the top of the main screen
        screenTop = (NSScreen.screens.first?.frame.maxY ?? 0) - screen.frame.maxY
        look()
    }

    @ObservationIgnored private var pending: Task<Void, Never>?
    private func soon() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { self?.look() }
        }
    }

    @ObservationIgnored private var scanning = false
    /// Asking every app where its icons are can take a while (a slow app answers late): never on the main thread.
    func look() {
        guard !previewing else { return }
        trusted = AXIsProcessTrusted()
        guard trusted, notchWidth > 0 else { roomLeft = nil; roomRight = nil; icons = []; return }
        guard !scanning else { return }
        scanning = true
        let me = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != me }
            .map { (pid: $0.processIdentifier, name: $0.localizedName ?? "App", apple: $0.bundleIdentifier?.hasPrefix("com.apple.") == true) }
        let front = NSWorkspace.shared.frontmostApplication.map(\.processIdentifier).flatMap { $0 == me ? nil : $0 }
        let (top, right, left) = (screenTop, midX + notchWidth / 2, midX - notchWidth / 2)
        Task.detached(priority: .utility) { [weak self] in
            let found = Self.scan(apps, top: top)
            let menusEnd = front.flatMap { Self.menusEnd($0, top: top, left: left) }
            await self?.apply(found, menusEnd: menusEnd, right: right, left: left)
        }
    }

    private func apply(_ found: [Icon], menusEnd: CGFloat?, right: CGFloat, left: CGFloat) {
        scanning = false
        let firstRight = found.first { $0.x >= right - 2 }?.x
        roomRight = firstRight.map { max(0, $0 - right - 6) }
        roomLeft = menusEnd.map { max(0, left - $0 - 6) }
        // system icons (battery, Wi-Fi, clock) always stay visible on the far right: not worth repeating
        icons = found.filter { !$0.apple }
    }

    nonisolated private static func scan(_ apps: [(pid: pid_t, name: String, apple: Bool)], top: CGFloat) -> [Icon] {
        var found: [Icon] = []
        for app in apps {
            let a = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(a, 0.15) // a hung app can't hold things up
            guard let bar: AXUIElement = value(a, kAXExtrasMenuBarAttribute) else { continue }
            let kids: [AXUIElement] = value(bar, kAXChildrenAttribute) ?? []
            for (i, k) in kids.enumerated() {
                guard let f = frame(k), abs(f.minY - top) < 8, f.width > 0 else { continue }
                let name = (value(k, kAXDescriptionAttribute) as String?).flatMap { $0.isEmpty ? nil : $0 } ?? app.name
                found.append(Icon(id: "\(app.pid)-\(i)", pid: app.pid, name: name, x: f.minX, width: f.width, element: k, apple: app.apple))
            }
        }
        return found.sorted { $0.x < $1.x }
    }
    nonisolated private static func menusEnd(_ pid: pid_t, top: CGFloat, left: CGFloat) -> CGFloat? {
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 0.15)
        guard let bar: AXUIElement = value(a, kAXMenuBarAttribute) else { return nil }
        return (value(bar, kAXChildrenAttribute) as [AXUIElement]? ?? []).compactMap(frame).filter { abs($0.minY - top) < 8 && $0.maxX <= left + 2 }.map(\.maxX).max()
    }


    /// Opens that icon's menu: the pill gets out of the way first.
    func open(_ icon: Icon) {
        AXUIElementPerformAction(icon.element, kAXPressAction as CFString)
    }

    /// Straight to Privacy & Security → Accessibility.
    func openSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") { NSWorkspace.shared.open(u) }
        askPermission()
    }

    func askPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(2))
                if AXIsProcessTrusted() { self?.look(); return }
            }
        }
    }

    /// The widest each ear may be: what fits before the first icon (or menu) on either side.
    func cap(_ want: CGFloat) -> CGFloat {
        guard let r = roomRight ?? roomLeft else { return want }
        return min(want, r, roomLeft ?? r)
    }

    func preview(room: CGFloat) { previewing = true; roomRight = room; roomLeft = room; trusted = true }

    nonisolated private static func value<T>(_ e: AXUIElement, _ attr: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
        return v as? T
    }
    nonisolated private static func frame(_ e: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &s) == .success else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }
}

/// In the open pill's header: other apps' menu bar icons. Click one and its menu opens where it lives.
struct MenuBarTray: View {
    var model: AppModel
    var close: () -> Void
    private var bar: MenuBarIcons { model.menuBar }
    var body: some View {
        HStack(spacing: 2) {
            if !bar.trusted {
                Button { bar.askPermission() } label: {
                    Image(systemName: "menubar.rectangle").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                }
                .buttonStyle(.plain)
                .help("Let the pill see menu bar icons: it keeps clear of them and shows them here")
                .accessibilityLabel("Allow menu bar icons")
            } else {
                ForEach(bar.icons.prefix(10)) { i in
                    Button {
                        close()
                        // its menu opens under the icon, once the pill has moved out of the way
                        Task { try? await Task.sleep(for: .milliseconds(280)); bar.open(i) }
                    } label: {
                        Group {
                            if let img = i.image { Image(nsImage: img).resizable().interpolation(.high) } else { Image(systemName: "app.fill").resizable() }
                        }
                        .frame(width: 15, height: 15)
                        .frame(width: 20, height: 20).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(i.name)
                    .accessibilityLabel(i.name)
                }
            }
        }
        .onAppear { bar.look() }
    }
}
