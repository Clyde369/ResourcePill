import QuartzCore
import SwiftUI

/// How the album's colours move.
enum AlbumStyle: String, CaseIterable {
    case circles, bands
    var title: String { rawValue.capitalized }
}

/// The playing album's own colours, flowing through the whole notch in every state. macOS's compositor
/// moves them: the app does nothing per picture. Text gets dark ground of its own, so that the colours
/// themselves never have to be dulled.
struct AlbumFlow: View {
    var colors: [Color]
    var style: AlbumStyle
    var performance: Performance
    /// A still picture: Reduce Motion, snapshots.
    var still: Bool

    var body: some View {
        let palette = Self.palette(colors)
        Group {
            if still, style == .bands {
                LinearGradient(colors: palette + [palette[0]], startPoint: .leading, endPoint: .trailing)
            } else if still {
                Canvas { c, size in
                    c.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Self.base(palette)))
                    let k = Blob.scale(height: size.height)
                    for (b, color) in zip(Blob.all, Self.colors(palette)) {
                        let p = CGPoint(x: b.x * size.width, y: b.y * size.height), r = b.size * k / 2
                        c.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)),
                               with: .radialGradient(Gradient(stops: [.init(color: color, location: 0), .init(color: color, location: Blob.solid), .init(color: color.opacity(0), location: 1)]), center: p, startRadius: 0, endRadius: r))
                    }
                }
            } else {
                FlowLayers(palette: palette, style: style, performance: performance).id(style).transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Three or more colours that go round smoothly, exactly as they are on the cover.
    static func palette(_ colors: [Color]) -> [Color] {
        var out = Array(colors.prefix(5))
        guard let first = out.first else { return [.black, .black, .black] }
        if out.count == 1 { out.append(turned(first, by: 0.09)) }
        if out.count == 2 { out.append(out[0].mix(with: .black, by: 0.55, in: .device)) }
        return out
    }

    /// The ground is the cover's darkest colour; the circles have the others.
    static func base(_ palette: [Color]) -> Color { palette.min { $0.luminance < $1.luminance } ?? .black }
    static func colors(_ palette: [Color]) -> [Color] {
        let dark = palette.indices.min { palette[$0].luminance < palette[$1].luminance } ?? 0
        let rest = palette.indices.filter { $0 != dark }.map { palette[$0] }
        return Blob.all.indices.map { rest[($0 < Blob.big ? $0 : $0 + 1) % rest.count] }
    }

    private static func turned(_ c: Color, by turn: CGFloat) -> Color {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .gray
        return Color(hue: Double((n.hueComponent + turn).truncatingRemainder(dividingBy: 1)), saturation: Double(n.saturationComponent), brightness: Double(n.brightnessComponent))
    }
}

/// Dark ground under a page or a drop-down. It grows in from the edge, where the colours stay pure.
struct AlbumGround: View {
    var shape: NotchShape
    private static let layers = 4
    static let layer = 0.235
    /// How much of the colours is left in the middle.
    static var left: Double { pow(1 - layer, Double(layers)) }

    var body: some View {
        ZStack {
            ForEach(1...Self.layers, id: \.self) { i in
                let inset = CGFloat(i) * 3
                shape.fill(.black.opacity(Self.layer))
                    .padding(.horizontal, inset)
                    .padding(.bottom, inset)
                    .padding(.top, -2)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Dark ground under a few words on the closed notch.
struct AlbumPill: ViewModifier {
    static let darkness = 0.58
    var on: Bool
    func body(content: Content) -> some View {
        content.background { Capsule().fill(.black.opacity(on ? Self.darkness : 0)).frame(height: 26).padding(.horizontal, -8) }
    }
}

/// One soft circle: where it lives (0...1 of the notch), how big it is on the closed notch, how it drifts.
struct Blob {
    var x, y: CGFloat
    var size: CGFloat
    var drift: CGSize
    var seconds: Double
    var back = false

    /// The first three are big, the rest small.
    static let big = 3
    static let all = [
        Blob(x: 0.12, y: 0.35, size: 92, drift: CGSize(width: 46, height: 9), seconds: 17),
        Blob(x: 0.88, y: 0.60, size: 84, drift: CGSize(width: 50, height: 10), seconds: 21, back: true),
        Blob(x: 0.50, y: 0.95, size: 104, drift: CGSize(width: 70, height: 8), seconds: 26),
        Blob(x: 0.28, y: 0.40, size: 30, drift: CGSize(width: 74, height: 8), seconds: 13, back: true),
        Blob(x: 0.74, y: 0.35, size: 26, drift: CGSize(width: 62, height: 9), seconds: 15),
        Blob(x: 0.93, y: 0.55, size: 20, drift: CGSize(width: 40, height: 10), seconds: 11),
    ]
    /// How much of the radius is full colour before it fades.
    static let solid = 0.5
    /// Circles and their drift grow with the notch, so the open one looks the same, only larger.
    static func scale(height: CGFloat) -> CGFloat { 1 + 2.3 * min(max((height - 37) / 365, 0), 1) }
}

private struct FlowLayers: NSViewRepresentable {
    var palette: [Color]
    var style: AlbumStyle
    var performance: Performance
    func makeNSView(context: Context) -> FlowView { style == .bands ? BandsView(frame: .zero) : CirclesView(frame: .zero) }
    func updateNSView(_ v: FlowView, context: Context) { v.show(palette, fps: performance == .high ? 60 : 30) }
}

/// What both kinds share.
class FlowView: NSView {
    fileprivate(set) var fps: Float = 0
    override var isFlipped: Bool { true }
    override func hitTest(_: NSPoint) -> NSView? { nil }
    func show(_ palette: [Color], fps: Float) {
        paint(palette)
        if self.fps != fps {
            self.fps = fps
            run()
        }
    }
    func paint(_ palette: [Color]) {}
    /// Starts the motion.
    func run() {}
    /// Where things are right now, for tests.
    var `where`: String { "" }
    /// Layers lose their animations when they leave a window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        run()
    }
    fileprivate static func cg(_ c: Color) -> CGColor { NSColor(c).usingColorSpace(.sRGB)?.cgColor ?? .black }
    fileprivate var range: CAFrameRateRange { CAFrameRateRange(minimum: 15, maximum: fps, preferred: fps) }

    /// A new song's colours melt in.
    fileprivate func melt(_ l: CALayer, _ key: String, _ from: Any?, _ to: Any) {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from
        a.toValue = to
        a.duration = 1.6
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        l.add(a, forKey: key)
    }
}

/// Two long gradients gliding past each other at different speeds; each repeats without a seam.
private final class BandsView: FlowView {
    private let back = CAGradientLayer(), front = CAGradientLayer()
    private var shown: [CGColor] = []
    /// One round of all the colours. Three rounds are wider than the open notch by more than one, so
    /// nothing starts over while the notch changes size, and sliding by a round never shows an end.
    private static let period: CGFloat = 400
    private static let rounds = 3

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        for l in [back, front] {
            l.startPoint = CGPoint(x: 0, y: 0.5)
            l.endPoint = CGPoint(x: 1, y: 0.5)
            l.anchorPoint = .zero
            l.actions = ["position": NSNull(), "bounds": NSNull(), "colors": NSNull()]
            layer?.addSublayer(l)
        }
        front.opacity = 0.4 // more would stir the colours into mud
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func paint(_ palette: [Color]) {
        let colors = palette.map(Self.cg)
        guard colors != shown else { return }
        let first = shown.isEmpty
        shown = colors
        func around(_ c: [CGColor]) -> [CGColor] { (0..<Self.rounds).flatMap { _ in c } + [c[0]] }
        // the front one is see-through in places, so the mix keeps changing
        let mixed = colors.reversed().flatMap { [$0, $0.copy(alpha: 0) ?? $0] }
        for (l, new) in [(back, around(colors)), (front, around(mixed))] {
            if !first, l.colors?.count == new.count { melt(l, "colors", l.presentation()?.colors ?? l.colors, new) }
            l.colors = new
        }
    }

    override func run() {
        guard window != nil, fps > 0 else { return }
        for (l, seconds, right) in [(back, 11.0, true), (front, 17.0, false)] {
            let a = CABasicAnimation(keyPath: "transform.translation.x")
            a.fromValue = right ? -Self.period : 0
            a.toValue = right ? 0 : -Self.period
            a.duration = seconds
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false
            a.preferredFrameRateRange = range
            l.add(a, forKey: "flow")
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [back, front] { l.frame = CGRect(x: 0, y: 0, width: CGFloat(Self.rounds) * Self.period, height: bounds.height) }
        CATransaction.commit()
    }

    override var `where`: String { "bands " + [back, front].map { String(format: "%.1f", $0.presentation()?.value(forKeyPath: "transform.translation.x") as? Double ?? .nan) }.joined(separator: " ") }
}

/// A few soft circles, small and big, each on its own slow way.
private final class CirclesView: FlowView {
    /// A holder stays at its place and takes the size; the circle in it drifts.
    private let holders = Blob.all.map { _ in CALayer() }
    private let circles = Blob.all.map { _ in CAGradientLayer() }
    private var shown: [CGColor] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        for (b, (h, c)) in zip(Blob.all, zip(holders, circles)) {
            h.actions = ["position": NSNull(), "transform": NSNull()]
            c.type = .radial
            c.startPoint = CGPoint(x: 0.5, y: 0.5)
            c.endPoint = CGPoint(x: 1, y: 1)
            c.locations = [0, NSNumber(value: Blob.solid), 1]
            c.bounds = CGRect(x: 0, y: 0, width: b.size, height: b.size)
            c.actions = ["colors": NSNull()]
            h.addSublayer(c)
            layer?.addSublayer(h)
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func paint(_ palette: [Color]) {
        let base = Self.cg(AlbumFlow.base(palette)), colors = AlbumFlow.colors(palette).map(Self.cg)
        if [base] + colors != shown {
            let first = shown.isEmpty
            shown = [base] + colors
            if let layer {
                if !first { melt(layer, "backgroundColor", layer.presentation()?.backgroundColor, base) }
                layer.backgroundColor = base
            }
            for (l, c) in zip(circles, colors) {
                let new = [c, c, c.copy(alpha: 0) ?? c]
                if !first { melt(l, "colors", l.presentation()?.colors ?? l.colors, new) }
                l.colors = new
            }
        }
    }

    override func run() {
        guard window != nil, fps > 0 else { return }
        for (i, (b, c)) in zip(Blob.all, circles).enumerated() {
            let round = CAKeyframeAnimation(keyPath: "position")
            let box = CGRect(x: -b.drift.width, y: -b.drift.height, width: 2 * b.drift.width, height: 2 * b.drift.height)
            round.path = CGPath(ellipseIn: box, transform: nil)
            round.calculationMode = .paced
            round.duration = b.seconds
            round.speed = b.back ? -1 : 1
            round.timeOffset = b.seconds * Double(i) * 0.37
            round.repeatCount = .infinity
            round.isRemovedOnCompletion = false
            round.preferredFrameRateRange = range
            let breathe = CABasicAnimation(keyPath: "transform.scale")
            breathe.fromValue = 0.86
            breathe.toValue = 1.14
            breathe.duration = b.seconds * 0.31
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breathe.isRemovedOnCompletion = false
            breathe.preferredFrameRateRange = range
            c.add(round, forKey: "round")
            c.add(breathe, forKey: "breathe")
        }
    }

    override func layout() {
        super.layout()
        let k = Blob.scale(height: bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (b, h) in zip(Blob.all, holders) {
            h.position = CGPoint(x: b.x * bounds.width, y: b.y * bounds.height)
            h.transform = CATransform3DMakeScale(k, k, 1)
        }
        CATransaction.commit()
    }

    override var `where`: String { "circles " + circles.prefix(4).map { l in l.presentation().map { "\(Int($0.position.x)),\(Int($0.position.y))" } ?? "?" }.joined(separator: "  ") }
}
