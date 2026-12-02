import AppKit
import SwiftUI

/// `ResourcePill --snapshot <dir>`: pictures of every state, drawn without a window on screen.
@MainActor enum Snapshot {
    static func run(to path: String) {
        let dir = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suite = "com.resourcepill.snapshot"
        Settings.store = UserDefaults(suiteName: suite)!
        Settings.store.removePersistentDomain(forName: suite)
        defer { Settings.store.removePersistentDomain(forName: suite) }
        _ = NSApplication.shared

        let model = AppModel()
        model.stats.fake()
        func state(_ p: NotchState.Phase, alert: NotchAlert? = nil) -> NotchState {
            let s = NotchState(model: model)
            s.systemReduceMotion = true // no half-finished animations
            if let alert { s.show(alert) } else { s.set(p) }
            return s
        }
        func shot(_ name: String, _ s: NotchState, layered: Bool = false, size: CGSize? = nil) {
            let c = size ?? NotchMetrics.canvas(notch: s.notch)
            let v = NotchRoot(state: s, actions: Actions(), still: true).frame(width: c.width, height: c.height).background(Desktop())
            write(layered ? hosted(v, c, light: model.theme.light) : rendered(v), dir.appendingPathComponent(name + ".png"))
        }
        let small = CGSize(width: 480, height: 120)

        Fake.on = Fake()
        shot("closed-stats", state(.closed), size: small)
        Fake.on = Fake(agents: 3)
        shot("closed-agents", state(.closed), size: small)
        Fake.on = Fake(playing: true, agents: 3)
        model.music.preview(status: .ready, now: TrackReport(source: "remote", title: "Midnight Harbour", artist: "The Paper Lanterns", album: "Low Tide", duration: 237, elapsed: 83, rate: 1, timestamp: nil, playing: true, pid: 1, bundle: "com.apple.Music", parent: nil, name: "Music", commands: [0], shuffle: 1, repeat: 1).nowPlaying(), colors: Fake().cover)
        shot("closed-music", state(.closed), size: small)
        Fake.on = Fake(recording: true, playing: true)
        model.recorder.showFake("live")
        shot("closed-recording", state(.closed), size: small)
        model.settings.theme = Theme.named("frost")
        shot("closed-recording-frost", state(.closed), size: small)
        model.settings.theme = Theme.named("onyx")
        model.recorder.showFake("list")
        Fake.on = Fake(playing: true, cover: [Color(hex: 0xD31A21), Color(hex: 0xFFD41A), .white, Color(hex: 0x0E0E0E)])
        shot("flow-closed", state(.closed), size: small)
        shot("flow-alert", state(.alert, alert: NotchAlert(symbol: "music.note", tint: .white, title: "Midnight Harbour", detail: "The Paper Lanterns", tab: .music)), size: small)
        shot("flow-open", state(.open))
        model.settings.albumStyle = .bands
        shot("flow-closed-bands", state(.closed), size: small)
        shot("flow-open-bands", state(.open))
        model.settings.albumStyle = .circles
        model.settings.ears = false
        shot("closed-bare", state(.closed), size: small)
        model.settings.ears = true
        Fake.on = Fake()
        for (name, s) in [("idle", 0.08), ("medium", 0.48), ("heavy", 0.93)] {
            model.stats.fake(score: s)
            shot("load-\(name)", state(.closed), size: small)
        }
        model.stats.fake()
        for (name, h, m) in [("hour", 15, 0), ("half", 15, 30)] {
            let at = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: h, minute: m))!
            let s = state(.alert, alert: NotchAlert(symbol: "clock", title: "Time", tab: .home, chime: at))
            s.systemReduceMotion = false
            shot("chime-\(name)", s, size: small)
        }
        model.settings.clock = false
        shot("closed-noclock", state(.closed), size: small)
        model.settings.clock = true
        Fake.on = Fake()
        let peek = state(.closed)
        peek.setPeek(true)
        shot("closed-peek", peek, size: small)
        shot("alert", state(.alert, alert: NotchAlert(symbol: "checkmark", tint: .green, title: "Agent finished", detail: "Fix the login screen, 4 files changed", tab: .paseo)), size: small)
        shot("alert-sticky", state(.alert, alert: NotchAlert(symbol: "hand.raised.fill", tint: .orange, title: "An agent needs your permission to continue", detail: "Run the test suite in notch-shell?", tab: .paseo, sticky: true)), size: small)

        for t in Theme.all {
            model.settings.theme = t
            model.tab = .home
            shot("theme-\(t.id)", state(.open))
        }
        for id in ["onyx", "frost"] {
            model.settings.theme = Theme.named(id)
            for t in NotchTab.allCases {
                model.tab = t
                shot("tab-\(t.rawValue)-\(id)", state(.open), layered: true)
                if t == .settings { shot("flat-settings-\(id)", state(.open)) }
            }
            let env = model.theme
            for sec in SettingsPage.Section.allCases {
                let v = SettingsPage(model: model, section: sec).frame(width: 640, height: 480).padding(16)
                    .background(ThemeFill(theme: env, still: true)).environment(\.theme, env).environment(\.colorScheme, env.light ? .light : .dark).environment(\.plainMotion, true)
                write(hosted(v, CGSize(width: 672, height: 512), light: env.light), dir.appendingPathComponent("settings-\(sec.rawValue)-\(id).png"))
            }
        }
        // Slack, with made-up people
        model.settings.theme = Theme.named("onyx")
        model.tab = .slack
        shot("slack-setup", state(.open), layered: true)
        func j(_ s: String) -> J { J(line: Data(s.utf8))! }
        func talk(_ id: String, _ more: String, _ said: [(String, String)]) -> SlackConversation {
            var c = SlackConversation(j("{\"id\":\"\(id)\",\(more)}"))!
            for (i, m) in said.enumerated() { c.add(SlackMessage(ts: "\(1_796_108_000 + i * 180 + (id.hashValue & 1)).000100", user: m.0, text: m.1)) }
            c.loaded = true
            return c
        }
        var anna = talk("D1", "\"is_im\":true,\"user\":\"U1\"", [("U1", "Morning! Did the build go through?"), ("ME", "Yes, all green :tada:"), ("U1", "Great. Can you look at <https://example.com/pr/12|the last review> before lunch? <@ME>")])
        anna.messages[2].replies = 2
        var general = talk("C1", "\"name\":\"general\"", [("U2", "Reminder: demo at three")])
        (general.unread, general.mentions) = (4, 1)
        model.slack.preview([anna, general, talk("G1", "\"is_mpim\":true,\"name\":\"mpdm-anna--ben--clyde-1\"", [("U2", "I'll bring the snacks")]), talk("C2", "\"name\":\"design\",\"is_private\":true", [])],
                            users: [SlackUser(id: "U1", name: "Anna Meyer"), SlackUser(id: "U2", name: "Ben")], me: "ME", team: "Paper Lanterns")
        for id in ["onyx", "frost"] {
            model.settings.theme = Theme.named(id)
            model.slack.selected = nil
            shot("slack-list-\(id)", state(.open), layered: true)
            model.slack.selected = "D1"
            shot("slack-chat-\(id)", state(.open), layered: true)
        }
        // half way: the shape with what is in it
        model.settings.theme = Theme.named("aurora")
        model.tab = .home
        let lifted = state(.open)
        lifted.lift = 40
        lifted.swipe = 60
        shot("open-fingers", lifted)
        print("snapshots in \(dir.path)")
    }

    /// Draws glass, blur and shadows, but not scroll views.
    private static func rendered(_ v: some View) -> CGImage? {
        let r = ImageRenderer(content: v)
        r.scale = 2
        return r.cgImage
    }

    /// Draws scroll views, but not glass or blur, and some symbols come out white (they are not on screen).
    private static func hosted(_ v: some View, _ size: CGSize, light: Bool) -> CGImage? {
        let h = NSHostingView(rootView: v)
        h.frame = CGRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: h.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        w.contentView = h // never ordered in
        h.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date() + 0.25)
        guard let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds) else { return nil }
        h.cacheDisplay(in: h.bounds, to: rep)
        return rep.cgImage
    }

    private static func write(_ image: CGImage?, _ url: URL) {
        guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return print("could not draw \(url.lastPathComponent)") }
        try? png.write(to: url)
    }
}

/// A made-up wallpaper with a menu bar's worth of brightness.
private struct Desktop: View {
    var body: some View {
        MeshGradient(width: 3, height: 2, points: [[0, 0], [0.5, 0], [1, 0], [0, 1], [0.5, 1], [1, 1]],
                     colors: [0xC9DDF5, 0xF1E3EE, 0xF8D9BE, 0x4F7FC4, 0xA77BB8, 0xE79A6A].map { Color(hex: $0) })
    }
}

/// A short run of the real window, away from the real notch: NOTCH_TEST_OFFSET="dx,dy" (points right
/// and down). NOTCH_TEST_SECONDS quits by itself, NOTCH_TEST_SCRIPT=1 goes through the motions.
@MainActor enum LiveTest {
    private static let env = ProcessInfo.processInfo.environment
    static let on = env["NOTCH_TEST_OFFSET"] != nil
    static let offset: CGSize = {
        let n = (env["NOTCH_TEST_OFFSET"] ?? "").split(separator: ",").compactMap { Double($0) }
        return n.count == 2 ? CGSize(width: n[0], height: n[1]) : .zero
    }()
    private static let suite = "com.resourcepill.livetest"

    /// Its own settings, and made-up news.
    static func prepare() {
        Settings.store = UserDefaults(suiteName: suite)!
        Settings.store.removePersistentDomain(forName: suite)
        if let s = env["NOTCH_TEST_STYLE"] { Settings.store.set(s, forKey: "albumStyle") }
        if env["NOTCH_TEST_FLOW"] == "0" { Settings.store.set(false, forKey: "albumFlow") }
        if env["NOTCH_TEST_EARS"] == "0" { Settings.store.set(false, forKey: "ears") }
        if let p = env["NOTCH_TEST_PERF"] { Settings.store.set(p, forKey: "performance") }
        Fake.on = Fake(playing: env["NOTCH_TEST_MUSIC"] == "1")
    }

    static func run(_ shell: NotchShell, _ model: AppModel) {
        if let t = Double(env["NOTCH_TEST_SECONDS"] ?? "") {
            Task {
                try? await Task.sleep(for: .seconds(t))
                Settings.store.removePersistentDomain(forName: suite)
                NSApp.terminate(nil)
            }
        }
        if env["NOTCH_TEST_MUSIC"] == "1" {
            Task {
                try? await Task.sleep(for: .seconds(3))
                @MainActor func find(_ v: NSView?) -> FlowView? {
                    if let f = v as? FlowView { return f }
                    for s in v?.subviews ?? [] { if let f = find(s) { return f } }
                    return nil
                }
                @MainActor func names(_ v: NSView?) -> [String] { v.map { [String(describing: type(of: $0))] + $0.subviews.flatMap { names($0) } } ?? [] }
                print("bars on screen:", names(shell.panel.contentView).contains("BarsView"), "playing:", model.music.now?.isPlaying ?? false)
                for _ in 0..<4 {
                    print("flow", find(shell.panel.contentView)?.where ?? "not there")
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        guard env["NOTCH_TEST_SCRIPT"] == "1" else { return }
        Task {
            func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            print("window \(shell.panel.frame) notch \(shell.state.notch) level \(shell.panel.level.rawValue) ignoresMouse \(shell.panel.ignoresMouseEvents) seen \(shell.panel.occlusionState.contains(.visible)) display asleep \(CGDisplayIsAsleep(CGMainDisplayID()) != 0)")
            await wait(1)
            shell.state.pinned = true // the pointer is elsewhere
            for (name, act) in [("open", { shell.open() }), ("close", { shell.close() }), ("open again", { shell.state.pinned = true; shell.open() })] as [(String, () -> Void)] {
                let meter = FrameMeter(shell.panel)
                let c = cpu()
                act()
                await wait(1.1)
                print("\(name): \(meter.stop()), cpu \(Int((cpu() - c) * 1000)) ms, phase \(shell.state.phase)")
            }
            for id in ["liquid", "clear", "tinted", "aurora", "frost", "onyx"] {
                let meter = FrameMeter(shell.panel)
                model.settings.theme = Theme.named(id)
                await wait(0.9)
                print("theme \(id): \(meter.stop())")
            }
            for t in NotchTab.allCases.dropFirst() {
                let meter = FrameMeter(shell.panel)
                shell.state.select(t)
                await wait(0.5)
                print("tab \(t): \(meter.stop())")
            }
            shell.close()
            await wait(0.6)
            AlertCenter.shared.post(NotchAlert(symbol: "checkmark", tint: .green, title: "Agent finished", detail: "Test drop-down", tab: .paseo))
            await wait(1)
            print("alert: phase \(shell.state.phase)")
            await wait(4)
            do {
                let meter = FrameMeter(shell.panel), c = cpu()
                Chimer.post(.now)
                await wait(3)
                print("chime: \(meter.stop()), cpu \(Int((cpu() - c) * 1000)) ms, phase \(shell.state.phase)")
                await wait(2)
            }
            print("after 4 s: phase \(shell.state.phase), key window \(String(describing: NSApp.keyWindow)), app active \(NSApp.isActive), front app unchanged \(front == NSWorkspace.shared.frontmostApplication?.bundleIdentifier)")
            await wait(Double(env["NOTCH_TEST_TAIL"] ?? "") ?? 0)
            NSApp.terminate(nil)
        }
    }

    /// Counts pictures the main thread was late for.
    @MainActor private final class FrameMeter: NSObject {
        private var link: CADisplayLink?
        private var times: [CFTimeInterval] = []
        init(_ w: NSWindow) {
            super.init()
            // the screen's, not the window's: that one stands still while the window cannot be seen
            link = (w.screen ?? NSScreen.main)?.displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
        @objc private func tick(_ l: CADisplayLink) { times.append(CACurrentMediaTime()) }
        func stop() -> String {
            link?.invalidate()
            let gaps = zip(times, times.dropFirst()).map { ($1 - $0) * 1000 }
            return "\(times.count) frames, worst \(Int(gaps.max() ?? 0)) ms, \(gaps.filter { $0 > 25 }.count) late"
        }
    }
}
