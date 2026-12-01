import SwiftUI

/// The open sheet's background. A new theme washes over the old one from the top.
struct SheetSurface: View {
    var theme: Theme
    var shape: NotchShape
    var strip: CGFloat
    var still: Bool
    var darkness: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.plainMotion) private var plain
    @State private var shown: Theme?
    @State private var wash: CGFloat = 1
    /// The theme `wash` is about; until it has caught up with a new one, that one is not shown yet.
    @State private var washing: String?

    var body: some View {
        ZStack {
            let part: CGFloat = shown == nil || shown?.id == theme.id ? 1 : washing == theme.id ? wash : 0
            if let shown, shown.id != theme.id { layer(shown) }
            // glass cannot be masked without losing what is behind it, so it fades in instead
            if theme.glass { layer(theme).opacity(part) }
            else { layer(theme).mask(Wash(progress: part)) }
        }
        .onAppear { shown = theme }
        .onChange(of: theme.id) { old, new in
            washing = new
            if shown?.id != old { shown = Theme.named(old) }
            wash = 0
            withAnimation(plain ? .easeOut(duration: 0.2) : .spring(duration: 0.7, bounce: 0)) { wash = 1 } completion: {
                if washing == new { shown = theme }
            }
        }
    }

    @ViewBuilder private func layer(_ t: Theme) -> some View {
        if t.glass && !reduceTransparency {
            GlassFill(theme: t, shape: shape, scrim: GlassFill.scrim(darkness: darkness, clear: t.clear, contrast: contrast == .increased))
                .overlay(BlackTop(strip: strip).clipShape(shape))
        } else if t.light {
            // a fade to white would look grey: a light sheet has its own round corners under the black
            ZStack {
                Color.black
                ThemeFill(theme: t, still: still)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20, style: .continuous))
                    .padding(.top, strip + 2)
                    .padding(.horizontal, shape.flare)
            }
            .clipShape(shape)
        } else {
            ZStack {
                ThemeFill(theme: t, still: still)
                if contrast == .increased { Color.black.opacity(0.45) }
                BlackTop(strip: strip)
            }
            .clipShape(shape)
        }
    }
}

/// Real Liquid Glass, darkened just enough that white text reads over any wallpaper.
struct GlassFill: View {
    var theme: Theme
    var shape: NotchShape
    var scrim: Double
    var body: some View {
        ZStack {
            Color.clear.glassEffect((theme.clear ? Glass.clear : .regular).tint(theme.tint?.opacity(0.45)), in: shape)
            shape.fill(.black.opacity(scrim))
            if let tint = theme.tint { shape.fill(tint.mix(with: .black, by: 0.55).opacity(0.35)) }
        }
    }
    /// Over a pure white wallpaper white text on a card keeps 4.5 : 1, secondary text 3.2 : 1.
    static func scrim(darkness: Double, clear: Bool, contrast: Bool) -> Double {
        if contrast { return 0.82 }
        let floor = clear ? 0.62 : 0.6
        return floor + (0.88 - floor) * min(max(darkness, 0), 1)
    }
}

/// Pure black around the hardware notch, so it disappears into the sheet, then a soft fade.
private struct BlackTop: View {
    var strip: CGFloat
    var body: some View {
        VStack(spacing: 0) {
            Color.black.frame(height: strip)
            LinearGradient(stops: (0...8).map { i in
                let t = Double(i) / 8
                return .init(color: .black.opacity((1 - t) * (1 - t) * (1 + 2 * t)), location: t) // smoothstep
            }, startPoint: .top, endPoint: .bottom).frame(height: 64)
            Spacer(minLength: 0)
        }
    }
}

/// A theme without its glass: base, gradient, moving mesh.
struct ThemeFill: View {
    var theme: Theme
    var still = false
    @Environment(\.plainMotion) private var plain
    var body: some View {
        ZStack {
            theme.base
            if theme.mesh.count == 9 {
                if still || plain { mesh(1.3) } else {
                    // slow enough that 24 pictures a second look smooth
                    TimelineView(.animation(minimumInterval: 1 / 24)) { mesh($0.date.timeIntervalSinceReferenceDate) }
                }
                Color.black.opacity(0.16)
            } else if theme.gradient.count > 1 {
                LinearGradient(colors: theme.gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }
    private func mesh(_ time: Double) -> some View {
        func d(_ speed: Double, _ phase: Double) -> Float { Float(sin(time * speed + phase)) }
        return MeshGradient(width: 3, height: 3, points: [
            [0, 0], [0.5 + 0.14 * d(0.31, 0), 0], [1, 0],
            [0, 0.5 + 0.18 * d(0.37, 1)], [0.5 + 0.2 * d(0.23, 2), 0.5 + 0.2 * d(0.29, 4)], [1, 0.5 + 0.18 * d(0.33, 3)],
            [0, 1], [0.5 + 0.18 * d(0.27, 5), 1], [1, 1],
        ], colors: theme.mesh)
    }
}

/// A circle growing from the top middle until it covers everything.
private struct Wash: Shape {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func path(in r: CGRect) -> Path {
        let full = hypot(r.width / 2, r.height) * 1.05 * max(progress, 0)
        return Path(ellipseIn: CGRect(x: r.midX - full, y: r.minY - full, width: full * 2, height: full * 2))
    }
}
