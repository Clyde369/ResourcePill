import Foundation
import SwiftUI

struct SlackUser: Equatable {
    var id, name: String
    var avatar: URL?
    var bot = false
    init(id: String, name: String, avatar: URL? = nil) { (self.id, self.name, self.avatar) = (id, name, avatar) }
    init?(_ j: J) {
        guard let id = j["id"].str else { return nil }
        let p = j["profile"]
        func named(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }
        self.id = id
        name = named(p["display_name"].str) ?? named(p["real_name"].str) ?? named(j["real_name"].str) ?? named(j["name"].str) ?? id
        name = name.straight
        avatar = Self.picture(p["image_72"].str)
        bot = j["is_bot"].bool
    }
    /// Pictures only from where Slack keeps them.
    static func picture(_ s: String?) -> URL? {
        guard let s, let u = URL(string: s), u.scheme == "https", let h = u.host() else { return nil }
        return ["slack-edge.com", "slack.com", "gravatar.com", "wp.com"].contains { h == $0 || h.hasSuffix("." + $0) } ? u : nil
    }
}

struct SlackMessage: Identifiable, Equatable {
    var id: String { ts }
    var ts: String
    var user: String?
    var author: String? // bots and apps
    var text: String
    var thread: String?
    var replies = 0
    var edited = false
    var files = 0
    var date: Date { Date(timeIntervalSince1970: Double(ts) ?? 0) }
    /// An answer inside a thread, not shown in the channel itself.
    var isReply: Bool { thread != nil && thread != ts }

    /// Joins, topic changes and the like are not messages to anyone.
    private static let spoken: Set<String> = ["bot_message", "file_share", "thread_broadcast", "me_message"]
    init?(_ j: J) {
        guard let ts = j["ts"].str, Double(ts) != nil, j["subtype"].str.map(Self.spoken.contains) ?? true else { return nil }
        self.ts = ts
        user = j["user"].str
        author = (j["username"].str ?? j["bot_profile"]["name"].str)?.straight
        files = j["files"].list.count
        var t = j["text"].str ?? ""
        if t.isEmpty { t = j["attachments"].list.compactMap { $0["fallback"].str ?? $0["text"].str }.joined(separator: "\n") }
        text = String(t.prefix(8000)).straight
        thread = j["thread_ts"].str
        if j["subtype"].str == "thread_broadcast" { thread = nil }
        replies = j["reply_count"].int ?? 0
        edited = j["edited"]["ts"].str != nil
        if text.isEmpty, files == 0 { text = "(something the notch can't show)" }
    }
    init(ts: String, user: String, text: String) { (self.ts, self.user, self.text) = (ts, user, text) }
}

struct SlackConversation: Identifiable, Equatable {
    enum Kind: Int { case dm, group, channel, locked }
    var id: String
    var kind: Kind
    var name: String
    var user: String? // of a direct message
    var messages: [SlackMessage] = []
    var unread = 0
    var mentions = 0
    var lastRead = "0"
    var loaded = false
    var latest: String
    var private_: Bool { kind != .channel }
    var symbol: String {
        switch kind {
        case .dm: "person.fill"
        case .group: "person.2.fill"
        case .channel: "number"
        case .locked: "lock.fill"
        }
    }
    init?(_ j: J) {
        guard let id = j["id"].str else { return nil }
        self.id = id
        user = j["user"].str
        kind = j["is_im"].bool ? .dm : j["is_mpim"].bool ? .group : j["is_private"].bool ? .locked : .channel
        name = (j["name"].str ?? id).straight
        unread = j["unread_count_display"].int ?? 0
        lastRead = j["last_read"].str ?? "0"
        // milliseconds since 1970, when Slack says; otherwise as if long ago
        latest = j["updated"].dbl.map { String(format: "%.6f", $0 / 1000) } ?? "0"
    }
    static let keep = 200
    /// Puts a message in its place. False if it was there already.
    @discardableResult mutating func add(_ m: SlackMessage) -> Bool {
        if let i = messages.firstIndex(where: { $0.ts == m.ts }) {
            var new = m
            new.replies = max(new.replies, messages[i].replies)
            messages[i] = new
            return false
        }
        let at = messages.lastIndex { $0.ts.slackTime < m.ts.slackTime }.map { $0 + 1 } ?? 0
        messages.insert(m, at: at)
        if messages.count > Self.keep { messages.removeFirst(messages.count - Self.keep) }
        if m.ts.slackTime > latest.slackTime { latest = m.ts }
        return true
    }
}

extension String {
    /// Without the invisible characters that turn text around: a name should look like what it is.
    var straight: String { String(String.UnicodeScalarView(unicodeScalars.filter { !(0x202A...0x202E ~= $0.value) && !(0x2066...0x2069 ~= $0.value) && $0.value != 0x200E && $0.value != 0x200F })) }
    /// Slack's "1700000000.000100" as something to sort by.
    var slackTime: Double { Double(self) ?? 0 }
}

/// Slack's own text format.
enum SlackText {
    /// What you type, so that Slack shows exactly that.
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }
    struct Piece: Equatable {
        var text: String
        var link: URL?
        var mention = false
    }
    /// Names instead of codes, and links that may be opened (web and mail only).
    static func pieces(_ raw: String, name: (String) -> String?, channel: (String) -> String?) -> [Piece] {
        var out: [Piece] = [], rest = Substring(raw)
        func plain(_ s: Substring) { if !s.isEmpty { out.append(Piece(text: emoji(unescape(String(s))))) } }
        while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">") {
            plain(rest[..<open])
            let inner = rest[rest.index(after: open)..<close]
            let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let code = parts.first ?? "", label = parts.count > 1 && !parts[1].isEmpty ? unescape(parts[1]) : nil
            if code.hasPrefix("@") { out.append(Piece(text: "@" + (name(String(code.dropFirst())) ?? label ?? "someone"), mention: true)) }
            else if code.hasPrefix("#") { out.append(Piece(text: "#" + (label ?? channel(String(code.dropFirst())) ?? "channel"), mention: true)) }
            else if code.hasPrefix("!") {
                let word = code.hasPrefix("!subteam") ? label ?? "group" : label ?? String(code.dropFirst().prefix { $0.isLetter })
                out.append(Piece(text: word.hasPrefix("@") ? word : "@" + word, mention: true))
            } else {
                let url = URL(string: unescape(code))
                let safe = ["http", "https", "mailto"].contains(url?.scheme?.lowercased() ?? "")
                out.append(Piece(text: label ?? unescape(code).replacingOccurrences(of: "mailto:", with: ""), link: safe ? url : nil))
            }
            rest = rest[rest.index(after: close)...]
        }
        plain(rest)
        return out
    }
    static func mentions(_ raw: String, _ me: String) -> Bool { raw.contains("<@\(me)>") || raw.contains("<@\(me)|") || raw.contains("<!channel>") || raw.contains("<!here>") || raw.contains("<!everyone>") }

    private static let faces = ["+1": "👍", "thumbsup": "👍", "-1": "👎", "smile": "😄", "slightly_smiling_face": "🙂", "grinning": "😀", "joy": "😂", "heart": "❤️", "fire": "🔥", "tada": "🎉", "eyes": "👀",
                                "pray": "🙏", "ok_hand": "👌", "clap": "👏", "rocket": "🚀", "white_check_mark": "✅", "x": "❌", "warning": "⚠️", "wave": "👋", "thinking_face": "🤔", "sob": "😭", "sweat_smile": "😅",
                                "laughing": "😆", "100": "💯", "raised_hands": "🙌", "muscle": "💪", "sunglasses": "😎", "wink": "😉", "cry": "😢", "bulb": "💡"]
    private static func emoji(_ s: String) -> String {
        guard s.contains(":") else { return s }
        return s.replacing(#/:([a-z0-9_+\-]+):/#) { m in faces[String(m.1)] ?? String(m.0) }
    }
}
