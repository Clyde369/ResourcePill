import SwiftUI

/// One agent: its conversation, live, and everything you can tell it.
struct AgentDetail: View {
    var model: AppModel
    var id: String
    @Environment(\.theme) private var theme
    @State private var sending = false
    @AppStorage("paseoDelivery") private var delivery = PaseoStore.Delivery.queue
    @State private var confirmArchive = false
    @State private var renaming: String?
    @State private var showWork = false
    @State private var subagents: [J] = []
    @State private var work: [J] = []
    @State private var commands: [Command] = []
    @State private var viewing: Subagent?
    @FocusState private var focused: Bool
    @FocusState private var renameFocused: Bool

    struct Command: Identifiable { var id: String { name }; var name, detail: String }
    struct Subagent: Equatable { var id, title: String }

    private var paseo: PaseoStore { model.paseo }
    private var text: String { get { paseo.drafts[id] ?? "" } nonmutating set { paseo.drafts[id] = newValue.isEmpty ? nil : newValue } }
    private var agent: PaseoAgent? { paseo.agent(id) }
    private var chat: Chat { paseo.chat(id) }

    var body: some View {
        VStack(spacing: 6) {
            if let a = agent {
                header(a)
                if confirmArchive {
                    ConfirmBar(question: a.isRunning ? "Archive this agent? It is still running and will be stopped." : "Archive this agent? It leaves your list.", verb: "Archive") { confirmArchive = false } confirm: {
                        Task { if await paseo.archive(id) { paseo.screen = nil } else { confirmArchive = false } }
                    }
                }
                ProblemBar(paseo: paseo)
                if showWork { workList(a) }
                if let viewing {
                    SubagentChat(paseo: paseo, parent: id, subagent: viewing) { self.viewing = nil }
                } else {
                    ChatView(paseo: paseo, chat: chat, agent: a)
                    if !suggestions.isEmpty { suggestionList }
                    composer(a)
                }
            } else {
                header(nil)
                EmptyNote(symbol: "archivebox", title: "This agent is no longer here", detail: "It was archived or removed in Paseo.")
            }
        }
        .fluid(confirmArchive)
        .fluid(showWork)
        .fluid(paseo.problem)
        .fluid(viewing)
        .holdsOpen(model, typing: focused || renameFocused)
        .onAppear { paseo.watch(id) }
        .onDisappear { paseo.unwatch(id) }
        .task(id: agent?.isRunning) { await loadWork() }
        .onExitCommand(perform: back)
    }

    private func back() { if viewing != nil { viewing = nil } else { paseo.screen = nil } }

    // MARK: Header

    private func header(_ a: PaseoAgent?) -> some View {
        HStack(spacing: 6) {
            IconButton(symbol: "chevron.left", label: "Back", action: back)
            if let a {
                StateDot(state: a.state)
                VStack(alignment: .leading, spacing: 0) {
                    if let name = renaming {
                        TextField("Name", text: Binding(get: { name }, set: { renaming = $0 }))
                            .textFieldStyle(.plain).font(.system(size: 12.5, weight: .semibold)).focused($renameFocused)
                            .onSubmit { renaming = nil; if !name.isEmpty, name != a.title { Task { await paseo.rename(id, name) } } }
                            .onExitCommand { renaming = nil }
                    } else {
                        Text(a.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    }
                    Text([a.projectName, a.branch, a.isRunning ? nil : a.state.label].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 10.5)).foregroundStyle(theme.text.opacity(0.55)).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let since = a.turnStartedAt, a.isRunning {
                    Text(since, style: .timer).font(.system(size: 11).monospacedDigit()).foregroundStyle(theme.accent).frame(minWidth: 34, alignment: .trailing)
                }
                let children = paseo.subagents(of: id).count + subagents.count
                if children + work.count > 0 {
                    Button { showWork.toggle() } label: {
                        Label([children > 0 ? "\(children)" : nil, work.isEmpty ? nil : "\(work.count) bg"].compactMap { $0 }.joined(separator: " · "), systemImage: "person.2")
                    }
                    .buttonStyle(PillButton(prominent: showWork)).help("Subagents and background work")
                }
                if a.attention != nil, a.state != .needsYou {
                    IconButton(symbol: "checkmark.circle", label: "Mark as read") { Task { await paseo.markRead(id) } }
                }
                IconButton(symbol: "arrow.up.forward.app", label: "Open in Paseo") { paseo.openInPaseo(id) }
                Menu {
                    Button("Rename…") { renaming = a.title; renameFocused = true }
                    if let w = a.workspaceID, paseo.workspace(w) != nil {
                        Button("Show workspace") { paseo.screen = .workspace(w) }
                        Button("New agent here…") { paseo.screen = .newAgent(workspaceID: w) }
                    }
                    if let p = a.parentID, paseo.agent(p) != nil { Button("Show parent agent") { paseo.screen = .agent(p) } }
                    Divider()
                    Button("Archive…", role: .destructive) { confirmArchive = true }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium)).frame(width: 24, height: 24).contentShape(.circle)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
            } else {
                Spacer()
            }
        }
        .foregroundStyle(theme.text)
    }

    // MARK: Subagents and background work

    private func loadWork() async {
        subagents = (try? await paseo.call("listProviderSubagents", id))?["subagents"].list ?? []
        work = (try? await paseo.call("listAgentBackgroundWork", id))?.list ?? []
    }

    private func workList(_ a: PaseoAgent) -> some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(paseo.subagents(of: id)) { s in
                    Button { paseo.screen = .agent(s.id) } label: { AgentRow(agent: s, selected: false) }.buttonStyle(.plain)
                }
                ForEach(Array(subagents.enumerated()), id: \.offset) { _, s in
                    let title = s["title"].str ?? s["description"].str ?? "Subagent"
                    Button { if let sid = s["id"].str { viewing = Subagent(id: sid, title: title) } } label: {
                        HStack(spacing: 6) {
                            StateDot(state: s["status"].str == "running" ? .running : s["status"].str == "failed" ? .error : .idle)
                            Text(title).lineLimit(1)
                            Spacer()
                            Text(s["subtitle"].str ?? s["status"].str ?? "").foregroundStyle(theme.text.opacity(0.5)).lineLimit(1)
                        }
                        .font(.system(size: 11.5)).padding(.horizontal, 6).frame(height: 24).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(Array(work.enumerated()), id: \.offset) { _, w in
                    HStack(spacing: 6) {
                        Image(systemName: "gearshape.2").font(.system(size: 10)).frame(width: 14)
                        Text(w["description"].str ?? w["command"].str ?? w["kind"].str ?? "Background work").lineLimit(1)
                        Spacer()
                        if let since = w["startedAt"].date { Text(since, style: .timer).monospacedDigit().foregroundStyle(theme.text.opacity(0.5)) }
                        if w["canStop"].bool, let v = w.v {
                            Button("Stop") { Task { await paseo.act { try await paseo.call("stopAgentBackgroundWork", id, v) }; await loadWork() } }.buttonStyle(PillButton(tint: .red))
                        }
                    }
                    .font(.system(size: 11.5)).padding(.horizontal, 6).frame(height: 24)
                }
            }
            .padding(4)
        }
        .frame(maxHeight: 96)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(theme.text)
        .card()
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: Composer

    private func composer(_ a: PaseoAgent) -> some View {
        Composer(prompt: a.isRunning ? "\(delivery.label) a message…" : "Message \(a.provider.capitalized)…", text: Binding(get: { text }, set: { text = $0 }), busy: sending, running: a.isRunning, focus: $focused) {
            let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let sent = text
            sending = true
            Task {
                if await paseo.message(id, message, delivery: delivery), text == sent { text = "" } // not what was typed meanwhile
                sending = false
            }
        } stop: {
            Task { await paseo.cancel(id) }
        } leading: {
            AgentOptions(paseo: paseo, agent: a)
            if a.isRunning {
                PillMenu(symbol: "text.insert", title: delivery.label) {
                    Picker("While it works", selection: $delivery) {
                        ForEach(PaseoStore.Delivery.allCases.filter { $0 != .queue || paseo.canQueue }) { Text("\($0.label) — \($0.detail)").tag($0) }
                    }
                    .pickerStyle(.inline)
                }
            }
            if let used = a.contextUsed {
                Text("\(Int(used * 100))%").font(.system(size: 10).monospacedDigit()).foregroundStyle(used > 0.85 ? .orange : theme.text.opacity(0.45)).help("Context used")
            }
        }
        .onChange(of: text.hasPrefix("/")) { _, slash in
            guard slash, commands.isEmpty else { return }
            Task {
                commands = ((try? await paseo.call("listCommands", ["agentId": id]))?["commands"].list ?? []).compactMap { c in
                    c["name"].str.map { Command(name: $0, detail: c["description"].str ?? "") }
                }
            }
        }
    }

    private var suggestions: [Command] {
        guard text.hasPrefix("/"), !text.contains(" "), !text.contains("\n") else { return [] }
        let q = text.dropFirst().lowercased()
        let hits = commands.filter { q.isEmpty || $0.name.lowercased().hasPrefix(q) }
        return Array((hits.isEmpty ? commands.filter { $0.name.lowercased().contains(q) } : hits).prefix(4))
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(suggestions) { c in
                Button { text = "/\(c.name) "; focused = true } label: {
                    HStack(spacing: 6) {
                        Text("/\(c.name)").fontWeight(.medium)
                        Text(c.detail).foregroundStyle(theme.text.opacity(0.5)).lineLimit(1)
                        Spacer()
                    }
                    .font(.system(size: 11)).foregroundStyle(theme.text).padding(.horizontal, 8).frame(height: 20).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 3)
        .card()
    }
}

/// Model, thinking and mode of a running agent.
struct AgentOptions: View {
    var paseo: PaseoStore
    var agent: PaseoAgent
    var body: some View {
        let p = paseo.provider(agent.provider)
        let m = p?.model(agent.model)
        if let p {
            PillMenu(title: m?.label ?? agent.model ?? "Model") {
                ForEach(p.models) { o in check(o.label, o.id == agent.model) { await paseo.setModel(agent.id, o.id) } }
            }
            if let m, !m.thinking.isEmpty {
                PillMenu(symbol: "brain", title: m.thinking.first { $0.id == agent.thinking }?.label ?? agent.thinking ?? "Thinking") {
                    ForEach(m.thinking) { o in check(o.label, o.id == agent.thinking) { await paseo.setThinking(agent.id, o.id) } }
                }
            }
            if !p.modes.isEmpty {
                PillMenu(symbol: "shield", title: p.modes.first { $0.id == agent.mode }?.label ?? agent.mode ?? "Mode") {
                    ForEach(p.modes) { o in check(o.label, o.id == agent.mode) { await paseo.setMode(agent.id, o.id) } }
                }
            }
        }
    }
    private func check(_ label: String, _ on: Bool, _ pick: @escaping () async -> Void) -> some View {
        Toggle(label, isOn: Binding(get: { on }, set: { if $0 { Task { await pick() } } }))
    }
}

// MARK: - Conversation

struct ChatView: View {
    var paseo: PaseoStore
    var chat: Chat
    var agent: PaseoAgent
    @Environment(\.theme) private var theme

    var body: some View {
        let log = chat.log
        Group {
            if !log.loaded {
                Loading(title: "Loading conversation…")
            } else if let e = log.error, log.rows.isEmpty {
                EmptyNote(symbol: "exclamationmark.bubble", title: "Couldn't load this conversation", detail: e)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if log.hasOlder {
                            Button("Show earlier") { Task { await paseo.loadOlder(chat) } }.buttonStyle(PillButton()).frame(maxWidth: .infinity)
                        }
                        ForEach(log.rows) { ChatRowView(row: $0).equatable() }
                        ForEach(chat.queued) { q in
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(q.text).font(.system(size: 11.5)).lineLimit(2)
                                Label(agent.isRunning ? "Queued" : "Held until your next message", systemImage: "clock").font(.system(size: 10))
                            }
                            .foregroundStyle(theme.text.opacity(0.5)).frame(maxWidth: .infinity, alignment: .trailing)
                            .accessibilityElement(children: .combine)
                        }
                        ForEach(agent.permissions) { PermissionCard(paseo: paseo, agentID: agent.id, permission: $0) }
                        if agent.isRunning, agent.permissions.isEmpty { Working() }
                        if let e = agent.lastError, agent.status == "error" { Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.red).textSelection(.enabled) }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .scrollIndicators(.automatic)
                .overlay { if log.rows.isEmpty, agent.permissions.isEmpty, !agent.isRunning { EmptyNote(symbol: "bubble.left", title: "No messages yet") } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Working: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Image(systemName: "ellipsis").symbolEffect(.variableColor.iterative, options: .repeat(.continuous), isActive: !still)
            .font(.system(size: 14, weight: .bold)).foregroundStyle(theme.accent).accessibilityLabel("Working")
    }
}

struct ChatRowView: View, Equatable {
    var row: ChatRow
    @Environment(\.theme) private var theme
    @State private var open = false
    nonisolated static func == (a: Self, b: Self) -> Bool { a.row == b.row }

    var body: some View {
        switch row.kind {
        case .user(let t):
            Text(t).font(.system(size: 12)).foregroundStyle(theme.text).textSelection(.enabled)
                .padding(.horizontal, 10).padding(.vertical, 6).card(theme.accent)
                .frame(maxWidth: 440, alignment: .trailing).frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant(let t):
            MarkdownText(text: t).equatable().frame(maxWidth: .infinity, alignment: .leading)
        case .reasoning(let t):
            fold("brain", "Thinking", .none) { Text(t).font(.system(size: 11)).foregroundStyle(theme.text.opacity(0.6)).textSelection(.enabled) }
        case .tool(let c):
            fold(c.symbol, c.title, c) { if !c.output.isEmpty { OutputText(text: c.output, diff: c.isDiff) } }
        case .todo(let items):
            VStack(alignment: .leading, spacing: 3) {
                Text("Tasks · \(items.count(where: \.done)) of \(items.count)").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.text.opacity(0.6))
                ForEach(Array(items.enumerated()), id: \.offset) { _, t in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: t.done ? "checkmark.circle.fill" : t.active ? "circle.dotted.circle" : "circle").font(.system(size: 10)).foregroundStyle(t.done ? .green : t.active ? theme.accent : theme.text.opacity(0.4))
                        Text(t.text).strikethrough(t.done).foregroundStyle(theme.text.opacity(t.done ? 0.5 : 0.9))
                    }
                    .font(.system(size: 11.5))
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading).card()
        case .error(let t):
            Label(t, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11.5)).foregroundStyle(.red).textSelection(.enabled)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading).card(.red)
        case .note(let t):
            Label(t, systemImage: "info.circle").font(.system(size: 11)).foregroundStyle(theme.text.opacity(0.6))
        case .compaction(let done):
            Text(done ? "Conversation summarised to save space" : "Summarising the conversation…").font(.system(size: 10.5)).foregroundStyle(theme.text.opacity(0.45)).frame(maxWidth: .infinity)
        }
    }

    private func fold<C: View>(_ symbol: String, _ title: String, _ call: ToolCall?, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: 10)).frame(width: 14)
                    Text(title).font(.system(size: 11, design: call?.kind == "shell" ? .monospaced : .default)).lineLimit(1).truncationMode(.middle)
                    if call?.status == "running" { ProgressView().controlSize(.mini) }
                    if call?.status == "failed" { Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(.red).accessibilityLabel("Failed") }
                    if call == nil || call?.output.isEmpty == false {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).opacity(0.6)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(theme.text.opacity(0.55))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(open ? "expanded" : "collapsed")")
            if open { content().padding(.leading, 20).transition(.opacity) }
        }
        .fluid(open)
    }
}

/// A read-only look at a provider's own subagent.
private struct SubagentChat: View {
    var paseo: PaseoStore
    var parent: String
    var subagent: AgentDetail.Subagent
    var close: () -> Void
    @State private var log = ChatLog()
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(subagent.title, systemImage: "person").font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                Spacer()
                Button("Back to agent", action: close).buttonStyle(PillButton())
            }
            .foregroundStyle(theme.text)
            if !log.loaded {
                Loading(title: "Loading…")
            } else if let e = log.error {
                EmptyNote(symbol: "exclamationmark.bubble", title: "Couldn't load this subagent", detail: e)
            } else {
                ScrollView { LazyVStack(alignment: .leading, spacing: 8) { ForEach(log.rows) { ChatRowView(row: $0).equatable() } }.padding(4) }
                    .defaultScrollAnchor(.bottom)
            }
        }
        .task(id: subagent.id) {
            do {
                var page = (try await paseo.call("fetchProviderSubagentTimeline", parent, subagent.id, ["direction": "tail", "limit": 80])).v as? [String: Any] ?? [:]
                page["reset"] = true
                log.apply(J(page))
            } catch { log.apply(J(["error": error.localizedDescription])) }
        }
    }
}

// MARK: - Permissions

struct PermissionCard: View {
    var paseo: PaseoStore
    var agentID: String
    var permission: PaseoPermission
    @Environment(\.theme) private var theme
    @State private var chosen: [Int: [String]] = [:]
    @State private var typed: [Int: String] = [:]
    @State private var busy = false

    private var answers: [String: String]? {
        var all = chosen
        for (i, t) in typed where !t.trimmingCharacters(in: .whitespaces).isEmpty {
            let multiple = permission.questions.first { $0.id == i }?.multiple == true
            all[i] = multiple ? (all[i] ?? []) + [t] : [t]
        }
        return permission.answers(all)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(permission.title, systemImage: permission.kind == "question" ? "questionmark.bubble.fill" : permission.kind == "plan" ? "list.bullet.clipboard.fill" : "hand.raised.fill")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange)
            if permission.kind == "plan" {
                MarkdownText(text: permission.detail).equatable()
            } else if !permission.detail.isEmpty {
                Text(permission.detail).font(.system(size: 11, design: permission.kind == "tool" ? .monospaced : .default)).foregroundStyle(theme.text.opacity(0.8)).lineLimit(8).textSelection(.enabled)
            }
            ForEach(permission.questions) { question($0) }
            HStack(spacing: 6) {
                Spacer()
                if permission.questions.isEmpty {
                    if permission.actions.isEmpty {
                        Button("Deny") { respond(false) }.buttonStyle(PillButton(tint: .red))
                        Button("Allow") { respond(true) }.buttonStyle(PillButton(tint: .green, prominent: true))
                    } else {
                        ForEach(permission.actions) { a in
                            Button(a.label) { respond(a.allows, a.id) }
                                .buttonStyle(PillButton(tint: a.danger || !a.allows ? .red : .green, prominent: a.allows && !a.danger))
                        }
                    }
                } else {
                    Button("Dismiss") { respond(false) }.buttonStyle(PillButton())
                    Button("Answer") { respond(true, answers: answers) }.buttonStyle(PillButton(tint: .green, prominent: true)).disabled(answers == nil)
                }
            }
            .disabled(busy)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(.orange)
        .transition(.scale(scale: 0.97).combined(with: .opacity))
    }

    private func question(_ q: PaseoPermission.Question) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(q.text).font(.system(size: 12)).foregroundStyle(theme.text)
            ForEach(q.options, id: \.self) { o in
                let on = chosen[q.id]?.contains(o) == true
                Button { pick(q, o, on) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: on ? (q.multiple ? "checkmark.square.fill" : "largecircle.fill.circle") : (q.multiple ? "square" : "circle")).font(.system(size: 11)).foregroundStyle(on ? theme.accent : theme.text.opacity(0.5))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(o).font(.system(size: 11.5))
                            if let d = q.details[o] { Text(d).font(.system(size: 10.5)).foregroundStyle(theme.text.opacity(0.55)) }
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(theme.text).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            TextField(q.options.isEmpty ? "Your answer" : "Something else", text: Binding(get: { typed[q.id] ?? "" }, set: { typed[q.id] = $0 }))
                .textFieldStyle(.plain).font(.system(size: 11.5)).padding(.horizontal, 8).frame(height: 22).card()
        }
    }

    private func pick(_ q: PaseoPermission.Question, _ o: String, _ on: Bool) {
        if q.multiple {
            if on { chosen[q.id]?.removeAll { $0 == o } } else { chosen[q.id, default: []].append(o) }
        } else {
            chosen[q.id] = [o]
            typed[q.id] = nil
        }
    }

    private func respond(_ allow: Bool, _ action: String? = nil, answers: [String: String]? = nil) {
        busy = true
        Task { await paseo.respond(agentID, permission, allow: allow, action: action, answers: answers); busy = false }
    }
}
