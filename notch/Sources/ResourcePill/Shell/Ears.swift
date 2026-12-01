import SwiftUI

/// Either side of the closed notch: the one thing that matters most right now.
struct Ears: View {
    var state: NotchState
    var body: some View {
        let kind = state.ear
        HStack(spacing: 0) {
            side(kind, left: true)
            Color.clear.frame(width: state.notch.width)
            side(kind, left: false)
        }
        .frame(height: state.notch.height)
        .animation(state.openAnimation, value: kind)
    }

    private func side(_ kind: EarKind, left: Bool) -> some View {
        ZStack {
            EarContent(kind: kind, left: left, model: state.model)
                .id(kind)
                .transition(state.plain ? .opacity : AnyTransition(.blurReplace).combined(with: .scale(scale: 0.8, anchor: left ? .trailing : .leading)))
        }
        .frame(width: kind.width, height: state.notch.height)
        .environment(\.colorScheme, .dark) // always on black
    }
}

private struct EarContent: View {
    var kind: EarKind
    var left: Bool
    var model: AppModel
    var body: some View {
        switch kind {
        case .recording: if left { RecorderEar(model: model) } else { RecorderBars(model: model) }
        case .music: if left { MusicEar(model: model) } else { MusicBars(model: model) }
        case .agents:
            if left {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(accent(0)).accessibilityHidden(true)
            } else {
                Text("\(model.runningAgents)").font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(.white)
                    .contentTransition(.numericText(value: Double(model.runningAgents)))
                    .animation(.snappy, value: model.runningAgents)
                    .accessibilityLabel("\(model.runningAgents) agents running")
            }
        case .stats:
            left ? StatEar(value: model.stats.cpu, color: accent(0), label: "CPU", left: true) : StatEar(value: model.stats.memory.fraction, color: accent(1), label: "Memory", left: false)
        case .none: EmptyView()
        }
    }
    /// On black, whatever the theme.
    private func accent(_ i: Int) -> Color {
        let a = model.theme.accents
        return (a.indices.contains(i) ? a[i] : model.theme.accent).readable
    }
}

private struct StatEar: View {
    var value: Double
    var color: Color
    var label: String
    /// The rings are on the outside, like brackets.
    var left: Bool
    var body: some View {
        let percent = Int((value * 100).rounded())
        HStack(spacing: 4) {
            if left { ring(percent) }
            Text("\(percent)").font(.system(size: 10.5, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(.white.opacity(0.88))
                .fixedSize().frame(width: 17, alignment: left ? .leading : .trailing)
            if !left { ring(percent) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(percent) percent")
    }

    private func ring(_ percent: Int) -> some View {
        ZStack {
            Circle().stroke(.white.opacity(0.17), lineWidth: 2.5)
            Circle().trim(from: 0, to: max(Double(percent) / 100, 0.02)).stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .frame(width: 12, height: 12)
    }
}
