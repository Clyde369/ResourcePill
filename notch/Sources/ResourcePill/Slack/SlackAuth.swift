import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Security

/// Signing in, without any secret in this app: you own a small private Slack app, and PKCE proves that
/// the sign-in and the exchange come from the same place. Only its public Client ID is needed.
enum SlackAuth {
    static let scheme = "resourcepill"
    static let redirect = "resourcepill://slack"
    /// Reading what you can see, and answering as you. Nothing that manages the workspace.
    static let scopes = ["channels:history", "channels:read", "channels:write", "groups:history", "groups:read", "groups:write", "im:history", "im:read", "im:write",
                         "mpim:history", "mpim:read", "mpim:write", "users:read", "chat:write", "team:read"]

    /// Slack's page for making the app, filled in.
    static var createAppURL: URL? {
        let manifest: [String: Any] = [
            "display_information": ["name": "ResourcePill Notch", "description": "My Slack messages in my Mac's notch"],
            "oauth_config": ["redirect_urls": [redirect], "scopes": ["user": scopes], "pkce_enabled": true],
            "settings": ["org_deploy_enabled": false, "socket_mode_enabled": true, "token_rotation_enabled": true,
                         "event_subscriptions": ["user_events": ["message.channels", "message.groups", "message.im", "message.mpim"]]],
        ]
        guard let json = try? JSONSerialization.data(withJSONObject: manifest, options: .sortedKeys) else { return nil }
        var c = URLComponents(string: "https://api.slack.com/apps")
        c?.queryItems = [URLQueryItem(name: "new_app", value: "1"), URLQueryItem(name: "manifest_json", value: String(decoding: json, as: UTF8.self))]
        return c?.url
    }

    struct Request {
        let verifier = random(48), state = random(24)
        let clientID: String
        var challenge: String { SlackAuth.base64url(Data(SHA256.hash(data: Data(verifier.utf8)))) }
        var url: URL? {
            var c = URLComponents(string: "https://slack.com/oauth/v2/authorize")
            c?.queryItems = [URLQueryItem(name: "client_id", value: clientID), URLQueryItem(name: "user_scope", value: SlackAuth.scopes.joined(separator: ",")),
                             URLQueryItem(name: "redirect_uri", value: SlackAuth.redirect), URLQueryItem(name: "state", value: state),
                             URLQueryItem(name: "code_challenge", value: challenge), URLQueryItem(name: "code_challenge_method", value: "S256")]
            return c?.url
        }
        /// The code in Slack's answer, only if it answers this very request.
        func code(from url: URL) throws -> String {
            guard url.scheme?.lowercased() == SlackAuth.scheme, url.host == "slack", let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { throw SlackError("Slack's answer made no sense") }
            func value(_ n: String) -> String? { items.filter { $0.name == n }.count == 1 ? items.first { $0.name == n }?.value : nil }
            guard value("state") == state else { throw SlackError("That answer belongs to another sign-in. Please try again.") }
            if let e = value("error") { throw SlackError(e == "access_denied" ? "Sign-in was cancelled" : SlackError.words(e)) }
            guard let code = value("code"), !code.isEmpty else { throw SlackError("Slack sent no sign-in code") }
            return code
        }
    }

    static func random(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        precondition(SecRandomCopyBytes(kSecRandomDefault, bytes, &b) == errSecSuccess, "no randomness")
        return base64url(Data(b))
    }
    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func isClientID(_ s: String) -> Bool { s.range(of: #"^\d{6,}\.\d{6,}$"#, options: .regularExpression) != nil }
    static func isAppToken(_ s: String) -> Bool { s.range(of: #"^xapp-[A-Za-z0-9-]{20,}$"#, options: .regularExpression) != nil }
}

struct SlackError: LocalizedError, Equatable {
    var text: String
    var code = ""
    init(_ text: String, code: String = "") { (self.text, self.code) = (text, code) }
    var errorDescription: String? { text }
    /// The token is no good any more: sign in again.
    var signedOut: Bool { ["invalid_auth", "not_authed", "token_revoked", "account_inactive", "invalid_refresh_token", "token_expired"].contains(code) }

    static func words(_ code: String) -> String {
        switch code {
        case "invalid_auth", "not_authed", "token_revoked", "account_inactive", "invalid_refresh_token", "token_expired": "Slack signed you out. Please sign in again."
        case "missing_scope", "no_permission", "restricted_action": "Slack doesn't allow that for this app"
        case "not_in_channel", "channel_not_found": "You aren't in that conversation any more"
        case "is_archived": "That conversation is archived"
        case "msg_too_long": "That message is too long for Slack"
        case "invalid_client_id", "bad_client_id": "Slack doesn't know that Client ID"
        case "bad_redirect_uri": "The Slack app is missing the address \(SlackAuth.redirect)"
        case "app_not_approved", "org_login_required", "unapproved_scope": "Your workspace's admins have to approve this app first"
        default: "Slack said: " + String(code.prefix(60)).replacingOccurrences(of: "_", with: " ")
        }
    }
}

/// What has to stay secret. Kept in the Keychain only, on this Mac only.
struct SlackTokens: Codable, Equatable {
    var access: String
    var refresh: String?
    var expires: Date?
    var user, team: String
    var clientID: String
    /// Renew ten minutes early.
    func stale(_ now: Date = .now) -> Bool { refresh != nil && (expires.map { $0.timeIntervalSince(now) < 600 } ?? false) }

    /// Slack puts a user's token under `authed_user` or at the top, depending on the method.
    init?(_ j: J, clientID: String, old: SlackTokens? = nil, now: Date = .now) {
        let u = j["authed_user"], from = u["access_token"].str != nil ? u : j
        guard let access = from["access_token"].str, access.hasPrefix("xox") else { return nil }
        self.access = access
        refresh = from["refresh_token"].str
        expires = from["expires_in"].dbl.map { now.addingTimeInterval($0) }
        guard let user = u["id"].str ?? j["user_id"].str ?? old?.user else { return nil }
        self.user = user
        team = j["team"]["id"].str ?? old?.team ?? ""
        self.clientID = clientID
    }
}

enum SlackVault {
    enum Item: String { case tokens, app }
    private static let service = "com.resourcepill.slack"
    private static func query(_ i: Item) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: i.rawValue] }

    static func save(_ data: Data, _ i: Item) throws {
        var q = query(i)
        let change: [CFString: Any] = [kSecValueData: data]
        var s = SecItemUpdate(q as CFDictionary, change as CFDictionary)
        if s == errSecItemNotFound {
            q[kSecValueData] = data
            q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            q[kSecAttrSynchronizable] = false
            s = SecItemAdd(q as CFDictionary, nil)
        }
        guard s == errSecSuccess else { throw SlackError("The Keychain refused to keep the sign-in (\(s))") }
    }
    /// nil: nothing kept. Throws when there is something but it may not be read (a locked or refused Keychain).
    static func load(_ i: Item) throws -> Data? {
        var q = query(i), out: CFTypeRef?
        q[kSecReturnData] = true
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        if s == errSecItemNotFound { return nil }
        guard s == errSecSuccess else { throw SlackError("The Keychain didn't hand over the sign-in. Allow ResourcePill, then try again.") }
        return out as? Data
    }
    /// False if it is still there.
    static func delete(_ i: Item) -> Bool { [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query(i) as CFDictionary)) }
}

/// Shows Slack's own page in the default browser and waits for its answer.
@MainActor final class SlackSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func run(_ request: SlackAuth.Request) async throws -> String {
        guard let url = request.url else { throw SlackError("That Client ID can't be used") }
        let answer: URL = try await withCheckedThrowingContinuation { c in
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: SlackAuth.scheme) { url, error in
                if let url { c.resume(returning: url) }
                else { c.resume(throwing: SlackError((error as? ASWebAuthenticationSessionError)?.code == .canceledLogin ? "Sign-in was cancelled" : "The sign-in page couldn't be shown")) }
            }
            s.presentationContextProvider = self
            session = s
            if !s.start() {
                session = nil
                // its handler is not called then
                c.resume(throwing: SlackError("The sign-in page couldn't be opened"))
            }
        }
        session = nil
        return try request.code(from: answer)
    }
    func cancel() { session?.cancel() }
    func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor { NSApp.windows.first { $0 is NotchPanel } ?? NSWindow() }
}
