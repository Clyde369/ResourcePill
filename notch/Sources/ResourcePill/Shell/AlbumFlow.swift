import QuartzCore
import SwiftUI

/// The playing album's colours, flowing through the whole closed notch, edge to edge. macOS's own compositor moves them:
/// the app does nothing per picture.
struct AlbumFlow: View {
    var colors: [Color]
    var performance: Performance
    /// A still picture: Reduce Motion, snapshots.
    var still: Bool

    var body: some View {
        let palette = Self.palette(colors)
        Group {
            if still {
                LinearGradient(colors: palette + [palette[0]], startPoint: .leading, endPoint: .trailing)
            } else {
                FlowLayers(palette: palette, performance: performance)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Three or more colours that go round smoothly, all dark enough for white text.
    static func palette(_ colors: [Color]) -> [Color] {
        var out = colors.prefix(4).map(deep)
        guard let first = out.first else { return [.black, .black, .black] }
        if out.count == 1 { out.append(deep(turned(colors[0], by: 0.09))) }
        if out.count == 2 { out.append(first.mix(with: .black, by: 0.45, in: .device)) }
        return out
    }

    /// The same colour, as dark as white text needs it.
    static func deep(_ c: Color) -> Color {
        var c = c
        for _ in 0..<24 where c.luminance > 0.12 { c = c.mix(with: .black, by: 0.08, in: .device) }
        return c
    }

    private static func turned(_ c: Color, by turn: CGFloat) -> Color {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .gray
        return Color(hue: Double((n.hueComponent + turn).truncatingRemainder(dividingBy: 1)), saturation: Double(n.saturationComponent), brightness: Double(n.brightnessComponent))
    }
}

/// Two long gradients gliding past each other at different speeds; each repeats without a seam.
private struct FlowLayers: NSViewRepresentable {
    var palette: [Color]
    var performance: Performance
    func makeNSView(context: Context) -> FlowView { FlowView() }
    func updateNSView(_ v: FlowView, context: Context) {
        v.show(palette.map { NSColor($0).usingColorSpace(.sRGB)?.cgColor ?? .black }, fps: performance == .high ? 60 : 30)
    }
}

final class FlowView: NSView {
    private let back = CAGradientLayer(), front = CAGradientLayer()
    private var shown: [CGColor] = []
    private var fps: Float = 30
    private var laidOut = CGFloat.zero
    /// Wide enough for every state, so nothing starts over while the notch changes size.
    private static let period: CGFloat = 520

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        for l in [back, front] {
            l.startPoint = CGPoint(x: 0, y: 0.5)
            l.endPoint = CGPoint(x: 1, y: 0.5)
            l.anchorPoint = .zero
            l.actions = ["position": NSNull(), "bounds": NSNull()]
            layer?.addSublayer(l)
        }
        // the front one is see-through in places, so the back shines through and the mix keeps changing
        front.opacity = 0.75
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    func show(_ colors: [CGColor], fps: Float) {
        if colors != shown {
            let first = shown.isEmpty
            shown = colors
            // twice round and back to the start: sliding by one round shows no seam
            set(back, colors + colors + [colors[0]], first)
            let clear = colors.map { $0.copy(alpha: 0)! }
            let mixed = zip(colors.reversed(), clear.reversed()).flatMap { [$0, $1] }
            set(front, mixed + mixed + [mixed[0]], first)
        }
        if self.fps != fps || back.animation(forKey: "flow") == nil {
            self.fps = fps
            run()
        }
    }

    private func set(_ l: CAGradientLayer, _ colors: [CGColor], _ first: Bool) {
        if !first, l.colors?.count == colors.count {
            // a new song's colours melt in
            let a = CABasicAnimation(keyPath: "colors")
            a.fromValue = l.presentation()?.colors ?? l.colors
            a.toValue = colors
            a.duration = 1.6
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            l.add(a, forKey: "colors")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.colors = colors
        CATransaction.commit()
    }

    private func run() {
        for (l, seconds, way) in [(back, 11.0, 1.0), (front, 17.0, -1.0)] {
            let a = CABasicAnimation(keyPath: "transform.translation.x")
            a.fromValue = way > 0 ? -Self.period : 0
            a.toValue = way > 0 ? 0 : -Self.period
            a.duration = seconds
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: fps, preferred: fps)
            l.add(a, forKey: "flow")
        }
    }

    override func layout() {
        super.layout()
        guard laidOut != bounds.height else { return }
        laidOut = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [back, front] {
            l.bounds = CGRect(x: 0, y: 0, width: 2 * Self.period, height: bounds.height)
            l.position = .zero
        }
        CATransaction.commit()
    }

    /// Where the layers are right now, for tests.
    var `where`: String { [back, front].map { String(format: "%.1f", $0.presentation()?.value(forKeyPath: "transform.translation.x") as? Double ?? .nan) }.joined(separator: " ") + " of \(Int(bounds.width))x\(Int(bounds.height))" }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, !shown.isEmpty { run() }
    }
}
