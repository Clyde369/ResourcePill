import Foundation
import Observation

struct PaseoAgent: Identifiable, Equatable {
    enum State: Int { case needsYou, error, running, starting, unread, idle, closed }

    var id: String
    var provider = ""
    var cwd = ""
    var workspaceID: String?
    var model: String?
    var thinking: String?
    var mode: String?
    var status = "closed"
    var title = "Untitled agent"
    var createdAt = Date.distantPast
    var updatedAt = Date.distantPast
    var turnStartedAt: Date?
    var attention: String?
    var attentionAt: Date?
    var archived = false
    var lastError: String?
    var permissions: [PaseoPermission] = []
    var parentID: String?
    var isAsk = false
    var backgroundWork = 0
    var contextUsed: Double?
    var project: String?
    var workspaceName: String?
    var branch: String?

    /// `previous` fills in the placement, which Paseo leaves out of some updates.
    init?(_ j: J, previous: PaseoAgent? = nil) {
        guard let id = j["id"].str else { return nil }
        self.id = id
        provider = j["provider"].str ?? ""
        cwd = j["cwd"].str ?? ""
        workspaceID = j["workspaceId"].str
        model = j["model"].str
        thinking = j["thinking"].str
        mode = j["mode"].str
        status = j["status"].str ?? "closed"
        if let t = j["title"].str, !t.isEmpty { title = t }
        createdAt = j["createdAt"].date ?? .distantPast
        updatedAt = j["updatedAt"].date ?? createdAt
        turnStartedAt = j["turnStartedAt"].date
        attention = j["attention"].str
        attentionAt = j["attentionAt"].date
        archived = j["archivedAt"].str != nil
        lastError = j["lastError"].str
        permissions = j["permissions"].list.compactMap(PaseoPermission.init)
        parentID = j["parentId"].str
        isAsk = j["ask"].str != nil
        backgroundWork = j["background"].int ?? 0
        if let used = j["contextUsed"].dbl, let max = j["contextMax"].dbl, max > 0 { contextUsed = min(used / max, 1) }
        project = j["project"].str ?? previous?.project
        workspaceName = j["workspaceName"].str ?? previous?.workspaceName
        branch = j["branch"].str ?? previous?.branch
    }

    var isRunning: Bool { status == "running" || status == "initializing" }
    var isSubagent: Bool { parentID != nil }

    var state: State {
        if !permissions.isEmpty || attention == "permission" { return .needsYou }
        if attention == "error" { return .error }
        if status == "running" { return .running }
        if status == "initializing" { return .starting }
        if attention != nil { return .unread }
        return status == "closed" ? .closed : .idle
    }

    var projectName: String {
        if let project, !project.isEmpty { return project.split(separator: "/").last.map(String.init) ?? project }
        return cwd.split(separator: "/").last.map(String.init) ?? "Other"
    }
}

struct PaseoPermission: Identifiable, Equatable {
    struct Action: Identifiable, Equatable { var id, label: String; var allows: Bool; var danger: Bool }
    struct Question: Identifiable, Equatable {
        var id: Int
        var header: String?
        var text: String
        var options: [String]
        var details: [String: String]
        var multiple: Bool
    }

    var id: String
    var kind: String
    var title: String
    var detail: String
    var actions: [Action]
    var questions: [Question]

    init?(_ j: J) {
        guard let id = j["id"].str else { return nil }
        self.id = id
        kind = j["kind"].str ?? "tool"
        let name = j["name"].str ?? "Permission"
        title = j["title"].str ?? (kind == "question" ? "Question" : kind == "plan" ? "Plan ready for review" : "Use \(name)")
        let tool = ToolCall.subtitle(j["detail"])
        detail = [j["description"].str, tool.isEmpty ? (j["detail"]["text"].str ?? (kind == "question" ? nil : j["input"].str.flatMap { $0 == "{}" ? nil : $0 })) : tool]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        actions = j["actions"].list.compactMap { a in
            guard let id = a["id"].str, let label = a["label"].str else { return nil }
            return Action(id: id, label: label, allows: a["behavior"].str == "allow", danger: a["variant"].str == "danger")
        }
        questions = j["questions"].list.enumerated().map { i, q in
            Question(id: i, header: q["header"].str, text: q["question"].str ?? "Question",
                     options: q["options"].list.compactMap { $0["label"].str ?? $0.str },
                     details: Dictionary(q["options"].list.compactMap { o in o["label"].str.flatMap { l in o["description"].str.map { (l, $0) } } }, uniquingKeysWith: { a, _ in a }),
                     multiple: q["multiSelect"].bool || q["multiple"].bool)
        }
    }

    /// Providers look answers up by header or by the question's own words, so both are sent.
    func answers(_ chosen: [Int: [String]]) -> [String: String]? {
        var out: [String: String] = [:]
        for q in questions {
            let text = (chosen[q.id] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: ", ")
            if text.isEmpty { return nil }
            if let h = q.header, !h.isEmpty { out[h] = text }
            out[q.text] = text
        }
        return out.isEmpty ? nil : out
    }
}

struct PaseoWorkspace: Identifiable, Equatable {
    struct Script: Identifiable, Equatable {
        var id: String { name }
        var name: String
        var running: Bool
        var isService: Bool
        var url: String?
        var exitCode: Int?
    }
    struct PR: Equatable { var number: Int?; var url, title, state: String; var draft: Bool; var checks, review: String? }

    var id: String
    var name: String
    var projectID: String
    var project: String
    var root: String
    var directory: String
    var isGit: Bool
    var isWorktree: Bool
    var status: String
    var pinned: Bool
    var activityAt: Date
    var branch: String?
    var dirty: Bool
    var ahead, behind: Int
    var additions, deletions: Int
    var scripts: [Script]
    var pr: PR?

    init?(_ j: J) {
        guard let id = j["id"].str else { return nil }
        self.id = id
        name = j["name"].str ?? "Workspace"
        projectID = j["projectId"].str ?? ""
        project = j["project"].str ?? "Other"
        root = j["root"].str ?? ""
        directory = j["directory"].str ?? root
        isGit = j["projectKind"].str == "git"
        isWorktree = j["kind"].str == "worktree"
        status = j["status"].str ?? "done"
        pinned = j["pinned"].bool
        activityAt = j["activityAt"].date ?? .distantPast
        branch = j["branch"].str
        dirty = j["dirty"].bool
        ahead = j["ahead"].int ?? 0
        behind = j["behind"].int ?? 0
        additions = j["additions"].int ?? 0
        deletions = j["deletions"].int ?? 0
        scripts = j["scripts"].list.compactMap { s in
            s["name"].str.map { Script(name: $0, running: s["running"].bool, isService: s["type"].str != "script", url: s["url"].str, exitCode: s["exitCode"].int) }
        }
        let p = j["pr"]
        pr = p["url"].str.map {
            PR(number: p["number"].int, url: $0, title: p["title"].str ?? "Pull request",
               state: p["merged"].bool ? "merged" : p["state"].str?.lowercased() ?? "open", draft: p["draft"].bool, checks: p["checks"].str, review: p["review"].str)
        }
    }

    var projectName: String { project.split(separator: "/").last.map(String.init) ?? project }
}

struct PaseoSchedule: Identifiable, Equatable {
    var id: String
    var name: String
    var prompt: String
    var cadence: String
    var status: String
    var nextRun, lastRun: Date?
    var target: String

    init?(_ j: J) {
        guard let id = j["id"].str else { return nil }
        self.id = id
        prompt = j["prompt"].str ?? ""
        name = j["name"].str ?? String(prompt.prefix(60))
        status = j["status"].str ?? "active"
        nextRun = j["nextRunAt"].date
        lastRun = j["lastRunAt"].date
        target = j["target"]["type"].str == "agent" ? "Continues an agent" : [j["target"]["config"]["provider"].str, j["target"]["config"]["model"].str].compactMap { $0 }.joined(separator: " · ")
        let c = j["cadence"]
        cadence = c["type"].str == "cron" ? Self.describe(cron: c["expression"].str ?? "") : Self.describe(ms: c["everyMs"].dbl ?? 0)
    }

    static func describe(ms: Double) -> String {
        guard ms > 0 else { return "Custom" }
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.maximumUnitCount = 2
        f.allowedUnits = [.day, .hour, .minute, .second]
        return "Every " + (f.string(from: ms / 1000) ?? "\(Int(ms / 1000)) seconds")
    }

    static func describe(cron: String) -> String {
        let p = cron.split(separator: " ").map(String.init)
        guard p.count == 5, let m = Int(p[0]), let h = Int(p[1]), p[2] == "*", p[3] == "*" else { return cron }
        let time = String(format: "%d:%02d", h, m)
        switch p[4] {
        case "*": return "Daily at \(time)"
        case "1-5": return "Weekdays at \(time)"
        default: return cron
        }
    }
}

struct PaseoUsage: Identifiable, Equatable {
    struct Window: Identifiable, Equatable { var id, label: String; var used: Double; var resets: Date?; var tone: String }
    struct Line: Identifiable, Equatable { var id, label, value: String }
    var id: String
    var name: String
    var plan: String?
    var account: String?
    var windows: [Window] = []
    var lines: [Line] = []
    var problem: String?

    init?(_ j: J) {
        guard let id = j["id"].str else { return nil }
        self.id = id
        name = j["sourceLabel"].str ?? "Subscription"
        account = j["account"]["label"].str
        let r = j["report"]
        plan = r["planLabel"].str
        windows = r["windows"].list.compactMap { w in
            guard let id = w["id"].str, let used = w["usedPct"].dbl ?? w["remainingPct"].dbl.map({ 100 - $0 }) else { return nil }
            return Window(id: id, label: w["label"].str ?? id, used: max(0, min(used / 100, 1)), resets: w["resetsAt"].date, tone: w["tone"].str ?? "default")
        }
        lines = r["balances"].list.compactMap { b in
            guard let id = b["id"].str, let amount = b["remaining"].dbl ?? b["used"].dbl else { return nil }
            let unit = b["unit"].str ?? ""
            let value = unit == "usd" ? amount.formatted(.currency(code: "USD")) : "\(amount.formatted(.number.precision(.fractionLength(0...1)))) \(unit)"
            return Line(id: id, label: b["label"].str ?? id, value: value + (b["remaining"].dbl == nil ? " used" : " left"))
        } + r["details"].list.compactMap { d in d["id"].str.map { Line(id: $0, label: d["label"].str ?? $0, value: d["value"].str ?? "") } }
        switch r["status"].str {
        case "available": break
        case "error": problem = r["error"].str ?? "Couldn't read usage"
        default:
            let p = r["problem"]
            problem = p["detail"].str.flatMap { $0.isEmpty ? nil : $0 } ?? (p["kind"].str == "expired" ? "Sign-in expired" : p["kind"].str == "rejected" ? "Sign-in was refused" : "No usage available")
        }
    }
}

struct PaseoProvider: Identifiable, Equatable {
    struct Option: Identifiable, Equatable { var id, label: String; var tier: String? }
    struct Model: Identifiable, Equatable { var id, label: String; var isDefault: Bool; var thinking: [Option]; var defaultThinking: String? }
    var id: String
    var label: String
    var defaultMode: String?
    var modes: [Option]
    var models: [Model]

    init?(_ j: J) {
        guard let id = j["id"].str else { return nil }
        self.id = id
        label = j["label"].str ?? id
        defaultMode = j["defaultMode"].str
        modes = j["modes"].list.compactMap { m in m["id"].str.map { Option(id: $0, label: m["label"].str ?? $0, tier: m["tier"].str) } }
        models = j["models"].list.compactMap { m in
            m["id"].str.map {
                Model(id: $0, label: m["label"].str ?? $0, isDefault: m["isDefault"].bool,
                      thinking: m["thinking"].list.compactMap { t in t["id"].str.map { Option(id: $0, label: t["label"].str ?? $0) } }, defaultThinking: m["defaultThinking"].str)
            }
        }
    }

    var defaultModel: Model? { models.first(where: \.isDefault) ?? models.first }
    func model(_ id: String?) -> Model? { models.first { $0.id == id } }

    /// A mode that only reads or plans. Never a stand-in that could do more: without one, Ask refuses.
    var readOnlyMode: String? {
        ["read-only", "plan"].first { id in modes.contains { $0.id == id } }
    }
}

struct PaseoProfile: Identifiable, Equatable {
    var id, name, provider: String
    var model, mode, thinking: String?
    init?(_ j: J) {
        guard let id = j["id"].str, let name = j["name"].str, let provider = j["provider"].str else { return nil }
        (self.id, self.name, self.provider) = (id, name, provider)
        (model, mode, thinking) = (j["model"].str, j["mode"].str, j["thinking"].str)
    }
}

// MARK: - Summary

/// What the Home page shows.
struct PaseoSummary: Equatable {
    struct Running: Identifiable, Equatable { var id, title, project: String; var since: Date? }
    struct Project: Identifiable, Equatable { var id: String { name }; var name: String; var running, total: Int }
    var running = 0
    var needsPermission = 0
    var needsAttention = 0
    var errors = 0
    var finishedRecently = 0
    var total = 0
    /// Up to three running agents, longest-running first.
    var top: [Running] = []
    var projects: [Project] = []

    /// Subagents count when they run or need you; their finishes belong to their parent. Ask chats never count.
    init(_ agents: some Collection<PaseoAgent> = [PaseoAgent](), now: Date = .now) {
        let work = agents.filter { !$0.isAsk && !$0.archived }
        let mine = work.filter { !$0.isSubagent }
        let active = work.filter(\.isRunning)
        running = active.count
        needsPermission = work.filter { $0.state == .needsYou }.count
        errors = work.filter { $0.state == .error }.count
        needsAttention = mine.filter { $0.state == .unread }.count
        finishedRecently = mine.filter { !$0.isRunning && $0.attention != "error" && $0.attentionAt.map { now.timeIntervalSince($0) < 3600 } == true }.count
        total = mine.count
        top = active.sorted { ($0.isSubagent ? 1 : 0, $0.turnStartedAt ?? $0.updatedAt) < ($1.isSubagent ? 1 : 0, $1.turnStartedAt ?? $1.updatedAt) }
            .prefix(3).map { Running(id: $0.id, title: $0.title, project: $0.projectName, since: $0.turnStartedAt) }
        projects = Dictionary(grouping: work, by: \.projectName)
            .map { Project(name: $0, running: $1.filter(\.isRunning).count, total: $1.filter { !$0.isSubagent }.count) }
            .sorted { ($1.running, $1.total, $0.name) < ($0.running, $0.total, $1.name) }
    }
}

// MARK: - Alerts

/// Decides what is new since launch, and says each thing once.
struct PaseoAlerts {
    struct Event: Equatable {
        enum Kind { case permission, finished, error }
        var kind: Kind
        var agentID: String
        /// The permission's id, for a permission.
        var key: String
    }

    private var seen: Set<String> = []
    private var started: Date?

    mutating func ingest(_ agents: some Collection<PaseoAgent>, now: Date = .now) -> [Event] {
        let first = started == nil
        if first { started = now }
        var out: [Event] = []
        for a in agents where !a.archived {
            for p in a.permissions where seen.insert("p|\(a.id)|\(p.id)").inserted && !first {
                out.append(Event(kind: .permission, agentID: a.id, key: p.id))
            }
            guard let reason = a.attention, reason != "permission", let at = a.attentionAt,
                  seen.insert("\(reason)|\(a.id)|\(at.timeIntervalSince1970)").inserted, !first, at >= started! else { continue }
            if reason == "error" {
                out.append(Event(kind: .error, agentID: a.id, key: reason))
            } else if !a.isSubagent {
                out.append(Event(kind: .finished, agentID: a.id, key: reason))
            }
        }
        // The last one posted is the one on screen, so the most pressing goes last.
        return out.sorted { $0.kind.rank < $1.kind.rank }
    }
}

extension PaseoAlerts.Event.Kind {
    fileprivate var rank: Int { switch self { case .finished: 0; case .error: 1; case .permission: 2 } }
}

// MARK: - Conversation

struct ToolCall: Equatable {
    var name: String
    var kind: String
    var status: String
    var title: String
    var output: String
    var isDiff = false

    init(_ i: J) {
        name = i["name"].str ?? "Tool"
        status = i["status"].str ?? "completed"
        let d = i["detail"]
        kind = d["type"].str ?? "unknown"
        let sub = Self.subtitle(d)
        title = sub.isEmpty ? name : sub
        let error = i["error"].str
        var body: String? = nil
        switch kind {
        case "shell": body = d["output"].str
        case "read", "write": body = d["content"].str
        case "edit":
            body = d["unifiedDiff"].str
            isDiff = body != nil
            if body == nil {
                let old = (d["oldString"].str ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "-\($0)" }
                let new = (d["newString"].str ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "+\($0)" }
                body = (old + new).joined(separator: "\n")
                isDiff = true
            }
        case "search": body = d["content"].str ?? d["filePaths"].list.compactMap(\.str).joined(separator: "\n")
        case "fetch": body = d["result"].str
        case "plain_text", "plan": body = d["text"].str
        case "worktree_setup": body = d["log"].str
        case "unknown": body = Self.pretty(d["output"]) ?? Self.pretty(d["input"])
        default: break
        }
        output = [error, body].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var symbol: String {
        switch kind {
        case "shell": "terminal"
        case "read": "eye"
        case "edit", "write": "pencil"
        case "search": "magnifyingglass"
        case "fetch": "globe"
        case "sub_agent": "person.2"
        case "plan": "list.bullet.clipboard"
        case "worktree_setup": "arrow.triangle.branch"
        default: "wrench.and.screwdriver"
        }
    }

    static func subtitle(_ d: J) -> String {
        switch d["type"].str {
        case "shell": d["command"].str ?? ""
        case "read", "edit", "write": (d["filePath"].str as NSString?)?.lastPathComponent ?? ""
        case "search": d["query"].str ?? ""
        case "fetch": d["url"].str ?? ""
        case "sub_agent": [d["subAgentType"].str, d["description"].str].compactMap { $0 }.joined(separator: ": ")
        case "plain_text": d["label"].str ?? ""
        case "plan": "Plan"
        case "worktree_setup": "Set up \(d["branchName"].str ?? "worktree")"
        default: ""
        }
    }

    private static func pretty(_ j: J) -> String? {
        if let s = j.str { return s }
        guard let v = j.v, JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        let s = String(decoding: d, as: UTF8.self)
        return s == "{}" || s == "[]" ? nil : s
    }
}

struct ChatRow: Identifiable, Equatable {
    struct Todo: Equatable { var text: String; var done: Bool; var active: Bool }
    enum Kind: Equatable {
        case user(String), assistant(String), reasoning(String), tool(ToolCall), todo([Todo]), error(String), note(String), compaction(done: Bool)
    }
    var id: String
    var turn: String?
    var messageID: String?
    var kind: Kind
}

/// The rows of one conversation, built from a page and then the live pieces that follow it.
struct ChatLog: Equatable {
    private(set) var rows: [ChatRow] = []
    private(set) var hasOlder = false
    private(set) var startSeq: Int?
    private(set) var epoch: String?
    private(set) var loaded = false
    var error: String?

    mutating func apply(_ j: J) {
        if let e = j["error"].str { error = e; loaded = true; return }
        if j["reset"].bool {
            self = ChatLog()
            epoch = j["epoch"].str
            hasOlder = j["hasOlder"].bool
            startSeq = j["startSeq"].int
            loaded = true
        }
        for e in j["items"].list { add(e) }
    }

    /// Puts an older page in front.
    mutating func prepend(_ page: J) {
        guard page["epoch"].str == epoch else { return }
        var older = ChatLog()
        for e in page["items"].list { older.add(e) }
        let known = Set(rows.map(\.id))
        rows = older.rows.filter { !known.contains($0.id) } + rows
        hasOlder = page["hasOlder"].bool
        startSeq = page["startSeq"].int ?? startSeq
    }

    private mutating func add(_ e: J) {
        if e["kind"].str == "failed" {
            let failure = ChatRow.Kind.error(e["error"].str ?? "The turn failed")
            if rows.last?.kind != failure { rows.append(ChatRow(id: "failed-\(rows.count)", kind: failure)) }
            return
        }
        guard e["kind"].str == "item" else { return }
        let i = e["item"], turn = e["turnId"].str
        let id = e["seq"].int.map { "s\($0)" } ?? "r\(rows.count)"
        func row(_ k: ChatRow.Kind) -> ChatRow { ChatRow(id: id, turn: turn, messageID: i["messageId"].str, kind: k) }

        switch i["type"].str {
        case "user_message":
            let text = i["text"].str ?? "", images = i["images"].int ?? 0
            rows.append(row(.user(images == 0 ? text : text + (text.isEmpty ? "" : "\n") + (images == 1 ? "1 image" : "\(images) images"))))
        case "assistant_message":
            let text = i["text"].str ?? ""
            if let last = rows.last, case .assistant(let old) = last.kind, last.turn == turn, i["messageId"].str == nil || i["messageId"].str == last.messageID {
                rows[rows.count - 1].kind = .assistant(old + text)
            } else {
                rows.append(row(.assistant(text)))
            }
        case "reasoning":
            let text = i["text"].str ?? ""
            if let last = rows.last, case .reasoning(let old) = last.kind, last.turn == turn {
                rows[rows.count - 1].kind = .reasoning(old + text)
            } else {
                rows.append(row(.reasoning(text)))
            }
        case "tool_call":
            let toolID = "t\(i["callId"].str ?? id)|\(turn ?? "")"
            if let at = rows.lastIndex(where: { $0.id == toolID }) {
                var call = ToolCall(i)
                // A later update may know less than the one before it.
                if call.kind == "unknown", case .tool(let old) = rows[at].kind, old.kind != "unknown" {
                    let status = call.status
                    call = old
                    call.status = status
                }
                rows[at].kind = .tool(call)
            } else {
                rows.append(ChatRow(id: toolID, turn: turn, kind: .tool(ToolCall(i))))
            }
        case "todo":
            let todos = i["items"].list.map { ChatRow.Todo(text: $0["text"].str ?? "", done: $0["completed"].bool || $0["status"].str == "completed", active: $0["status"].str == "in_progress") }
            // Each one replaces the list before it.
            rows.removeAll { if case .todo = $0.kind { $0.turn == turn } else { false } }
            rows.append(row(.todo(todos)))
        case "error": rows.append(row(.error(i["message"].str ?? "Something went wrong")))
        case "notification": rows.append(row(i["level"].str == "error" ? .error(i["message"].str ?? "") : .note(i["message"].str ?? "")))
        case "compaction":
            let done = i["status"].str == "completed"
            if done, let at = rows.lastIndex(where: { $0.kind == .compaction(done: false) }) { rows[at].kind = .compaction(done: true) } else { rows.append(row(.compaction(done: done))) }
        default: break // a kind this version doesn't know
        }
    }
}

/// A conversation on screen. Its own object, so streaming redraws only the chat.
@MainActor @Observable final class Chat {
    let agentID: String
    var log = ChatLog()
    struct Held: Identifiable, Equatable { var id = UUID(); var text: String; var after: Set<String> }
    /// Messages Paseo is holding: until the turn ends or, after a Stop, until your next message.
    private(set) var queued: [Held] = []
    @ObservationIgnored var watchers = 0
    init(_ id: String) { agentID = id }

    func apply(_ j: J) {
        log.apply(j)
        if queued.isEmpty { return }
        // Held messages may arrive joined together, as one.
        let said = log.rows.suffix(20).compactMap { r in if case .user(let t) = r.kind { (r.id, t) } else { nil } }
        queued.removeAll { h in said.contains { !h.after.contains($0.0) && $0.1.contains(h.text) } }
    }

    func hold(_ text: String) {
        queued.append(Held(text: text, after: Set(log.rows.map(\.id))))
    }
}
