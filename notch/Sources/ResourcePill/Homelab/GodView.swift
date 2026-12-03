import AppKit
import SwiftUI

/// God Mode: who's online, what to do to them, and the world. Risky things ask first with the exact command.
struct GodSection: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    @State private var pending: (title: String, commands: [String], go: () async -> Void)?
    @State private var tool: Tool?
    @State private var showLog = false
    @State private var say = ""
    @State private var console = ""
    @FocusState private var typing: Bool
    private var god: GodStore { model.god }

    enum Tool: Equatable { case give, effect, xp, kick, ban, pardon }

    var body: some View {
        VStack(spacing: 7) {
            top
            if case .unreachable(let why) = god.status {
                HStack(spacing: 7) {
                    Image(systemName: "bolt.horizontal.circle").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Server unreachable").font(.system(size: 11.5, weight: .semibold))
                        Text(why + " Trying again every 30 s.").font(.system(size: 10.5)).foregroundStyle(theme.secondary).lineLimit(2)
                    }
                    Spacer()
                    Button("Try now") { Task { await god.refresh() } }.buttonStyle(PillButton())
                }
                .padding(.horizontal, 9).padding(.vertical, 5).card(.orange)
            }
            if let p = pending {
                VStack(alignment: .leading, spacing: 5) {
                    ConfirmBar(question: p.title, verb: "Do it", cancel: { pending = nil }) {
                        let go = p.go
                        pending = nil
                        Task { await go() }
                    }
                    Text(p.commands.first ?? "").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.secondary).textSelection(.enabled).lineLimit(2)
                        .padding(.horizontal, 10)
                }
            }
            if showLog { log } else {
                HStack(alignment: .top, spacing: 8) {
                    players.frame(width: 165).frame(maxHeight: .infinity, alignment: .topLeading).padding(9).card()
                    sheet.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(9).card()
                }
            }
            bottom
        }
        .fluid(god.status)
        .fluid(tool)
        .fluid(pending == nil)
        .task { god.open = true }
        .onDisappear { god.open = false }
        .holdsOpen(model, typing: typing || tool != nil || pending != nil)
    }

    // MARK: rows

    private var top: some View {
        HStack(spacing: 6) {
            Image(systemName: "bolt.fill").foregroundStyle(.yellow).font(.system(size: 11))
            Text(god.status == .ok ? "God Mode · \(god.players.count) online" : "God Mode").font(.system(size: 11.5, weight: .semibold))
            if god.busy { ProgressView().controlSize(.mini) }
            Spacer()
            ForEach(WorldAction.allCases, id: \.self) { w in
                IconButton(symbol: w.symbol, label: w.label) { Task { await god.world(w) } }.disabled(god.status != .ok || god.busy)
            }
            Divider().frame(height: 14)
            IconButton(symbol: showLog ? "person.2.fill" : "list.bullet.rectangle", label: showLog ? "Players" : "Action log") { showLog.toggle() }
        }
    }

    private var players: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Online").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.secondary)
            if god.players.isEmpty { Text(god.status == .ok ? "Nobody right now" : "–").font(.system(size: 11)).foregroundStyle(theme.secondary) }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(god.players, id: \.self) { p in
                        Button { god.selected = p; tool = nil } label: {
                            HStack(spacing: 6) {
                                Circle().fill(.green).frame(width: 6, height: 6)
                                Text(p).font(.system(size: 11.5, weight: god.selected == p ? .semibold : .regular)).lineLimit(1)
                                if !God.me.isEmpty, p == God.me { Text("you").font(.system(size: 9.5)).foregroundStyle(theme.secondary) }
                                Spacer()
                            }
                            .padding(.horizontal, 7).frame(height: 24)
                            .background(god.selected == p ? theme.accent.opacity(0.25) : .clear, in: .rect(cornerRadius: 7))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder private var sheet: some View {
        if let p = god.selected {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(p).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if tool != nil { Button("Back") { tool = nil }.buttonStyle(PillButton()) }
                }
                switch tool {
                case .give: GiveTool(god: god) { item, n in act(.give(item, n), p) }
                case .effect: EffectTool { id, s, l in act(.effect(id, seconds: s, level: l), p) }
                case .xp: NumberTool(label: "Levels", range: 1...100, start: 10, verb: "Grant") { act(.xp($0), p) }
                case .kick: ReasonTool(verb: "Kick") { act(.kick($0), p) }
                case .ban: ReasonTool(verb: "Ban") { act(.ban($0), p) }
                case .pardon: ReasonTool(verb: "Pardon", prompt: "Exact name to pardon (case-sensitive)", tint: nil) { name in
                    let n = God.clean(name, limit: 16)
                    if God.validName(n) { act(.pardon, n) }
                }
                case nil: actions(p)
                }
            }
        } else {
            EmptyNote(symbol: "hand.point.left", title: "Pick a player", detail: "Gifts and punishments are announced in chat as God.")
        }
    }

    private func actions(_ p: String) -> some View {
        let others = god.players.filter { $0 != p }
        return VStack(alignment: .leading, spacing: 6) {
            group("Gifts") {
                chip("Give…", "gift.fill") { tool = .give }
                chip("Heal", "heart.fill") { act(.heal, p) }
                chip("Feed", "fork.knife") { act(.feed, p) }
                chip("Effect…", "sparkles") { tool = .effect }
                chip("XP…", "star.fill") { tool = .xp }
            }
            group("Move") {
                Menu {
                    ForEach(God.modes, id: \.self) { m in Button(m.capitalized) { act(.gamemode(m), p) } }
                } label: { Label("Gamemode", systemImage: "gamecontroller.fill") }
                .menuStyle(.button).buttonStyle(PillButton()).fixedSize()
                Menu {
                    if !God.me.isEmpty, p != God.me { Button("To me (\(God.me))") { act(.summon, p) } }
                    ForEach(others, id: \.self) { o in Button("To \(o)") { act(.tp(to: o), p) } }
                } label: { Label("Teleport", systemImage: "arrow.up.right.circle.fill") }
                .menuStyle(.button).buttonStyle(PillButton()).fixedSize().disabled(others.isEmpty)
            }
            group("Wrath") {
                chip("Smite", "bolt.fill") { act(.smite, p) }
                chip("Kill…", "xmark.octagon.fill", red: true) { act(.kill, p) }
                chip("Clear…", "trash.fill", red: true) { act(.clear, p) }
            }
            group("Rule") {
                chip("Kick…", "door.left.hand.open") { tool = .kick }
                chip("Ban…", "nosign", red: true) { tool = .ban }
                chip("Pardon…", "hand.raised.fill") { tool = .pardon }
            }
            group("Rank") {
                chip("Op…", "crown.fill") { act(.op, p) }
                chip("Deop…", "crown") { act(.deop, p) }
                // through kc: the offline-mode ID, never the server's own whitelist add
                chip("Whitelist", "checkmark.shield") { Task { _ = await model.minecraft.add(p) } }
                chip("Unlist…", "xmark.shield", red: true) { pending = ("Take \(p) off the whitelist?", ["kc whitelist remove \(p)"], { await model.minecraft.remove(p) }) }
            }
        }
    }

    private var log: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Action log").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.secondary)
                Spacer()
                Button("Show file") { NSWorkspace.shared.selectFile(GodStore.logPath, inFileViewerRootedAtPath: "") }.buttonStyle(PillButton())
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(god.log) { e in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(e.time.formatted(date: .omitted, time: .shortened)).font(.system(size: 10)).foregroundStyle(theme.secondary)
                                Text(e.command).font(.system(size: 10.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            }
                            if !e.reply.isEmpty { Text(e.reply).font(.system(size: 10.5)).foregroundStyle(e.ok ? theme.secondary : .orange).lineLimit(2) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(9).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).card()
    }

    private var bottom: some View {
        HStack(spacing: 6) {
            field("Say as God…", $say, "megaphone.fill") { let t = say; say = ""; Task { await god.announce(t) } }
            field("Console: any command", $console, "chevron.right") {
                let line = God.clean(console, limit: 1000)
                guard !line.isEmpty else { return }
                if GodConsole.needsConfirm(line) {
                    pending = ("Run this on the server?", [line], { await god.console(line) })
                } else {
                    Task { await god.console(line) }
                }
                console = ""
            }
        }
        .disabled(god.status != .ok)
    }

    // MARK: parts

    private func act(_ a: GodAction, _ p: String) {
        guard let cmds = a.commands(p) else { return }
        tool = nil
        if a.confirm {
            pending = ("\(a.title) \(p)?", cmds, { await god.perform(a, on: p) })
        } else {
            Task { await god.perform(a, on: p) }
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(theme.secondary).textCase(.uppercase)
            HStack(spacing: 5) { content() }
        }
    }
    private func chip(_ title: String, _ symbol: String, red: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }.buttonStyle(PillButton(tint: red ? .red : nil)).disabled(god.busy || god.status != .ok)
    }
    private func field(_ prompt: String, _ text: Binding<String>, _ symbol: String, send: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(theme.secondary)
            TextField(prompt, text: text).textFieldStyle(.plain).font(.system(size: 11.5)).focused($typing).onSubmit(send)
        }
        .padding(.horizontal, 9).frame(height: 26).frame(maxWidth: .infinity)
        .background(theme.text.opacity(0.08), in: .rect(cornerRadius: 8))
    }
}

/// Search every item, vanilla and modded; pick an amount.
private struct GiveTool: View {
    var god: GodStore
    var give: (String, Int) -> Void
    @State private var q = ""
    @State private var picked: String?
    @State private var amount = 1.0
    @Environment(\.theme) private var theme
    var body: some View {
        let typed = q.trimmingCharacters(in: .whitespaces).lowercased()
        let results = god.search(q)
        VStack(alignment: .leading, spacing: 5) {
            TextField("Search \(god.items.count) items, or type an ID like mekanism:atomic_disassembler", text: $q).textFieldStyle(.plain).font(.system(size: 11.5))
                .padding(.horizontal, 8).frame(height: 24).background(theme.text.opacity(0.08), in: .rect(cornerRadius: 7))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if God.validItem(typed), !results.contains(typed) { row(typed, note: "typed") }
                    ForEach(results, id: \.self) { row($0) }
                }
            }
            HStack(spacing: 8) {
                Text("Amount").font(.system(size: 11)).foregroundStyle(theme.secondary)
                Slider(value: $amount, in: 1...64, step: 1).controlSize(.mini)
                Text("\(Int(amount))").font(.system(size: 11.5, weight: .semibold)).monospacedDigit().frame(width: 22)
                Button("Give") { if let p = picked { give(p, Int(amount)) } }.buttonStyle(PillButton(prominent: true)).disabled(picked == nil)
            }
        }
    }
    private func row(_ id: String, note: String? = nil) -> some View {
        Button { picked = id } label: {
            HStack {
                Text(God.itemName(id).capitalized).font(.system(size: 11.5)).lineLimit(1)
                Text(id).font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.secondary).lineLimit(1)
                if let note { Text(note).font(.system(size: 9.5)).foregroundStyle(theme.secondary) }
                Spacer()
            }
            .padding(.horizontal, 6).frame(height: 20)
            .background(picked == id ? theme.accent.opacity(0.25) : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct EffectTool: View {
    var apply: (String, Int, Int) -> Void
    @State private var id = "speed"
    @State private var seconds = 60.0
    @State private var level = 1.0
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Effect", selection: $id) { ForEach(God.effects, id: \.id) { Text($0.name).tag($0.id) } }.pickerStyle(.menu).fixedSize()
            HStack(spacing: 8) {
                Text("Seconds").font(.system(size: 11)).foregroundStyle(theme.secondary).frame(width: 52, alignment: .leading)
                Slider(value: $seconds, in: 5...600, step: 1).controlSize(.mini)
                Text("\(Int(seconds))").font(.system(size: 11.5, weight: .semibold)).monospacedDigit().frame(width: 30)
            }
            HStack(spacing: 8) {
                Text("Level").font(.system(size: 11)).foregroundStyle(theme.secondary).frame(width: 52, alignment: .leading)
                Slider(value: $level, in: 1...5, step: 1).controlSize(.mini)
                Text(God.roman(Int(level.rounded()))).font(.system(size: 11.5, weight: .semibold)).frame(width: 30)
            }
            Button("Bless") { apply(id, Int(seconds), Int(level.rounded())) }.buttonStyle(PillButton(prominent: true))
        }
    }
}

private struct NumberTool: View {
    var label: String
    var range: ClosedRange<Double>
    var start: Double
    var verb: String
    var go: (Int) -> Void
    @State private var value: Double?
    @Environment(\.theme) private var theme
    var body: some View {
        let v = Binding(get: { value ?? start }, set: { value = $0 })
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11)).foregroundStyle(theme.secondary)
            Slider(value: v, in: range, step: 1).controlSize(.mini)
            Text("\(Int(v.wrappedValue))").font(.system(size: 11.5, weight: .semibold)).monospacedDigit().frame(width: 30)
            Button(verb) { go(Int(v.wrappedValue)) }.buttonStyle(PillButton(prominent: true))
        }
    }
}

private struct ReasonTool: View {
    var verb: String
    var prompt = "Reason (optional)"
    var tint: Color? = .red
    var go: (String) -> Void
    @State private var reason = ""
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 8) {
            TextField(prompt, text: $reason).textFieldStyle(.plain).font(.system(size: 11.5))
                .padding(.horizontal, 8).frame(height: 24).background(theme.text.opacity(0.08), in: .rect(cornerRadius: 7))
                .onSubmit { go(reason) }
            Button(verb + "…") { go(reason) }.buttonStyle(PillButton(tint: tint, prominent: true))
        }
    }
}
