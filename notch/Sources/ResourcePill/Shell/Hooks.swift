import SwiftUI

/// The few facts the shell needs from the other stores. One line each: connect them here.
extension AppModel {
    var isRecording: Bool { Fake.on?.recording ?? (recorder.phase != .off) }
    var isPlaying: Bool { Fake.on?.playing ?? (music.now?.isPlaying ?? false) }
    var runningAgents: Int { Fake.on?.agents ?? paseo.summary.running }
    /// Short text for the Home tile; nil while Paseo is not connected.
    var paseoSummary: String? {
        if let f = Fake.on { return f.summary }
        guard paseo.connected else { return nil }
        let s = paseo.summary, waiting = s.needsPermission
        let running = s.running == 0 ? "Nothing running" : "\(s.running) running"
        return waiting > 0 ? "\(running), \(waiting) waiting for you" : running
    }
    /// The playing song's cover, most important colour first; empty when there is none.
    var coverPalette: [Color] { Fake.on?.cover ?? music.coverPalette }
    var coverColors: [Color] { Fake.on?.cover ?? music.dominantColors }
    /// Home's Record button.
    func toggleRecording() { tab = .recorder; recorder.toggleRecording() }

    var theme: Theme {
        var t = settings.theme.resolved(accent: settings.accent.map { Color(hex: $0) }, coverColors: coverColors)
        // over the album's colours everything is drawn for a dark ground, in the cover's accent
        if albumFlows { t = Theme.named("cover").resolved(accent: settings.accent.map { Color(hex: $0) }, coverColors: coverColors) }
        if settings.performance == .low { t.glass = false } // the same solid colours Reduce Transparency gets
        return t
    }

    /// The album's colours flow through the closed notch.
    var albumFlows: Bool { settings.albumFlow && settings.performance.background && isPlaying && !coverPalette.isEmpty }

    var earKind: EarKind {
        guard settings.ears else { return .none }
        for k in EarKind.choices where settings.earItems.contains(k) {
            switch k {
            case .recording: if settings.has(.meetings), isRecording { return k }
            case .music: if settings.has(.music), settings.performance.background, isPlaying { return k }
            case .agents: if settings.has(.paseo), settings.performance.background, runningAgents > 0 { return k }
            case .desktop: if settings.has(.desktop), desktop.status == .ok, desktop.stats != nil { return k }
            case .stats: return k
            case .none: break
            }
        }
        return .none
    }
}

/// Made-up values for snapshots and the live test only.
@MainActor struct Fake {
    static var on: Fake?
    var recording = false
    var playing = false
    var agents = 0
    var summary: String? = "3 running, 1 waiting for you"
    var cover: [Color] = [Color(hex: 0xE0567F), Color(hex: 0x4F7BD9), Color(hex: 0xE8A04C)]
}
