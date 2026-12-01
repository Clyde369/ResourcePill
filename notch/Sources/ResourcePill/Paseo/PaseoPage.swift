import SwiftUI

struct PaseoPage: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    @Namespace private var tabs

    private var paseo: PaseoStore { model.paseo }

    var body: some View {
        VStack(spacing: 8) {
            if !paseo.loaded, !paseo.connected {
                Disconnected(paseo: paseo)
            } else {
                switch paseo.screen {
                case .agent(let id): AgentDetail(model: model, id: id).id(id).transition(.push(from: .trailing))
                case .workspace(let id): WorkspaceDetail(model: model, id: id).id(id).transition(.push(from: .trailing))
                case .newAgent(let w): NewAgentView(model: model, workspaceID: w).transition(.push(from: .bottom))
                case nil:
                    bar
                    ProblemBar(paseo: paseo)
                    Group {
                        switch paseo.section {
                        case .overview: OverviewSection(paseo: paseo)
                        case .agents: AgentsSection(model: model)
                        case .workspaces: WorkspacesSection(model: model)
                        case .schedules: SchedulesSection(paseo: paseo)
                        case .usage: UsageSection(paseo: paseo)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .foregroundStyle(theme.text)
        .background { shortcuts }
        .fluid(paseo.screen)
        .fluid(paseo.section)
        .fluid(paseo.problem)
        .clipped()
    }

    private var bar: some View {
        HStack(spacing: 2) {
            ForEach(PaseoStore.Section.allCases, id: \.self) { s in
                Button { paseo.section = s } label: {
                    HStack(spacing: 4) {
                        Text(s.rawValue.capitalized)
                        if s == .agents, paseo.summary.needsPermission > 0 {
                            Text("\(paseo.summary.needsPermission)").font(.system(size: 9, weight: .bold).monospacedDigit()).padding(.horizontal, 4).background(.orange.opacity(0.3), in: .capsule)
                        }
                    }
                    .font(.system(size: 11.5, weight: paseo.section == s ? .semibold : .regular))
                    .padding(.horizontal, 10).frame(height: 24)
                    .background { if paseo.section == s { Capsule().fill(theme.text.opacity(0.12)).matchedGeometryEffect(id: "tab", in: tabs) } }
                    .foregroundStyle(theme.text.opacity(paseo.section == s ? 1 : 0.6))
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(paseo.section == s ? .isSelected : [])
            }
            Spacer(minLength: 4)
            if !paseo.connected {
                Label("Reconnecting", systemImage: "bolt.horizontal.circle").font(.system(size: 10.5)).foregroundStyle(.orange)
            }
            IconButton(symbol: "arrow.up.forward.app", label: "Open Paseo") { paseo.openInPaseo() }
            Button { paseo.screen = .newAgent(workspaceID: nil) } label: { Label("New agent", systemImage: "plus") }
                .buttonStyle(PillButton(prominent: true)).help("New agent (⌘N)")
        }
    }

    /// ⌘1–5 sections, ⌘N new agent.
    private var shortcuts: some View {
        ZStack {
            ForEach(Array(PaseoStore.Section.allCases.enumerated()), id: \.offset) { i, s in
                Button("") { paseo.screen = nil; paseo.section = s }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Button("") { paseo.screen = .newAgent(workspaceID: nil) }.keyboardShortcut("n", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

// MARK: - Overview

private struct OverviewSection: View {
    var paseo: PaseoStore
    @Environment(\.theme) private var theme

    var body: some View {
        let s = paseo.summary
        let needs = paseo.agents.filter { !$0.isAsk && ($0.state == .needsYou || $0.state == .error || ($0.state == .unread && !$0.isSubagent)) }.sorted { ($0.state.rawValue, $1.updatedAt) < ($1.state.rawValue, $0.updatedAt) }
        let running = paseo.agents.filter { !$0.isAsk && $0.isRunning && $0.permissions.isEmpty }
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                tile("Running", s.running, theme.accent)
                tile("Need you", s.needsPermission, .orange)
                tile("Finished, unread", s.needsAttention, .green)
                tile("Errors", s.errors, .red)
                tile("Done this hour", s.finishedRecently, theme.text)
            }
            if !paseo.loaded {
                Loading(title: "Loading agents…")
            } else if needs.isEmpty, running.isEmpty {
                EmptyNote(symbol: "checkmark.circle", title: "All quiet", detail: "Nothing is running and nothing needs you.")
            } else {
                HStack(alignment: .top, spacing: 8) {
                    column("Running now", running, "Nothing is running")
                    column("Needs you", needs, "Nothing needs you")
                }
            }
        }
    }

    private func tile(_ title: String, _ value: Int, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(value)").font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(value == 0 ? theme.text.opacity(0.35) : tint).contentTransition(.numericText())
            Text(title).font(.system(size: 10)).foregroundStyle(theme.text.opacity(0.55)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .fluid(value)
        .accessibilityElement(children: .combine)
    }

    private func column(_ title: String, _ list: [PaseoAgent], _ none: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.text.opacity(0.6))
                Text("\(list.count)").font(.system(size: 10).monospacedDigit()).foregroundStyle(theme.text.opacity(0.4))
            }
            .padding(.leading, 6)
            if list.isEmpty {
                Text(none).font(.system(size: 11)).foregroundStyle(theme.text.opacity(0.4)).padding(6)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(list) { a in
                            Button { paseo.open(agent: a.id) } label: { AgentRow(agent: a, selected: false, compact: true) }.buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AgentRow: View {
    var agent: PaseoAgent
    var selected: Bool
    var compact = false
    @Environment(\.theme) private var theme
    @State private var hover = false

    var body: some View {
        HStack(spacing: 7) {
            StateDot(state: agent.state)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    if agent.isSubagent { Image(systemName: "arrow.turn.down.right").font(.system(size: 8)).foregroundStyle(theme.text.opacity(0.4)).accessibilityLabel("Subagent") }
                    Text(agent.title).font(.system(size: 12, weight: agent.attention != nil ? .medium : .regular)).lineLimit(1)
                }
                Text(detail).font(.system(size: 10)).foregroundStyle(theme.text.opacity(0.5)).lineLimit(1)
            }
            Spacer(minLength: 4)
            Group {
                if agent.isRunning, let since = agent.turnStartedAt {
                    Text(since, style: .timer).foregroundStyle(theme.accent)
                } else if agent.updatedAt > .distantPast {
                    Text(agent.updatedAt, format: .relative(presentation: .named, unitsStyle: .narrow))
                }
            }
            .font(.system(size: 10).monospacedDigit()).foregroundStyle(theme.text.opacity(0.45)).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 6)
        .frame(height: 34)
        .background(theme.text.opacity(selected ? 0.12 : hover ? 0.06 : 0), in: .rect(cornerRadius: 8, style: .continuous))
        .contentShape(.rect)
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        if let p = agent.permissions.first { return p.title }
        if agent.state == .error, let e = agent.lastError { return e }
        return [compact ? agent.projectName : agent.provider, compact ? agent.branch : agent.model, compact ? nil : agent.branch].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Agents

private enum AgentFilter: String, CaseIterable, Identifiable {
    case main = "My agents", needs = "Needs you", running = "Running", unread = "Unread", all = "With subagents", ask = "Ask chats", archived = "Archived"
    var id: String { rawValue }
    func admits(_ a: PaseoAgent) -> Bool {
        switch self {
        case .main: !a.isAsk && !a.isSubagent
        case .needs: !a.isAsk && (a.state == .needsYou || a.state == .error)
        case .running: !a.isAsk && a.isRunning
        case .unread: !a.isAsk && a.attention != nil && !a.isSubagent
        case .all: !a.isAsk
        case .ask: a.isAsk
        case .archived: a.archived
        }
    }
}

private struct AgentsSection: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    @State private var search = ""
    @AppStorage("paseoFilter") private var filter = AgentFilter.main
    @State private var selected: String?
    @State private var archived: [PaseoAgent]?
    @FocusState private var focused: Bool

    private var paseo: PaseoStore { model.paseo }

    private var groups: [(name: String, agents: [PaseoAgent])] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let hits = (filter == .archived ? archived ?? [] : paseo.agents).filter { a in
            filter.admits(a) && (q.isEmpty || filter == .archived || [a.title, a.projectName, a.branch ?? "", a.provider, a.model ?? "", a.workspaceName ?? ""].contains { $0.localizedCaseInsensitiveContains(q) })
        }
        // Projects in order of their newest agent; inside, what needs you first.
        var order: [String] = [], by: [String: [PaseoAgent]] = [:]
        for a in hits {
            if by[a.projectName] == nil { order.append(a.projectName) }
            by[a.projectName, default: []].append(a)
        }
        return order.map { n in (n, by[n]!.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)) }
    }
    private func rank(_ a: PaseoAgent) -> Int { a.state.rawValue < PaseoAgent.State.unread.rawValue ? a.state.rawValue : 9 }

    var body: some View {
        let groups = groups
        let ids = groups.flatMap { $0.agents.map(\.id) }
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                SearchField(prompt: "Search agents", text: $search, focus: $focused)
                    .onKeyPress(.downArrow) { move(1, ids) }
                    .onKeyPress(.upArrow) { move(-1, ids) }
                    .onKeyPress(.return) { if let s = selected ?? ids.first { paseo.open(agent: s); show(s) }; return .handled }
                PillMenu(symbol: "line.3.horizontal.decrease", title: filter.rawValue) {
                    Picker("Show", selection: $filter) { ForEach(AgentFilter.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
                }
                Text("\(ids.count)").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(theme.text.opacity(0.45)).contentTransition(.numericText()).accessibilityLabel("\(ids.count) agents")
            }
            if filter == .archived ? archived == nil : !paseo.loaded {
                Loading(title: "Loading agents…")
            } else if ids.isEmpty {
                EmptyNote(symbol: "person.crop.circle.dashed", title: search.isEmpty ? "No agents here" : "No matches")
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(groups, id: \.name) { g in
                                Text(g.name).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.text.opacity(0.5)).padding(.leading, 6).padding(.top, 6).id("group-\(g.name)")
                                ForEach(g.agents) { a in
                                    Button { paseo.open(agent: a.id); show(a.id) } label: { AgentRow(agent: a, selected: a.id == selected) }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .onChange(of: selected) { _, s in if let s { scroll.scrollTo(s) } }
                }
            }
        }
        .holdsOpen(model, typing: focused)
        .background { Button("") { focused = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true) }
        .task(id: "\(filter.rawValue)\(filter == .archived ? search : "")") {
            guard filter == .archived else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            archived = await paseo.archived(search)
        }
    }

    private func show(_ id: String) { if paseo.agent(id)?.isAsk == true { model.tab = .ask } }

    private func move(_ step: Int, _ ids: [String]) -> KeyPress.Result {
        guard !ids.isEmpty else { return .handled }
        let at = selected.flatMap(ids.firstIndex(of:))
        selected = ids[max(0, min(ids.count - 1, at.map { $0 + step } ?? 0))]
        return .handled
    }
}

struct SearchField: View {
    var prompt: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(theme.text.opacity(0.5))
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 11.5)).focused(focus)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)) }.buttonStyle(.plain).foregroundStyle(theme.text.opacity(0.5)).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(theme.text.opacity(0.08), in: .capsule)
    }
}

// MARK: - Workspaces

private struct WorkspacesSection: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    @State private var search = ""
    @FocusState private var focused: Bool
    private var paseo: PaseoStore { model.paseo }

    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let hits = paseo.visibleWorkspaces.filter { w in q.isEmpty || [w.name, w.projectName, w.branch ?? "", w.pr?.title ?? ""].contains { $0.localizedCaseInsensitiveContains(q) } }
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                SearchField(prompt: "Search workspaces", text: $search, focus: $focused)
                Text("\(hits.count)").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(theme.text.opacity(0.45)).accessibilityLabel("\(hits.count) workspaces")
            }
            if hits.isEmpty {
                EmptyNote(symbol: "folder", title: q.isEmpty ? "No workspaces" : "No matches")
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(hits) { w in Button { paseo.screen = .workspace(w.id) } label: { WorkspaceRow(workspace: w) }.buttonStyle(.plain) }
                    }
                }
            }
        }
        .holdsOpen(model, typing: focused)
        .background { Button("") { focused = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true) }
    }
}

private struct WorkspaceRow: View {
    var workspace: PaseoWorkspace
    @Environment(\.theme) private var theme
    @State private var hover = false
    var body: some View {
        HStack(spacing: 7) {
            StateDot(state: workspace.state)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(workspace.name).font(.system(size: 12)).lineLimit(1)
                    if workspace.pinned { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(theme.text.opacity(0.5)).accessibilityLabel("Pinned") }
                }
                Text([workspace.projectName, workspace.branch].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 10)).foregroundStyle(theme.text.opacity(0.5)).lineLimit(1)
            }
            Spacer(minLength: 4)
            if workspace.scripts.contains(where: \.running) { Image(systemName: "play.circle.fill").font(.system(size: 10)).foregroundStyle(.green).accessibilityLabel("Script running") }
            DiffStat(additions: workspace.additions, deletions: workspace.deletions)
            if let pr = workspace.pr { PRBadge(pr: pr) }
        }
        .padding(.horizontal, 6)
        .frame(height: 34)
        .background(theme.text.opacity(hover ? 0.06 : 0), in: .rect(cornerRadius: 8, style: .continuous))
        .contentShape(.rect)
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
    }
}

extension PaseoWorkspace {
    var state: PaseoAgent.State {
        switch status {
        case "needs_input": .needsYou
        case "failed": .error
        case "running": .running
        case "attention": .unread
        default: .idle
        }
    }
}

private struct DiffStat: View {
    var additions, deletions: Int
    var body: some View {
        if additions + deletions > 0 {
            HStack(spacing: 3) {
                Text("+\(additions)").foregroundStyle(.green)
                Text("−\(deletions)").foregroundStyle(.red)
            }
            .font(.system(size: 10).monospacedDigit())
        }
    }
}

private struct PRBadge: View {
    var pr: PaseoWorkspace.PR
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: pr.state == "merged" ? "arrow.triangle.merge" : "arrow.triangle.pull")
            Text(pr.number.map { "#\($0)" } ?? "PR").monospacedDigit()
            switch pr.checks {
            case "success": Image(systemName: "checkmark").foregroundStyle(.green).accessibilityLabel("Checks passed")
            case "failure": Image(systemName: "xmark").foregroundStyle(.red).accessibilityLabel("Checks failed")
            case "pending": Image(systemName: "clock").foregroundStyle(.orange).accessibilityLabel("Checks running")
            default: EmptyView()
            }
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(pr.state == "merged" ? .purple : pr.state == "closed" ? .red : pr.draft ? theme.text.opacity(0.6) : .green)
        .padding(.horizontal, 6).frame(height: 18)
        .background(theme.text.opacity(0.08), in: .capsule)
    }
}

private struct WorkspaceDetail: View {
    var model: AppModel
    var id: String
    @Environment(\.theme) private var theme
    @State private var files: [J]?
    @State private var diffProblem: String?
    @State private var openFile: String?
    @State private var terminals: [J] = []
    @State private var output: (name: String, text: String)?
    @State private var confirmArchive = false
    private var paseo: PaseoStore { model.paseo }

    var body: some View {
        VStack(spacing: 6) {
            if let w = paseo.workspace(id) {
                header(w)
                if confirmArchive {
                    ConfirmBar(question: w.isWorktree ? "Archive this workspace? Paseo removes its worktree folder and stops its agents." : "Archive this workspace? Its agents are stopped; the folder stays.", verb: "Archive") { confirmArchive = false } confirm: {
                        Task { if await paseo.act({ try await paseo.call("archiveWorkspace", id) }) { paseo.screen = nil } else { confirmArchive = false } }
                    }
                }
                ProblemBar(paseo: paseo)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        status(w)
                        if !w.scripts.isEmpty { scripts(w) }
                        agents(w)
                        if w.isGit { changes }
                        if !terminals.isEmpty { terminalList }
                    }
                    .padding(.bottom, 4)
                }
            } else {
                HStack { IconButton(symbol: "chevron.left", label: "Back") { paseo.screen = nil }; Spacer() }
                EmptyNote(symbol: "archivebox", title: "This workspace is no longer here")
            }
        }
        .holdsOpen(model, typing: false)
        .fluid(confirmArchive)
        .fluid(openFile)
        .task(id: paseo.workspace(id).map { "\($0.additions)/\($0.deletions)" }) { await load() }
        .onExitCommand { paseo.screen = nil }
    }

    private func load() async {
        guard let w = paseo.workspace(id) else { return }
        if w.isGit {
            do { files = try await paseo.call("getCheckoutDiff", w.directory, ["mode": w.isWorktree ? "base" : "uncommitted"])["files"].list; diffProblem = nil } catch { diffProblem = error.localizedDescription }
        }
        terminals = (try? await paseo.call("listTerminals", w.directory))?["terminals"].list ?? []
    }

    private func header(_ w: PaseoWorkspace) -> some View {
        HStack(spacing: 6) {
            IconButton(symbol: "chevron.left", label: "Back") { paseo.screen = nil }
            VStack(alignment: .leading, spacing: 0) {
                Text(w.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Text(w.projectName).font(.system(size: 10.5)).foregroundStyle(theme.text.opacity(0.55)).lineLimit(1)
            }
            Spacer(minLength: 4)
            if w.status == "attention" || w.status == "failed" {
                IconButton(symbol: "checkmark.circle", label: "Mark as read") { act("clearWorkspaceAttention", id) }
            }
            IconButton(symbol: "folder", label: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: w.directory)]) }
            Button { paseo.screen = .newAgent(workspaceID: id) } label: { Label("New agent", systemImage: "plus") }.buttonStyle(PillButton(prominent: true))
            Menu {
                Button(w.pinned ? "Unpin" : "Pin") { act("setWorkspacePinned", id, !w.pinned) }
                Button("Mark as unread") { act("markWorkspaceUnread", id) }
                Divider()
                Button("Archive…", role: .destructive) { confirmArchive = true }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium)).frame(width: 24, height: 24).contentShape(.circle)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
        }
    }

    private func act(_ method: String, _ params: Any...) {
        let paseo = paseo
        Task { await paseo.act { try await paseo.call(method, with: params) } }
    }

    private func status(_ w: PaseoWorkspace) -> some View {
        HStack(spacing: 8) {
            if let b = w.branch { Label(b, systemImage: "arrow.triangle.branch").lineLimit(1) }
            DiffStat(additions: w.additions, deletions: w.deletions)
            if w.ahead > 0 { Label("\(w.ahead)", systemImage: "arrow.up").help("Commits not on the remote") }
            if w.behind > 0 { Label("\(w.behind)", systemImage: "arrow.down").help("Commits behind the remote") }
            if w.dirty { Text("Uncommitted changes").foregroundStyle(.orange) }
            Spacer(minLength: 4)
            if let pr = w.pr {
                Button { if let u = URL(string: pr.url) { NSWorkspace.shared.open(u) } } label: {
                    HStack(spacing: 5) { PRBadge(pr: pr); Text(pr.title).lineLimit(1).frame(maxWidth: 160, alignment: .leading) }
                }
                .buttonStyle(.plain).help("Open the pull request")
            }
        }
        .font(.system(size: 11)).foregroundStyle(theme.text.opacity(0.8))
        .padding(.horizontal, 10).padding(.vertical, 7).card()
    }

    private func title(_ t: String) -> some View { Text(t).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.text.opacity(0.5)).padding(.leading, 6) }

    private func scripts(_ w: PaseoWorkspace) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            title("Scripts")
            ForEach(w.scripts) { s in
                HStack(spacing: 7) {
                    Image(systemName: s.running ? "play.circle.fill" : "circle").font(.system(size: 10)).foregroundStyle(s.running ? .green : theme.text.opacity(0.35)).frame(width: 14)
                    Text(s.name).font(.system(size: 12))
                    if let e = s.exitCode, !s.running, e != 0 { Text("exited \(e)").font(.system(size: 10)).foregroundStyle(.red) }
                    Spacer()
                    if s.running, let u = s.url.flatMap(URL.init) { Button("Open") { NSWorkspace.shared.open(u) }.buttonStyle(PillButton()) }
                    Button(s.running ? "Stop" : "Start") { act(s.running ? "stopWorkspaceScript" : "startWorkspaceScriptWithStatus", id, s.name) }.buttonStyle(PillButton(tint: s.running ? .red : .green))
                }
                .padding(.horizontal, 6).frame(height: 28)
            }
        }
    }

    @ViewBuilder private func agents(_ w: PaseoWorkspace) -> some View {
        let mine = paseo.agents.filter { $0.workspaceID == id }
        if !mine.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                title("Agents")
                ForEach(mine.prefix(12)) { a in Button { paseo.open(agent: a.id) } label: { AgentRow(agent: a, selected: false) }.buttonStyle(.plain) }
            }
        }
    }

    @ViewBuilder private var changes: some View {
        VStack(alignment: .leading, spacing: 2) {
            title("Changes")
            if let diffProblem {
                Text(diffProblem).font(.system(size: 11)).foregroundStyle(.red).padding(.leading, 6)
            } else if let files {
                if files.isEmpty { Text("No changes").font(.system(size: 11)).foregroundStyle(theme.text.opacity(0.45)).padding(.leading, 6) }
                ForEach(Array(files.enumerated()), id: \.offset) { _, f in
                    let path = f["path"].str ?? "File"
                    Button { openFile = openFile == path ? nil : path } label: {
                        HStack(spacing: 6) {
                            Image(systemName: f["isNew"].bool ? "plus.square" : f["isDeleted"].bool ? "minus.square" : "doc").font(.system(size: 10)).frame(width: 14)
                            Text(path).font(.system(size: 11)).lineLimit(1).truncationMode(.head)
                            Spacer(minLength: 4)
                            DiffStat(additions: f["additions"].int ?? 0, deletions: f["deletions"].int ?? 0)
                        }
                        .padding(.horizontal, 6).frame(height: 22).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if openFile == path {
                        OutputText(text: f["lines"].list.map { l in (["add": "+", "remove": "-"][l["type"].str ?? ""] ?? " ") + (l["text"].str ?? "") }.joined(separator: "\n"), diff: true)
                    }
                }
            } else {
                ProgressView().controlSize(.mini).padding(.leading, 6)
            }
        }
    }

    private var terminalList: some View {
        VStack(alignment: .leading, spacing: 2) {
            title("Terminals")
            ForEach(Array(terminals.enumerated()), id: \.offset) { _, t in
                let name = t["title"].str ?? t["name"].str ?? "Terminal"
                Button {
                    Task {
                        guard let tid = t["id"].str, let r = try? await paseo.call("captureTerminal", tid, ["stripAnsi": true, "start": -60]) else { return }
                        output = output?.name == name ? nil : (name, r["lines"].list.compactMap(\.str).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                } label: {
                    Label(name, systemImage: "terminal").font(.system(size: 11)).padding(.horizontal, 6).frame(height: 22).contentShape(.rect)
                }
                .buttonStyle(.plain)
                if let output, output.name == name { OutputText(text: output.text.isEmpty ? "No output yet" : output.text) }
            }
        }
    }
}

// MARK: - Schedules

private struct SchedulesSection: View {
    var paseo: PaseoStore
    @Environment(\.theme) private var theme
    var body: some View {
        Group {
            if let list = paseo.schedules {
                if list.isEmpty {
                    VStack(spacing: 10) {
                        EmptyNote(symbol: "calendar.badge.clock", title: "No schedules", detail: "Start a new agent and choose when it should repeat.").fixedSize()
                        Button("New agent") { paseo.screen = .newAgent(workspaceID: nil) }.buttonStyle(PillButton(prominent: true))
                    }
                } else {
                    ScrollView { LazyVStack(spacing: 4) { ForEach(list) { row($0) } } }
                }
            } else {
                Loading(title: "Loading schedules…")
            }
        }
        .task(id: paseo.connected) { if paseo.connected { await paseo.loadSchedules() } }
    }

    private func row(_ s: PaseoSchedule) -> some View {
        HStack(spacing: 8) {
            Image(systemName: s.status == "active" ? "clock.fill" : s.status == "paused" ? "pause.circle" : "checkmark.circle").foregroundStyle(s.status == "active" ? theme.accent : theme.text.opacity(0.4)).accessibilityLabel(s.status.capitalized)
            VStack(alignment: .leading, spacing: 0) {
                Text(s.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                HStack(spacing: 4) {
                    Text([s.cadence, s.target].filter { !$0.isEmpty }.joined(separator: " · ")).lineLimit(1)
                    if s.status == "active", let n = s.nextRun { Text("· next \(n.formatted(.relative(presentation: .named)))").lineLimit(1) }
                }
                .font(.system(size: 10)).foregroundStyle(theme.text.opacity(0.5))
            }
            Spacer(minLength: 4)
            Button("Run once") { Task { await paseo.runSchedule(s.id) } }.buttonStyle(PillButton())
            if s.status != "completed" {
                Button(s.status == "active" ? "Pause" : "Resume") { Task { await paseo.setSchedule(s.id, paused: s.status == "active") } }.buttonStyle(PillButton(prominent: s.status != "active"))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7).card()
    }
}

// MARK: - Usage

private struct UsageSection: View {
    var paseo: PaseoStore
    @Environment(\.theme) private var theme
    @State private var refreshing = false
    var body: some View {
        Group {
            if let list = paseo.usage {
                if list.isEmpty {
                    EmptyNote(symbol: "chart.bar", title: "No subscriptions to show")
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) { ForEach(list) { card($0) } }
                        Button(refreshing ? "Refreshing…" : "Refresh") {
                            refreshing = true
                            Task { await paseo.loadUsage(force: true); refreshing = false }
                        }
                        .buttonStyle(PillButton()).disabled(refreshing).padding(.top, 4)
                    }
                }
            } else {
                Loading(title: "Reading subscription limits…")
            }
        }
        .task(id: paseo.connected) { if paseo.connected { await paseo.loadUsage() } }
    }

    private func card(_ u: PaseoUsage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(u.name).font(.system(size: 12, weight: .semibold))
                Spacer()
                if let p = u.plan { Text(p).font(.system(size: 10)).foregroundStyle(theme.text.opacity(0.55)).lineLimit(1) }
            }
            if let p = u.problem { Label(p, systemImage: "exclamationmark.circle").font(.system(size: 10.5)).foregroundStyle(.orange).lineLimit(3) }
            ForEach(u.windows) { w in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(w.label).lineLimit(1)
                        Spacer(minLength: 2)
                        if let r = w.resets, r > .now { Text("resets \(r.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)))").foregroundStyle(theme.text.opacity(0.45)).lineLimit(1) }
                        Text("\(Int(w.used * 100))%").monospacedDigit().contentTransition(.numericText())
                    }
                    .font(.system(size: 10.5))
                    Capsule().fill(theme.text.opacity(0.1)).frame(height: 4)
                        .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(w.used > 0.9 || w.tone == "danger" ? .red : w.used > 0.75 || w.tone == "warning" ? .orange : theme.accent).frame(width: max(4, g.size.width * w.used)) } }
                }
                .fluid(w.used)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(w.label), \(Int(w.used * 100)) percent used")
            }
            ForEach(u.lines) { l in
                HStack { Text(l.label).foregroundStyle(theme.text.opacity(0.55)); Spacer(); Text(l.value).monospacedDigit() }.font(.system(size: 10.5)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }
}
