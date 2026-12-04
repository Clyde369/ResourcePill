import SwiftUI

/// The notch's size and corners in one of its states. `width` is the body, without the flares.
struct NotchMetrics: Equatable {
    var width: CGFloat
    var height: CGFloat
    var radius: CGFloat
    var flare: CGFloat
    var full: CGSize { CGSize(width: width + 2 * flare, height: height) }

    static let page = CGSize(width: 640, height: 340)
    static let openWidth: CGFloat = page.width + 2 * 22

    static func closed(notch: CGSize, ear: CGFloat, strip: Bool = false, time: Bool = false, peek: Bool) -> NotchMetrics {
        // without ears it is exactly the hardware notch: nothing may stick out
        let grow: CGFloat = peek ? 4 : 0
        let below: CGFloat = time ? TimeStrip.height : strip ? LoadStrip.height : 0
        return NotchMetrics(width: notch.width + 2 * ear + 2 * grow, height: notch.height + grow + below, radius: min(10, notch.height / 3) + grow / 2 + (below > 0 ? 2 : 0), flare: ear > 0 || peek ? 6 : 0)
    }
    static func alert(notch: CGSize, ear: CGFloat) -> NotchMetrics {
        NotchMetrics(width: max(notch.width + 2 * ear, 400), height: notch.height + 58, radius: 24, flare: 9)
    }
    static func open(notch: CGSize, lift: CGFloat = 0) -> NotchMetrics {
        NotchMetrics(width: openWidth, height: notch.height + 12 + page.height + 18 - lift, radius: 32, flare: 14)
    }

    /// The window: the open notch with room for its shadow and a springy overshoot.
    static func canvas(notch: CGSize) -> CGSize {
        let o = open(notch: notch)
        return CGSize(width: o.full.width + 96, height: o.height + 84)
    }

    /// Is `p` (from the top centre, y down) on the visible shape, give or take `slack`? A point above
    /// the top edge counts: the pointer can rest on the very edge of the screen.
    func contains(_ p: CGPoint, slack: CGFloat = 0) -> Bool {
        let r = CGRect(x: -width / 2 - flare, y: 0, width: width + 2 * flare, height: height)
        guard p.y >= -2, p.y <= height + slack, abs(p.x) <= r.width / 2 + slack else { return false }
        let path = NotchShape(radius: radius, flare: flare).path(in: r)
        let q = CGPoint(x: p.x, y: max(p.y, 0.25))
        if path.contains(q) { return true }
        guard slack > 0 else { return false }
        // the same shape, grown
        return NotchMetrics(width: width + 2 * slack, height: height + slack, radius: radius + slack, flare: flare).contains(q)
    }
}

/// Hangs from the screen's top edge: concave flares into it, round corners at the bottom.
struct NotchShape: Shape {
    var radius: CGFloat
    var flare: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(radius, flare) }
        set { (radius, flare) = (newValue.first, newValue.second) }
    }

    func path(in r: CGRect) -> Path {
        let f = min(max(flare, 0), r.width / 4, r.height / 2)
        let left = r.minX + f, right = r.maxX - f, top = r.minY, bottom = r.maxY
        // a little longer than a circle's corner, so the curve eases in like the hardware's
        let room = min((right - left) / 2, r.height - f)
        let c = min(max(radius, 0) * 1.22, max(room, 0))
        let k = c * 0.36, j = f * 0.4
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: top))
        p.addCurve(to: CGPoint(x: left, y: top + f), control1: CGPoint(x: left - j, y: top), control2: CGPoint(x: left, y: top + j))
        p.addLine(to: CGPoint(x: left, y: bottom - c))
        p.addCurve(to: CGPoint(x: left + c, y: bottom), control1: CGPoint(x: left, y: bottom - k), control2: CGPoint(x: left + k, y: bottom))
        p.addLine(to: CGPoint(x: right - c, y: bottom))
        p.addCurve(to: CGPoint(x: right, y: bottom - c), control1: CGPoint(x: right - k, y: bottom), control2: CGPoint(x: right, y: bottom - k))
        p.addLine(to: CGPoint(x: right, y: top + f))
        p.addCurve(to: CGPoint(x: r.maxX, y: top), control1: CGPoint(x: right, y: top + j), control2: CGPoint(x: right + j, y: top))
        p.closeSubpath()
        return p
    }
}
