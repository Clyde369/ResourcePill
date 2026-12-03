import SwiftUI

struct HomePage: View {
    var model: AppModel
    var body: some View {
        let s = model.stats
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                CPUTile(stats: s).frame(width: 236)
                MemoryTile(memory: s.memory)
                GPUTile(gpu: s.gpu)
                ClockTile(settings: model.settings).frame(width: 132)
            }
            .frame(height: 160)
            HStack(spacing: 10) {
                NetworkTile(stats: s).frame(width: 236)
                DiskTile(free: s.diskFree, total: s.diskTotal)
                BatteryTile(battery: s.battery)
                if model.settings.has(.meetings) { RecordTile(model: model).frame(width: 132) } else { FeaturesTile(model: model).frame(width: 132) }
            }
            .frame(height: 88)
            HStack(spacing: 10) {
                // MusicMini has buttons of its own, so the tile is not one
                MusicMini(model: model).padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity).tile()
                ServersTile(model: model).frame(width: 300)
            }
            .frame(height: 72)
        }
        .frame(width: NotchMetrics.page.width, height: NotchMetrics.page.height)
    }
}

// MARK: tiles

private struct CPUTile: View {
    var stats: StatsStore
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                TileLabel("CPU", "cpu", color: theme.accents[0])
                Spacer()
                Percent(value: stats.cpu, size: 26).padding(.top, -6)
            }
            Spacer(minLength: 4)
            AreaLine(values: stats.cpuHistory, color: theme.accents[0], top: 1).frame(height: 44)
            Spacer(minLength: 6)
            // one little line per core
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 5), spacing: 5) {
                ForEach(Array(stats.cores.enumerated()), id: \.offset) { i, core in
                    AreaLine(values: Array(core.suffix(24)), color: theme.accents[0], top: 1, width: 1.2)
                        .padding(2)
                        .frame(height: 21)
                        .background(theme.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .accessibilityLabel("Core \(i + 1), \(Int((core.last ?? 0) * 100)) percent")
                        .help("Core \(i + 1): \(Int((core.last ?? 0) * 100))%")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tile()
    }
}

private struct MemoryTile: View {
    var memory: StatsStore.Memory
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(spacing: 8) {
            TileLabel("Memory", "memorychip", color: theme.accents[1]).frame(maxWidth: .infinity, alignment: .leading)
            Gauge(value: memory.fraction, color: theme.accents[1]) {
                VStack(spacing: -1) {
                    Percent(value: memory.fraction, size: 19)
                    Text(String(format: "%.1f GB", Double(memory.used) / 1_073_741_824)).font(.system(size: 9.5, weight: .medium)).monospacedDigit().foregroundStyle(theme.secondary)
                }
            }
            HStack(spacing: 4) {
                Image(systemName: memory.pressure == .normal ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(pressureColor)
                Text(pressureText).font(.system(size: 10.5, weight: .medium)).foregroundStyle(theme.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .tile()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Memory \(Int(memory.fraction * 100)) percent, \(pressureText)")
    }
    private var pressureText: String {
        switch memory.pressure {
        case .normal: "Low pressure"
        case .warning: "Busy"
        case .critical: "Very full"
        }
    }
    private var pressureColor: Color {
        switch memory.pressure {
        case .normal: .green
        case .warning: .yellow
        case .critical: .red
        }
    }
}

private struct GPUTile: View {
    var gpu: Double?
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(spacing: 8) {
            TileLabel("GPU", "cube.transparent", color: theme.accents[2]).frame(maxWidth: .infinity, alignment: .leading)
            Gauge(value: gpu ?? 0, color: theme.accents[2]) {
                if let gpu { Percent(value: gpu, size: 19) } else { Text("–").foregroundStyle(theme.secondary) }
            }
            Text(gpu == nil ? "Not available" : gpu! < 0.05 ? "Resting" : gpu! < 0.6 ? "Working" : "Busy")
                .font(.system(size: 10.5, weight: .medium)).foregroundStyle(theme.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .tile()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(gpu.map { "GPU \(Int($0 * 100)) percent" } ?? "GPU not available")
    }
}

private struct ClockTile: View {
    var settings: Settings
    @Environment(\.theme) private var theme
    var body: some View {
        TimelineView(.everyMinute) { t in
            VStack(alignment: .leading, spacing: 0) {
                Text(t.date.formatted(.dateTime.weekday(.wide))).font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.accent)
                Text(t.date.formatted(.dateTime.day().month(.wide))).font(.system(size: 12, weight: .medium)).foregroundStyle(theme.secondary)
                Spacer(minLength: 0)
                Text(settings.time(t.date))
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .foregroundStyle(theme.text)
                    .contentTransition(.numericText())
                DayBar(date: t.date).padding(.top, 6)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .tile()
    }
}

/// How far through the day it is.
private struct DayBar: View {
    var date: Date
    @Environment(\.theme) private var theme
    var body: some View {
        let start = Calendar.current.startOfDay(for: date)
        Meter(value: date.timeIntervalSince(start) / 86400, color: theme.accent).frame(height: 4).accessibilityHidden(true)
    }
}

private struct NetworkTile: View {
    var stats: StatsStore
    @Environment(\.theme) private var theme
    var body: some View {
        let top = max((stats.downHistory + stats.upHistory).max() ?? 0, 20_000)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TileLabel("Network", "network", color: theme.accents[0])
                    .fixedSize()
                Spacer(minLength: 0)
                Rate(symbol: "arrow.down", bytes: stats.down, color: theme.accents[0], label: "Down")
                Rate(symbol: "arrow.up", bytes: stats.up, color: theme.accents[3], label: "Up")
            }
            ZStack {
                AreaLine(values: stats.downHistory, color: theme.accents[0], top: top)
                AreaLine(values: stats.upHistory, color: theme.accents[3], top: top, fill: false)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tile()
    }
}

private struct Rate: View {
    var symbol: String
    var bytes: Double
    var color: Color
    var label: String
    @Environment(\.theme) private var theme
    var body: some View {
        let b = shortBytes(bytes)
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .heavy)).foregroundStyle(color)
            Text("\(b.value) \(b.unit)/s").font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(theme.text).lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(b.value) \(b.unit) per second")
    }
}

private struct DiskTile: View {
    var free: Int64
    var total: Int64
    @Environment(\.theme) private var theme
    var body: some View {
        let b = shortBytes(Double(free))
        VStack(alignment: .leading, spacing: 0) {
            TileLabel("Disk", "internaldrive", color: theme.accents[3])
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(b.value).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(theme.text)
                Text("\(b.unit) free").font(.system(size: 10.5, weight: .medium)).foregroundStyle(theme.secondary)
            }
            Meter(value: total > 0 ? 1 - Double(free) / Double(total) : 0, color: theme.accents[3]).frame(height: 5).padding(.top, 5)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .tile()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disk, \(b.value) \(b.unit) free")
    }
}

private struct BatteryTile: View {
    var battery: StatsStore.Battery?
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TileLabel("Battery", symbol, color: color)
            Spacer(minLength: 0)
            if let b = battery {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Percent(value: b.level, size: 20)
                    Text(note(b)).font(.system(size: 10.5, weight: .medium)).foregroundStyle(theme.secondary).lineLimit(1)
                }
                Meter(value: b.level, color: color).frame(height: 5).padding(.top, 5)
            } else {
                Text("No battery").font(.system(size: 12, weight: .medium)).foregroundStyle(theme.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .tile()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(battery.map { "Battery \(Int($0.level * 100)) percent, \(note($0))" } ?? "No battery")
    }
    private var symbol: String {
        guard let b = battery else { return "powerplug" }
        if b.plugged { return "battery.100percent.bolt" }
        return b.level > 0.85 ? "battery.100percent" : b.level > 0.6 ? "battery.75percent" : b.level > 0.35 ? "battery.50percent" : b.level > 0.12 ? "battery.25percent" : "battery.0percent"
    }
    private var color: Color {
        guard let b = battery else { return theme.secondary }
        return b.level <= 0.2 && !b.plugged ? .red : theme.accents[1]
    }
    private func note(_ b: StatsStore.Battery) -> String {
        if let m = b.minutes { return "\(m / 60):\(String(format: "%02d", m % 60)) \(b.charging ? "to full" : "left")" }
        return b.charging ? "Charging" : b.plugged ? "Plugged in" : ""
    }
}

private struct RecordTile: View {
    var model: AppModel
    @State private var hover = false
    @Environment(\.theme) private var theme
    var body: some View {
        let live = model.isRecording
        Button { model.toggleRecording() } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    Circle().stroke(Color.red.opacity(0.45), lineWidth: 2)
                    RoundedRectangle(cornerRadius: live ? 3 : 10, style: .continuous).fill(.red).padding(live ? 8 : 4)
                }
                .frame(width: 26, height: 26)
                .scaleEffect(hover ? 1.08 : 1)
                Spacer(minLength: 0)
                Text(live ? "Stop" : "Record").font(.system(size: 14, weight: .semibold)).foregroundStyle(theme.text)
                Text(live ? "Recording now" : "A meeting or call").font(.system(size: 10.5)).foregroundStyle(theme.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .tile(hover: hover)
            .overlay { if live { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.red.opacity(0.5), lineWidth: 1) } }
        }
        .buttonStyle(PressStyle())
        .onHover { h in withAnimation(.snappy(duration: 0.2)) { hover = h } }
        .animation(.spring(duration: 0.35, bounce: 0.3), value: live)
    }
}

/// When Meetings is off: a way to the feature list.
private struct FeaturesTile: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    var body: some View {
        Button { model.tab = .settings } label: {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "square.grid.2x2").font(.system(size: 18, weight: .semibold)).foregroundStyle(theme.accent)
                Spacer(minLength: 0)
                Text("Features").font(.system(size: 14, weight: .semibold)).foregroundStyle(theme.text)
                Text("Add what you need").font(.system(size: 11)).foregroundStyle(theme.secondary)
            }
            .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).tile()
        }
        .buttonStyle(PressStyle())
    }
}

/// Everything running elsewhere at a glance: the homelab, Kuumba and Paseo. Each line opens its tab.
private struct ServersTile: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            let f = model.settings.features
            if f.isDisjoint(with: [.desktop, .homelab, .kuumba, .paseo]) {
                Button { model.tab = .settings } label: {
                    Label("Add servers and agents in Settings → Features", systemImage: "plus.circle").font(.system(size: 11)).foregroundStyle(theme.secondary)
                }
                .buttonStyle(PressStyle())
            }
            if f.contains(.desktop) { line(.homelab, "desktopcomputer", "PC", desktop.0, desktop.1) { model.homelab.section = 5 } }
            if f.contains(.homelab) { line(.homelab, "server.rack", "Homelab", homelab.0, homelab.1) }
            if f.contains(.kuumba) { line(.kuumba, "stethoscope", "Kuumba", kuumba.0, kuumba.1) }
            if f.contains(.paseo) { line(.paseo, "square.stack.3d.up.fill", "Paseo", model.paseoSummary ?? "Not connected", model.paseoSummary == nil || model.paseo.summary.needsPermission > 0 ? .orange : model.runningAgents > 0 ? theme.accent : .green) }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .tile()
    }

    private var homelab: (String, Color) {
        let lab = model.homelab
        switch lab.status {
        case .ok:
            guard let h = lab.health else { return ("Connected", .green) }
            let parts = [h.cpu.map { "\(Int(($0 * 100).rounded()))%" }, h.cpuTemp.map { "\(Int($0))°" }].compactMap { $0 }
            return (parts.isEmpty ? "Connected" : parts.joined(separator: " · "), LabWatchColor.of(h))
        case .needsKey: return ("Sign in", .orange)
        case .unreachable: return ("Not answering", .orange)
        case .unknown: return ("Looking…", theme.secondary)
        }
    }
    private var desktop: (String, Color) {
        let pc = model.desktop
        switch pc.status {
        case .ok:
            guard let s = pc.stats else { return ("Connected", .green) }
            return ("CPU \(Int((s.cpu * 100).rounded()))% · GPU \(Int((s.gpu * 100).rounded()))% · RAM \(Int((s.ram * 100).rounded()))%", Load.next(.idle, score: s.load).color)
        case .unpaired: return ("Pair", theme.secondary)
        case .refused: return ("Pair again", .orange)
        case .unreachable: return ("Off or asleep", theme.secondary)
        case .unknown: return ("Looking…", theme.secondary)
        }
    }
    private var kuumba: (String, Color) {
        let k = model.kuumba
        guard k.hasToken else { return ("Add token", theme.secondary) }
        if k.problem != nil, k.updated == nil { return ("Can't read", .orange) }
        if k.updated == nil { return ("Looking…", theme.secondary) }
        let n = k.issues.count
        return (n == 0 ? "No issues" : n == 1 ? "1 issue" : "\(n) issues", n == 0 ? .green : Color(hex: 0xFFB340))
    }

    private func line(_ tab: NotchTab, _ symbol: String, _ name: String, _ text: String, _ color: Color, also: (() -> Void)? = nil) -> some View {
        Button { also?(); if tab == .homelab, also == nil, model.homelab.section == 5 { model.homelab.section = 0 }; model.tab = tab } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.accent).frame(width: 16)
                Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.text)
                Spacer(minLength: 4)
                Circle().fill(color).frame(width: 6, height: 6)
                Text(text).font(.system(size: 11)).monospacedDigit().foregroundStyle(theme.secondary).lineLimit(1).contentTransition(.numericText())
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(name): \(text)")
        .accessibilityHint("Opens \(name)")
    }
}

// MARK: parts

extension View {
    /// The rounded card everything sits on.
    func tile(hover: Bool = false) -> some View { modifier(TileStyle(hover: hover)) }
}

private struct TileStyle: ViewModifier {
    var hover: Bool
    @Environment(\.theme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let r = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content
            .background { r.fill(theme.light ? .white.opacity(hover ? 0.95 : 0.72) : theme.text.opacity(hover ? 0.13 : 0.075)) }
            .overlay { r.strokeBorder(LinearGradient(colors: [theme.text.opacity(contrast == .increased ? 0.5 : 0.12), theme.text.opacity(contrast == .increased ? 0.5 : 0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1) }
            .contentShape(r)
    }
}

private struct TileLabel: View {
    var text: String, symbol: String, color: Color
    init(_ text: String, _ symbol: String, color: Color) { (self.text, self.symbol, self.color) = (text, symbol, color) }
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
            Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(theme.secondary)
        }
        .lineLimit(1)
    }
}

struct Percent: View {
    var value: Double
    var size: CGFloat
    @Environment(\.theme) private var theme
    var body: some View {
        let n = Int((value * 100).rounded())
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text("\(n)").font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText(value: Double(n)))
            Text("%").font(.system(size: size * 0.55, weight: .semibold, design: .rounded)).foregroundStyle(theme.secondary)
        }
        .foregroundStyle(theme.text)
        .animation(.snappy(duration: 0.35), value: n)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(n) percent")
    }
}

/// A 270 degree ring.
private struct Gauge<Middle: View>: View {
    var value: Double
    var color: Color
    @ViewBuilder var middle: Middle
    @Environment(\.theme) private var theme
    @Environment(\.plainMotion) private var plain
    var body: some View {
        ZStack {
            Circle().trim(from: 0, to: 0.75).stroke(theme.text.opacity(0.1), style: StrokeStyle(lineWidth: 7, lineCap: .round)).rotationEffect(.degrees(135))
            Circle().trim(from: 0, to: 0.75 * min(max(value, 0.012), 1)).stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round)).rotationEffect(.degrees(135))
                .animation(plain ? nil : .spring(duration: 0.6, bounce: 0.1), value: value)
            middle
        }
        .frame(width: 80, height: 80)
        .padding(4)
    }
}

struct Meter: View {
    var value: Double
    var color: Color
    @Environment(\.theme) private var theme
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.text.opacity(0.1))
                Capsule().fill(color).frame(width: max(g.size.height, g.size.width * min(max(value, 0), 1)))
            }
        }
    }
}

/// A smooth line over a soft fill, newest on the right. Until there is history it grows in from there.
struct AreaLine: View {
    var values: [Double]
    var color: Color
    var top: Double
    var width: CGFloat = 1.8
    var fill = true
    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1, top > 0 else {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height - 1))
                p.addLine(to: CGPoint(x: size.width, y: size.height - 1))
                return ctx.stroke(p, with: .color(color.opacity(0.25)), lineWidth: 1)
            }
            let slots = max(values.count, width < 1.5 ? 24 : StatsStore.length) - 1
            let dx = size.width / CGFloat(slots), first = size.width - dx * CGFloat(values.count - 1)
            let pts = values.enumerated().map { i, v in CGPoint(x: first + dx * CGFloat(i), y: width + (size.height - 2 * width) * (1 - min(max(v / top, 0), 1))) }
            var line = Path()
            line.move(to: pts[0])
            for (a, b) in zip(pts, pts.dropFirst()) {
                let mid = (a.x + b.x) / 2
                line.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
            }
            if fill {
                var area = line
                area.addLine(to: CGPoint(x: pts.last!.x, y: size.height))
                area.addLine(to: CGPoint(x: pts[0].x, y: size.height))
                area.closeSubpath()
                ctx.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.34), color.opacity(0.02)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            }
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}
