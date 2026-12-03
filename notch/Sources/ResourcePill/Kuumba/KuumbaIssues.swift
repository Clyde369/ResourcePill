import Foundation

/// One thing that is going wrong.
struct KuumbaIssue: Identifiable, Equatable {
    /// The same problem keeps its id from one refresh to the next, whatever its size.
    var id: String
    var title: String
    var people: [String] = [] // names only
    var size = 1
    var unit = ""
    var runs: [String] = []
    var last: Date?
    var note: String?

    var sizeText: String { unit.isEmpty ? "\(size)" : "\(size) \(unit)" }
    /// For Claude Code, copied on a tap.
    var prompt: String {
        let server = Site.raw("kuumbaMCPName").isEmpty ? "the Kuumba telemetry MCP server" : Site.raw("kuumbaMCPName")
        if let r = runs.first { return "Use \(server). run_trace \(r) and tell me the cause, the fix and the file to change." }
        return "Use \(server). Look into \"\(title)\" from the last 24 hours and tell me the cause, the fix and the file to change."
    }
}

/// Telemetry made into a list of issues. Pure: the same JSON always gives the same list.
enum KuumbaIssues {
    static func from(summary s: J, health h: J) -> [KuumbaIssue] {
        var out: [KuumbaIssue] = []
        func names(_ j: J) -> [String] {
            var seen: [String] = []
            for n in j.list.compactMap({ $0["name"].str ?? $0.str }) where !n.isEmpty && !seen.contains(n) { seen.append(n) }
            return seen
        }
        func runs(_ j: J) -> [String] {
            var seen: [String] = []
            for r in j.list.compactMap(\.str) where !seen.contains(r) { seen.append(r) }
            return Array(seen.prefix(3))
        }
        func size(_ j: J, _ keys: [String]) -> Int { keys.lazy.compactMap { j[$0].int }.first ?? 1 }
        func when(_ j: J) -> Date? { j["lastAt"].date ?? j["at"].date ?? j["lastRunAt"].date ?? j["lastWakeAt"].date }

        for e in s["runErrors"].list {
            let code = e["code"].str ?? e["error"].str ?? "unknown"
            out.append(KuumbaIssue(id: "run:" + code, title: "Runs failed: " + code, people: names(e["people"]), size: size(e, ["runs", "count", "failed"]), unit: "runs", runs: runs(e["exampleRuns"]), last: when(e)))
        }
        for t in s["refusedTools"].list {
            let tool = t["tool"].str ?? "a tool"
            out.append(KuumbaIssue(id: "refused:" + tool, title: "Refused: " + tool, people: names(t["people"]), size: size(t, ["refusals", "count", "calls", "runs"]), unit: "times", runs: runs(t["exampleRuns"]), last: when(t)))
        }
        var empty: [J] = []
        for t in s["toolErrors"].list {
            let tool = t["tool"].str ?? "a tool"
            if (t["errors"].int ?? 0) > 0 {
                out.append(KuumbaIssue(id: "tool:" + tool, title: tool + " errors", people: names(t["people"]), size: t["errors"].int ?? 1, unit: "errors", runs: runs(t["exampleRuns"]), last: when(t)))
            } else if (t["empty"].int ?? 0) > 0 {
                empty.append(t)
            }
        }
        if !empty.isEmpty {
            out.append(KuumbaIssue(id: "tool:empty", title: "Searches came back empty (" + empty.compactMap { $0["tool"].str }.joined(separator: ", ") + ")",
                                   people: names(J(empty.flatMap { $0["people"].list.compactMap(\.v) })), size: empty.reduce(0) { $0 + ($1["empty"].int ?? 0) }, unit: "empty",
                                   runs: runs(J(empty.flatMap { $0["exampleRuns"].list.compactMap(\.v) })), note: "May be the input, not a bug"))
        }
        let ea = s["emptyAnswers"]
        if (ea["runs"].int ?? 0) > 0 {
            out.append(KuumbaIssue(id: "empty-answers", title: "Empty answers", people: names(ea["people"]), size: ea["runs"].int ?? 1, unit: "runs", runs: runs(ea["exampleRuns"])))
        }
        for w in s["helperWakes"].list {
            let name = w["helper"]["name"].str ?? w["helper"].str ?? w["name"].str ?? "A helper"
            let what = w["outcome"].str ?? w["reason"].str ?? w["kind"].str ?? "wake"
            out.append(KuumbaIssue(id: "wake:" + name + ":" + what, title: name + ": " + what.replacingOccurrences(of: "_", with: " "), people: names(w["people"]), size: size(w, ["wakes", "count", "times"]), unit: "wakes", runs: runs(w["exampleRuns"]), last: when(w)))
        }
        for r in s["kuumbaRoutinesFailingNow"].list {
            let name = r["routine"].str ?? r["name"].str ?? r["title"].str ?? "A routine"
            out.append(KuumbaIssue(id: "routine:" + name, title: "Routine failing: " + name, people: names(r["people"]), size: size(r, ["failures", "count", "runs"]), unit: "failures", runs: runs(r["exampleRuns"]), last: when(r)))
        }
        // a watch source that routine_health no longer lists has recovered
        let failing = Set(h["watchSourcesFailing"].list.compactMap { $0.str ?? $0["source"].str })
        for w in s["watchFailures"].list {
            guard let source = w["source"].str, failing.contains(source), !out.contains(where: { $0.id == "watch:" + source }) else { continue }
            let sweeps = s["watchFailures"].list.filter { $0["source"].str == source }
            // sweeps carry no time; the worker's "watch failed" lines with the same code do
            let codes = Set(sweeps.compactMap { $0["code"].str })
            let logged = s["workerLogLines"].list.filter { $0["event"].str == "kuumba_watch_failed" && codes.contains($0["code"].str ?? "") }.compactMap(when).max()
            out.append(KuumbaIssue(id: "watch:" + source, title: "Watching \(source) fails", people: names(J(sweeps.flatMap { $0["people"].list.compactMap(\.v) })),
                                   size: sweeps.reduce(0) { $0 + ($1["sweeps"].int ?? 1) }, unit: "sweeps", last: sweeps.compactMap(when).max() ?? logged))
        }
        for l in s["workerLogLines"].list {
            let event = l["event"].str ?? "event", code = l["code"].str ?? ""
            out.append(KuumbaIssue(id: "log:" + event + ":" + code, title: event.replacingOccurrences(of: "_", with: " ") + (code.isEmpty ? "" : " (\(code))"), size: l["lines"].int ?? 1, unit: "lines", runs: runs(l["exampleRuns"]), last: when(l)))
        }
        var connectors: [String: KuumbaIssue] = [:], order: [String] = []
        for c in s["connectorFailures"].list {
            let who = c["person"]["name"].str ?? "Someone", outcome = c["outcome"].str ?? "failed"
            let key = "connector:" + (c["person"]["id"].str ?? who) + ":" + outcome
            if connectors[key] == nil {
                order.append(key)
                connectors[key] = KuumbaIssue(id: key, title: "Connector calls \(outcome) for \(who)", people: [who], size: 0, unit: "calls")
            }
            connectors[key]!.size += c["calls"].int ?? 1
            if let t = when(c), t > (connectors[key]!.last ?? .distantPast) { connectors[key]!.last = t }
        }
        out += order.compactMap { connectors[$0] }
        // and what routine_health itself calls a problem
        for (list, kind) in [(h["helpers"], "helper"), (h["kuumbaRoutines"], "routine")] {
            for item in list.list {
                let name = item["name"].str ?? item["title"].str ?? item["id"].str ?? "A \(kind)"
                for p in item["problems"].list.compactMap({ $0.str ?? $0["text"].str ?? $0["problem"].str }) where !out.contains(where: { $0.id == "\(kind)-problem:\(name):\(p)" }) {
                    out.append(KuumbaIssue(id: "\(kind)-problem:\(name):\(p)", title: name + ": " + p, people: names(item["people"]), last: when(item)))
                }
            }
        }
        for p in h["problems"].list.compactMap({ $0.str }) where !out.contains(where: { $0.id == "problem:" + p }) { out.append(KuumbaIssue(id: "problem:" + p, title: p)) }
        // an undated issue takes the time of a dated one from the same run
        var runTime: [String: Date] = [:]
        for i in out { if let t = i.last { for r in i.runs { runTime[r] = max(runTime[r] ?? t, t) } } }
        for k in out.indices where out[k].last == nil { out[k].last = out[k].runs.compactMap { runTime[$0] }.max() }
        return Self.ordered(out)
    }

    /// Newest first; those with no time at all last, biggest first.
    static func ordered(_ issues: [KuumbaIssue]) -> [KuumbaIssue] {
        issues.enumerated().sorted { a, b in
            switch (a.element.last, b.element.last) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return (a.element.size, -a.offset) > (b.element.size, -b.offset)
            }
        }.map(\.element)
    }

    /// Issues not there last time and never announced before. Nothing is new on the first look.
    static func fresh(_ now: [KuumbaIssue], last: Set<String>?, told: Set<String>) -> [KuumbaIssue] {
        guard let last else { return [] }
        return now.filter { !last.contains($0.id) && !told.contains($0.id) }
    }
}
