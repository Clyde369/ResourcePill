import SwiftUI

/// The Windows PC: processor, graphics, memory and every drive, live while it's open.
struct DesktopSection: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    @State private var code = ""
    @State private var working = false
    @FocusState private var typing: Bool
    private var pc: DesktopStore { model.desktop }

    var body: some View {
        Group {
            if !pc.paired { pairing } else if let s = pc.stats { live(s) } else {
                switch pc.status {
                case .unreachable(let why): EmptyNote(symbol: "desktopcomputer.trianglebadge.exclamationmark", title: why, detail: "\(pc.host) · checked every 15 s")
                case .refused: pairing
                default: Loading(title: "Asking the PC…")
                }
            }
        }
        .task { pc.open = true }
        .onDisappear { pc.open = false }
        .holdsOpen(model, typing: typing)
        .fluid(pc.status)
    }

    private func live(_ s: DesktopStats) -> some View {
        VStack(spacing: 8) {
            if case .unreachable(let why) = pc.status {
                Label(why + " Showing the last reading.", systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).padding(.vertical, 4).card(.orange)
            }
            HStack(spacing: 8) {
                gauge("Processor", s.cpu, s.cpuTemp, s.cpuDetail.isEmpty ? "up \(HomelabPage.uptime(Double(s.uptime)))" : s.cpuDetail)
                gauge("Graphics", s.gpu, s.gpuTemp, s.gpuDetail)
                gauge("Memory", s.ram, nil, "\(Self.gb(s.ramUsed)) of \(Self.gb(s.ramTotal))")
                gauge("Drives", s.disk, s.disks.compactMap(\.temp).max(), s.diskDetail)
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Working, last 2 minutes").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.secondary)
                        Spacer()
                        if !s.down.isEmpty { Text("↓ \(s.down)  ↑ \(s.up)").font(.system(size: 10)).monospacedDigit().foregroundStyle(theme.secondary) }
                    }
                    DesktopSpark(values: pc.history, color: Load.next(.idle, score: s.load).color).frame(maxHeight: .infinity)
                }
                .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).card()
                VStack(alignment: .leading, spacing: 5) {
                    Text("Storage").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.secondary)
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(s.volumes) { v in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Text(v.letter).font(.system(size: 11, weight: .semibold))
                                        Text(v.label).font(.system(size: 10.5)).foregroundStyle(theme.secondary).lineLimit(1)
                                        Spacer()
                                        Text("\(Self.gb(v.total - v.used)) free").font(.system(size: 10)).monospacedDigit().foregroundStyle(theme.secondary)
                                    }
                                    bar(v.fraction, v.fraction > 0.9 ? Load.heavy.color : theme.accent)
                                }
                            }
                            if !s.disks.isEmpty {
                                ForEach(s.disks) { d in
                                    HStack(spacing: 4) {
                                        Text(d.name).font(.system(size: 10)).lineLimit(1)
                                        Spacer()
                                        Text("\(Int((d.use * 100).rounded()))% busy" + (d.temp.map { " · \(Int($0))°" } ?? "")).font(.system(size: 10)).monospacedDigit().foregroundStyle(theme.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(10).frame(width: 260).frame(maxHeight: .infinity, alignment: .topLeading).card()
            }
        }
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pair your PC").font(.system(size: 15, weight: .semibold))
            Text("On the PC: ResourcePill settings → System → Share stats with my Mac. Turn it on, then type the pairing code it shows. If Windows asks about the firewall, allow private networks only.")
                .font(.system(size: 11)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
            if pc.status == .refused { Label("The PC didn't accept that code.", systemImage: "xmark.circle").font(.system(size: 11)).foregroundStyle(.orange) }
            HStack(spacing: 8) {
                field("PC address", Binding(get: { pc.host }, set: { pc.host = $0.trimmingCharacters(in: .whitespaces) })).frame(width: 150)
                field("Pairing code, like K7QF-2MXD-9PRA", $code)
                Button(working ? "Pairing…" : "Pair") {
                    working = true
                    Task { if await pc.pair(code: code) { code = "" }; working = false }
                }
                .buttonStyle(PillButton(prominent: true)).disabled(working || !DesktopStore.validCode(DesktopStore.normalise(code)) || !DesktopStore.validHost(pc.host))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func field(_ prompt: String, _ text: Binding<String>) -> some View {
        TextField(prompt, text: text).textFieldStyle(.plain).font(.system(size: 12)).focused($typing)
            .padding(.horizontal, 9).frame(height: 28).background(theme.text.opacity(0.08), in: .rect(cornerRadius: 8))
    }

    private func gauge(_ title: String, _ v: Double, _ temp: Double?, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.secondary)
                Spacer()
                if let temp { Text("\(Int(temp))°").font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(temp >= 85 ? Load.heavy.color : theme.secondary) }
            }
            Text("\(Int((v * 100).rounded()))%").font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
            bar(v, Load.next(.idle, score: v).color)
            Text(small).font(.system(size: 10)).foregroundStyle(theme.secondary).lineLimit(1)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).card()
        .accessibilityElement(children: .combine)
    }
    private func bar(_ v: Double, _ color: Color) -> some View {
        Capsule().fill(theme.text.opacity(0.1)).frame(height: 4).overlay(alignment: .leading) {
            GeometryReader { g in Capsule().fill(color).frame(width: max(4, g.size.width * min(max(v, 0), 1))) }
        }
        .animation(.smooth(duration: 0.6), value: v)
    }
    static func gb(_ b: Int64) -> String { b >= 1_000_000_000_000 ? String(format: "%.1f TB", Double(b) / 1_099_511_627_776) : String(format: "%.0f GB", Double(b) / 1_073_741_824) }
}

private struct DesktopSpark: View {
    var values: [Double]
    var color: Color
    var body: some View {
        Canvas { c, size in
            guard values.count > 1 else { return }
            var p = Path()
            for (i, v) in values.enumerated() {
                let pt = CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1), y: size.height * (1 - CGFloat(min(max(v, 0), 1))))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            var area = p
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            c.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.35), color.opacity(0)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            c.stroke(p, with: .color(color), lineWidth: 1.5)
        }
    }
}

/// On the closed notch: "PC" with the processor and graphics, each a ring and a number.
struct DesktopEar: View {
    var pc: DesktopStore
    var left: Bool
    var both = false
    var body: some View {
        let s = pc.stats ?? DesktopStats()
        HStack(spacing: 4) {
            if both {
                // beside the clock: one nest of rings, processor outside and graphics inside
                Text("PC").font(.system(size: 9, weight: .heavy, design: .rounded)).foregroundStyle(.white.opacity(0.55))
                number(s.cpu)
                ZStack {
                    ring(s.cpu, .cyan).frame(width: 16, height: 16)
                    ring(s.gpu, .green).frame(width: 8.5, height: 8.5)
                }
                .frame(width: 18, height: 18)
            } else if left {
                Text("PC").font(.system(size: 9, weight: .heavy, design: .rounded)).foregroundStyle(.white.opacity(0.55))
                ring(s.cpu, .cyan)
                number(s.cpu)
            }
            if !both && !left {
                number(s.gpu)
                ring(s.gpu, .green)
            }
        }
        .fixedSize()
        .onAppear { pc.onEar = true }
        .onDisappear { pc.onEar = false }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("PC: processor \(Int(s.cpu * 100)) percent, graphics \(Int(s.gpu * 100)) percent")
    }
    private func number(_ v: Double) -> some View {
        Text("\(Int((v * 100).rounded()))").font(.system(size: 10.5, weight: .semibold, design: .rounded)).monospacedDigit()
            .foregroundStyle(.white.opacity(0.88)).frame(width: 18).contentTransition(.numericText())
    }
    private func ring(_ v: Double, _ c: Color) -> some View {
        ZStack {
            Circle().stroke(.white.opacity(0.17), lineWidth: 2.5)
            Circle().trim(from: 0, to: max(v, 0.02)).stroke(Load.next(.idle, score: v) == .idle ? c : Load.next(.idle, score: v).color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .frame(width: both ? nil : 12, height: both ? nil : 12)
        .animation(.smooth(duration: 0.6), value: v)
    }
}
