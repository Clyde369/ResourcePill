import Foundation
import Security

/// The operator token. In the Keychain only, on this Mac only, under its own name.
enum KuumbaVault {
    private static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.resourcepill.kuumba-telemetry", kSecAttrAccount: "operator"]
    static func save(_ token: String) throws {
        let data = Data(token.utf8)
        var s = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if s == errSecItemNotFound {
            var q = query
            q[kSecValueData] = data
            q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            q[kSecAttrSynchronizable] = false
            s = SecItemAdd(q as CFDictionary, nil)
        }
        guard s == errSecSuccess else { throw KuumbaError("The Keychain refused to keep the token") }
    }
    static func load() throws -> String? {
        var q = query, out: CFTypeRef?
        q[kSecReturnData] = true
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        if s == errSecItemNotFound { return nil }
        guard s == errSecSuccess, let d = out as? Data else { throw KuumbaError("The Keychain didn't hand over the token") }
        return String(decoding: d, as: UTF8.self)
    }
    @discardableResult static func delete() -> Bool { [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query as CFDictionary)) }
    static func looksRight(_ s: String) -> Bool { s.range(of: #"^ktel_[A-Za-z0-9_\-]{16,}$"#, options: .regularExpression) != nil }
}

struct KuumbaError: LocalizedError, Equatable {
    var text: String
    var retry = false
    init(_ text: String, retry: Bool = false) { (self.text, self.retry) = (text, retry) }
    var errorDescription: String? { text }

    /// The server's own words, in plain English. Never echoes what was sent.
    static func from(status: Int, body: Data) -> KuumbaError {
        let j = J(line: body)
        let code = j?["error"].str ?? j?["error"]["code"].str ?? j?["code"].str ?? ""
        switch code {
        case "operator_token_invalid": return KuumbaError("Token not accepted. Check it in Settings.")
        case "telemetry_not_set_up": return KuumbaError("Telemetry isn't set up for this company yet")
        case "telemetry_unavailable": return KuumbaError("Telemetry is unavailable right now", retry: true)
        case "rate_limited": return KuumbaError("Asked too often. It tries again later.", retry: true)
        case "browser_not_allowed": return KuumbaError("The server took this for a browser")
        default: break
        }
        switch status {
        case 401: return KuumbaError("Token not accepted. Check it in Settings.")
        case 429: return KuumbaError("Asked too often. It tries again later.", retry: true)
        case 503: return KuumbaError("Telemetry is unavailable right now", retry: true)
        default: return KuumbaError("Telemetry answered \(status)", retry: status >= 500)
        }
    }
}

/// The telemetry server over MCP's streamable HTTP. Read only.
actor KuumbaClient {
    /// Your telemetry server, set in Settings → Features. No default: nothing is sent until you add one.
    static var endpoint: URL { Site.kuumbaURL ?? URL(string: "https://telemetry.invalid/mcp")! }
    private let token: String
    private let session: URLSession
    private var sessionID: String?
    private var version: String?
    private var next = 0

    init(token: String, session: URLSession = KuumbaClient.plain) { (self.token, self.session) = (token, session) }

    /// No cookies, no cache, no redirects to elsewhere.
    static let plain: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.timeoutIntervalForRequest = 45
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }()
    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
    }

    /// Exactly what goes out. No Origin header, ever: the server takes those for a browser.
    static func request(_ body: [String: Any], token: String, session: String?, version: String?) -> URLRequest {
        var r = URLRequest(url: endpoint)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let session { r.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
        if let version { r.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
        r.setValue(nil, forHTTPHeaderField: "Origin")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return r
    }

    /// The JSON-RPC answer, from plain JSON or from an event stream ("data:" lines).
    static func message(_ data: Data, contentType: String) -> J? {
        guard contentType.lowercased().contains("text/event-stream") else { return J(line: data) }
        var found: J?, event: [String] = []
        func flush() {
            if !event.isEmpty, let j = J(line: Data(event.joined(separator: "\n").utf8)), j["result"].v != nil || j["error"].v != nil { found = j }
            event = []
        }
        for raw in String(decoding: data, as: UTF8.self).components(separatedBy: "\n") {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            if line.isEmpty { flush() } else if line.hasPrefix("data:") { event.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)) }
        }
        flush()
        return found
    }

    /// What a tool answered: its structured content, or the JSON in its text.
    static func toolResult(_ m: J) throws -> J {
        if let e = m["error"]["message"].str { throw KuumbaError(tooLong(e) ? "The read took too long. It tries again later." : "Telemetry said: " + String(e.prefix(120)), retry: tooLong(e)) }
        let r = m["result"]
        let text = r["content"].list.compactMap { $0["text"].str }.joined(separator: "\n")
        if r["isError"].bool { throw KuumbaError(tooLong(text) ? "The read took too long. It tries again later." : "Telemetry said: " + String(text.prefix(160)), retry: tooLong(text)) }
        if r["structuredContent"].v != nil { return r["structuredContent"] }
        guard let j = J(line: Data(text.utf8)) else { throw KuumbaError("Telemetry answered something unreadable") }
        return j
    }
    private static func tooLong(_ s: String) -> Bool { ["too long", "timed out", "timeout", "time out"].contains { s.lowercased().contains($0) } }

    func call(_ tool: String, _ arguments: [String: Any]) async throws -> J {
        if sessionID == nil { try await open() }
        do { return try await invoke(tool, arguments) }
        catch let e as KuumbaError where e.text == "session" {
            // the server forgot us: once more, from the start
            (sessionID, version) = (nil, nil)
            try await open()
            return try await invoke(tool, arguments)
        }
    }

    private func invoke(_ name: String, _ arguments: [String: Any]) async throws -> J {
        try Self.toolResult(try await send(["method": "tools/call", "params": ["name": name, "arguments": arguments]]))
    }

    private func open() async throws {
        let m = try await send(["method": "initialize", "params": ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "resourcepill-notch", "version": "1"]]])
        version = m["result"]["protocolVersion"].str
        _ = try await send(["method": "notifications/initialized"], note: true)
    }

    private func send(_ body: [String: Any], note: Bool = false) async throws -> J {
        var b = body
        b["jsonrpc"] = "2.0"
        if !note {
            next += 1
            b["id"] = next
        }
        let r = Self.request(b, token: token, session: sessionID, version: version)
        let data: Data, answer: URLResponse
        do { (data, answer) = try await session.data(for: r) }
        catch is CancellationError { throw CancellationError() }
        catch { throw KuumbaError("Telemetry can't be reached", retry: true) }
        guard let http = answer as? HTTPURLResponse else { throw KuumbaError("Telemetry can't be reached", retry: true) }
        if let s = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !s.isEmpty { sessionID = s }
        if (http.statusCode == 404 || http.statusCode == 400), sessionID != nil, b["method"] as? String == "tools/call" { throw KuumbaError("session") }
        guard (200..<300).contains(http.statusCode) else { throw KuumbaError.from(status: http.statusCode, body: data) }
        if note { return J(nil) }
        guard data.count < 8 << 20, let m = Self.message(data, contentType: http.value(forHTTPHeaderField: "Content-Type") ?? "") else { throw KuumbaError("Telemetry answered something unreadable") }
        return m
    }
}
