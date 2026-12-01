import AppKit
import Observation
import SwiftUI

/// Everything Paseo, live. The Home page uses `summary` and `connected`.
@MainActor @Observable final class PaseoStore {
    enum Status: Equatable {
        case connecting, connected, notInstalled, notRunning, failed(String)
    }
    enum Section: String, CaseIterable { case overview, agents, workspaces, schedules, usage }
    enum Screen: Equatable { case agent(String), workspace(String), newAgent(workspaceID: String?) }

    private(set) var status = Status.connecting
    var connected: Bool { status == .connected }
    private(set) var summary = PaseoSummary()
    /// Newest first, Ask chats included.
    private(set) var agents: [PaseoAgent] = []
    private(set) var workspaces: [PaseoWorkspace] = []
    private(set) var loaded = false
    private(set) var schedules: [PaseoSchedule]?
    private(set) var usage: [PaseoUsage]?
    private(set) var providers: [PaseoProvider] = []
    private(set) var profiles: [PaseoProfile] = []
    private(set) var canQueue = false

    // Where the Paseo page is; kept here so closing the notch or an alert never loses your place.
    var section = Section.overview
    var screen: Screen?
    /// The last thing that went wrong when you asked Paseo to do something.
    var problem: String?

    /// Views that are keeping the notch open.
    @ObservationIgnored var holders: Set<UUID> = []

    // The Ask page.
    var askChatID: String?
    /// Unsent text, kept here because pages go away when the notch closes.
    var askText = ""
    var drafts: [String: String] = [:]
    var newPrompt = ""
    var askVisible = false

    private var byID: [String: PaseoAgent] = [:]
    private var spaces: [String: PaseoWorkspace] = [:]
    @ObservationIgnored private var chats: [String: Chat] = [:]
    @ObservationIgnored private var alerts = PaseoAlerts()
    @ObservationIgnored private var shown: [String: UUID] = [:] // permission id -> its sticky alert
    @ObservationIgnored private var bridge: PaseoBridge?
    @ObservationIgnored private var restart: Task<Void, Never>?
    @ObservationIgnored private var delay = 1.0
    @ObservationIgnored private var serverID: String?
    @ObservationIgnored private var running = false
    /// Answers calls in snapshots and checks; nothing is launched then.
    @ObservationIgnored var fake: ((String, [Any]) -> J)?

    // MARK: Bridge

    func start() {
        guard fake == nil, !running else { return }
        running = true
        launch()
    }

    func stop() {
        guard running else { return }
        running = false
        restart?.cancel()
        bridge?.stop()
        bridge = nil
        status = .connecting
    }

    /// Milliseconds that list changes are gathered for.
    @ObservationIgnored var batch = 120 {
        didSet {
            guard batch != oldValue, running, bridge != nil else { return }
            stop()
            start()
        }
    }
    /// An answer is on its way: not the moment to disconnect.
    var answering: Bool { agents.contains { $0.isAsk && $0.isRunning } }

    /// The bridge's process, for checks.
    var bridgePID: Int32? { bridge?.pid }

    private func launch() {
        guard running else { return }
        guard PaseoBridge.isInstalled else { status = .notInstalled; return relaunch(after: 60) }
        guard let script = PaseoBridge.script else { status = .failed("The Paseo bridge is missing from this app"); return }
        let b = PaseoBridge()
        bridge = b
        b.onEvent = { [weak self] in self?.handle($0, $1) }
        b.onExit = { [weak self, weak b] in
            guard let self, self.bridge === b else { return }
            self.bridge = nil
            if self.connected { self.status = .connecting }
            self.relaunch(after: self.delay)
            self.delay = min(self.delay * 2, 60)
        }
        do {
            try b.start(script: script, batch: batch)
            send("subscribe", "agents")
            send("subscribe", "workspaces")
            for c in chats.values where c.watchers > 0 { send("subscribe", "timeline:\(c.agentID)") }
        } catch {
            bridge = nil
            status = .failed("Couldn't start the Paseo bridge")
            relaunch(after: delay)
            delay = min(delay * 2, 60)
        }
    }

    private func relaunch(after seconds: Double) {
        restart?.cancel()
        guard running else { return }
        restart = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.launch() }
        }
    }

    @discardableResult func call(_ method: String, _ params: Any...) async throws -> J { try await call(method, with: params) }

    @discardableResult func call(_ method: String, with params: [Any]) async throws -> J {
        if let fake { return fake(method, params) }
        guard let bridge else { throw PaseoError(text: "Paseo isn't connected") }
        return try await bridge.call(method, params)
    }

    /// Asks without waiting; a failure shows in the page.
    private func send(_ method: String, _ params: Any...) {
        Task { _ = try? await call(method, with: params) }
    }

    /// Runs an action and shows its failure in the page. Returns whether it worked.
    @discardableResult func act(_ work: @escaping () async throws -> Void) async -> Bool {
        problem = nil
        do { try await work(); return true } catch { problem = error.localizedDescription; return false }
    }

    func handle(_ event: String, _ data: J) {
        switch event {
        case "connection": connection(data)
        case "agents":
            merge(data, into: &byID) { PaseoAgent($0, previous: $1) }
            loaded = true
            agentsChanged()
        case "workspaces":
            merge(data, into: &spaces) { j, _ in PaseoWorkspace(j) }
            workspaces = spaces.values.sorted { ($0.pinned ? 1 : 0, $0.activityAt) > ($1.pinned ? 1 : 0, $1.activityAt) }
        case "timeline":
            if let id = data["agentId"].str { chats[id]?.apply(data) }
        default: break
        }
    }

    private func merge<T>(_ data: J, into all: inout [String: T], make: (J, T?) -> T?) {
        let old = all
        if data["reset"].bool { all = [:] }
        for j in data["upsert"].list {
            if let id = j["id"].str, let value = make(j, old[id]) { all[id] = value }
        }
        for id in data["remove"].list.compactMap(\.str) { all[id] = nil }
    }

    private func connection(_ d: J) {
        switch d["status"].str {
        case "connected":
            delay = 1
            status = .connected
            serverID = d["serverId"].str
            canQueue = d["canQueue"].bool
            Task { await loadProviders() }
        case "notInstalled": status = .notInstalled
        case "notRunning": status = .notRunning
        case "error": status = .failed(d["message"].str ?? "Couldn't connect to Paseo")
        default: status = .connecting
        }
    }

    private func agentsChanged() {
        agents = byID.values.filter { !$0.archived }.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
        let s = PaseoSummary(agents)
        if s != summary { summary = s }
        for e in alerts.ingest(byID.values) { announce(e) }
        // A request that has been answered, here or anywhere else, no longer needs its alert.
        if !shown.isEmpty {
            let open = Set(agents.flatMap { a in a.permissions.map { "\(a.id)|\($0.id)" } })
            for (key, alert) in shown where !open.contains(key) {
                AlertCenter.shared.clear(alert)
                shown[key] = nil
            }
        }
    }

    private func announce(_ e: PaseoAlerts.Event) {
        guard let a = byID[e.agentID] else { return }
        if a.isAsk, askVisible, askChatID == a.id { return }
        let tab: NotchTab = a.isAsk ? .ask : .paseo
        switch e.kind {
        case .finished:
            post(NotchAlert(symbol: "checkmark.circle.fill", tint: .green, title: a.isAsk ? "Answer ready" : "Agent finished", detail: a.title, tab: tab), a)
        case .error:
            post(NotchAlert(symbol: "exclamationmark.triangle.fill", tint: .red, title: "Agent stopped with an error", detail: a.title, tab: tab), a)
        case .permission:
            // Many are settled at once by the provider's own reviewer; only ones that stay are worth interrupting for.
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                guard let now = byID[e.agentID], let p = now.permissions.first(where: { $0.id == e.key }) else { return }
                let alert = NotchAlert(symbol: p.kind == "question" ? "questionmark.bubble.fill" : "hand.raised.fill", tint: .orange,
                                       title: p.kind == "question" ? "Agent has a question" : "Agent needs permission", detail: now.title, tab: tab, sticky: true)
                shown["\(now.id)|\(p.id)"] = alert.id
                post(alert, now)
            }
        }
    }

    private func post(_ alert: NotchAlert, _ a: PaseoAgent) {
        guard alert.sticky || UserDefaults.standard.object(forKey: "agentAlerts") as? Bool ?? true else { return }
        if a.isAsk { askChatID = a.id }
        AlertCenter.shared.post(alert)
    }

    // MARK: Lookups

    func agent(_ id: String?) -> PaseoAgent? { id.flatMap { byID[$0] } }
    func workspace(_ id: String?) -> PaseoWorkspace? { id.flatMap { spaces[$0] } }
    func provider(_ id: String?) -> PaseoProvider? { providers.first { $0.id == id } }
    func subagents(of id: String) -> [PaseoAgent] { agents.filter { $0.parentID == id } }
    var visibleWorkspaces: [PaseoWorkspace] { workspaces.filter { $0.directory != Self.askFolder.path } }

    /// A conversation, created on first use. `watch` it while it is on screen.
    func chat(_ id: String) -> Chat {
        if let c = chats[id] { return c }
        let c = Chat(id)
        chats[id] = c
        return c
    }

    func watch(_ id: String) {
        let c = chat(id)
        c.watchers += 1
        if c.watchers == 1 { send("subscribe", "timeline:\(id)") }
    }

    func unwatch(_ id: String) {
        guard let c = chats[id] else { return }
        c.watchers -= 1
        if c.watchers <= 0 {
            c.watchers = 0
            send("unsubscribe", "timeline:\(id)")
            // Nothing keeps the long ones in memory; opening again loads the latest page.
            if c.queued.isEmpty { chats[id] = nil }
        }
    }

    func loadOlder(_ chat: Chat) async {
        guard let epoch = chat.log.epoch, let seq = chat.log.startSeq, chat.log.hasOlder else { return }
        let query: [String: Any] = ["direction": "before", "cursor": ["epoch": epoch, "seq": seq], "limit": 60, "projection": "projected", "wholeTurns": true]
        if let page = try? await call("fetchAgentTimeline", chat.agentID, query) { chat.log.prepend(page) }
    }

    // MARK: Loading

    func loadProviders() async {
        if let r = try? await call("getProvidersSnapshot", [String: Any]()) { providers = r.list.compactMap(PaseoProvider.init) }
        if let r = try? await call("agentProfiles") { profiles = r.list.compactMap(PaseoProfile.init) }
    }

    func loadSchedules() async {
        do { schedules = try await call("scheduleList")["schedules"].list.compactMap(PaseoSchedule.init) } catch { if schedules == nil { problem = error.localizedDescription } }
    }

    func loadUsage(force: Bool = false) async {
        do {
            let r = try await call("listUsageReports", ["forceRefresh": force])
            usage = r["reports"].list.compactMap(PaseoUsage.init)
        } catch { if usage == nil { problem = error.localizedDescription } }
    }

    /// Archived agents matching `query`, newest first.
    func archived(_ query: String) async -> [PaseoAgent] {
        var options: [String: Any] = ["page": ["limit": 60]]
        if !query.isEmpty { options["search"] = query }
        options["filter"] = ["includeArchived": true]
        guard let r = try? await call("fetchAgentHistory", options) else { return [] }
        return r["entries"].list.compactMap { PaseoAgent($0) }.filter(\.archived)
    }

    // MARK: Acting

    /// How a message reaches an agent that is already working.
    enum Delivery: String, CaseIterable, Identifiable {
        case queue, steer, interrupt
        var id: String { rawValue }
        var label: String { switch self { case .queue: "Queue"; case .steer: "Steer"; case .interrupt: "Interrupt" } }
        var detail: String {
            switch self {
            case .queue: "Wait until the current turn ends"
            case .steer: "Add to the current turn"
            case .interrupt: "Stop the current turn and start on this"
            }
        }
    }

    func message(_ id: String, _ text: String, delivery: Delivery) async -> Bool {
        await act { [self] in
            var options: [String: Any] = ["messageId": UUID().uuidString]
            if agent(id)?.isRunning == true { options["activeTurnBehavior"] = (delivery == .queue && !canQueue ? .steer : delivery).rawValue }
            let r = try await call("sendAgentMessage", id, text, options)
            if r["deliveryStatus"].str == "queued" { chat(id).hold(text) }
        }
    }

    func cancel(_ id: String) async { await act { [self] in try await call("cancelAgent", id) } }
    func markRead(_ id: String) async { await act { [self] in try await call("clearAgentAttention", id) } }
    func rename(_ id: String, _ name: String) async { await act { [self] in try await call("updateAgent", id, ["name": name]) } }
    func archive(_ id: String) async -> Bool { await act { [self] in try await call("archiveAgent", id) } }
    func setMode(_ id: String, _ mode: String) async { await act { [self] in try await call("setAgentMode", id, mode) } }
    func setModel(_ id: String, _ model: String) async { await act { [self] in try await call("setAgentModel", id, model) } }
    func setThinking(_ id: String, _ option: String) async { await act { [self] in try await call("setAgentThinkingOption", id, option) } }

    func respond(_ agentID: String, _ p: PaseoPermission, allow: Bool, action: String? = nil, answers: [String: String]? = nil) async {
        await act { [self] in
            var r: [String: Any] = ["behavior": allow ? "allow" : "deny"]
            if let action { r["selectedActionId"] = action }
            if let answers { r["updatedInput"] = ["answers": answers] }
            try await call("respondToPermissionAndWait", agentID, p.id, r)
        }
    }

    struct Draft {
        var provider = "claude"
        var model, mode, thinking: String?
        var prompt = ""
        /// An existing workspace, or a project to make one in.
        var workspaceID: String?
        var newWorktree = false
    }

    /// Starts an agent and returns its id.
    func create(_ d: Draft) async throws -> String {
        guard let w = workspace(d.workspaceID) else { throw PaseoError(text: "Choose a workspace first") }
        var config: [String: Any] = ["provider": d.provider, "cwd": d.newWorktree ? w.root : w.directory]
        if let m = d.model { config["model"] = m }
        if let m = d.mode { config["modeId"] = m }
        if let t = d.thinking { config["thinkingOptionId"] = t }
        var agent: [String: Any] = ["config": config, "labels": [String: String]()]
        if !d.prompt.isEmpty { agent["initialPrompt"] = d.prompt }
        let key = UUID().uuidString
        if d.newWorktree {
            let r = try await call("createWorkspace", ["source": ["kind": "worktree", "cwd": w.root, "projectId": w.projectID, "action": "branch-off"], "agent": agent, "idempotencyKey": key, "firstAgentContext": ["prompt": d.prompt]])
            if let e = r["error"].str { throw PaseoError(text: e) }
            guard let id = r["agent"]["id"].str else { throw PaseoError(text: "The worktree was made, but its agent didn't start") }
            return id
        }
        agent["workspaceId"] = w.id
        agent["idempotencyKey"] = key
        guard let id = try await call("createAgent", agent)["id"].str else { throw PaseoError(text: "The agent didn't start") }
        return id
    }

    func schedule(_ d: Draft, cadence: [String: Any]) async throws {
        guard let w = workspace(d.workspaceID) else { throw PaseoError(text: "Choose a workspace first") }
        var config: [String: Any] = ["provider": d.provider, "cwd": d.newWorktree ? w.root : w.directory, "isolation": d.newWorktree ? "worktree" : "local"]
        if let m = d.model { config["model"] = m }
        if let m = d.mode { config["modeId"] = m }
        if let t = d.thinking { config["thinkingOptionId"] = t }
        try await call("scheduleCreate", ["prompt": d.prompt, "cadence": cadence, "target": ["type": "new-agent", "config": config]])
        await loadSchedules()
    }

    func runSchedule(_ id: String) async { await act { [self] in try await call("scheduleRunOnce", ["id": id]) }; await loadSchedules() }
    func setSchedule(_ id: String, paused: Bool) async { await act { [self] in try await call(paused ? "schedulePause" : "scheduleResume", ["id": id]) }; await loadSchedules() }

    func openInPaseo(_ id: String? = nil) {
        if let id, let serverID, let url = URL(string: "paseo://h/\(serverID)/agent/\(id)"), NSWorkspace.shared.open(url) { return }
        NSWorkspace.shared.openApplication(at: PaseoBridge.app, configuration: .init())
    }

    func open(agent id: String) {
        problem = nil
        if agent(id)?.isAsk == true { askChatID = id } else { screen = .agent(id) }
    }

    // MARK: Ask

    /// Ask chats live in their own empty folder, so there is nothing to read or change.
    static let askFolder = URL.applicationSupportDirectory.appending(path: "ResourcePill/ask", directoryHint: .notDirectory)
    static let askLabel = "resourcepill.ask"
    var askChats: [PaseoAgent] { agents.filter(\.isAsk) }

    /// Starts a chat on the user's own subscription, held to reading only.
    func ask(_ text: String, provider id: String, model: String?) async -> Bool {
        await act { [self] in
            guard let p = provider(id) else { throw PaseoError(text: "\(id == "codex" ? "GPT" : "Claude") isn't set up in Paseo") }
            try FileManager.default.createDirectory(at: Self.askFolder, withIntermediateDirectories: true)
            var config: [String: Any] = ["provider": p.id, "cwd": Self.askFolder.path, "title": String(text.prefix(60)),
                                         "systemPrompt": "You are answering quick questions in a small chat window. Answer directly and briefly, in Markdown. Do not change files, and do not write a plan unless asked for one."]
            if let m = model ?? p.defaultModel?.id { config["model"] = m }
            if p.id == "codex" {
                // Codex lists no read-only mode; its own sandbox setting, which wins over any mode, gives the same.
                config["providerOptions"] = ["sandbox_mode": "read-only", "approval_policy": "never"]
                if p.modes.contains(where: { $0.id == "auto" }) { config["modeId"] = "auto" }
            } else {
                guard let m = p.readOnlyMode else { throw PaseoError(text: "\(p.label) has no read-only mode, so Ask won't start it") }
                config["modeId"] = m
            }
            let r = try await call("createAgent", ["config": config, "workspaceId": try await askWorkspace(), "labels": [Self.askLabel: "1"], "initialPrompt": text, "idempotencyKey": UUID().uuidString])
            guard let a = r["id"].str else { throw PaseoError(text: "The chat didn't start") }
            if byID[a] == nil, let agent = PaseoAgent(r) { byID[a] = agent; agentsChanged() }
            askChatID = a
        }
    }

    private func askWorkspace() async throws -> String {
        if let w = workspaces.first(where: { $0.directory == Self.askFolder.path }) { return w.id }
        let r = try await call("createWorkspace", ["source": ["kind": "directory", "path": Self.askFolder.path], "title": "Ask"])
        guard let id = r["workspace"]["id"].str else { throw PaseoError(text: r["error"].str ?? "Couldn't prepare the chat folder") }
        return id
    }
}
