import SwiftUI

struct NewAgentView: View {
    var model: AppModel
    var workspaceID: String?
    @Environment(\.theme) private var theme
    @State private var draft = PaseoStore.Draft()
    @State private var profile: String?
    @State private var repeats = Repeat.never
    @State private var busy = false
    @State private var search = ""
    @State private var choosing = false
    @FocusState private var focused: Bool
    @FocusState private var searching: Bool

    enum Repeat: String, CaseIterable, Identifiable {
        case never = "Once, now", hourly = "Every hour", daily = "Daily at 9:00", weekdays = "Weekdays at 9:00"
        var id: String { rawValue }
        var cadence: [String: Any]? {
            switch self {
            case .never: nil
            case .hourly: ["type": "every", "everyMs": 3_600_000]
            case .daily: ["type": "cron", "expression": "0 9 * * *", "timezone": TimeZone.current.identifier]
            case .weekdays: ["type": "cron", "expression": "0 9 * * 1-5", "timezone": TimeZone.current.identifier]
            }
        }
    }

    private var paseo: PaseoStore { model.paseo }
    private var workspace: PaseoWorkspace? { paseo.workspace(draft.workspaceID) }
    private var provider: PaseoProvider? { paseo.provider(draft.provider) }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                IconButton(symbol: "chevron.left", label: "Back") { paseo.screen = nil }
                Text("New agent").font(.system(size: 13, weight: .semibold))
                Spacer()
                PillMenu(symbol: "clock", title: repeats.rawValue) {
                    Picker("When", selection: $repeats) { ForEach(Repeat.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
                }
            }
            ProblemBar(paseo: paseo)
            HStack(spacing: 6) {
                Button { choosing.toggle(); searching = choosing } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                        Text(workspace.map { "\($0.projectName) · \($0.name)" } ?? "Choose a workspace").frame(maxWidth: 220, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.6)
                    }
                }
                .buttonStyle(PillButton(prominent: choosing))
                if workspace?.isGit == true {
                    Toggle("New worktree", isOn: $draft.newWorktree).toggleStyle(.checkbox).font(.system(size: 11)).help("Work in a fresh copy on its own branch")
                }
                Spacer(minLength: 0)
                if !paseo.profiles.isEmpty {
                    PillMenu(symbol: "person.crop.square", title: paseo.profiles.first { $0.id == profile }?.name ?? "Profile") {
                        Button("No profile") { profile = nil }
                        Divider()
                        ForEach(paseo.profiles) { p in Button(p.name) { use(p) } }
                    }
                }
            }
            if choosing { chooser } else { prompt }
        }
        .holdsOpen(model, typing: focused || searching)
        .fluid(choosing)
        .fluid(workspace?.isGit)
        .onAppear(perform: prepare)
        .onChange(of: draft.prompt) { _, p in paseo.newPrompt = p }
        .onChange(of: paseo.providers) { if draft.model == nil { pick(draft.provider) } }
        .onExitCommand { if choosing { choosing = false } else { paseo.screen = nil } }
    }

    private var prompt: some View {
        VStack(spacing: 6) {
            TextField("What should it do?", text: $draft.prompt, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(3...9).focused($focused)
                .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).card()
                .contentShape(.rect).onTapGesture { focused = true }
            HStack(spacing: 6) {
                PillMenu(symbol: "cpu", title: provider?.label ?? draft.provider.capitalized) { ForEach(paseo.providers) { p in Button(p.label) { pick(p.id); profile = nil } } }
                if let p = provider {
                    PillMenu(title: p.model(draft.model)?.label ?? "Model") { ForEach(p.models) { m in Button(m.label) { draft.model = m.id; draft.thinking = m.defaultThinking } } }
                    if let t = p.model(draft.model)?.thinking, !t.isEmpty {
                        PillMenu(symbol: "brain", title: t.first { $0.id == draft.thinking }?.label ?? "Thinking") { ForEach(t) { o in Button(o.label) { draft.thinking = o.id } } }
                    }
                    if !p.modes.isEmpty {
                        PillMenu(symbol: "shield", title: p.modes.first { $0.id == draft.mode }?.label ?? "Mode") { ForEach(p.modes) { o in Button(o.label) { draft.mode = o.id } } }
                    }
                }
                Spacer(minLength: 4)
                Button(action: submit) {
                    if busy { ProgressView().controlSize(.mini) } else { Text(repeats == .never ? "Start" : "Schedule") }
                }
                .buttonStyle(PillButton(prominent: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(busy || workspace == nil || draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("⌘Return")
            }
        }
    }

    private var chooser: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let hits = paseo.visibleWorkspaces.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || $0.projectName.localizedCaseInsensitiveContains(q) || $0.branch?.localizedCaseInsensitiveContains(q) == true }
        return VStack(spacing: 4) {
            SearchField(prompt: "Find a project or workspace", text: $search, focus: $searching)
                .onKeyPress(.return) { if let w = hits.first { choose(w) }; return .handled }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(hits) { w in
                        Button { choose(w) } label: {
                            HStack {
                                Text(w.name).lineLimit(1)
                                Spacer()
                                Text([w.projectName, w.branch].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(theme.text.opacity(0.5)).lineLimit(1)
                                if w.id == draft.workspaceID { Image(systemName: "checkmark").foregroundStyle(theme.accent) }
                            }
                            .font(.system(size: 11.5)).padding(.horizontal, 8).frame(height: 24).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .transition(.opacity)
    }

    private func choose(_ w: PaseoWorkspace) {
        draft.workspaceID = w.id
        if !w.isGit { draft.newWorktree = false }
        choosing = false
        focused = true
    }

    private func prepare() {
        draft.prompt = paseo.newPrompt
        draft.workspaceID = workspaceID ?? paseo.visibleWorkspaces.first?.id
        pick(paseo.provider("claude")?.id ?? paseo.providers.first?.id ?? "claude")
        focused = true
    }

    private func pick(_ id: String) {
        draft.provider = id
        let p = paseo.provider(id)
        draft.model = p?.defaultModel?.id
        draft.thinking = p?.defaultModel?.defaultThinking
        draft.mode = p?.defaultMode ?? p?.modes.first?.id
    }

    private func use(_ p: PaseoProfile) {
        pick(p.provider)
        profile = p.id
        if let m = p.model { draft.model = m; draft.thinking = provider?.model(m)?.defaultThinking }
        if let t = p.thinking { draft.thinking = t }
        if let m = p.mode { draft.mode = m }
    }

    private func submit() {
        guard !busy else { return }
        busy = true
        let d = draft, cadence = repeats.cadence, paseo = paseo
        Task {
            var made: String?
            let ok = await paseo.act {
                if let cadence { try await paseo.schedule(d, cadence: cadence) } else { made = try await paseo.create(d) }
            }
            busy = false
            guard ok else { return }
            paseo.newPrompt = ""
            if let made { paseo.screen = .agent(made) } else { paseo.section = .schedules; paseo.screen = nil }
        }
    }
}
