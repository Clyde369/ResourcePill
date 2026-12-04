import SwiftUI

/// What the views ask of the shell.
struct Actions {
    var pin: () -> Void = {}
    var openAlert: () -> Void = {}
    var dismissAlert: () -> Void = {}
    var close: () -> Void = {}
}

/// Everything in the window: one shape that grows out of the hardware notch, with what is in it.
/// The contents never change size while it moves; the shape uncovers them.
struct NotchRoot: View {
    var state: NotchState
    var actions: Actions
    /// Snapshots draw a still picture.
    var still = false

    var body: some View {
        let m = state.metrics, theme = state.model.theme
        let shape = NotchShape(radius: m.radius, flare: m.flare)
        let open = state.phase == .open
        ZStack(alignment: .top) {
            // a shadow that is always there in the tree, so it can fade instead of appear
            shape.fill(.black)
                .opacity(theme.glass && open ? 0 : 1)
                .shadow(color: .black.opacity(state.phase == .closed || state.model.settings.performance == .low ? 0 : 0.38), radius: state.rich && open ? 22 : 12, y: open ? 10 : 5)
            if state.model.albumFlows {
                let tucked = state.tucked
                AlbumFlow(colors: state.model.coverPalette, style: state.model.settings.albumStyle, performance: state.model.settings.performance, still: still || state.plain)
                    .frame(width: m.full.width, height: m.height)
                    // tucked: only a soft band along the bottom edge, the top stays the notch's black
                    .mask(LinearGradient(stops: tucked ? [.init(color: .clear, location: 0.6), .init(color: .black.opacity(0.8), location: 1)] : [.init(color: .black, location: 0), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom))
                    .clipShape(shape)
                    // and its light falls just below the notch
                    .shadow(color: (tucked && state.model.settings.performance != .low) || (state.rich && !open) ? (state.model.coverColors.first ?? .clear).opacity(tucked ? 0.6 : 0.55) : .clear,
                            radius: tucked ? 8 : state.rich ? 9 : 0, y: tucked ? 5 : 2)
                    .transition(.opacity.animation(.easeInOut(duration: 0.9)))
            }
            if state.model.albumFlows, state.phase != .closed {
                AlbumGround(shape: shape).transition(.opacity.animation(.easeOut(duration: 0.25)))
            }
            if open, !state.model.albumFlows {
                SheetSurface(theme: theme, shape: shape, strip: state.notch.height, still: still || !state.rich, darkness: state.model.settings.glassTint)
                    .transition(.opacity.animation(.easeOut(duration: state.plain ? 0.15 : 0.12)))
            }
            contents
                .frame(width: m.full.width, height: m.height, alignment: .top)
                .clipShape(shape)
            if open { Rim(shape: shape, theme: theme).transition(.opacity.animation(.easeOut(duration: 0.2))) }
        }
        .frame(width: m.full.width, height: m.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.9), value: state.model.albumFlows)
        .animation(.easeInOut(duration: 0.6), value: state.model.settings.albumStyle)
        .animation(state.openAnimation, value: state.earWidth) // the ears widen and narrow the shape
        .animation(state.openAnimation, value: state.tucked)
        .environment(\.theme, theme)
        .environment(\.plainMotion, state.plain)
        .environment(\.colorScheme, theme.light ? .light : .dark)
        .tint(theme.accent)
    }

    private var contents: some View {
        ZStack(alignment: .top) {
            switch state.phase {
            case .closed:
                VStack(spacing: 0) {
                    if state.tucked { Color.clear.frame(height: state.notch.height) } else { Ears(state: state).transition(.opacity) }
                    if state.tuckedTime { TimeStrip(model: state.model, plain: state.plain).frame(width: state.metrics.width).transition(.opacity) }
                    else if state.model.settings.loadStrip { LoadStrip(model: state.model, plain: state.plain).frame(width: state.metrics.width) }
                }
                .transition(.behind(state.plain, blur: state.rich, scale: 0.9, delay: 0.1))
            case .alert:
                VStack(spacing: 0) {
                    Ears(state: state)
                    if let a = state.alert, let at = a.chime {
                        Button(action: actions.openAlert) {
                            ChimeView(at: at, settings: state.model.settings, theme: state.model.theme, plain: state.plain, rich: state.rich, still: still)
                        }
                        .buttonStyle(.plain)
                        .id(a.id)
                    } else if let a = state.alert { AlertView(alert: a, actions: actions, plain: state.plain) }
                }
                .transition(.behind(state.plain, blur: state.rich, scale: 0.92, delay: 0.05))
            case .open:
                VStack(spacing: 12) {
                    Header(state: state, actions: actions)
                    Pager(state: state)
                }
                .frame(width: NotchMetrics.openWidth)
                .transition(.behind(state.plain, blur: state.rich, scale: 0.93, delay: 0.06))
            }
        }
    }
}

/// The open page, following the fingers and sliding towards the next tab.
private struct Pager: View {
    @Bindable var state: NotchState
    var body: some View {
        ZStack {
            PageView(model: state.model)
                .frame(width: NotchMetrics.page.width, height: NotchMetrics.page.height)
                .id(state.model.tab)
                .transition(state.plain ? .opacity : .asymmetric(insertion: .page(x: 46 * state.model.tabDirection, blur: state.rich), removal: .page(x: -46 * state.model.tabDirection, blur: state.rich)))
        }
        .frame(width: NotchMetrics.page.width, height: NotchMetrics.page.height)
        .animation(state.openAnimation, value: state.model.tab) // also when a page changes it
        .offset(x: state.swipe)
        .opacity(1 - Double(abs(state.swipe)) / 220)
    }
}

struct PageView: View {
    @Bindable var model: AppModel
    var body: some View {
        switch model.tab {
        case .home: HomePage(model: model)
        case .music: MusicPage(model: model)
        case .paseo: PaseoPage(model: model)
        case .ask: AskPage(model: model)
        case .slack: SlackPage(model: model)
        case .kuumba: KuumbaPage(model: model)
        case .homelab: HomelabPage(model: model)
        case .recorder: RecorderPage(model: model)
        case .settings: SettingsPage(model: model)
        }
    }
}

/// A hair of light along the sheet's edge, fading towards the black top.
private struct Rim: View {
    var shape: NotchShape
    var theme: Theme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        shape.stroke(theme.light ? Color.black.opacity(0.12) : .white.opacity(contrast == .increased ? 0.5 : 0.16), lineWidth: 1)
            .mask(LinearGradient(colors: [.clear, .clear, .black], startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false)
    }
}

// MARK: transitions

private struct Behind: ViewModifier {
    var hidden: Bool
    var scale: CGFloat
    var blur: Bool
    func body(content: Content) -> some View {
        content.scaleEffect(hidden ? scale : 1, anchor: .top).blur(radius: hidden && blur ? 10 : 0).opacity(hidden ? 0 : 1).offset(y: hidden ? -8 : 0)
    }
}

private struct Aside: ViewModifier {
    var x: CGFloat
    var hidden: Bool
    var blur: Bool
    func body(content: Content) -> some View {
        content.offset(x: hidden ? x : 0).blur(radius: hidden && blur ? 8 : 0).opacity(hidden ? 0 : 1).scaleEffect(hidden ? 0.985 : 1)
    }
}

extension AnyTransition {
    /// Comes in just behind the growing shape, is gone before it has shrunk.
    static func behind(_ plain: Bool, blur: Bool, scale: CGFloat, delay: Double) -> AnyTransition {
        guard !plain else { return .opacity.animation(.easeOut(duration: 0.15)) }
        let m = AnyTransition.modifier(active: Behind(hidden: true, scale: scale, blur: blur), identity: Behind(hidden: false, scale: scale, blur: blur))
        return .asymmetric(insertion: m.animation(.spring(duration: 0.38, bounce: 0.1).delay(delay)), removal: m.animation(.easeOut(duration: 0.16)))
    }
    static func page(x: CGFloat, blur: Bool) -> AnyTransition { .modifier(active: Aside(x: x, hidden: true, blur: blur), identity: Aside(x: x, hidden: false, blur: blur)) }
}
