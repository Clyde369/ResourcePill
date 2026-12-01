import Observation
import ServiceManagement
import SwiftUI

/// Saved preferences (UserDefaults). Add properties here; views bind to them.
@MainActor @Observable final class Settings {
    /// Snapshots and test runs use a throw-away one.
    static var store: UserDefaults = .standard

    // Look
    var theme = Theme.named(Settings.store.string(forKey: "theme")) { didSet { put("theme", theme.id) } }
    /// nil: the theme's own.
    var accent: Int? = Settings.store.object(forKey: "accent") as? Int { didSet { put("accent", accent) } }
    /// How dark the glass is, 0...1. Never so light that text gets lost.
    var glassTint = Settings.saved("glassTint", 0.2) { didSet { put("glassTint", glassTint) } }
    var reducePizzazz = Settings.saved("reducePizzazz", false) { didSet { put("reducePizzazz", reducePizzazz) } }

    // Motion
    var motion = MotionStyle(rawValue: Settings.saved("motion", "")) ?? .fluid { didSet { put("motion", motion.rawValue) } }
    var speed = Settings.saved("speed", 1.0) { didSet { put("speed", speed) } }
    var bounce = Settings.saved("bounce", 1.0) { didSet { put("bounce", bounce) } }

    // Notch
    var ears = Settings.saved("ears", true) { didSet { put("ears", ears) } }
    var earItems = Set(Settings.saved("earItems", EarKind.choices.map(\.rawValue)).compactMap(EarKind.init)) { didSet { put("earItems", earItems.map(\.rawValue).sorted()) } }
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
    var tabs: [NotchTab] { tabOrder.filter { $0 == .settings || !hiddenTabs.contains($0) } }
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
    case recording, music, agents, stats, none
    static let choices: [EarKind] = [.recording, .music, .agents, .stats]
    var title: String {
        switch self {
        case .recording: "Recording"
        case .music: "Music"
        case .agents: "Agents"
        case .stats: "CPU and memory"
        case .none: "Nothing"
        }
    }
    var symbol: String {
        switch self {
        case .recording: "record.circle"
        case .music: "music.note"
        case .agents: "square.stack.3d.up"
        case .stats: "cpu"
        case .none: "minus"
        }
    }
    /// Width of each ear.
    var width: CGFloat {
        switch self {
        case .recording: 62
        case .music: 46
        case .agents: 44
        case .stats: 48
        case .none: 0
        }
    }
}
