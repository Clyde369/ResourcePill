import Foundation

/// The logic, on made-up fixtures: no network and no Keychain.
@MainActor enum KuumbaChecks {
    private static var count = 0
    private static func check(_ ok: Bool, _ what: String) {
        count += 1
        guard !ok else { return }
        print("FAILED kuumba: \(what)")
        exit(1)
    }
    private static func j(_ s: String) -> J { J(line: Data(s.utf8)) ?? J(nil) }

    /// Shaped like the real thing; everyone in it is made up.
    static let summary = #"""
    {"totals":{"runs":7},"runErrors":[{"code":"model_timeout","runs":2,"people":[{"name":"Ann Fake","email":"ann@example.com"}],"exampleRuns":["r-1","r-2"]}],
     "refusedTools":[{"tool":"send_mail","count":3,"people":[{"name":"Ben Fake"}],"exampleRuns":["r-3"]}],
     "toolErrors":[{"tool":"make_helper","errors":4,"empty":0,"people":[{"name":"Ann Fake","email":"ann@example.com"}],"exampleRuns":["r-4","r-4"]},
                   {"tool":"find_records","errors":1,"empty":7,"people":[{"name":"Ann Fake"}],"exampleRuns":["r-5"]},
                   {"tool":"read_record","errors":0,"empty":7,"people":[{"name":"Ben Fake"}],"exampleRuns":[]},{"tool":"describe","errors":0,"empty":2,"people":[],"exampleRuns":[]}],
     "emptyAnswers":{"runs":0,"people":[],"exampleRuns":[]},
     "helperWakes":[{"helper":{"name":"Morning brief"},"outcome":"could_not","wakes":2,"exampleRuns":["r-6"]}],
     "kuumbaRoutinesFailingNow":[{"name":"Invoice check","failures":1}],
     "watchFailures":[{"source":"calendar","sweeps":4,"people":[{"name":"Ann Fake"}]},{"source":"mail","sweeps":2,"people":[{"name":"Ben Fake"}]}],
     "workerLogLines":[{"event":"helper_source_failed","code":"42501","lines":2,"lastAt":"2026-12-02T09:48:48.775Z","exampleRuns":[]}],
     "connectorFailures":[{"person":{"id":"p1","name":"Ben Fake"},"tool":"PROXY","outcome":"refused","calls":1647,"lastAt":"2026-12-02T03:18:50.623Z"},
                          {"person":{"id":"p1","name":"Ben Fake"},"tool":"OUTLOOK","outcome":"refused","calls":3,"lastAt":"2026-12-02T10:07:08.580Z"},
                          {"person":{"id":"p2","name":"Ann Fake"},"tool":"PROXY","outcome":"failed","calls":330,"lastAt":"2026-12-02T11:02:51.459Z"}]}
    """#
    static let health = #"""
    {"helpers":[{"name":"Morning brief","problems":["missed 2 wakes"]}],"kuumbaRoutines":[{"name":"Invoice check","problems":["stale for 3 days"]}],"watchSourcesFailing":["mail"]}
    """#

    static func run() {
        // replies: plain JSON, and the same in an event stream
        let reply = #"{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"{\"totals\":{\"runs\":7}}"}]}}"#
        check(KuumbaClient.message(Data(reply.utf8), contentType: "application/json")?["id"].int == 2, "plain JSON")
        let sse = "event: message\r\nid: 1\r\ndata: \(reply)\r\n\r\n"
        let m = KuumbaClient.message(Data(sse.utf8), contentType: "text/event-stream; charset=utf-8")
        check(m?["id"].int == 2 && (try? KuumbaClient.toolResult(m!))?["totals"]["runs"].int == 7, "event stream")
        check(KuumbaClient.message(Data("data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\ndata: \(reply)\n\n".utf8), contentType: "text/event-stream")?["id"].int == 2, "progress first, answer after")
        check((try? KuumbaClient.toolResult(j(#"{"result":{"structuredContent":{"a":1},"content":[]}}"#)))?["a"].int == 1, "structured content")
        do { _ = try KuumbaClient.toolResult(j(#"{"result":{"isError":true,"content":[{"type":"text","text":"The read took too long"}]}}"#)); check(false, "too long") }
        catch { check((error as? KuumbaError)?.text.contains("too long") == true && (error as? KuumbaError)?.retry == true, "a read that took too long") }

        // what is sent
        let r = KuumbaClient.request(["jsonrpc": "2.0", "id": 1, "method": "tools/call"], token: "ktel_fixture_not_real_000000", session: "s-1", version: "2025-06-18")
        check(r.value(forHTTPHeaderField: "Origin") == nil && KuumbaClient.plain.configuration.httpAdditionalHeaders?["Origin"] == nil, "never an Origin header")
        check(r.value(forHTTPHeaderField: "Accept") == "application/json, text/event-stream" && r.value(forHTTPHeaderField: "Mcp-Session-Id") == "s-1" && r.httpMethod == "POST" && r.url?.host() == KuumbaClient.endpoint.host(), "headers")
        check(r.value(forHTTPHeaderField: "Authorization") == "Bearer ktel_fixture_not_real_000000" && !(r.url?.absoluteString.contains("ktel_") ?? true), "the token only in the header")

        // errors in plain words
        func says(_ s: Int, _ b: String) -> String { KuumbaError.from(status: s, body: Data(b.utf8)).text }
        check(says(401, #"{"error":"operator_token_invalid"}"#).hasPrefix("Token not accepted") && says(401, "").hasPrefix("Token not accepted"), "401")
        check(says(503, #"{"error":"telemetry_not_set_up"}"#).contains("isn't set up") && says(503, #"{"error":{"code":"telemetry_unavailable"}}"#).contains("unavailable"), "503")
        check(says(429, #"{"error":"rate_limited"}"#).contains("too often") && KuumbaError.from(status: 429, body: Data()).retry, "429")
        check(!says(500, #"{"error":"x"}"#).contains("ktel_"), "nothing echoed")
        check(KuumbaVault.looksRight("ktel_abcdefghijklmnop1234") && !KuumbaVault.looksRight("ktel_x") && !KuumbaVault.looksRight("xoxp-abcdefghijklmnop"), "token shape")

        // grouping
        let issues = KuumbaIssues.from(summary: j(summary), health: j(health))
        let ids = Set(issues.map(\.id))
        check(ids.contains("run:model_timeout") && ids.contains("refused:send_mail") && ids.contains("tool:make_helper") && ids.contains("tool:find_records"), "one per code and tool")
        let empty = issues.first { $0.id == "tool:empty" }
        check(empty?.size == 9 && empty?.note == "May be the input, not a bug" && empty?.title.contains("read_record") == true && !(empty?.title.contains("find_records") ?? true), "empty-only tools counted together")
        check(!ids.contains("empty-answers"), "no empty answers")
        check(ids.contains("watch:mail") && !ids.contains("watch:calendar"), "a recovered watch is dropped")
        check(ids.contains("log:helper_source_failed:42501") && ids.contains("wake:Morning brief:could_not") && ids.contains("routine:Invoice check"), "logs, wakes, routines")
        let ben = issues.first { $0.id == "connector:p1:refused" }
        check(ben?.size == 1650 && ben?.people == ["Ben Fake"] && issues.filter { $0.id.hasPrefix("connector:") }.count == 2, "connectors per person and outcome")
        check(ids.contains("helper-problem:Morning brief:missed 2 wakes") && ids.contains("routine-problem:Invoice check:stale for 3 days"), "routine_health problems")
        let dated = issues.prefix { $0.last != nil }
        check(zip(dated, dated.dropFirst()).allSatisfy { $0.last! >= $1.last! } && issues.dropFirst(dated.count).allSatisfy { $0.last == nil }, "newest first, undated last")
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let sorted = KuumbaIssues.ordered([KuumbaIssue(id: "old", title: "", size: 900, last: t0), KuumbaIssue(id: "none-big", title: "", size: 50), KuumbaIssue(id: "new", title: "", size: 1, last: t0 + 60), KuumbaIssue(id: "none-small", title: "", size: 2)])
        check(sorted.map(\.id) == ["new", "old", "none-big", "none-small"], "date beats size; size orders the undated")
        check(issues.first { $0.id == "tool:make_helper" }?.runs == ["r-4"] && issues.allSatisfy { !$0.people.joined().contains("@") }, "runs once each, names without emails")
        check(issues.first { $0.id == "tool:make_helper" }!.prompt == "Use the Kuumba telemetry MCP server. run_trace r-4 and tell me the cause, the fix and the file to change.", "the prompt")
        check(KuumbaIssues.from(summary: J(nil), health: J(nil)).isEmpty, "nothing")

        // what is new
        check(KuumbaIssues.fresh(issues, last: nil, told: []).isEmpty, "nothing is new on the first look")
        var less = Set(ids)
        less.remove("run:model_timeout")
        check(KuumbaIssues.fresh(issues, last: less, told: []).map(\.id) == ["run:model_timeout"], "a new issue")
        check(KuumbaIssues.fresh(issues, last: less, told: ["run:model_timeout"]).isEmpty, "never twice")
        var bigger = issues
        bigger[0].size += 100
        check(KuumbaIssues.fresh(bigger, last: ids, told: []).isEmpty, "a bigger issue is not a new one")
        print("kuumba: \(count) checks passed")
    }
}
