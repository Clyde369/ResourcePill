import AppKit
import SwiftUI

/// The Minecraft server: is it up, who's on, who may join, and the big switches (each asks first).
struct MinecraftSection: View {
    var mc: MinecraftStore
    @Environment(\.theme) private var theme
    @State private var confirm: Confirm?
    @State private var newName = ""
    @State private var playerAction: (verb: String, name: String)?

    enum Confirm: Identifiable { case stop, restart; var id: Self { self } }

    var body: some View {
        VStack(spacing: 8) {
            header
            if let p = mc.problem { banner(p, symbol: "exclamationmark.circle") { mc.problem = nil } }
            if let n = mc.note { banner(n, symbol: "info.circle", tint: .blue) { mc.note = nil } }
            HStack(alignment: .top, spacing: 8) {
                players.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(10).card()
                whitelist.frame(width: 250).frame(maxHeight: .infinity, alignment: .topLeading).padding(10).card()
            }
        }
        .fluid(mc.state)
        .task { mc.open = true; await mc.check(); await mc.loadWhitelist() }
        .onDisappear { mc.open = false }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { c in
            Button(c == .stop ? "Stop the server" : "Restart the server", role: .destructive) {
                Task { c == .stop ? await mc.stopServer() : await mc.restartServer() }
            }
        } message: { _ in Text(kickNote) }
        .confirmationDialog(playerTitle, isPresented: Binding(get: { playerAction != nil }, set: { if !$0 { playerAction = nil } }), presenting: playerAction) { a in
            Button(playerButton(a.verb), role: a.verb == "op" ? nil : .destructive) { Task { await mc.player(a.verb, a.name) } }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(mc.state.color).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(mc.state.ok ? "\(mc.status.world) · \(mc.status.players.count) online" : mc.state.words)
                    .font(.system(size: 11.5, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if mc.state.ok, let up = mc.status.uptime {
                    Text("up \(MCState.time(up))" + (mc.status.memory.map { " · \(String(format: "%.1f", Double($0) / 1_073_741_824)) GB of 8" } ?? ""))
                        .font(.system(size: 10.5)).foregroundStyle(theme.secondary)
                }
            }
            Spacer(minLength: 6)
            fix
            if let b = mc.busy { ProgressView().controlSize(.mini); Text(b + "…").font(.system(size: 10.5)).foregroundStyle(theme.secondary) }
            if !MinecraftStore.publicName.isEmpty { HStack(spacing: 4) {
                Text(MinecraftStore.publicName).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.secondary).lineLimit(1)
                CopyAddress(text: MinecraftStore.publicName)
            } }
            power
        }
    }

    /// The one button that fixes the first failure, when there is one.
    @ViewBuilder private var fix: some View {
        switch mc.state {
        case .stopped: Button("Start") { Task { await mc.startServer() } }.buttonStyle(PillButton(prominent: true)).disabled(mc.busy != nil)
        case .playitOff, .publicDown: Button("Restart playit") { Task { await mc.restartPlayit() } }.buttonStyle(PillButton(prominent: true)).disabled(mc.busy != nil)
        case .unreachable, .unknown, .helperFailed: Button("Check again") { Task { await mc.check() } }.buttonStyle(PillButton())
        default: EmptyView()
        }
    }

    @ViewBuilder private var power: some View {
        if case .frozen = mc.state {
            Button("Restart…") { confirm = .restart }.buttonStyle(PillButton()).disabled(mc.busy != nil)
        } else if mc.status.active {
            Menu {
                Button("Restart…") { confirm = .restart }
                Button("Stop…") { confirm = .stop }
            } label: { Image(systemName: "power").font(.system(size: 12, weight: .medium)) }
            .menuStyle(.button).buttonStyle(.plain).fixedSize().disabled(mc.busy != nil)
            .accessibilityLabel("Server power")
        }
    }

    private var players: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Online").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.secondary)
            if mc.status.players.isEmpty {
                Text(mc.state.ok ? "Nobody right now" : "–").font(.system(size: 11)).foregroundStyle(theme.secondary)
            }
            ForEach(mc.status.players, id: \.self) { p in
                HStack(spacing: 6) {
                    Circle().fill(.green).frame(width: 6, height: 6)
                    Text(p).font(.system(size: 11.5, weight: .medium))
                    if p == Site.minecraftName { Text("you").font(.system(size: 9.5)).foregroundStyle(theme.secondary) }
                    Spacer()
                    Menu {
                        Button("Make operator") { playerAction = ("op", p) }
                        Button("Remove operator") { playerAction = ("deop", p) }
                        Button("Reset password…") { playerAction = ("resetpassword", p) }
                        Divider()
                        Button("Kick…") { playerAction = ("kick", p) }
                    } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize().accessibilityLabel("Actions for \(p)")
                }
            }
        }
    }

    private var whitelist: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Whitelist").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.secondary)
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(mc.whitelist, id: \.name) { w in
                        HStack(spacing: 6) {
                            Text(w.name).font(.system(size: 11.5))
                            if !w.offline {
                                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(.orange)
                                    .help("This entry's ID isn't the offline one, so this player can't join. Remove and add again.")
                            }
                            if !mc.registered.isEmpty, !mc.registered.contains(w.name.lowercased()), !mc.registered.contains(w.name) {
                                Text("no password yet").font(.system(size: 9.5)).foregroundStyle(theme.secondary)
                            }
                            Spacer()
                            IconButton(symbol: "minus.circle", label: "Remove \(w.name)") { Task { await mc.remove(w.name) } }.disabled(mc.busy != nil)
                        }
                    }
                }
            }
            HStack(spacing: 6) {
                TextField("Add a name", text: $newName).textFieldStyle(.plain).font(.system(size: 11.5))
                    .padding(.horizontal, 8).frame(height: 24).background(theme.text.opacity(0.08), in: .rect(cornerRadius: 7))
                    .onSubmit(add)
                IconButton(symbol: "plus.circle.fill", label: "Add to whitelist", action: add)
                    .disabled(!MinecraftStore.validName(newName.trimmingCharacters(in: .whitespaces)) || mc.busy != nil)
            }
            Text("Exact spelling: names are case-sensitive.").font(.system(size: 9.5)).foregroundStyle(theme.secondary)
        }
    }

    private func add() {
        let n = newName
        Task { if await mc.add(n) { newName = "" } }
    }

    private func banner(_ text: String, symbol: String, tint: Color = .orange, dismiss: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.system(size: 11)).lineLimit(2)
            Spacer()
            IconButton(symbol: "xmark", label: "Dismiss", action: dismiss)
        }
        .padding(.horizontal, 9).padding(.vertical, 4).card(tint)
    }

    private var confirmTitle: String { confirm == .stop ? "Stop \(mc.status.world)?" : "Restart \(mc.status.world)?" }
    private var kickNote: String {
        let n = mc.status.players.count
        return n == 0 ? "Nobody is online." : "\(n) player\(n == 1 ? "" : "s") will be kicked (\(mc.status.players.joined(separator: ", "))). They get a 30-second warning in the game first."
    }
    private var playerTitle: String {
        guard let a = playerAction else { return "" }
        switch a.verb {
        case "kick": return "Kick \(a.name)?"
        case "op": return "Make \(a.name) an operator?"
        case "deop": return "Remove \(a.name) as operator?"
        default: return "Reset \(a.name)'s password? They choose a new one next time they join."
        }
    }
    private func playerButton(_ verb: String) -> String {
        switch verb { case "kick": "Kick"; case "op": "Make operator"; case "deop": "Remove operator"; default: "Reset password" }
    }
}

/// Copies only when you click.
private struct CopyAddress: View {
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

/// Beside the clock: a cube and how many are online, green when all is well. The words are in the tab.
struct MinecraftChip: View {
    var mc: MinecraftStore
    static let width: CGFloat = 34
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "cube.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(mc.state.color)
            Text(label).font(.system(size: 10.5, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(.white.opacity(0.88)).contentTransition(.numericText())
        }
        .frame(width: Self.width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mc.state.ok ? "Minecraft, \(mc.status.players.count) online" : "Minecraft: " + mc.state.words)
    }
    private var label: String {
        switch mc.state {
        case .up: "\(mc.status.players.count)"
        case .stopped: "off"
        case .starting, .unknown: "…"
        default: "!"
        }
    }
}
