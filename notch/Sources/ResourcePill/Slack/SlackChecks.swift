import Foundation

/// The logic, without Slack: nothing is sent and no Keychain is touched.
@MainActor enum SlackChecks {
    private static var count = 0
    private static func check(_ ok: Bool, _ what: String) {
        count += 1
        guard !ok else { return }
        print("FAILED slack: \(what)")
        exit(1)
    }
    private static func j(_ s: String) -> J { J(line: Data(s.utf8)) ?? J(nil) }

    static func run() {
        signingIn()
        texts()
        messages()
        events()
        print("slack: \(count) checks passed")
    }

    private static func signingIn() {
        let r = SlackAuth.Request(clientID: "1234567890.9876543210")
        check(SlackAuth.base64url(Data([251, 255])) == "-_8", "base64url")
        check(r.verifier.count >= 43 && r.verifier.count <= 128 && r.challenge.count == 43 && r.challenge != r.verifier, "PKCE")
        let q = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)!
        check(q.host == "slack.com" && q.queryItems!.contains { $0.name == "code_challenge_method" && $0.value == "S256" } && !r.url!.absoluteString.contains(r.verifier) && !r.url!.absoluteString.lowercased().contains("secret"), "the link carries no secret")
        func answer(_ s: String) -> String? { try? r.code(from: URL(string: s)!) }
        check(answer("resourcepill://slack?code=abc&state=\(r.state)") == "abc", "the right answer")
        check(answer("resourcepill://slack?code=abc&state=other") == nil && answer("resourcepill://slack?code=abc") == nil, "someone else's answer")
        check(answer("https://slack?code=abc&state=\(r.state)") == nil && answer("resourcepill://evil?code=abc&state=\(r.state)") == nil, "from elsewhere")
        check(answer("resourcepill://slack?code=a&code=b&state=\(r.state)") == nil && answer("resourcepill://slack?error=access_denied&state=\(r.state)") == nil, "doubled or refused")
        check(SlackAuth.Request(clientID: "1").state != r.state, "never the same twice")
        check(SlackAuth.isClientID("1234567890.1234567890") && !SlackAuth.isClientID("xoxp-1") && !SlackAuth.isClientID("1.2"), "client id")
        check(SlackAuth.isAppToken("xapp-1-A0123456789-0123456789-abcdef") && !SlackAuth.isAppToken("xoxb-123456789012345678901234"), "app token")
        let now = Date(timeIntervalSince1970: 1000)
        let t = SlackTokens(j(#"{"authed_user":{"id":"U1","access_token":"xoxe.xoxp-1","refresh_token":"xoxe-1","expires_in":43200},"team":{"id":"T1"}}"#), clientID: "c", now: now)
        check(t?.user == "U1" && t?.team == "T1" && t?.refresh == "xoxe-1" && t?.stale(now) == false && t?.stale(now.addingTimeInterval(42700)) == true, "tokens of a user")
        let again = SlackTokens(j(#"{"access_token":"xoxp-2","refresh_token":"xoxe-2","expires_in":10}"#), clientID: "c", old: t, now: now)
        check(again?.user == "U1" && again?.access == "xoxp-2" && again?.team == "T1" && again?.stale(now) == true, "renewed")
        check(SlackTokens(j(#"{"authed_user":{"id":"U1"}}"#), clientID: "c") == nil && SlackTokens(j(#"{"access_token":"nope","authed_user":{"id":"U"}}"#), clientID: "c") == nil, "no token")
        check(SlackAPI.isSlackSocket(URL(string: "wss://wss-primary.slack.com/link")!) && !SlackAPI.isSlackSocket(URL(string: "wss://evilslack.com/")!) && !SlackAPI.isSlackSocket(URL(string: "ws://a.slack.com/")!), "only Slack's sockets")
        check(String(decoding: SlackAPI.form(["text": "a&b=c ü+\n", "channel": "C1"]), as: UTF8.self) == "channel=C1&text=a%26b%3Dc%20%C3%BC%2B%0A", "form")
        check(SlackAuth.createAppURL?.absoluteString.contains("pkce_enabled") == true, "the app's link")
        check(SlackUser.picture("https://avatars.slack-edge.com/a.png") != nil && SlackUser.picture("http://avatars.slack-edge.com/a.png") == nil && SlackUser.picture("https://slack-edge.com.evil.io/a") == nil, "pictures")
    }

    private static func texts() {
        func p(_ s: String) -> [SlackText.Piece] { SlackText.pieces(s, name: { ["U1": "Anna"][$0] }, channel: { _ in "general" }) }
        check(p("Hi <@U1>, see <https://x.com|this> &amp; <#C1>").map(\.text) == ["Hi ", "@Anna", ", see ", "this", " & ", "#general"], "names and links")
        check(p("<https://x.com|this>")[0].link?.host() == "x.com" && p("<file:///etc/hosts|x>")[0].link == nil && p("<javascript:alert(1)|x>")[0].link == nil && p("<slack://x|x>")[0].link == nil, "only web and mail links")
        check(p("a < b > c").map(\.text).joined().contains("a ") && p("<").map(\.text) == ["<"] && p("").isEmpty && p("<!here> <!subteam^S1|@team>").map(\.text) == ["@here", " ", "@team"], "odd text")
        check(SlackText.unescape(SlackText.escape("<@U1> & <!channel>")) == "<@U1> & <!channel>" && !SlackText.escape("<!channel>").contains("<"), "what you type cannot ping by accident")
        check(p("well :tada: 10:30:15 :nope:").map(\.text) == ["well 🎉 10:30:15 :nope:"], "emoji")
        check("gpj.\u{202E}exe".straight == "gpj.exe" && "Zoë 👍🏽".straight == "Zoë 👍🏽", "no turned-around text")
        check(SlackText.mentions("x <@U9> y", "U9") && !SlackText.mentions("<@U99>", "U9") && SlackText.mentions("<!here>", "U9"), "mentions")
    }

    private static func messages() {
        check(SlackMessage(j(#"{"ts":"1.1","user":"U1","text":"x"}"#)) != nil && SlackMessage(j(#"{"ts":"1.1","subtype":"channel_join"}"#)) == nil && SlackMessage(j(#"{"text":"x"}"#)) == nil, "what counts as a message")
        var c = SlackConversation(j(#"{"id":"D1","is_im":true,"user":"U1"}"#))!
        for ts in ["30.0", "10.0", "20.0", "10.0"] { c.add(SlackMessage(ts: ts, user: "U1", text: ts)) }
        check(c.messages.map(\.ts) == ["10.0", "20.0", "30.0"] && c.latest == "30.0", "in order, each once")
        for i in 100..<400 { c.add(SlackMessage(ts: "\(i).0", user: "U1", text: "")) }
        check(c.messages.count == SlackConversation.keep && c.messages.last?.ts == "399.0", "not without end")
    }

    private static func events() {
        let suite = "com.resourcepill.slackcheck", d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        defer { d.removePersistentDomain(forName: suite) }
        let s = SlackStore(defaults: d)
        s.preview([SlackConversation(j(#"{"id":"D1","is_im":true,"user":"U1"}"#))!, SlackConversation(j(#"{"id":"C1","name":"general"}"#))!], users: [SlackUser(id: "U1", name: "Anna")], me: "ME", team: "T")
        func got(_ ch: String, _ ts: String, _ user: String, _ text: String, _ more: String = "") { s.event(j(#"{"team_id":"T1","authorizations":[{"user_id":"ME"}],"event":{"type":"message","channel":"\#(ch)","ts":"\#(ts)","user":"\#(user)","text":"\#(text)"\#(more)}}"#)) }
        func clear() { while let a = AlertCenter.shared.current { AlertCenter.shared.clear(a.id) } }
        clear()
        got("D1", "100.1", "U1", "hello")
        check(s.conversation("D1")?.unread == 1 && s.unread == 1 && AlertCenter.shared.current?.title == "Anna" && AlertCenter.shared.current?.detail == "hello" && s.selected == "D1", "a direct message")
        got("D1", "100.1", "U1", "hello")
        check(s.conversation("D1")?.unread == 1, "sent twice counts once")
        clear()
        got("C1", "101.1", "U1", "just talk")
        check(s.conversation("C1")?.unread == 1 && AlertCenter.shared.current == nil && s.unread == 1, "channel talk is quiet")
        got("C1", "102.1", "U1", "<@ME> look")
        check(AlertCenter.shared.current?.title == "Anna in #general" && s.conversation("C1")?.mentions == 1, "a mention")
        clear()
        got("C1", "103.1", "ME", "mine")
        check(AlertCenter.shared.current == nil && s.conversation("C1")?.unread == 2, "your own message")
        d.set(false, forKey: "slackPreviews")
        got("D1", "104.1", "U1", "secret")
        check(AlertCenter.shared.current?.detail == "New message", "no words when switched off")
        d.set(false, forKey: "slackAlerts")
        clear()
        got("D1", "105.1", "U1", "x")
        check(AlertCenter.shared.current == nil, "alerts off")
        s.event(j(#"{"team_id":"T1","authorizations":[{"user_id":"OTHER"}],"event":{"type":"message","channel":"D1","ts":"106.1","user":"U1","text":"x"}}"#))
        check(s.conversation("D1")?.messages.last?.ts == "105.1", "not for this account")
        s.selected = "D1"
        s.visible = true
        check(s.conversation("D1")?.unread == 0, "seen is read")
        got("D1", "107.1", "U1", "while looking")
        check(s.conversation("D1")?.unread == 0, "read at once")
        s.event(j(#"{"authorizations":[{"user_id":"ME"}],"event":{"type":"message","subtype":"message_changed","channel":"D1","message":{"ts":"107.1","user":"U1","text":"edited","edited":{"ts":"1"}}}}"#))
        check(s.conversation("D1")?.messages.last?.text == "edited", "edits")
        s.event(j(#"{"authorizations":[{"user_id":"ME"}],"event":{"type":"message","subtype":"message_deleted","channel":"D1","deleted_ts":"107.1"}}"#))
        check(s.conversation("D1")?.messages.last?.ts == "105.1", "deletions")
        got("D1", "108.1", "U1", "in a thread", #","thread_ts":"100.1""#)
        check(s.conversation("D1")?.messages.first { $0.ts == "100.1" }?.replies == 1 && s.conversation("D1")?.messages.contains { $0.ts == "108.1" } == false, "a reply belongs to its thread")
        got("G9", "109.1", "U1", "new place", #","channel_type":"mpim""#)
        check(s.conversation("G9")?.kind == .group, "a new conversation")
        s.event(j(#"{"event":{"type":"message","channel":"D1","ts":"110.1","user":"U1","text":"for nobody"}}"#))
        check(s.conversation("D1")?.messages.contains { $0.ts == "110.1" } == false, "an event for nobody")
        // in a thread the conversation is not on screen
        s.selected = "C1"
        s.thread = "102.1"
        s.seen()
        let before = s.conversation("C1")!.unread
        got("C1", "111.1", "U1", "above the thread")
        check(s.conversation("C1")?.unread == before + 1, "unread while in a thread")
        got("C1", "112.1", "U1", "here", #","thread_ts":"102.1""#)
        check(s.conversation("C1")?.unread == before + 1 && s.replies.last?.ts == "112.1", "read in the thread")
        s.thread = nil
        s.seen()
        check(s.conversation("C1")?.unread == 0, "back in the conversation")
        check(s.title(SlackConversation(j(#"{"id":"G","is_mpim":true,"name":"mpdm-anna--ben-1"}"#))!) == "anna, ben", "group names")
        clear()
        s.visible = false
    }
}

/// A made-up slack.com, so that renewing the sign-in can be tried for real.
private final class FakeSlack: URLProtocol {
    nonisolated(unsafe) static var seen: [(method: String, token: String?, body: String)] = []
    static let lock = NSLock()
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let s = request.httpBodyStream {
            s.open()
            var b = [UInt8](repeating: 0, count: 4096)
            while case let n = s.read(&b, maxLength: 4096), n > 0 { body.append(contentsOf: b[..<n]) }
            s.close()
        }
        let method = request.url!.lastPathComponent, token = request.value(forHTTPHeaderField: "Authorization"), text = String(decoding: body, as: UTF8.self)
        let calls = Self.lock.withLock { () -> Int in
            Self.seen.append((method, token, text))
            return Self.seen.filter { $0.method == method }.count
        }
        var status = 200, headers = [String: String](), answer = #"{"ok":true}"#
        switch method {
        case "oauth.v2.access":
            Thread.sleep(forTimeInterval: 0.1) // so that both callers are waiting
            answer = text.contains("refresh_token=old") && calls == 1 ? #"{"ok":true,"authed_user":{"id":"U1","access_token":"xoxp-new","refresh_token":"new","expires_in":43200}}"# : #"{"ok":false,"error":"invalid_refresh_token"}"#
        case "slow" where calls == 1: (status, headers) = (429, ["Retry-After": "1"])
        case "gone": answer = #"{"ok":false,"error":"token_revoked"}"#
        case "away": (status, headers) = (302, ["Location": "https://evil.example/"])
        default: break
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension SlackChecks {
    static func server() {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeSlack.self]
        let session = URLSession(configuration: c)
        var old = SlackTokens(J(line: Data(#"{"authed_user":{"id":"U1","access_token":"xoxp-old","refresh_token":"old","expires_in":1}}"#.utf8))!, clientID: "1.2")!
        old.team = "T1"
        nonisolated(unsafe) var kept: [SlackTokens] = [], failures: [String] = []
        let api = SlackAPI(old, session: session) { kept.append($0) }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            async let a = api.call("one"), b = api.call("two"), c = api.call("three")
            if (try? await (a, b, c)) == nil { failures.append("three calls at once") }
            do { _ = try await api.call("slow") } catch { failures.append("waits when told to: \(error)") }
            do { _ = try await api.call("gone"); failures.append("revoked") } catch { if (error as? SlackError)?.signedOut != true { failures.append("revoked means signed out") } }
            if (try? await api.call("away")) != nil { failures.append("a redirect is not an answer") }
            if (try? await api.call("../evil")) != nil { failures.append("odd methods") }
            done.signal()
        }
        check2(done.wait(timeout: .now() + 20) == .success, "the fake server answers")
        let seen = FakeSlack.lock.withLock { FakeSlack.seen }
        // a Keychain that refuses: the new key is used all the same, the old one never again
        FakeSlack.lock.withLock { FakeSlack.seen = [] }
        nonisolated(unsafe) var refuse = true, saved: [SlackTokens] = []
        let stubborn = SlackAPI(old, session: session) { t in
            if refuse { throw SlackError("no") }
            saved.append(t)
        }
        // and one that is closed while it renews: nothing is saved
        nonisolated(unsafe) var late = 0
        Task.detached {
            if (try? await stubborn.call("one")) == nil { failures.append("works without the Keychain") }
            refuse = false
            if (try? await stubborn.call("two")) == nil { failures.append("and goes on") }
            FakeSlack.lock.withLock { FakeSlack.seen = [] }
            let leaving = SlackAPI(old, session: session) { _ in late += 1 }
            async let busy = leaving.call("one")
            try? await Task.sleep(for: .milliseconds(30))
            await leaving.close()
            _ = try? await busy
            do { try await leaving.revoke() } catch { failures.append("revokes with the renewed key: \(error)") }
            done.signal()
        }
        check2(done.wait(timeout: .now() + 20) == .success, "the fake server answers again")
        check2(saved.count == 1 && saved[0].refresh == "new", "saved as soon as the Keychain lets it")
        check2(late == 0, "nothing is saved after signing out")
        let last = FakeSlack.lock.withLock { FakeSlack.seen.last }
        check2(last?.method == "auth.revoke" && last?.token == "Bearer xoxp-new", "the live key is the one revoked")
        check2(failures.isEmpty, failures.joined(separator: "; "))
        check2(seen.filter { $0.method == "oauth.v2.access" }.count == 1, "the key is used once, however many wait")
        check2(kept.count == 1 && kept[0].refresh == "new" && kept[0].team == "T1", "and the new one is kept")
        check2(seen.first?.method == "oauth.v2.access" && seen[0].token == nil && !seen[0].body.contains("secret"), "no token and no secret with it")
        check2(seen.dropFirst().allSatisfy { $0.token == "Bearer xoxp-new" && !$0.body.contains("xox") }, "tokens travel in the header only")
        print("slack server: all good")
    }
    private static func check2(_ ok: Bool, _ what: String) {
        guard !ok else { return }
        print("FAILED slack server: \(what)")
        exit(1)
    }
}
