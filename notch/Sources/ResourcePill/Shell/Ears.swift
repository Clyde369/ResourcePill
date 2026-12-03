import SwiftUI

/// Either side of the closed notch: the one thing that matters most right now.
struct Ears: View {
    var state: NotchState
    var body: some View {
        let kind = state.ear
        HStack(spacing: 0) {
            if state.model.settings.clock {
                HStack(spacing: 8) {
                    Clock(settings: state.model.settings)
                    if state.showsMinecraft { MinecraftChip(mc: state.model.minecraft).transition(.blurReplace) }
                }
                .modifier(AlbumPill(on: pills)).padding(.leading, EarKind.margin).frame(width: state.earWidth, height: state.notch.height, alignment: .leading).clipped()
            } else {
                side(kind, left: true)
            }
            Color.clear.frame(width: state.notch.width)
            ZStack(alignment: .leading) {
                side(kind, left: false)
                if state.showsKuumba { KuumbaChip(model: state.model).padding(.leading, 8) }
            }
            .frame(width: state.earWidth).clipped()
        }
        .frame(height: state.notch.height)
        .animation(state.openAnimation, value: kind)
    }

    /// In the drop-down the whole ground is dark already.
    private var pills: Bool { state.model.albumFlows && state.phase == .closed }

    private func side(_ kind: EarKind, left: Bool) -> some View {
        ZStack {
            EarContent(kind: kind, left: left, model: state.model)
                .modifier(AlbumPill(on: pills && kind != .none))
                .id(kind)
                .environment(\.besideClock, state.model.settings.clock && !left)
                .transition(!state.rich ? .opacity : AnyTransition(.blurReplace).combined(with: .scale(scale: 0.8, anchor: left ? .trailing : .leading)))
        }
        .padding(.trailing, state.model.settings.clock ? EarKind.margin : 0)
        .frame(width: state.earWidth, height: state.notch.height, alignment: state.model.settings.clock ? .trailing : .center)
        .environment(\.colorScheme, .dark) // always on black
    }
}

private struct BesideClockKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// The clock has the left ear, so the right one says it all.
    var besideClock: Bool {
        get { self[BesideClockKey.self] }
        set { self[BesideClockKey.self] = newValue }
    }
}

private struct Clock: View {
    var settings: Settings
    var body: some View {
        TimelineView(.everyMinute) { t in
            Text(settings.time(t.date)).font(.system(size: 12.5, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(.white.opacity(0.92)).fixedSize().contentTransition(.numericText())
        }
    }
}

private struct EarContent: View {
    @Environment(\.besideClock) private var besideClock
    var kind: EarKind
    var left: Bool
    var model: AppModel
    var body: some View {
        switch kind {
        case .recording where besideClock: RecorderEar(model: model)
        case .music where besideClock:
            HStack(spacing: 8) {
                // without the room they bring along for standing alone
                MusicEar(model: model).frame(width: 22)
                MusicBars(model: model).frame(width: 22)
            }
        case .agents where besideClock:
            HStack(spacing: 5) {
                EarContent(kind: .agents, left: true, model: model)
                EarContent(kind: .agents, left: false, model: model)
            }
            .environment(\.besideClock, false) // the two plain halves, not this again
        case .desktop where besideClock: DesktopEar(pc: model.desktop, left: true, both: true)
        case .desktop: DesktopEar(pc: model.desktop, left: left)
        case .stats where besideClock: Rings(cpu: model.stats.cpu, memory: model.stats.memory.fraction, outer: accent(0), inner: accent(1))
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

/// Processor outside, memory inside, and the processor in numbers.
private struct Rings: View {
    var cpu, memory: Double
    var outer, inner: Color
    var body: some View {
        let percent = Int((cpu * 100).rounded())
        HStack(spacing: 5) {
            Text("\(percent)").font(.system(size: 10.5, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(.white.opacity(0.88)).fixedSize().frame(width: 18, alignment: .trailing)
            ZStack {
                ring(cpu, outer, 16)
                ring(memory, inner, 8.5)
            }
            .frame(width: 18, height: 18)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU \(percent) percent, memory \(Int((memory * 100).rounded())) percent")
    }
    private func ring(_ v: Double, _ color: Color, _ size: CGFloat) -> some View {
        ZStack {
            Circle().stroke(.white.opacity(0.16), lineWidth: 2.4)
            Circle().trim(from: 0, to: max(v, 0.02)).stroke(color, style: StrokeStyle(lineWidth: 2.4, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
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
