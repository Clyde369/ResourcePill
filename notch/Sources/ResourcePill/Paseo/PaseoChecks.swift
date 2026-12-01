import AppKit
import SwiftUI

/// `PaseoChecks.selfCheck()` checks the pure logic; `PaseoChecks.snapshots(to:)` draws every page with made-up data.
@MainActor enum PaseoChecks {
    static func selfCheck() {
        var count = 0
        func check(_ ok: Bool, _ what: String, line: UInt = #line) {
            count += 1
            precondition(ok, "Paseo check failed: \(what) (line \(line))")
        }
        func j(_ s: String) -> J { J(line: Data(s.utf8))! }

        // Lines split across reads.
        let lines = BridgeLines()
        check(lines.append(Data("{\"a\"".utf8)).isEmpty, "half a line waits")
        check(lines.append(Data(":1}\n{}\n{".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["{\"a\":1}", "{}"], "whole lines come out")
        check(lines.append(Data("}\n".utf8)).count == 1, "the rest follows")

        // Decoding puts up with anything.
        check(PaseoAgent(j("{}")) == nil, "an agent needs an id")
        let bare = PaseoAgent(j(#"{"id":"a","title":null,"unknown":[1],"permissions":"odd","updatedAt":"not a date"}"#))!
        check(bare.title == "Untitled agent" && bare.permissions.isEmpty && bare.state == .closed, "missing and odd fields")
        let full = PaseoAgent(j(#"{"id":"a","status":"running","project":"org/repo","branch":"main","updatedAt":"2026-12-01T05:56:27.095Z","contextUsed":50,"contextMax":200}"#))!
        check(full.projectName == "repo" && full.contextUsed == 0.25 && full.state == .running && full.updatedAt > .distantPast, "a full agent")
        check(J(["d": "2026-12-01T05:56:27Z"])["d"].date != nil, "dates without fractions")
        let moved = PaseoAgent(j(#"{"id":"a","status":"idle"}"#), previous: full)!
        check(moved.project == "org/repo" && moved.branch == "main", "placement survives an update without it")
        check(PaseoWorkspace(j(#"{"id":"w","scripts":[{"name":"dev","running":true},{}],"pr":{"url":"u","merged":true}}"#))!.pr?.state == "merged", "a workspace")
        check(PaseoSchedule(j(#"{"id":"s","prompt":"p","cadence":{"type":"cron","expression":"0 9 * * 1-5"}}"#))!.cadence == "Weekdays at 9:00", "a schedule")
        check(PaseoSchedule(j(#"{"id":"s","cadence":{"type":"every","everyMs":7200000}}"#))!.cadence.contains("2"), "an interval")
        let usage = PaseoUsage(j(#"{"id":"u","report":{"status":"available","windows":[{"id":"5h","remainingPct":30},{"id":"x"}]}}"#))!
        check(usage.windows.count == 1 && abs(usage.windows[0].used - 0.7) < 0.001, "usage windows")
        check(PaseoUsage(j(#"{"id":"u","report":{"status":"error","error":"no"}}"#))!.problem == "no", "a usage problem")

        // The quietest mode each provider offers.
        func mode(_ list: String) -> String? { PaseoProvider(j(#"{"id":"p","modes":["# + list + "]}"))!.readOnlyMode }
        check(mode(#"{"id":"default","tier":"safe"},{"id":"plan","tier":"planning"},{"id":"bypass","tier":"dangerous"}"#) == "plan", "plan wins")
        check(mode(#"{"id":"default","tier":"safe"},{"id":"auto","tier":"moderate"}"#) == nil, "nothing stands in for read-only")
        let links = MarkdownText.inline("[a](https://x.com) [b](file:///etc/hosts) [c](paseo://x) [d](MAILTO:a@b.c)")
        check(links.runs.compactMap { $0.link?.scheme?.lowercased() } == ["https", "mailto"], "only web and mail links work")

        // Answers.
        let q = PaseoPermission(j(#"{"id":"p","kind":"question","questions":[{"header":"H","question":"Which?","options":[{"label":"A"},{"label":"B"}],"multiSelect":true},{"question":"Why?"}]}"#))!
        check(q.answers([0: ["A"]]) == nil, "every question needs an answer")
        check(q.answers([0: ["A", "B"], 1: [" so "]]) == ["H": "A, B", "Which?": "A, B", "Why?": "so"], "answers by header and text")

        // Summary.
        let now = Date.now
        func agent(_ id: String, _ status: String = "idle", attention: String? = nil, at: Date? = nil, parent: String? = nil, ask: Bool = false, permission: String? = nil, project: String = "x") -> PaseoAgent {
            var d: [String: Any] = ["id": id, "status": status, "title": id, "project": project]
            if let attention { d["attention"] = attention; d["attentionAt"] = (at ?? now).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
            if let parent { d["parentId"] = parent }
            if ask { d["ask"] = "1" }
            if let permission { d["permissions"] = [["id": permission, "name": "Bash", "kind": "tool"]] }
            return PaseoAgent(J(d))!
        }
        let s = PaseoSummary([agent("a", "running"), agent("b", "running", permission: "p"), agent("c", attention: "finished"), agent("d", attention: "finished", at: now - 7200), agent("e", attention: "error"),
                              agent("f", attention: "finished", parent: "a"), agent("g", "running", ask: true), agent("h", "running", parent: "a", project: "y"), agent("i", "running")], now: now)
        check(s.running == 4 && s.needsPermission == 1 && s.errors == 1, "running, permission and errors")
        check(s.needsAttention == 2 && s.finishedRecently == 1, "unread and recent leave subagents and Ask out")
        check(s.top.count == 3 && !s.top.contains { $0.id == "g" || $0.id == "h" }, "three running, parents first")
        check(s.projects.first?.name == "x", "projects by running")

        // Alerts.
        var alerts = PaseoAlerts()
        check(alerts.ingest([agent("a", permission: "old"), agent("b", attention: "finished", at: now - 60), agent("c", attention: "error", at: now - 60)], now: now).isEmpty, "nothing for what was there at launch")
        let later = now + 10
        let news = [agent("a", permission: "new"), agent("b", attention: "finished", at: later), agent("c", attention: "error", at: later), agent("sub", attention: "finished", at: later, parent: "a")]
        check(alerts.ingest(news, now: later).map(\.kind) == [.finished, .error, .permission], "one each, the most pressing last")
        check(alerts.ingest(news, now: later).isEmpty, "said once")
        check(alerts.ingest([agent("z", attention: "finished", at: now - 9999)], now: later).isEmpty, "an old finish that reappears is not news")
        check(alerts.ingest([agent("b", attention: "finished", at: later + 5)], now: later).count == 1, "a second finish is news")

        // Conversation.
        var log = ChatLog()
        func item(_ seq: Int, _ body: String, turn: String = "t1") -> String { #"{"kind":"item","seq":\#(seq),"turnId":"\#(turn)","item":\#(body)}"# }
        func feed(_ items: [String], reset: Bool = false) { log.apply(j(#"{"reset":\#(reset),"epoch":"e","hasOlder":true,"startSeq":1,"items":["# + items.joined(separator: ",") + "]}")) }
        feed([item(1, #"{"type":"user_message","text":"hi"}"#), item(2, #"{"type":"assistant_message","text":"Hel","messageId":"m"}"#)], reset: true)
        feed([item(3, #"{"type":"assistant_message","text":"lo","messageId":"m"}"#), item(4, #"{"type":"tool_call","callId":"c","name":"Bash","status":"running","detail":{"type":"shell","command":"ls"}}"#)])
        feed([item(5, #"{"type":"tool_call","callId":"c","name":"Bash","status":"completed","detail":{"type":"unknown"}}"#), item(6, #"{"type":"future_thing"}"#), #"{"kind":"ended"}"#])
        check(log.rows.map(\.id) == ["s1", "s2", "tc|t1"] && log.rows[1].kind == .assistant("Hello"), "chunks join; tools update in place; unknown kinds pass")
        if case .tool(let c) = log.rows[2].kind { check(c.status == "completed" && c.title == "ls", "a vaguer update keeps what was known") } else { check(false, "a tool row") }
        feed([item(7, #"{"type":"todo","items":[{"text":"a","completed":false}]}"#), item(8, #"{"type":"todo","items":[{"text":"a","completed":true}]}"#), item(9, #"{"type":"assistant_message","text":"Bye"}"#, turn: "t2"), #"{"kind":"failed","error":"no"}"#, #"{"kind":"failed","error":"no"}"#])
        check(log.rows.count == 6 && log.rows.last?.kind == .error("no"), "one todo list, a new turn's message, one failure")
        log.prepend(j(#"{"epoch":"e","hasOlder":false,"startSeq":0,"items":["# + item(0, #"{"type":"user_message","text":"first"}"#) + "," + item(1, #"{"type":"user_message","text":"hi"}"#) + "]}"))
        check(log.rows.first?.id == "s0" && log.rows.count == 7 && !log.hasOlder, "an older page goes in front, once")

        // Held messages.
        let chat = Chat("a")
        chat.apply(j(#"{"reset":true,"epoch":"e","items":["# + item(1, #"{"type":"user_message","text":"go"}"#) + "]}"))
        chat.hold("go")
        chat.hold("then stop")
        chat.apply(j(#"{"items":["# + item(2, #"{"type":"assistant_message","text":"go"}"#) + "]}"))
        check(chat.queued.count == 2, "held until said again")
        chat.apply(j(#"{"items":["# + item(3, #"{"type":"user_message","text":"go\n\nthen stop"}"#) + "]}"))
        check(chat.queued.isEmpty, "delivered together")

        // Markdown.
        let blocks = MarkdownText.blocks("# T\n\ntext\nmore\n- one\n  - [x] two\n1. n\n> q\n```sh\na\n\nb\n```\n| a | b |\n---")
        check(blocks == [.heading("T"), .text("text\nmore"), .item("one", marker: "•", indent: 0), .item("two", marker: "✓", indent: 1), .item("n", marker: "1.", indent: 0), .quote("q"), .code("a\n\nb"), .code("| a | b |"), .rule], "markdown blocks")
        check(MarkdownText.blocks("```\nopen") == [.code("open")], "an unfinished code block, while it streams")
        check(MarkdownText.blocks("1.").count == 1 && MarkdownText.blocks("").isEmpty, "odd edges")

        print("Paseo: \(count) checks passed")
    }

    // MARK: - Snapshots

    /// Offscreen PNGs of every page, with made-up data only.
    static func snapshots(to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for theme in Theme.all.prefix(1) {
            let model = sample()
            let p = model.paseo
            func shot(_ name: String, _ page: some View) async {
                await draw(AnyView(page.environment(\.theme, theme)), theme, folder.appending(path: "\(name).png"))
            }
            for s in PaseoStore.Section.allCases {
                p.section = s
                await shot("paseo-\(s.rawValue)", PaseoPage(model: model))
            }
            for id in ["a1", "a2", "a3", "q1"] { p.watch(id) }
            p.screen = .agent("a1")
            p.handle("timeline", conversation)
            await shot("paseo-agent", PaseoPage(model: model))
            p.screen = .agent("a2")
            p.handle("timeline", J(["agentId": "a2", "reset": true, "epoch": "e", "items": [["kind": "item", "seq": 1, "item": ["type": "user_message", "text": "Tidy up the release notes"]]]]))
            await shot("paseo-permission", PaseoPage(model: model))
            p.screen = .agent("a3")
            p.handle("timeline", J(["agentId": "a3", "reset": true, "epoch": "e", "items": [[String: Any]]()]))
            await shot("paseo-question", PaseoPage(model: model))
            p.screen = .workspace("w1")
            await shot("paseo-workspace", PaseoPage(model: model))
            p.screen = .newAgent(workspaceID: "w1")
            await shot("paseo-new", PaseoPage(model: model))
            await shot("ask-empty", AskPage(model: model))
            p.askChatID = "q1"
            p.handle("timeline", J(["agentId": "q1", "reset": true, "epoch": "e", "items": [
                ["kind": "item", "seq": 1, "item": ["type": "user_message", "text": "What is the difference between a thread and an actor in Swift?"]],
                ["kind": "item", "seq": 2, "item": ["type": "assistant_message", "text": "A **thread** runs code; an **actor** protects state.\n\n- Threads can share memory freely, so you need locks.\n- An actor lets only one task touch its state at a time.\n\n```swift\nactor Counter {\n    var value = 0\n    func add() { value += 1 }\n}\n```\nCalls from outside need `await`."]],
            ]]))
            await shot("ask-chat", AskPage(model: model))
            let off = AppModel()
            off.paseo.fake = { _, _ in J(nil) }
            off.paseo.handle("connection", J(["status": "notRunning"]))
            await shot("paseo-notrunning", PaseoPage(model: off))
        }
    }

    private static func draw(_ view: AnyView, _ theme: Theme, _ url: URL) async {
        let size = NSSize(width: 640, height: 340)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(theme.base).environment(\.colorScheme, .dark))
        host.frame = NSRect(origin: .zero, size: size)
        // Never shown: a window is only needed for layout.
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        for _ in 0..<12 {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.contentView = nil
    }

    private static func sample() -> AppModel {
        let model = AppModel(), p = model.paseo
        func ago(_ seconds: Double) -> String { (Date.now - seconds).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
        p.fake = { method, _ in
            switch method {
            case "getProvidersSnapshot": J([
                ["id": "claude", "label": "Claude", "defaultMode": "auto", "modes": [["id": "plan", "label": "Plan Mode", "tier": "planning"], ["id": "auto", "label": "Auto mode", "tier": "moderate"]],
                 "models": [["id": "big", "label": "Opus", "isDefault": true, "defaultThinking": "high", "thinking": [["id": "low", "label": "Low"], ["id": "high", "label": "High"]]], ["id": "small", "label": "Haiku"]]],
                ["id": "codex", "label": "Codex", "defaultMode": "auto", "modes": [["id": "auto", "label": "Default Permissions", "tier": "moderate"]], "models": [["id": "sol", "label": "GPT Sol", "isDefault": true]]],
            ])
            case "agentProfiles": J([["id": "r", "name": "Reviewer", "provider": "claude", "model": "big"]])
            case "scheduleList": J(["schedules": [
                ["id": "s1", "name": "Morning triage", "prompt": "Look at new issues", "cadence": ["type": "cron", "expression": "0 9 * * 1-5"], "status": "active", "nextRunAt": ago(-5400), "target": ["type": "new-agent", "config": ["provider": "claude", "model": "big"]]],
                ["id": "s2", "name": "Dependency check", "prompt": "Check", "cadence": ["type": "every", "everyMs": 21_600_000], "status": "paused", "target": ["type": "agent"]],
            ]])
            case "listUsageReports": J(["reports": [
                ["id": "c", "sourceLabel": "Claude", "report": ["status": "available", "planLabel": "Max", "windows": [["id": "5h", "label": "5 hours", "usedPct": 42, "resetsAt": ago(-7200)], ["id": "wk", "label": "Week", "usedPct": 81, "resetsAt": ago(-200_000)]]]],
                ["id": "x", "sourceLabel": "Codex", "report": ["status": "available", "planLabel": "Pro", "windows": [["id": "5h", "label": "5 hours", "usedPct": 12, "resetsAt": ago(-3000)]], "balances": [["id": "b", "label": "Credits", "remaining": 18.5, "unit": "usd"]]]],
                ["id": "z", "sourceLabel": "Other", "report": ["status": "unavailable", "problem": ["kind": "expired"]]],
            ]])
            case "getCheckoutDiff": J(["files": [["path": "Sources/Garden/Plot.swift", "additions": 34, "deletions": 6, "lines": []], ["path": "Tests/PlotTests.swift", "additions": 52, "deletions": 0, "isNew": true, "lines": []]]])
            case "listTerminals": J(["terminals": [["id": "t", "name": "dev server"]]])
            case "listProviderSubagents": J(["subagents": [["id": "n", "title": "Explore tests", "status": "completed"]]])
            case "listAgentBackgroundWork": J([[String: Any]]())
            default: J([String: Any]())
            }
        }
        p.handle("connection", J(["status": "connected", "serverId": "demo", "canQueue": true]))
        func agent(_ id: String, _ title: String, _ project: String, _ status: String, _ more: [String: Any] = [:]) -> [String: Any] {
            var d: [String: Any] = ["id": id, "title": title, "project": project, "status": status, "provider": "claude", "model": "big", "thinking": "high", "mode": "auto", "branch": "main", "workspaceId": "w1", "updatedAt": ago(Double(id.hashValue & 0xfff) + 60)]
            d.merge(more) { $1 }
            return d
        }
        p.handle("agents", J(["reset": true, "upsert": [
            agent("a1", "Add drag and drop to the garden planner", "acme/garden", "running", ["turnStartedAt": ago(754), "branch": "drag-and-drop", "contextUsed": 62, "contextMax": 200]),
            agent("a4", "Speed up the search index", "acme/library", "running", ["turnStartedAt": ago(95), "provider": "codex", "model": "sol"]),
            agent("a2", "Tidy up the release notes", "acme/garden", "running", ["turnStartedAt": ago(30), "permissions": [["id": "p", "name": "Bash", "kind": "tool", "title": "Run a command", "detail": ["type": "shell", "command": "git log --oneline v1.4..HEAD"]]]]),
            agent("a3", "Choose a chart colour scheme", "acme/library", "running", ["permissions": [["id": "q", "name": "Ask", "kind": "question", "questions": [["header": "Palette", "question": "Which palette should the charts use?", "options": [["label": "Forest", "description": "Greens and browns"], ["label": "Harbor", "description": "Blues and greys"]]]]]]]),
            agent("a5", "Fix the flaky login test", "acme/library", "idle", ["attention": "finished", "attentionAt": ago(600)]),
            agent("a6", "Upgrade the image library", "acme/garden", "error", ["attention": "error", "attentionAt": ago(900), "lastError": "The build failed twice"]),
            agent("a7", "Write the onboarding guide", "acme/garden", "closed"),
            agent("a8", "Review drag and drop", "acme/garden", "idle", ["parentId": "a1"]),
            agent("q1", "Threads and actors in Swift", "ask", "idle", ["ask": "1", "mode": "plan"]),
        ]]))
        p.handle("workspaces", J(["reset": true, "upsert": [
            ["id": "w1", "name": "drag-and-drop", "project": "acme/garden", "projectKind": "git", "kind": "worktree", "directory": "/tmp/demo/garden", "root": "/tmp/demo", "branch": "drag-and-drop", "status": "running", "pinned": true, "additions": 86, "deletions": 6, "ahead": 3, "dirty": true, "activityAt": ago(10),
             "scripts": [["name": "dev", "running": true, "url": "http://localhost:3000"], ["name": "test", "running": false, "type": "script", "exitCode": 1]], "pr": ["number": 42, "url": "https://example.com", "title": "Drag and drop", "state": "OPEN", "checks": "pending"]],
            ["id": "w2", "name": "search-index", "project": "acme/library", "projectKind": "git", "kind": "worktree", "branch": "search-index", "status": "running", "additions": 214, "deletions": 97, "activityAt": ago(90), "pr": ["number": 7, "url": "https://example.com", "title": "Index", "state": "OPEN", "checks": "success"]],
            ["id": "w3", "name": "main", "project": "acme/library", "projectKind": "git", "kind": "checkout", "branch": "main", "status": "done", "activityAt": ago(9000)],
        ]]))
        return model
    }

    private static var conversation: J {
        func item(_ seq: Int, _ body: [String: Any]) -> [String: Any] { ["kind": "item", "seq": seq, "turnId": "t", "item": body] }
        return J(["agentId": "a1", "reset": true, "epoch": "e", "hasOlder": false, "items": [
            item(1, ["type": "user_message", "text": "Let people drag plants between plots, and keep undo working."]),
            item(2, ["type": "reasoning", "text": "The planner already has an undo stack."]),
            item(3, ["type": "tool_call", "callId": "1", "name": "Read", "status": "completed", "detail": ["type": "read", "filePath": "/x/Plot.swift", "content": "struct Plot {}"]]),
            item(4, ["type": "tool_call", "callId": "2", "name": "Bash", "status": "failed", "error": "exit 1", "detail": ["type": "shell", "command": "swift test --filter PlotTests"]]),
            item(5, ["type": "todo", "items": [["text": "Add a drop target to each plot", "completed": true], ["text": "Record moves on the undo stack", "completed": false, "status": "in_progress"], ["text": "Test moving between gardens", "completed": false]]]),
            item(6, ["type": "assistant_message", "text": "Drop targets work. **Next:** undo.\n\n1. Each move records the *old* plot\n2. `undo()` puts it back"]),
        ]])
    }
}
