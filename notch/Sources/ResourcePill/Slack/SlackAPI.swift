import Foundation

/// Slack's Web API. Only ever talks to slack.com over HTTPS, and only puts a token in a header.
actor SlackAPI {
    private var tokens: SlackTokens
    private var renewing: Task<SlackTokens, Error>?
    private var closed = false
    private var unsaved = false
    private let session: URLSession
    private let keep: @Sendable (SlackTokens) throws -> Void

    init(_ tokens: SlackTokens, session: URLSession = SlackAPI.plain, keep: @escaping @Sendable (SlackTokens) throws -> Void) {
        (self.tokens, self.session, self.keep) = (tokens, session, keep)
    }

    /// No cookies, no cache on disk, no following to other places.
    static let plain: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c, delegate: StayHere(), delegateQueue: nil)
    }()
    private final class StayHere: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
    }

    func call(_ method: String, _ params: [String: String] = [:]) async throws -> J {
        let token = try await fresh().access
        do { return try await Self.send(method, params, token: token, session: session) }
        catch let e as SlackError where e.code == "token_expired" && tokens.refresh != nil {
            // the clock was wrong, or it was renewed meanwhile
            let now = tokens.access == token ? try await renew() : tokens
            return try await Self.send(method, params, token: now.access, session: session)
        }
    }

    private func fresh() async throws -> SlackTokens {
        if unsaved { save() } // the Keychain may be willing by now
        return tokens.stale() ? try await renew() : tokens
    }

    /// Each renewal key works once. Only one renewal runs; what it brings replaces the old key at once,
    /// saved or not, so that a used key is never tried again.
    private func renew() async throws -> SlackTokens {
        if let renewing { return try await renewing.value }
        let old = tokens
        guard let refresh = old.refresh else { throw SlackError(SlackError.words("token_expired"), code: "token_expired") }
        let task = Task { [session] in
            let j = try await Self.send("oauth.v2.access", ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": old.clientID], token: nil, session: session)
            return try self.settle(SlackTokens(j, clientID: old.clientID, old: old))
        }
        renewing = task
        defer { if renewing == task { renewing = nil } }
        return try await task.value
    }
    private func settle(_ new: SlackTokens?) throws -> SlackTokens {
        guard let new else {
            tokens.refresh = nil // used up, and nothing to show for it
            throw SlackError(SlackError.words("token_expired"), code: "token_expired")
        }
        tokens = new
        save()
        return new
    }
    private func save() {
        guard !closed else { return }
        unsaved = (try? keep(tokens)) == nil
    }

    /// From here on nothing is saved any more, whatever is still on its way.
    func close() { closed = true }
    /// Tells Slack to forget this sign-in. Only after `close`.
    func revoke() async throws {
        _ = try? await renewing?.value
        _ = try await Self.send("auth.revoke", [:], token: try await fresh().access, session: session)
    }

    static func exchange(code: String, request: SlackAuth.Request, session: URLSession = SlackAPI.plain) async throws -> SlackTokens {
        let j = try await send("oauth.v2.access", ["client_id": request.clientID, "code": code, "code_verifier": request.verifier, "redirect_uri": SlackAuth.redirect], token: nil, session: session)
        guard let t = SlackTokens(j, clientID: request.clientID) else { throw SlackError("Slack signed you in without a key for your own account") }
        return t
    }

    /// The address of a live connection. Needs the app's own token, not yours.
    static func socketURL(appToken: String, session: URLSession = SlackAPI.plain) async throws -> URL {
        let j = try await send("apps.connections.open", [:], token: appToken, session: session)
        guard let s = j["url"].str, let url = URL(string: s), isSlackSocket(url) else { throw SlackError("Slack gave no live connection") }
        return url
    }
    static func isSlackSocket(_ url: URL) -> Bool {
        url.scheme == "wss" && (url.host().map { $0 == "slack.com" || $0.hasSuffix(".slack.com") } ?? false)
    }

    private static func send(_ method: String, _ params: [String: String], token: String?, session: URLSession, attempt: Int = 0) async throws -> J {
        guard method.range(of: #"^[a-zA-Z0-9.]+$"#, options: .regularExpression) != nil, let url = URL(string: "https://slack.com/api/" + method) else { throw SlackError("Unknown request") }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if let token { r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        r.httpBody = form(params)
        let data: Data, answer: URLResponse
        do { (data, answer) = try await session.data(for: r) }
        catch is CancellationError { throw CancellationError() }
        catch { throw SlackError("Slack can't be reached", code: "offline") }
        let http = answer as? HTTPURLResponse
        if http?.statusCode == 429 {
            let wait = max(Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 5, 1)
            guard attempt < 1, wait <= 60 else { throw SlackError("Slack asked to slow down", code: "ratelimited") }
            try await Task.sleep(for: .seconds(wait))
            return try await send(method, params, token: token, session: session, attempt: attempt + 1)
        }
        guard http?.statusCode == 200, data.count < 16 << 20, let j = J(line: data) else { throw SlackError("Slack isn't answering properly", code: "offline") }
        guard j["ok"].bool else {
            let code = j["error"].str ?? "unknown"
            throw SlackError(SlackError.words(code), code: code)
        }
        return j
    }

    static func form(_ params: [String: String]) -> Data {
        var ok = CharacterSet.alphanumerics
        ok.insert(charactersIn: "-._~")
        func e(_ s: String) -> String { s.unicodeScalars.allSatisfy { $0.isASCII && ok.contains($0) } ? s : s.utf8.map { b in
            let u = Unicode.Scalar(b)
            return u.isASCII && ok.contains(u) ? String(Character(u)) : String(format: "%%%02X", b)
        }.joined() }
        return Data(params.sorted { $0.key < $1.key }.map { e($0.key) + "=" + e($0.value) }.joined(separator: "&").utf8)
    }
}

/// The live connection: Slack sends messages as they happen, so nothing has to ask.
@MainActor final class SlackSocket {
    var onEvent: (J) -> Void = { _ in }
    var onState: (_ live: Bool, _ problem: SlackError?) -> Void = { _, _ in }
    private let token: String
    private var work: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?

    init(token: String) { self.token = token }

    func start() {
        guard work == nil else { return }
        work = Task { [weak self] in
            var delay = 1.0
            while !Task.isCancelled {
                let began = Date.now
                do { try await self?.connection() }
                catch let e as SlackError where ["invalid_auth", "not_authed", "account_inactive", "token_revoked", "not_allowed_token_type"].contains(e.code) {
                    self?.onState(false, SlackError("Slack refused the app-level token", code: e.code))
                    return
                } catch {}
                guard self != nil, !Task.isCancelled else { return }
                self?.onState(false, nil)
                delay = Date.now.timeIntervalSince(began) > 60 ? 1 : min(delay * 2, 60)
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    func stop() {
        work?.cancel()
        work = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }
    /// After sleep the old one is dead without knowing.
    func again() { socket?.cancel(with: .goingAway, reason: nil) }

    private func connection() async throws {
        let s = SlackAPI.plain.webSocketTask(with: try await SlackAPI.socketURL(appToken: token))
        s.maximumMessageSize = 4 << 20
        try Task.checkCancellation()
        socket = s
        s.resume()
        let ping = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(45))
                s.sendPing { if $0 != nil { s.cancel() } }
            }
        }
        defer {
            ping.cancel()
            s.cancel(with: .goingAway, reason: nil)
            if socket === s { socket = nil }
        }
        while !Task.isCancelled {
            let data: Data = switch try await s.receive() {
            case .string(let t): Data(t.utf8)
            case .data(let d): d
            @unknown default: Data()
            }
            guard let j = J(line: data) else { continue }
            if let id = j["envelope_id"].str, let ack = try? JSONSerialization.data(withJSONObject: ["envelope_id": id]) {
                try await s.send(.string(String(decoding: ack, as: UTF8.self)))
            }
            switch j["type"].str {
            case "hello": onState(true, nil)
            case "events_api": onEvent(j["payload"])
            case "disconnect": return // Slack moves connections about once an hour
            default: break
            }
        }
    }
}
