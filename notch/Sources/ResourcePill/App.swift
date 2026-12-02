import AppKit
import Observation
import SwiftUI

/// Everything the notch shows. One instance; each store is owned by its own folder.
@MainActor @Observable final class AppModel {
    let settings = Settings()
    let stats = StatsStore()
    let music = MusicStore()
    let paseo = PaseoStore()
    let recorder = RecorderStore()
    let slack = SlackStore()

    /// The open page. Any view may set it.
    var tab = NotchTab(rawValue: Settings.store.string(forKey: "tab") ?? "") ?? .home {
        didSet {
            guard tab != oldValue else { return }
            Settings.store.set(tab.rawValue, forKey: "tab")
            let order = settings.tabs
            tabDirection = (order.firstIndex(of: tab) ?? 0) >= (order.firstIndex(of: oldValue) ?? 0) ? 1 : -1
        }
    }
    /// Which way the last tab change went: 1 right, -1 left.
    private(set) var tabDirection: CGFloat = 1
    /// While true the notch stays open (typing, menus, popovers).
    var holdOpen = false

    func start() {
        // Only fills in the Ask box: nothing leaves this Mac until you press send.
        recorder.onAsk = { [weak self] text in
            guard let self else { return }
            paseo.askChatID = nil
            paseo.askText = "About this meeting:\n\n\(text)\n\n"
            tab = .ask
        }
        stats.start()
        recorder.start()
        slack.start()
        pace(open: false)
    }

    /// Fits everything to the chosen mode. In Low the music and Paseo helpers only run while needed.
    func pace(open: Bool) {
        let p = settings.performance
        (slack.open, slack.performance) = (open, p)
        stats.every = p.stats
        music.pace = p.musicPace
        paseo.batch = p.paseoBatch
        rest?.cancel()
        if p.background || open || paseo.answering {
            music.start()
            paseo.start()
        } else {
            rest = after(resting ? 15 : 0) { [weak self] in
                self?.music.stop()
                self?.paseo.stop()
            }
        }
        resting = true
    }
    @ObservationIgnored private var rest: Task<Void, Never>?
    @ObservationIgnored private var resting = false

    func stop() {
        stats.stop()
        recorder.stop()
        slack.stop()
        paseo.stop()
        music.stop()
    }
}

enum NotchTab: String, CaseIterable, Identifiable {
    case home, music, paseo, ask, slack, recorder, settings
    var id: String { rawValue }
    var title: String { self == .paseo ? "Paseo" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .home: "gauge.with.dots.needle.50percent"
        case .music: "music.note"
        case .paseo: "square.stack.3d.up"
        case .ask: "sparkles"
        case .slack: "bubble.left.and.bubble.right"
        case .recorder: "waveform"
        case .settings: "gearshape"
        }
    }
}

/// Something worth a brief drop-down under the closed notch (song change, agent finished, caption).
struct NotchAlert: Identifiable, Equatable {
    let id = UUID()
    var symbol: String
    var tint: Color = .white
    var title: String
    var detail: String = ""
    var tab: NotchTab
    /// Stays until dismissed (e.g. an agent needs permission).
    var sticky = false
    /// The hour or half-hour flourish.
    var chime: Date?
}

/// Stores post alerts here; the shell shows them. A sticky one comes back after a passing one.
@MainActor @Observable final class AlertCenter {
    static let shared = AlertCenter()
    private var passing: NotchAlert?
    private var waiting: [NotchAlert] = []
    var current: NotchAlert? { passing ?? waiting.last }
    func post(_ a: NotchAlert) {
        guard a.sticky else { return passing = a }
        waiting.removeAll { $0.tab == a.tab && $0.title == a.title }
        waiting.append(a)
        passing = nil
    }
    func clear(_ id: UUID) {
        if passing?.id == id { passing = nil }
        waiting.removeAll { $0.id == id }
    }
}

@main enum Main {
    static func main() {
        MainActor.assumeIsolated {
            let args = CommandLine.arguments
            if args.contains("--self-check") {
                ShellCheck.run()
                let music = MusicStore.selfCheck()
                if !music.isEmpty { print("FAILED music: \(music)"); exit(1) }
                PaseoChecks.selfCheck()
                SlackChecks.run()
                SlackChecks.server()
                let rec = RecorderStore.selfCheck()
                if !rec.isEmpty { print("FAILED recorder: \(rec)"); exit(1) }
                return print("music, paseo, recorder: all good")
            }
            if let i = args.firstIndex(of: "--snapshot") {
                return Snapshot.run(to: args.indices.contains(i + 1) ? args[i + 1] : "snapshots")
            }
            let app = NSApplication.shared
            let delegate = Delegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var shell: NotchShell?
    private var chimer: Chimer?
    func applicationDidFinishLaunching(_: Notification) {
        if LiveTest.on { LiveTest.prepare() } // before anything reads the settings
        let model = AppModel()
        self.model = model
        NSApp.mainMenu = .editing
        ProcessInfo.processInfo.disableAutomaticTermination("The notch is always on screen")
        model.start()
        let shell = NotchShell(model: model)
        self.shell = shell
        chimer = Chimer(settings: model.settings)
        if LiveTest.on { LiveTest.run(shell, model) }
    }
    /// macOS asks apps it only met in the background to quit (30 s after typing in a text field here,
    /// as it happens: its text intelligence looks in, and leaves). A notch is meant to stay.
    /// Every other request to quit is honoured: yours, a log out, a shutdown, an update.
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == kAEQuitApplication,
              let pid = e.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value else { return .terminateNow }
        return Self.isIdleCleanup(Self.path(of: pid)) ? .terminateCancel : .terminateNow
    }
    nonisolated static func isIdleCleanup(_ path: String) -> Bool {
        (path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/")) && path.hasSuffix("/linkd")
    }
    nonisolated static func path(of pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, 4096) > 0 ? String(cString: buffer) : ""
    }
    func applicationWillTerminate(_: Notification) { model?.stop() }
}

extension NSMenu {
    /// Never seen, but it is what makes Cmd-C, Cmd-V and the rest work in text fields.
    static var editing: NSMenu {
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector((action)), keyEquivalent: key)
        }
        let main = NSMenu(), item = NSMenuItem()
        item.submenu = edit
        main.addItem(item)
        return main
    }
}
