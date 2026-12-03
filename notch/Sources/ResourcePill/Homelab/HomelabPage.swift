import AppKit
import SwiftUI

struct HomelabPage: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    private var lab: HomelabStore { model.homelab }

    var body: some View {
        @Bindable var lab = model.homelab
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if lab.section == 5 {
                    // the PC, not the server
                    let pc = model.desktop
                    Circle().fill(pc.status == .ok ? Load.next(.idle, score: pc.stats?.load ?? 0).color : pc.paired ? .orange : .gray).frame(width: 7, height: 7)
                    Text(pc.stats?.host.isEmpty == false ? pc.stats!.host : "Desktop PC").font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                    if let s = pc.stats, pc.status == .ok { Text("up \(Self.uptime(Double(s.uptime)))").font(.system(size: 10.5)).foregroundStyle(theme.secondary) }
                } else {
                Circle().fill(dot).frame(width: 7, height: 7)
                Text(lab.host.isEmpty ? "Home server" : "\(lab.user)@\(lab.host)").font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                if let h = lab.health, lab.status == .ok { Text("up \(Self.uptime(h.uptime))").font(.system(size: 10.5)).foregroundStyle(theme.secondary) }
                }
                Spacer()
                PillPicker(options: sections, value: $lab.section)
            }
            if let p = lab.problem {
                HStack {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    Text(p).font(.system(size: 11))
                    Spacer()
                    IconButton(symbol: "xmark", label: "Dismiss") { lab.problem = nil }
                }
                .padding(.horizontal, 9).padding(.vertical, 4).card(.orange)
            }
            if lab.section == 3 {
                MinecraftSection(mc: model.minecraft)
            } else if lab.section == 4 {
                GodSection(model: model)
            } else if lab.section == 5 {
                DesktopSection(model: model)
            } else {
            switch lab.status {
            case .needsKey: LabSetup(step: .key, lab: lab)
            case .unknown: Loading(title: "Looking for the homelab…")
            case .unreachable(let why) where lab.health == nil: EmptyNote(symbol: "wifi.exclamationmark", title: why, detail: "It has to be on your home Wi-Fi, with this Mac.")
            default:
                switch lab.section {
                case 0: LabHealthView(lab: lab)
                case 1: LabDrives(lab: lab)
                default: LabProjects(model: model)
                }
            }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .foregroundStyle(theme.text)
        .fluid(lab.section)
        .fluid(lab.status)
        .task {
            if !sections.contains(where: { $0.0 == lab.section }), let first = sections.first { lab.section = first.0 }
            if model.settings.has(.homelab) { await lab.look() }
        }
    }

    /// Only the parts switched on in Settings → Features.
    private var sections: [(Int, String)] {
        let f = model.settings.features
        var out: [(Int, String)] = []
        if f.contains(.homelab) { out += [(0, "Health"), (1, "Drives"), (2, "Projects")] }
        if f.contains(.minecraft) { out.append((3, "Minecraft")) }
        if f.contains(.god) { out.append((4, "God")) }
        if f.contains(.desktop) { out.append((5, "PC")) }
        return out
    }

    private var dot: Color {
        switch lab.status {
        case .ok: lab.health.map { LabWatchColor.of($0) } ?? .green
        case .unknown: .gray
        default: .orange
        }
    }

    static func uptime(_ s: Double) -> String {
        let d = Int(s) / 86400, h = Int(s) % 86400 / 3600, m = Int(s) % 3600 / 60
        return d > 0 ? "\(d)d \(h)h" : h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}

/// Green, amber or red: the busiest of processor, heat and memory.
enum LabWatchColor {
    static func score(_ h: LabHealth) -> Double {
        let heat = h.cpuTemp.map { max(0, ($0 - 50) / 45) } ?? 0
        return min(max(h.cpu ?? 0, heat, h.memory > 0.8 ? h.memory : 0), 1)
    }
    static func of(_ h: LabHealth) -> Color { Load.next(.idle, score: score(h)).color }
}

private struct LabHealthView: View {
    var lab: HomelabStore
    @Environment(\.theme) private var theme
    var body: some View {
        if let h = lab.health {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    gauge("Processor", h.cpu ?? 0, "\(Int(((h.cpu ?? 0) * 100).rounded()))%", "load \(String(format: "%.2f", h.load)) on \(h.cores) cores")
                    gauge("Memory", h.memory, "\(Int((h.memory * 100).rounded()))%", "\(Self.gb(h.memTotal - h.memAvailable)) of \(Self.gb(h.memTotal))" + (h.swapTotal > 0 ? " · swap \(Int(h.swap * 100))%" : ""))
                    gauge("Heat", min(max(((h.cpuTemp ?? 0) - 30) / 70, 0), 1), h.cpuTemp.map { "\(Int($0))°" } ?? "–", h.diskTemp.map { "drive \(Int($0))°" } ?? "processor")
                    gauge("Battery", Double(h.battery ?? 0) / 100, h.battery.map { "\($0)%" } ?? "–", h.onPower == false ? "on battery" : h.charging?.lowercased() ?? "plugged in", tint: (h.battery ?? 100) <= 30 ? Load.heavy.color : Load.idle.color)
                }
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Processor, last few minutes").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.secondary)
                        Spark(values: lab.history, color: LabWatchColor.of(h)).frame(height: 70)
                    }
                    .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).card()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Containers").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.secondary)
                        if h.containers.isEmpty { Text("None running").font(.system(size: 11)).foregroundStyle(theme.secondary) }
                        ForEach(h.containers.prefix(6)) { c in
                            HStack(spacing: 6) {
                                Circle().fill(c.up ? .green : .orange).frame(width: 6, height: 6)
                                Text(c.name).font(.system(size: 11)).lineLimit(1)
                                Spacer()
                                Text(c.status).font(.system(size: 10)).foregroundStyle(theme.secondary).lineLimit(1)
                            }
                        }
                    }
                    .padding(10).frame(width: 260).frame(maxHeight: .infinity, alignment: .topLeading).card()
                }
            }
        }
    }
    private func gauge(_ title: String, _ v: Double, _ big: String, _ small: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.secondary)
            Text(big).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
            Capsule().fill(theme.text.opacity(0.1)).frame(height: 4).overlay(alignment: .leading) {
                GeometryReader { g in Capsule().fill(tint ?? Load.next(.idle, score: v).color).frame(width: max(4, g.size.width * min(max(v, 0), 1))) }
            }
            Text(small).font(.system(size: 10)).foregroundStyle(theme.secondary).lineLimit(1)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).card()
        .accessibilityElement(children: .combine)
    }
    static func gb(_ b: Int64) -> String { String(format: "%.1f GB", Double(b) / 1_073_741_824) }
}

private struct Spark: View {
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

private struct LabDrives: View {
    var lab: HomelabStore
    @Environment(\.theme) private var theme
    var body: some View {
        if let h = lab.health {
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(h.disks) { d in
                        HStack(spacing: 8) {
                            Image(systemName: d.spinning ? "internaldrive" : "memorychip").foregroundStyle(theme.accent).frame(width: 18)
                            Text(d.model.isEmpty ? d.name : d.model).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Text("\(d.name) · \(d.link == "-" ? "" : d.link.uppercased() + " · ")\(Self.size(d.size))").font(.system(size: 10.5)).foregroundStyle(theme.secondary)
                            Spacer()
                            if let t = h.diskTemp, d.link == "nvme" { Text("\(Int(t))°C").font(.system(size: 11)).monospacedDigit() }
                        }
                        .padding(.horizontal, 10).frame(height: 32).card()
                    }
                    ForEach(h.drives) { d in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(label(d.mount)).font(.system(size: 12, weight: .semibold))
                                Text(d.mount).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.secondary)
                                Spacer()
                                Text("\(Self.size(d.size - d.used)) free of \(Self.size(d.size))").font(.system(size: 10.5)).foregroundStyle(theme.secondary).monospacedDigit()
                            }
                            Capsule().fill(theme.text.opacity(0.1)).frame(height: 5).overlay(alignment: .leading) {
                                GeometryReader { g in Capsule().fill(d.fraction >= 0.9 ? Load.heavy.color : d.fraction >= 0.75 ? Load.medium.color : theme.accent).frame(width: max(5, g.size.width * d.fraction)) }
                            }
                        }
                        .padding(10).card()
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }
    private func label(_ m: String) -> String {
        switch m {
        case "/": "System"
        case "/boot", "/boot/efi": "Start-up"
        default: (m as NSString).lastPathComponent
        }
    }
    static func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}

private struct LabProjects: View {
    var model: AppModel
    @State private var naming = ""
    @State private var sure: String?
    @FocusState private var typing: Bool
    @FocusState private var asking: Bool
    @Environment(\.theme) private var theme
    private var lab: HomelabStore { model.homelab }

    var body: some View {
        Group {
            switch lab.ai {
            case .notSetUp: LabSetup(step: .ai, lab: lab)
            case .unknown: Loading(title: "Opening the projects…")
            case .ok:
                HStack(spacing: 10) {
                    list.frame(width: 180)
                    Rectangle().fill(theme.text.opacity(0.09)).frame(width: 1)
                    if let p = lab.project { chat(p).id(p) } else {
                        EmptyNote(symbol: "terminal", title: "Pick or make a project", detail: "Claude Code then changes it for you, on the homelab.").frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .task { await lab.loadProjects() }
        .holdsOpen(model, typing: typing || asking)
    }

    private var list: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                TextField("New project", text: $naming).textFieldStyle(.plain).font(.system(size: 11.5)).focused($typing)
                    .onSubmit(make)
                Button(action: make) { Image(systemName: "plus") }.buttonStyle(PillButton(prominent: true)).disabled(ProjectName.from(naming).isEmpty)
            }
            .padding(.horizontal, 8).frame(height: 26).card()
            ScrollView {
                LazyVStack(spacing: 1) {
                    if lab.projects.isEmpty { Text("No projects yet").font(.system(size: 11)).foregroundStyle(theme.secondary).padding(.top, 8) }
                    ForEach(lab.projects, id: \.name) { p in
                        HStack(spacing: 6) {
                            Button { lab.project = p.name } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: lab.running.contains(p.name) ? "ellipsis.circle" : "folder").foregroundStyle(theme.accent)
                                        .symbolEffect(.pulse, isActive: lab.running.contains(p.name))
                                    Text(p.name).font(.system(size: 11.5, weight: lab.project == p.name ? .semibold : .regular)).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            if sure == p.name {
                                Button("Delete") { sure = nil; Task { await lab.delete(p.name) } }.buttonStyle(PillButton(tint: .red, prominent: true))
                                    .task { try? await Task.sleep(for: .seconds(4)); if sure == p.name { sure = nil } }
                            } else {
                                IconButton(symbol: "trash", label: "Delete \(p.name)") { sure = p.name }.disabled(lab.running.contains(p.name))
                            }
                        }
                        .padding(.horizontal, 6).frame(height: 28)
                        .background(theme.text.opacity(lab.project == p.name ? 0.12 : 0), in: .rect(cornerRadius: 7))
                    }
                }
            }
            .scrollIndicators(.never)
            Text("Deleting moves it to .trash on the homelab").font(.system(size: 9.5)).foregroundStyle(theme.secondary)
        }
        .fluid(sure)
    }

    private func chat(_ name: String) -> some View {
        let lines = lab.chats[name] ?? []
        return VStack(spacing: 6) {
            HStack {
                Image(systemName: "terminal").foregroundStyle(theme.accent)
                Text(name).font(.system(size: 12.5, weight: .semibold))
                Text(HomelabStore.folder + "/" + name).font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.secondary).lineLimit(1)
                Spacer()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if lines.isEmpty { Text("Tell Claude Code what to build or change here. It works only in this project's folder.").font(.system(size: 11)).foregroundStyle(theme.secondary) }
                    ForEach(lines) { l in line(l) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity)
            Composer(prompt: "Ask Claude Code to change \(name)…", text: Binding(get: { lab.drafts[name] ?? "" }, set: { lab.drafts[name] = $0.isEmpty ? nil : $0 }),
                     running: lab.running.contains(name), focus: $asking, send: { lab.ask(lab.drafts[name] ?? "", in: name) }, stop: { lab.stop(name) }) {
                Text("Claude Code · this folder only").font(.system(size: 10)).foregroundStyle(theme.secondary)
            }
        }
        .onAppear { asking = true }
    }

    @ViewBuilder private func line(_ l: LabLine) -> some View {
        switch l.kind {
        case .you: Text(l.text).font(.system(size: 12, weight: .medium)).padding(.horizontal, 9).padding(.vertical, 5).background(theme.accent.opacity(0.22), in: .rect(cornerRadius: 9)).frame(maxWidth: .infinity, alignment: .trailing)
        case .ai: MarkdownText(text: l.text)
        case .tool: Label(l.text, systemImage: "chevron.right.2").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.secondary).lineLimit(2)
        case .problem: Label(l.text, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(.orange)
        case .done: Label(l.text, systemImage: "checkmark").font(.system(size: 10.5)).foregroundStyle(.green)
        }
    }

    private func make() {
        let n = naming
        Task { if await lab.create(n) { naming = "" } }
    }
}

/// What to run once, on this Mac. Copied only when you click.
private struct LabSetup: View {
    enum Step { case key, ai }
    var step: Step
    var lab: HomelabStore
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(step == .key ? "Let this Mac sign in" : "Set up the AI terminal").font(.system(size: 15, weight: .semibold))
            Text(step == .key ? "Run this in Terminal and type your homelab password once. After that the notch signs in with this Mac's key." :
                    "Once, in Terminal from the ResourcePill folder: it makes an account that can only touch \(HomelabStore.folder), and installs Claude Code there. Then sign Claude Code in.")
                .font(.system(size: 11)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Run in Terminal") { Terminal.run(script, title: step == .key ? "homelab-key" : "homelab-ai") }.buttonStyle(PillButton(prominent: true))
                Button("Check again") { Task { await lab.look(); await lab.loadProjects() } }.buttonStyle(PillButton())
            }
            Text("Terminal opens with it ready; you only type your homelab password.").font(.system(size: 10.5)).foregroundStyle(theme.secondary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    /// Works from anywhere: the set-up script travels inside the app.
    private var script: String {
        let host = Terminal.quote("\(lab.user)@\(lab.host)"), key = Terminal.quote(NSHomeDirectory() + "/.ssh/homelab_ed25519")
        if step == .key { return "ssh-copy-id -i \(key).pub \(host)" }
        let setup = Terminal.quote(Bundle.main.resourceURL?.appending(path: "setup-ai-user.sh").path ?? "")
        return """
        scp -i \(key) \(setup) \(host):setup-ai-user.sh && ssh -t -i \(key) \(host) 'sudo env AI=\(lab.aiUser) PROJECTS=\(HomelabStore.folder) bash setup-ai-user.sh; rm -f setup-ai-user.sh' && \\
        ssh -t -i \(key) \(Terminal.quote("\(lab.aiUser)@\(lab.host)")) '~/.local/bin/claude'
        """
    }

    private func command(_ c: String) -> some View {
        HStack {
            Text(c).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(2)
            Spacer()
            CopyText(text: c)
        }
        .padding(.horizontal, 10).padding(.vertical, 7).card()
    }
}

private struct CopyText: View {
    var text: String
    @State private var done = false
    var body: some View {
        IconButton(symbol: done ? "checkmark" : "doc.on.doc", label: "Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            done = true
            Task { try? await Task.sleep(for: .seconds(1.5)); done = false }
        }
    }
}
