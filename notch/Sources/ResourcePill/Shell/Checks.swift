import AppKit
import SwiftUI

/// `ResourcePill --self-check`
@MainActor enum ShellCheck {
    static func run() {
        Settings.store = UserDefaults(suiteName: "com.resourcepill.selfcheck")!
        Settings.store.removePersistentDomain(forName: "com.resourcepill.selfcheck")
        springs()
        shape()
        hits()
        alerts()
        settings()
        themes()
        modes()
        clocks()
        album()
        StatsStore().selfCheck()
        Settings.store.removePersistentDomain(forName: "com.resourcepill.selfcheck")
        print("shell: all good")
    }

    /// `assert` is compiled out of release builds; these are not.
    private static func check(_ ok: Bool, _ what: String) {
        guard !ok else { return }
        print("FAILED: \(what)")
        exit(1)
    }

    private static func album() {
        for cover in [[Color(hex: 0xFFE24A)], [.white], [.white, .black], [.black]] { check(AlbumFlow.palette(cover).count >= 3, "enough colours to flow") }
        check(AlbumFlow.palette([]).count == 3, "no cover, no crash")
        let four: [Color] = [Color(hex: 0xD31A21), Color(hex: 0xFFD41A), .white, Color(hex: 0x0E0E0E)]
        let dots = AlbumFlow.colors(four)
        check(AlbumFlow.base(four) == four[3] && dots.count == Blob.all.count && four.prefix(3).allSatisfy { c in dots.contains(c) } && !dots.contains(four[3]), "every colour has a circle, the darkest is the ground")
        check(AlbumFlow.colors(AlbumFlow.palette([.black])).count == Blob.all.count, "a black cover")
        // white text stays readable over pure white artwork: on a page, its cards and quiet text, and on the closed notch
        let page = Color.white.mix(with: .black, by: 1 - AlbumGround.left, in: .device)
        let card = page.mix(with: .white, by: 0.075, in: .device)
        check(card.contrast(.white) >= 4.5 && card.contrast(card.mix(with: .white, by: 0.64, in: .device)) >= 3, "pages read: \(card.contrast(.white))")
        check(Color.white.mix(with: .black, by: AlbumPill.darkness, in: .device).contrast(.white) >= 4.5, "the clock reads")
        // a white cover with red, black and a little yellow gives exactly those
        let art = NSImage(size: NSSize(width: 100, height: 100), flipped: false) { _ in
            for (c, r) in [(NSColor.white, NSRect(x: 0, y: 0, width: 100, height: 100)), (NSColor(srgbRed: 0.83, green: 0.1, blue: 0.13, alpha: 1), NSRect(x: 0, y: 0, width: 35, height: 60)),
                           (NSColor(srgbRed: 0.06, green: 0.06, blue: 0.06, alpha: 1), NSRect(x: 40, y: 0, width: 30, height: 60)), (NSColor(srgbRed: 1, green: 0.83, blue: 0.1, alpha: 1), NSRect(x: 80, y: 0, width: 18, height: 22))] {
                c.setFill()
                r.fill()
            }
            return true
        }
        let own = ArtworkColors.named(in: art.tiffRepresentation ?? Data())
        check(own.contains { $0.r > 0.7 && $0.g < 0.3 && $0.b < 0.3 }, "red: \(own)")
        check(own.contains { $0.r > 0.85 && $0.g > 0.65 && $0.b < 0.4 }, "yellow: \(own)")
        check(own.contains { min($0.r, $0.g, $0.b) > 0.9 } && own.contains { max($0.r, $0.g, $0.b) < 0.15 } && own.count == 4, "white and black: \(own)")
        check(ArtworkColors.named(in: Data("x".utf8)).isEmpty, "bad artwork")
    }

    private static func clocks() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        func at(_ h: Int, _ m: Int, _ s: Int = 0) -> Date { utc.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: h, minute: m, second: s))! }
        check(ChimeTimes.half.next(after: at(9, 10), calendar: utc) == at(9, 30), "half past")
        check(ChimeTimes.half.next(after: at(9, 30), calendar: utc) == at(10, 0), "on the half it is the next one")
        check(ChimeTimes.hour.next(after: at(9, 29, 59), calendar: utc) == at(10, 0) && ChimeTimes.off.next(after: at(9, 0)) == nil, "hour, off")
        var india = utc
        india.timeZone = TimeZone(identifier: "Asia/Kolkata")! // half an hour off
        check(ChimeTimes.hour.next(after: at(9, 10), calendar: india) == at(9, 30), "by the local clock")
        check(Load.score(cpu: 0.1, gpu: 0.8, pressure: .normal) == 0.8 && Load.score(cpu: 0.1, gpu: nil, pressure: .critical) > 0.9, "the busiest part counts")
        check(Load.next(.idle, score: 0.1) == .idle && Load.next(.idle, score: 0.4) == .medium && Load.next(.idle, score: 0.9) == .heavy, "levels")
        check(Load.next(.medium, score: 0.25) == .medium && Load.next(.idle, score: 0.25) == .idle && Load.next(.heavy, score: 0.66) == .heavy && Load.next(.medium, score: 0.66) == .medium, "no flicker on an edge")
        let notch = CGSize(width: 179, height: 32)
        check(NotchMetrics.closed(notch: notch, ear: 52, strip: true, peek: false).height == 32 + LoadStrip.height, "room for the strip")
    }

    private static func modes() {
        check(Performance.allCases.map(\.next) == [.medium, .high, .low], "modes go round")
        let s = Settings()
        check(s.performance == .medium, "medium to begin with")
        s.albumStyle = .bands
        check(Settings().albumStyle == .bands, "the gradient is remembered")
        s.performance = .low
        check(Settings().performance == .low, "the mode is remembered")
        // Only macOS's own idle clean-up is refused; anything else may quit the app.
        check(Delegate.isIdleCleanup("/usr/libexec/linkd") && Delegate.isIdleCleanup("/System/Library/PrivateFrameworks/X.framework/linkd"), "idle clean-up")
        check(!Delegate.isIdleCleanup("/tmp/linkd") && !Delegate.isIdleCleanup("/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow") && !Delegate.isIdleCleanup(""), "others may quit it")
        check(Delegate.path(of: getpid()).hasSuffix("/ResourcePill"), "finds who is asking")
    }

    private static func springs() {
        for style in MotionStyle.allCases {
            for speed in [0.6, 1, 1.6] {
                for bounce in [0, 1, 1.5] {
                    let s = style.spring(speed: speed, bounce: bounce)
                    var top = 0.0
                    for i in 0...600 { top = max(top, s.value(target: 1.0, time: Double(i) / 200)) }
                    check(top < 1.22, "\(style) overshoots by \(top)")
                    check(style == .calm || bounce == 0 ? top < 1.002 : top > 1, "\(style) bounce \(bounce): \(top)")
                    check(abs(s.value(target: 1.0, time: 2.5) - 1) < 0.005, "\(style) at \(speed) does not settle")
                    // the window has room for the overshoot
                    let o = NotchMetrics.open(notch: CGSize(width: 179, height: 32))
                    let c = NotchMetrics.canvas(notch: CGSize(width: 179, height: 32))
                    let grown = o.full.width + (top - 1) * (o.full.width - 179)
                    check(bounce > 1 || grown <= c.width, "\(style) \(bounce) overshoots the window: \(grown) > \(c.width)")
                }
            }
        }
        check(rubber(0, limit: 90) == 0 && rubber(9999, limit: 90) < 90 && rubber(-40, limit: 90) == -rubber(40, limit: 90), "rubber")
    }

    private static func shape() {
        let r = CGRect(x: 0, y: 0, width: 300, height: 200)
        let b = NotchShape(radius: 30, flare: 12).path(in: r).boundingRect
        check(abs(b.minX) < 0.01 && abs(b.maxX - 300) < 0.01 && abs(b.minY) < 0.01 && abs(b.maxY - 200) < 0.01, "shape fills its frame: \(b)")
        // squashed while it animates: never outside, never NaN
        for (w, h, rad, f) in [(0.0, 0.0, 30.0, 12.0), (4, 2, 90, 90), (200, 1, 32, 14), (10, 300, 50, 50), (100, 100, -5, -5)] {
            let p = NotchShape(radius: rad, flare: f).path(in: CGRect(x: 0, y: 0, width: w, height: h)).boundingRect
            check(p.isNull || (p.minX >= -0.01 && p.maxX <= w + 0.01 && p.minY >= -0.01 && p.maxY <= h + 0.01 && p.width.isFinite), "squashed \(w)x\(h): \(p)")
        }
    }

    private static func hits() {
        let notch = CGSize(width: 179, height: 32)
        let bare = NotchMetrics.closed(notch: notch, ear: 0, peek: false)
        check(bare.full == notch && bare.flare == 0, "without ears it is exactly the notch")
        check(bare.contains(CGPoint(x: 0, y: 0)) && bare.contains(CGPoint(x: 0, y: -1)) && bare.contains(CGPoint(x: 88, y: 10)), "in the notch")
        check(!bare.contains(CGPoint(x: 91, y: 10)) && !bare.contains(CGPoint(x: 0, y: 33)) && !bare.contains(CGPoint(x: 89, y: 31.5)), "beside, under, in the round corner")
        let open = NotchMetrics.open(notch: notch)
        check(open.contains(CGPoint(x: 0, y: 200)) && open.contains(CGPoint(x: open.width / 2 - 1, y: 200)), "in the sheet")
        check(!open.contains(CGPoint(x: open.width / 2 + 1, y: 200)), "beside the sheet")
        check(!open.contains(CGPoint(x: open.width / 2 + 8, y: 12)), "under the flare")
        check(open.contains(CGPoint(x: open.width / 2 + 8, y: 200), slack: 10), "slack")
        check(!open.contains(CGPoint(x: open.width / 2 - 2, y: open.height - 2)), "corner")
        let alert = NotchMetrics.alert(notch: notch, ear: 46)
        check(alert.contains(CGPoint(x: 0, y: 80)) && !alert.contains(CGPoint(x: 0, y: 91)), "drop-down")
        let c = NotchMetrics.canvas(notch: notch)
        check(c.width > open.full.width && c.height > open.height, "window larger than the sheet")
    }

    private static func alerts() {
        let c = AlertCenter.shared
        let song = NotchAlert(symbol: "music.note", title: "Song", tab: .music)
        let ask = NotchAlert(symbol: "hand.raised", title: "May I?", tab: .paseo, sticky: true)
        c.post(ask)
        c.post(song)
        check(c.current == song, "a passing alert shows over a sticky one")
        c.clear(song.id)
        check(c.current == ask, "the sticky one comes back")
        c.post(NotchAlert(symbol: "hand.raised", title: "May I?", tab: .paseo, sticky: true))
        c.clear(c.current!.id)
        check(c.current == nil, "the same question is not asked twice")
    }

    private static func settings() {
        let s = Settings()
        check(s.songAlerts && s.agentAlerts && s.ears && s.openOnHover, "defaults on")
        check(Settings.fullOrder(["ask", "nonsense", "ask"]) == [.ask, .home, .music, .paseo, .slack, .kuumba, .homelab, .recorder, .settings], "tab order survives new tabs")
        check(s.features == Feature.starter && !s.featuresChosen && s.tabs == [.home, .music, .settings], "a new install starts small")
        s.features.insert(.minecraft)
        check(s.tabs.contains(.homelab) && !s.tabs.contains(.slack), "a feature brings its tab")
        s.features = Set(Feature.allCases)
        check(Updater.isOfficial("https://github.com/Clyde369/ResourcePill.git") && Updater.isOfficial("git@github.com:Clyde369/ResourcePill.git\n") && !Updater.isOfficial("https://github.com/someone/ResourcePill.git") && !Updater.isOfficial("https://github.com/Clyde369/ResourcePill.evil.com"), "updates only from the official repository")
        check(Updater.head("1234567890abcdef1234567890abcdef12345678\trefs/heads/mac\n") == "1234567890abcdef1234567890abcdef12345678" && Updater.head("") == nil && Updater.head("nope\trefs/heads/x") == nil, "reading GitHub's answer")
        s.hiddenTabs = [.music, .settings]
        check(s.tabs == [.home, .paseo, .ask, .slack, .kuumba, .homelab, .recorder, .settings], "settings cannot be hidden")
        check(s.tab(after: .home, by: 1) == .paseo && s.tab(after: .settings, by: 1) == nil, "stepping")
        s.tabOrder.swapAt(0, 1)
        s.theme = Theme.named("frost")
        s.accent = 0xFF5C8A
        s.earItems = [.stats]
        s.speed = 1.3
        s.songAlerts = false
        s.motion = .playful
        let t = Settings()
        check(t.tabOrder == s.tabOrder && t.theme.id == "frost" && t.accent == 0xFF5C8A && t.earItems == [.stats] && t.speed == 1.3 && !t.songAlerts && t.motion == .playful && t.hiddenTabs == s.hiddenTabs, "everything is remembered")
        s.accent = nil
        check(Settings().accent == nil, "back to the theme's accent")
        s.clock24 = true
        let d = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 15, minute: 5))!
        check(s.time(d) == "15:05", "24 h: \(s.time(d))")
        s.clock24 = false
        check(s.time(d) == "3:05", "12 h: \(s.time(d))")
        let b = shortBytes(4_360_000)
        check(b.value == "4.4" && b.unit == "MB" && shortBytes(999_600).unit == "MB" && shortBytes(0).value == "0", "bytes")
    }

    /// Text has to be readable on every theme, in the worst spot.
    private static func themes() {
        check(Set(Theme.all.map(\.id)).count == Theme.all.count && Theme.all.count >= 8, "themes")
        for t in Theme.all {
            // glass may show a pure white wallpaper: what is left of it under the thinnest scrim
            let white = 1 - GlassFill.scrim(darkness: 0, clear: t.clear, contrast: false)
            let grounds = t.glass ? [Color(red: white, green: white, blue: white)] : [t.base] + t.mesh.map { $0.mix(with: .black, by: 0.16, in: .device) } + t.gradient
            for g in grounds {
                let card = t.light ? g.mix(with: .white, by: 0.72, in: .device) : g.mix(with: .white, by: 0.075, in: .device)
                let second = card.mix(with: t.text, by: t.glass ? 0.8 : t.light ? 0.68 : 0.64, in: .device)
                check(t.text.contrast(card) >= 4.5, "\(t.name) text: \(t.text.contrast(card))")
                check(second.contrast(card) >= 3.2, "\(t.name) secondary text: \(second.contrast(card))")
            }
            check(t.onAccent.contrast(t.accent) >= 3, "\(t.name) on accent: \(t.onAccent.contrast(t.accent))")
        }
    }
}
