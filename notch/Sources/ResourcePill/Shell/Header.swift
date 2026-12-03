import SwiftUI

/// The black strip beside the hardware notch: tabs on the left, title, clock and pin on the right.
struct Header: View {
    var state: NotchState
    var actions: Actions
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: state.model.settings.tabs.count > 8 ? 0 : 2) {
                ForEach(state.model.settings.tabs) { tab in
                    TabButton(tab: tab, selected: tab == state.model.tab, badge: state.badges.contains(tab) || (tab == .kuumba && state.model.kuumba.unseen), space: space, plain: state.plain, compact: state.model.settings.tabs.count > 6) { state.select(tab) }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity)
            .animation(state.openAnimation, value: state.model.tab)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Tabs")

            Color.clear.frame(width: state.notch.width + 8)

            HStack(spacing: 10) {
                Text(state.model.tab.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .contentTransition(state.plain ? .identity : .interpolate)
                    .id(state.model.tab)
                    .transition(!state.rich ? .opacity : AnyTransition(.blurReplace))
                Spacer(minLength: 0)
                TimelineView(.everyMinute) { t in
                    Text(state.model.settings.time(t.date)).font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit().foregroundStyle(.white.opacity(0.68))
                }
                if state.model.settings.has(.menuBar) { MenuBarTray(model: state.model, close: actions.close) }
                ModeButton(settings: state.model.settings)
                PinButton(pinned: state.pinned, action: actions.pin)
            }
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity)
        }
        .frame(width: NotchMetrics.openWidth, height: state.notch.height)
        .environment(\.colorScheme, .dark) // always on black
    }
}

private struct TabButton: View {
    var tab: NotchTab
    var selected: Bool
    var badge: Bool
    var space: Namespace.ID
    var plain: Bool
    var compact = false
    var action: () -> Void
    @State private var hover = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            Image(systemName: tab.symbol)
                .symbolVariant(selected ? .fill : .none)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? .white : .white.opacity(hover ? 0.9 : 0.55))
                .symbolEffect(.bounce.down, options: .speed(1.4), value: plain ? false : selected)
                .frame(width: compact ? 26 : 36, height: 25)
                .background {
                    if selected {
                        Capsule().fill(.white.opacity(0.17))
                            .overlay(Capsule().strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
                            .matchedGeometryEffect(id: "tab", in: space)
                    } else if hover {
                        Capsule().fill(.white.opacity(0.07))
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if badge { Circle().fill(theme.accent.readable).frame(width: 6, height: 6).offset(x: -6, y: 3).transition(.scale) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .help(tab.title)
        .accessibilityLabel(tab.title + (badge ? ", has news" : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Low, medium, high, round and round.
private struct ModeButton: View {
    var settings: Settings
    @State private var hover = false
    var body: some View {
        Button { settings.performance = settings.performance.next } label: {
            Image(systemName: settings.performance.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(hover ? 0.95 : 0.55))
                .frame(width: 24, height: 25)
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .help("Performance: \(settings.performance.title). Click for \(settings.performance.next.title).")
        .accessibilityLabel("Performance \(settings.performance.title)")
    }
}

private struct PinButton: View {
    var pinned: Bool
    var action: () -> Void
    @State private var hover = false
    @Environment(\.theme) private var theme
    var body: some View {
        Button(action: action) {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(pinned ? theme.accent.readable : .white.opacity(hover ? 0.95 : 0.55))
                .rotationEffect(.degrees(pinned ? 0 : 38))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 26, height: 25)
                .background(.white.opacity(hover ? 0.1 : 0), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .help(pinned ? "Let it close by itself" : "Keep it open")
        .accessibilityLabel(pinned ? "Unpin" : "Keep open")
    }
}

/// Gives a little under the finger.
struct PressStyle: ButtonStyle {
    @Environment(\.plainMotion) private var plain
    func makeBody(configuration c: Configuration) -> some View {
        c.label.scaleEffect(c.isPressed && !plain ? 0.94 : 1).opacity(c.isPressed ? 0.85 : 1).animation(.spring(duration: 0.25, bounce: 0.35), value: c.isPressed)
    }
}
