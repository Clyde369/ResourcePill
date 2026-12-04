import Observation
import ServiceManagement
import SwiftUI

/// Saved preferences (UserDefaults). Add properties here; views bind to them.
@MainActor @Observable final class Settings {
    /// Snapshots and test runs use a throw-away one.
    static var store: UserDefaults = .standard

    /// Runs before any setting is read: an install from before features keeps everything it had.
    @ObservationIgnored private let migrated: Void = Settings.migrate()
    private static func migrate() {
        guard store.object(forKey: "features") == nil else { return }
        let existing = store.object(forKey: "tab") != nil || store.object(forKey: "theme") != nil
        if existing {
            store.set(Feature.allCases.map(\.rawValue), forKey: "features")
            store.set(true, forKey: "featuresChosen")
            if store.object(forKey: "speechLanguage") == nil { store.set("af", forKey: "speechLanguage") }
        } else {
            store.set(Feature.starter.map(\.rawValue), forKey: "features")
        }
    }
    var features = Set(Settings.saved("features", [String]()).compactMap(Feature.init)) { didSet { put("features", features.map(\.rawValue).sorted()) } }
    /// The welcome screen has been answered.
    var featuresChosen = Settings.saved("featuresChosen", false) { didSet { put("featuresChosen", featuresChosen) } }
    func has(_ f: Feature) -> Bool { features.contains(f) }

    // Look
    var theme = Theme.named(Settings.store.string(forKey: "theme")) { didSet { put("theme", theme.id) } }
    /// nil: the theme's own.
    var accent: Int? = Settings.store.object(forKey: "accent") as? Int { didSet { put("accent", accent) } }
    /// How dark the glass is, 0...1. Never so light that text gets lost.
    var glassTint = Settings.saved("glassTint", 0.2) { didSet { put("glassTint", glassTint) } }
    var reducePizzazz = Settings.saved("reducePizzazz", false) { didSet { put("reducePizzazz", reducePizzazz) } }

    var performance = Performance(rawValue: Settings.saved("performance", "")) ?? .medium { didSet { put("performance", performance.rawValue) } }

    // Motion
    var motion = MotionStyle(rawValue: Settings.saved("motion", "")) ?? .fluid { didSet { put("motion", motion.rawValue) } }
    var speed = Settings.saved("speed", 1.0) { didSet { put("speed", speed) } }
    var bounce = Settings.saved("bounce", 1.0) { didSet { put("bounce", bounce) } }

    // Notch
    var ears = Settings.saved("ears", true) { didSet { put("ears", ears) } }
    var earItems = Set(Settings.saved("earItems", EarKind.choices.map(\.rawValue)).compactMap(EarKind.init)) { didSet { put("earItems", earItems.map(\.rawValue).sorted()) } }
    var clock = Settings.saved("clock", true) { didSet { put("clock", clock) } }
    var minecraft = Settings.saved("minecraft", true) { didSet { put("minecraft", minecraft) } }
    var minecraftAlerts = Settings.saved("minecraftAlerts", true) { didSet { put("minecraftAlerts", minecraftAlerts) } }
    /// At rest the pill is only the notch (and its strip); pointing at it brings the ears.
    var tuck = Settings.saved("tuck", true) { didSet { put("tuck", tuck) } }
    var loadStrip = Settings.saved("loadStrip", true) { didSet { put("loadStrip", loadStrip) } }
    var albumFlow = Settings.saved("albumFlow", true) { didSet { put("albumFlow", albumFlow) } }
    var albumStyle = AlbumStyle(rawValue: Settings.saved("albumStyle", "")) ?? .circles { didSet { put("albumStyle", albumStyle.rawValue) } }
    var chime = ChimeTimes(rawValue: Settings.saved("chime", "")) ?? .half { didSet { put("chime", chime.rawValue) } }
    var openOnHover = Settings.saved("openOnHover", true) { didSet { put("openOnHover", openOnHover) } }
    var hoverDelay = Settings.saved("hoverDelay", 0.09) { didSet { put("hoverDelay", hoverDelay) } }
    var haptics = Settings.saved("haptics", true) { didSet { put("haptics", haptics) } }
    var hotkey = Settings.saved("hotkey", true) { didSet { put("hotkey", hotkey) } }
    /// "auto" (the one with the notch), "main", "pointer", or a display's name.
    var screen = Settings.saved("screen", "auto") { didSet { put("screen", screen) } }

    // Tabs
    var tabOrder: [NotchTab] = Settings.fullOrder(Settings.saved("tabOrder", [String]())) { didSet { put("tabOrder", tabOrder.map(\.rawValue)) } }
    var hiddenTabs = Set(Settings.saved("hiddenTabs", [String]()).compactMap(NotchTab.init)) { didSet { put("hiddenTabs", hiddenTabs.map(\.rawValue).sorted()) } }

    // Alerts
    var songAlerts = Settings.saved("songAlerts", true) { didSet { put("songAlerts", songAlerts) } }
    var slackAlerts = Settings.saved("slackAlerts", true) { didSet { put("slackAlerts", slackAlerts) } }
    var slackPreviews = Settings.saved("slackPreviews", true) { didSet { put("slackPreviews", slackPreviews) } }
    var slackAllAlerts = Settings.saved("slackAllAlerts", false) { didSet { put("slackAllAlerts", slackAllAlerts) } }
    var homelabAlerts = Settings.saved("homelabAlerts", true) { didSet { put("homelabAlerts", homelabAlerts) } }
    var accuratePass = Settings.saved("accuratePass", true) { didSet { put("accuratePass", accuratePass) } }
    var speechLanguage = Settings.saved("speechLanguage", "auto") { didSet { put("speechLanguage", speechLanguage) } }
    var keepAudio = Settings.saved("keepAudio", true) { didSet { put("keepAudio", keepAudio) } }
    var agentAlerts = Settings.saved("agentAlerts", true) { didSet { put("agentAlerts", agentAlerts) } }

    // General
    var clock24 = Settings.saved("clock24", Settings.localeUses24h) { didSet { put("clock24", clock24) } }
    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    private(set) var launchProblem: String?

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchProblem = nil
        } catch { launchProblem = "macOS did not allow it: \(error.localizedDescription)" }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        if SMAppService.mainApp.status == .requiresApproval { launchProblem = "Allow it in System Settings, General, Login Items." }
    }

    // MARK: derived

    /// Settings can never be hidden: it is the way back.
    var tabs: [NotchTab] {
        tabOrder.filter { t in t == .settings || (!hiddenTabs.contains(t) && (t.features.map { !$0.isDisjoint(with: features) } ?? true)) }
    }
    func tab(after t: NotchTab, by step: Int) -> NotchTab? {
        guard let i = tabs.firstIndex(of: t) else { return tabs.first }
        return tabs.indices.contains(i + step) ? tabs[i + step] : nil
    }
    func openSpring() -> Spring { motion.spring(speed: speed, bounce: bounce) }
    func closeSpring() -> Spring { motion.spring(speed: speed * 1.15, bounce: bounce * 0.3) }
    /// The same clock everywhere.
    func time(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(locale: Locale(identifier: clock24 ? "en_GB" : "en_US")).hour(clock24 ? .twoDigits(amPM: .omitted) : .defaultDigits(amPM: .omitted)).minute(.twoDigits))
    }

    /// Saved order, then whatever is new since.
    nonisolated static func fullOrder(_ saved: [String]) -> [NotchTab] {
        var out: [NotchTab] = []
        for t in saved.compactMap(NotchTab.init) + NotchTab.allCases where !out.contains(t) { out.append(t) }
        return out
    }
    private static var localeUses24h: Bool { !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a") }
    private static func saved<T>(_ key: String, _ fallback: T) -> T { store.object(forKey: key) as? T ?? fallback }
    private func put(_ key: String, _ value: Any?) { Self.store.set(value, forKey: key) }
}

/// How much the notch may use. Every page works in all three.
enum Performance: String, CaseIterable {
    case low, medium, high
    var title: String { rawValue.capitalized }
    var next: Performance { self == .low ? .medium : self == .medium ? .high : .low }
    var symbol: String {
        switch self {
        case .low: "gauge.with.dots.needle.0percent"
        case .medium: "gauge.with.dots.needle.50percent"
        case .high: "gauge.with.dots.needle.100percent"
        }
    }
    var note: String {
        switch self {
        case .low: "Lightest. Plain look; music and Paseo only run while the notch is open, so no song or agent alerts."
        case .medium: "Springs and glass, without blur or moving backgrounds. Alerts stay on."
        case .high: "Everything: blur, moving backgrounds, the fastest updates."
        }
    }
    /// Seconds between readings, open and closed.
    var stats: (live: Double, slow: Double) {
        switch self {
        case .low: (2, 10)
        case .medium: (1, 5)
        case .high: (1, 3)
        }
    }
    /// How many times slower than 1 s (playing) or 2 s (idle) the music helper looks.
    var musicPace: Double { self == .high ? 1 : 2 }
    /// Milliseconds that Paseo's list changes are gathered for.
    var paseoBatch: Int { self == .high ? 120 : 1000 }
    var background: Bool { self != .low }
}

enum MotionStyle: String, CaseIterable {
    case calm, fluid, playful
    var base: (duration: Double, bounce: Double) {
        switch self {
        case .calm: (0.52, 0)
        case .fluid: (0.46, 0.17)
        case .playful: (0.5, 0.34)
        }
    }
    func spring(speed: Double, bounce: Double) -> Spring {
        Spring(duration: base.duration / min(max(speed, 0.5), 2), bounce: min(max(base.bounce * bounce, 0), 0.5))
    }
}

/// What the ears beside the closed notch show; the first one that applies wins.
enum EarKind: String, CaseIterable {
    case recording, music, agents, desktop, stats, none
    static let choices: [EarKind] = [.recording, .music, .agents, .desktop, .stats]
    var title: String {
        switch self {
        case .recording: "Recording"
        case .music: "Music"
        case .agents: "Agents"
        case .desktop: "Desktop PC"
        case .stats: "CPU and memory"
        case .none: "Nothing"
        }
    }
    var symbol: String {
        switch self {
        case .recording: "record.circle"
        case .music: "music.note"
        case .agents: "square.stack.3d.up"
        case .desktop: "desktopcomputer"
        case .stats: "cpu"
        case .none: "minus"
        }
    }
    /// Width of both ears when the left one is the clock: what is shown, the outer margin and a little
    /// air towards the notch. The same on both sides, so the notch stays in the middle.
    var besideClock: CGFloat {
        switch self {
        case .recording: 84
        case .music: 78
        case .agents, .none: 64
        case .stats: 68
        case .desktop: 90
        }
    }
    /// Space between the ears' contents and the notch's ends.
    static let margin: CGFloat = 16
    /// Width of each ear.
    var width: CGFloat {
        switch self {
        case .recording: 62
        case .music: 46
        case .agents: 44
        case .stats: 48
        case .desktop: 56
        case .none: 0
        }
    }
}
