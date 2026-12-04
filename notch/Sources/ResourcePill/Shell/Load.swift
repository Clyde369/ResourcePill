import SwiftUI

/// How hard the Mac is working, in three words.
enum Load: Int, CaseIterable {
    case idle, medium, heavy
    var title: String {
        switch self {
        case .idle: "Idle"
        case .medium: "Working"
        case .heavy: "Working hard"
        }
    }
    var color: Color {
        switch self {
        case .idle: Color(hex: 0x3DDC97)
        case .medium: Color(hex: 0xFFB340)
        case .heavy: Color(hex: 0xFF4D4F)
        }
    }

    /// 0...1: the busiest of processor, graphics and memory. Full memory alone is normal on a Mac;
    /// what counts is macOS saying it is short of it.
    static func score(cpu: Double, gpu: Double?, pressure: StatsStore.Pressure) -> Double {
        let memory = switch pressure {
        case .normal: 0.0
        case .warning: 0.6
        case .critical: 0.95
        }
        return min(max(cpu, gpu ?? 0, memory, 0), 1)
    }

    /// The next level. It takes a clear change to leave one, so the colour does not flicker on an edge.
    static func next(_ now: Load, score: Double) -> Load {
        let (toMedium, toHeavy) = (now == .idle ? 0.30 : 0.22, now == .heavy ? 0.62 : 0.72)
        return score >= toHeavy ? .heavy : score >= toMedium ? .medium : .idle
    }
}

/// A line of light under the closed notch: longer and warmer the harder the Mac works.
struct LoadStrip: View {
    var model: AppModel
    var plain: Bool
    static let height: CGFloat = 5
    var body: some View {
        let load = model.stats.load, score = model.stats.score
        GeometryReader { g in
            // on the album's colours it needs a track to be seen
            if model.albumFlows { Capsule().fill(.black.opacity(0.72)).frame(height: 4.5).frame(maxWidth: .infinity, maxHeight: .infinity) }
            Capsule().fill(load.color)
                .frame(width: max(18, g.size.width * score), height: 2.5)
                .shadow(color: load.color.opacity(model.settings.performance == .high ? 0.9 : 0), radius: 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 14)
        .frame(height: Self.height)
        .animation(plain ? nil : .spring(duration: 0.8, bounce: 0.1), value: score)
        .animation(.easeInOut(duration: 0.5), value: load)
        .accessibilityElement()
        .accessibilityLabel("This Mac: \(load.title), \(Int((score * 100).rounded())) percent")
    }
}


/// Under the resting notch: the time in the middle, the load as light running out from it on both sides.
struct TimeStrip: View {
    var model: AppModel
    var plain: Bool
    static let height: CGFloat = 14
    var body: some View {
        let load = model.stats.load, score = model.stats.score, bars = model.settings.loadStrip
        HStack(spacing: 6) {
            if bars { side(load, score, leading: false) }
            TimelineView(.everyMinute) { t in
                Text(model.settings.time(t.date)).font(.system(size: 10.5, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92)).fixedSize()
                    .shadow(color: .black.opacity(model.albumFlows ? 0.8 : 0), radius: 2)
                    .contentTransition(.numericText())
            }
            if bars { side(load, score, leading: true) }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 2)
        .frame(height: Self.height)
        .animation(plain ? nil : .spring(duration: 0.8, bounce: 0.1), value: score)
        .animation(.easeInOut(duration: 0.5), value: load)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.settings.time(.now)). This Mac: \(load.title)")
    }
    /// Grows outwards from the time.
    private func side(_ load: Load, _ score: Double, leading: Bool) -> some View {
        GeometryReader { g in
            ZStack(alignment: leading ? .leading : .trailing) {
                if model.albumFlows { Capsule().fill(.black.opacity(0.72)).frame(height: 4.5) }
                Capsule().fill(load.color).frame(width: max(6, g.size.width * score), height: 2.5)
                    .shadow(color: load.color.opacity(model.settings.performance == .high ? 0.9 : 0), radius: 3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: leading ? .leading : .trailing)
        }
    }
}
