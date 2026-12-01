import AppKit
import SwiftUI

/// The flourish on the hour and the half hour.
enum ChimeTimes: String, CaseIterable {
    case off, hour, half
    var title: String {
        switch self {
        case .off: "Off"
        case .hour: "Hour"
        case .half: "Half hour"
        }
    }
    /// The next moment after `d`.
    func next(after d: Date, calendar: Calendar = .current) -> Date? {
        guard self != .off else { return nil }
        return (self == .half ? [0, 30] : [0]).compactMap {
            calendar.nextDate(after: d, matching: DateComponents(minute: $0, second: 0), matchingPolicy: .nextTime)
        }.min()
    }
}

/// Posts it at the right moment. One timer, no polling.
@MainActor final class Chimer {
    private let settings: Settings
    private var timer: Timer?
    private var watching: [NSObjectProtocol] = []

    init(settings: Settings) {
        self.settings = settings
        let again: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.schedule() } }
        watching = [NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main, using: again),
                    NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main, using: again),
                    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: again)]
        track({ _ = settings.chime }) { [weak self] in self?.schedule() }
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard let at = settings.chime.next(after: .now) else { return }
        let t = Timer(fire: at, interval: 0, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.fire(at) } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func fire(_ at: Date) {
        // not late, after a sleep, and not to a dark screen
        if abs(at.timeIntervalSinceNow) < 20, CGDisplayIsAsleep(CGMainDisplayID()) == 0 { Self.post(at) }
        schedule()
    }

    static func post(_ at: Date) { AlertCenter.shared.post(NotchAlert(symbol: "clock", title: "Time", tab: .home, chime: at)) }
}

/// The drop-down: the time rolls in, a wave of light runs along the notch, and sparks fall on the hour.
struct ChimeView: View {
    var at: Date
    var settings: Settings
    var theme: Theme
    var plain: Bool
    var rich: Bool
    var still = false
    @State private var shown = false
    @State private var began = Date.now

    private static let life = 3.2
    private var onTheHour: Bool { Calendar.current.component(.minute, from: at) == 0 }

    var body: some View {
        ZStack {
            if !plain {
                TimelineView(.animation(minimumInterval: rich ? 1 / 60 : 1 / 30, paused: still || done)) { t in
                    let age = still ? 0.8 : t.date.timeIntervalSince(began)
                    Canvas { c, size in light(&c, size, age) }
                }
                // no seam where it meets the black around the hardware notch
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.4)], startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
            }
            VStack(spacing: -1) {
                Text(settings.time(shown || still || plain ? at : at.addingTimeInterval(-60)))
                    .font(.system(size: 27, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.white)
                    .contentTransition(.numericText(countsDown: false))
                    .scaleEffect(shown || still || plain ? 1 : 0.82)
                Text(at.formatted(.dateTime.weekday(.wide).day(.defaultDigits).month(.wide)))
                    .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.68))
            }
            .padding(.bottom, 4)
        }
        .frame(width: 400, height: 60)
        .task {
            began = .now
            withAnimation(plain ? nil : .spring(duration: 0.7, bounce: 0.35).delay(0.25)) { shown = true }
            try? await Task.sleep(for: .seconds(Self.life))
            done = true
        }
        .accessibilityElement(children: .combine)
    }
    @State private var done = false

    private func light(_ c: inout GraphicsContext, _ size: CGSize, _ age: Double) {
        guard age > 0, age < Self.life else { return }
        let colors = theme.accents.map(\.readable) + [theme.accent.readable]
        let all = Path(CGRect(origin: .zero, size: size))
        func glow(_ at: CGPoint, _ radius: CGFloat, _ color: Color, _ o: Double) {
            c.fill(all, with: .radialGradient(Gradient(stops: [.init(color: color.opacity(o), location: 0), .init(color: color.opacity(o * 0.35), location: 0.45), .init(color: color.opacity(0), location: 1)]), center: at, startRadius: 0, endRadius: radius))
        }
        c.blendMode = .plusLighter
        let first = colors[0], second = colors[min(1, colors.count - 1)]
        // it lights up behind the time
        let flash = exp(-pow((age - 0.45) / 0.5, 2))
        glow(CGPoint(x: size.width / 2, y: size.height * 0.45), 130, first, 0.5 * flash)
        // and a wave of light runs from the middle to both ends, along the bottom edge
        let p = min(age / 1.3, 1), reach = (1 - pow(1 - p, 3)) * size.width * 0.47
        let fade = max(0, 1 - age / 2.6)
        for side in [-1.0, 1] {
            let color = side < 0 ? first : second, x = size.width / 2 + side * reach
            glow(CGPoint(x: x, y: size.height), 105, color, 0.75 * fade)
            let edge = Path(CGRect(x: min(size.width / 2, x), y: size.height - 2, width: abs(x - size.width / 2), height: 2))
            c.fill(edge, with: .linearGradient(Gradient(colors: [color.opacity(0), color.opacity(fade)]), startPoint: CGPoint(x: size.width / 2, y: 0), endPoint: CGPoint(x: x, y: 0)))
        }
        // rings spread from the time, on the hour
        if onTheHour {
            for k in 0..<2 {
                let t = age - 0.3 - Double(k) * 0.35
                guard t > 0, t < 1.4 else { continue }
                let r = 20 + t * 170
                c.stroke(Path(ellipseIn: CGRect(x: size.width / 2 - r, y: size.height * 0.45 - r * 0.42, width: 2 * r, height: r * 0.84)), with: .color((k == 0 ? first : second).opacity(0.55 * (1 - t / 1.4))), lineWidth: 1.5)
            }
        }
        // sparks: many on the hour, a few on the half
        for i in 0..<(onTheHour ? 46 : 22) {
            let a = noise(i, 1), b = noise(i, 2), d = noise(i, 3)
            let t = age - 0.15 - 0.35 * d
            guard t > 0 else { continue }
            let x = size.width / 2 + (a - 0.5) * size.width * 0.95 * (1 - exp(-3 * t))
            let y = -4 + (14 + 30 * b) * t * 0.9 + 9 * t * t
            let o = max(0, 1 - t / (1.2 + b))
            let s = 1.4 + 2.2 * d
            c.fill(Path(ellipseIn: CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s)), with: .color(colors[i % colors.count].opacity(o)))
        }
    }
    /// The same sparks every time: 0...1.
    private func noise(_ i: Int, _ k: Int) -> Double {
        let v = sin(Double(i * 127 + k * 311)) * 43758.5453
        return v - v.rounded(.down)
    }
}
