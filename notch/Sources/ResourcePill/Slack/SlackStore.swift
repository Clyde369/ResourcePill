import AppKit
import Observation
import SwiftUI

/// Your Slack: conversations, new messages as they come, and answering. Messages live in memory only.
@MainActor @Observable final class SlackStore {
    enum Status: Equatable { case signedOut, signingIn, connecting, connected, failed(String) }

    private(set) var status = Status.signedOut
    /// Messages arrive by themselves; otherwise they are looked for now and then.
    private(set) var live = false
    private(set) var team = ""
    private(set) var me = ""
    /// Newest first.
    private(set) var conversations: [SlackConversation] = []
    private(set) var users: [String: SlackUser] = [:]
    /// The last thing that went wrong when asked to do something.
    var problem: String?

    // Where the page is, and unsent text: kept here because pages go away when the notch closes.
    var selected: String?
    var thread: String?
    private(set) var replies: [SlackMessage] = []
    var drafts: [String: String] = [:]
    var visible = false { didSet { if visible != oldValue { seen() } } }
    /// The notch is open: worth looking for messages more often.
    @ObservationIgnored var open = false { didSet { if open != oldValue { schedulePoll() } } }
    @ObservationIgnored var performance = Performance.medium { didSet { if performance != oldValue { schedulePoll() } } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var api: SlackAPI?
    @ObservationIgnored private var socket: SlackSocket?
    @ObservationIgnored private let signer = SlackSignIn()
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var marks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var asking: Set<String> = []
    @ObservationIgnored private var wake: NSObjectProtocol?
    @ObservationIgnored private var leaving: Task<Void, Never>?
    /// Every try for a live connection: a forgotten or replaced token must not come back.
    @ObservationIgnored private var liveTry = 0
    /// Messages on their way, by draft: kept here, so that leaving the page cannot send one twice.
    private(set) var sending: Set<String> = []
    /// Every sign-in and sign-out starts a new life; answers to an earlier one are dropped.
    @ObservationIgnored private var life = 0
    /// Answers calls in checks and snapshots; nothing is launched then.
    @ObservationIgnored var fake: ((String, [String: String]) throws -> J)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        clientID = defaults.string(forKey: "slackClientID") ?? ""
        hasAppToken = defaults.bool(forKey: "slackAppToken")
    }

    // MARK: Set up

    /// Public, so it may live in the settings.
    var clientID: String { didSet { defaults.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "slackClientID") } }
    private(set) var hasAppToken: Bool
    var signedIn: Bool { switch status { case .connecting, .connected: true; case .failed: api != nil; default: false } }

    /// The app-level token (xapp-…) for the live connection. Straight into the Keychain.
    func keepAppToken(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SlackAuth.isAppToken(t) else { problem = "That isn't an app-level token. It starts with xapp-."; return }
        do {
            try SlackVault.save(Data(t.utf8), .app)
            problem = nil
            hasAppToken = true
            defaults.set(true, forKey: "slackAppToken")
            if api != nil { connectLive() }
        } catch { problem = error.localizedDescription }
    }
    func forgetAppToken() {
        liveTry += 1
        if !SlackVault.delete(.app) { problem = "The token is still in the Keychain: delete com.resourcepill.slack in Keychain Access" }
        hasAppToken = false
        defaults.set(false, forKey: "slackAppToken")
        socket?.stop()
        socket = nil
        live = false
        schedulePoll()
    }

    func start() {
        guard fake == nil, !LiveTest.on, api == nil, work == nil, defaults.bool(forKey: "slackSignedIn") else { return }
        status = .connecting
        let mine = begin()
        work = Task {
            // macOS may have to ask you first: not on the main thread
            let found = await Task.detached { Result { try SlackVault.load(.tokens).map { try JSONDecoder().decode(SlackTokens.self, from: $0) } } }.value
            guard mine == life else { return }
            work = nil
            switch found {
            case .success(let t?): connect(t)
            case .success(nil): status = .signedOut
            case .failure(let e): status = .failed(e.localizedDescription)
            }
        }
    }

    func stop() {
        life += 1
        liveTry += 1
        work?.cancel()
        work = nil
        poll?.cancel()
        marks.values.forEach { $0.cancel() }
        marks = [:]
        socket?.stop()
        socket = nil
        live = false
        api = nil
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
        wake = nil
    }
    private func begin() -> Int { life += 1; return life }

    func signIn() {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SlackAuth.isClientID(id) else { problem = "The Client ID is two numbers with a dot, like 1234567890.1234567890"; return }
        guard status != .signingIn else { return }
        problem = nil
        status = .signingIn
        let mine = begin(), request = SlackAuth.Request(clientID: id)
        work = Task {
            do {
                let code = try await signer.run(request)
                await leaving?.value
                let t = try await SlackAPI.exchange(code: code, request: request)
                guard mine == life else { return }
                try SlackVault.save(try JSONEncoder().encode(t), .tokens)
                defaults.set(true, forKey: "slackSignedIn")
                work = nil
                connect(t)
            } catch {
                guard mine == life else { return }
                work = nil
                status = .signedOut
                if !(error is CancellationError) { problem = error.localizedDescription }
            }
        }
    }
    func cancelSignIn() { signer.cancel() }

    /// Also tells Slack to forget this sign-in.
    func signOut() {
        problem = nil
        forget(revoke: true)
    }
    /// The old connection stops saving first, then the Keychain is emptied, then Slack is told. A new
    /// sign-in waits for all that, so nothing of the old one can come back or take the new one along.
    private func forget(revoke: Bool) {
        let old = api, before = leaving
        stop()
        defaults.set(false, forKey: "slackSignedIn")
        leaving = Task {
            await before?.value
            await old?.close()
            let gone = await Task.detached { SlackVault.delete(.tokens) }.value
            if !gone { problem = "The sign-in is still in the Keychain: delete com.resourcepill.slack in Keychain Access" }
            guard revoke, let old else { return }
            do { try await old.revoke() } catch let e as SlackError where e.signedOut {} catch {
                problem = "Signed out here, but Slack couldn't be told. Remove the app in Slack's settings to be sure."
            }
        }
        (conversations, users, replies, drafts) = ([], [:], [], [:])
        (selected, thread, team, me) = (nil, nil, "", "")
        status = .signedOut
    }

    func retry() {
        guard let api else { start(); return }
        status = .connecting
        load(api)
    }

    private func connect(_ t: SlackTokens) {
        _ = begin()
        me = t.user
        status = .connecting
        let api = SlackAPI(t) { new in try SlackVault.save(try JSONEncoder().encode(new), .tokens) }
        self.api = api
        wake = wake ?? NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.socket?.again()
                self?.catchUp()
            }
        }
        load(api)
        connectLive()
    }

    private func connectLive() {
        socket?.stop()
        socket = nil
        liveTry += 1
        guard hasAppToken else { return schedulePoll() }
        let mine = liveTry
        Task {
            let found = await Task.detached { try? SlackVault.load(.app) }.value
            guard mine == liveTry, hasAppToken, api != nil else { return }
            guard let data = found ?? nil else { return schedulePoll() }
            let s = SlackSocket(token: String(decoding: data, as: UTF8.self))
            s.onEvent = { [weak self] e in if let self, mine == liveTry { event(e) } }
            s.onState = { [weak self] on, trouble in
                guard let self, mine == liveTry else { return }
                let back = on && !live
                live = on
                if let trouble { problem = trouble.text }
                schedulePoll()
                if back { catchUp() } // what was said in between
            }
            socket = s
            s.start()
        }
    }

    // MARK: Asking Slack

    private func call(_ method: String, _ params: [String: String] = [:]) async throws -> J {
        if let fake { return try fake(method, params) }
        guard let api else { throw SlackError("You aren't signed in to Slack") }
        let mine = life
        do {
            let j = try await api.call(method, params)
            guard mine == life else { throw CancellationError() }
            return j
        } catch let e as SlackError where e.signedOut {
            if mine == life {
                forget(revoke: false)
                problem = e.text
            }
            throw e
        }
    }

    private func load(_ api: SlackAPI) {
        work?.cancel()
        let mine = life
        work = Task {
            do {
                try await loadAll()
                guard mine == life else { return }
                status = .connected
                await unreadMessages()
            } catch {
                guard mine == life, !(error is CancellationError) else { return }
                if status != .signedOut { status = .failed(error.localizedDescription) }
            }
        }
    }

    /// The conversations you are in, and who is in this workspace.
    func loadAll() async throws {
        team = (try? await call("team.info"))?["team"]["name"].str ?? ""
        var found: [SlackConversation] = [], cursor = "", pages = 0
        repeat {
            var p = ["types": "im,mpim,private_channel,public_channel", "exclude_archived": "true", "limit": "200"]
            if !cursor.isEmpty { p["cursor"] = cursor }
            let j = try await call("users.conversations", p)
            found += j["channels"].list.compactMap(SlackConversation.init)
            cursor = j["response_metadata"]["next_cursor"].str ?? ""
            pages += 1
        } while !cursor.isEmpty && pages < 5
        // what is known already stays
        for i in found.indices {
            if let old = conversations.first(where: { $0.id == found[i].id }) {
                (found[i].messages, found[i].loaded, found[i].mentions) = (old.messages, old.loaded, old.mentions)
                found[i].unread = max(found[i].unread, old.unread)
                found[i].latest = found[i].latest.slackTime > old.latest.slackTime ? found[i].latest : old.latest
                found[i].lastRead = found[i].lastRead.slackTime > old.lastRead.slackTime ? found[i].lastRead : old.lastRead
            }
        }
        conversations = found
        sort()
        cursor = ""
        pages = 0
        repeat {
            let j = try await call("users.list", cursor.isEmpty ? ["limit": "200"] : ["limit": "200", "cursor": cursor])
            var all = users
            for u in j["members"].list.compactMap(SlackUser.init) { all[u.id] = u }
            users = all
            cursor = j["response_metadata"]["next_cursor"].str ?? ""
            pages += 1
        } while !cursor.isEmpty && pages < 5
    }

    /// Slack only tells the unread count of direct messages, one at a time: the latest few, gently.
    private func unreadMessages() async {
        for c in conversations.filter({ $0.kind == .dm }).prefix(20) {
            guard let j = try? await call("conversations.info", ["channel": c.id]), let i = index(c.id) else { continue }
            let n = j["channel"]["unread_count_display"].int ?? 0
            conversations[i].lastRead = j["channel"]["last_read"].str ?? conversations[i].lastRead
            if selected != c.id || !visible { conversations[i].unread = max(conversations[i].unread, n) }
            if let m = SlackMessage(j["channel"]["latest"]) { conversations[i].add(m) }
            try? await Task.sleep(for: .milliseconds(fake == nil ? 1300 : 0))
            if Task.isCancelled { return }
        }
        sort()
    }

    func openConversation(_ id: String) {
        selected = id
        thread = nil
        replies = []
        seen()
        Task { await loadMessages(id) }
    }
    func loadMessages(_ id: String) async {
        do {
            let j = try await call("conversations.history", ["channel": id, "limit": "40"])
            guard let i = index(id) else { return }
            for m in j["messages"].list.compactMap(SlackMessage.init) where !m.isReply { conversations[i].add(m) }
            conversations[i].loaded = true
            problem = nil
            seen()
        } catch { fail(error) }
    }

    func openThread(_ ts: String) {
        thread = ts
        replies = []
        Task { await loadThread() }
    }
    private func loadThread() async {
        guard let id = selected, let ts = thread else { return }
        do {
            let j = try await call("conversations.replies", ["channel": id, "ts": ts, "limit": "100"])
            guard selected == id, thread == ts else { return }
            replies = j["messages"].list.compactMap(SlackMessage.init)
        } catch { fail(error) }
    }

    /// Sends as you. Returns whether Slack took it.
    @discardableResult func send(_ text: String, to id: String, thread ts: String?) async -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let box = Self.draft(id, ts)
        guard !t.isEmpty, sending.insert(box).inserted else { return false }
        defer { sending.remove(box) }
        guard t.count <= 4000 else { problem = SlackError.words("msg_too_long"); return false }
        var p = ["channel": id, "text": SlackText.escape(t)]
        if let ts { p["thread_ts"] = ts }
        do {
            let j = try await call("chat.postMessage", p)
            problem = nil
            if drafts[box] == text { drafts[box] = nil } // not what was typed meanwhile
            if var m = SlackMessage(j["message"]) {
                if m.user == nil { m.user = me }
                take(m, in: id)
            }
            return true
        } catch {
            fail(error)
            return false
        }
    }

    /// A thread has a draft of its own.
    static func draft(_ id: String, _ thread: String?) -> String { id + (thread.map { "/" + $0 } ?? "") }

    private func fail(_ e: Error) { if !(e is CancellationError) { problem = e.localizedDescription } }

    // MARK: What comes in

    func event(_ payload: J) {
        let e = payload["event"]
        guard e["type"].str == "message", let id = e["channel"].str else { return }
        // only what Slack sends for this very account
        guard !me.isEmpty, payload["authorizations"].list.contains(where: { $0["user_id"].str == me }) else { return }
        switch e["subtype"].str {
        case "message_deleted":
            guard let ts = e["deleted_ts"].str ?? e["previous_message"]["ts"].str else { return }
            if let i = index(id) { conversations[i].messages.removeAll { $0.ts == ts } }
            replies.removeAll { $0.ts == ts }
        case "message_changed":
            guard let m = SlackMessage(e["message"]) else { return }
            if let i = index(id), conversations[i].messages.contains(where: { $0.ts == m.ts }) { conversations[i].add(m) }
            if let i = replies.firstIndex(where: { $0.ts == m.ts }) { replies[i] = m }
        default:
            guard let m = SlackMessage(e) else { return }
            if index(id) == nil {
                // a conversation that is new to us
                var c = SlackConversation(J(["id": id, "is_im": e["channel_type"].str == "im", "is_mpim": e["channel_type"].str == "mpim", "is_private": e["channel_type"].str == "group", "name": id] as [String: Any]))
                c?.user = m.user == me ? nil : m.user
                if let c { conversations.append(c) }
                learn(id)
            }
            arrived(m, in: id)
        }
    }

    private func arrived(_ m: SlackMessage, in id: String) {
        let reply = m.isReply
        let new = take(m, in: id)
        if let u = m.user { learnUser(u) }
        guard new, m.user != me, let i = index(id), m.ts.slackTime > conversations[i].lastRead.slackTime else { return }
        let forMe = conversations[i].kind == .dm || conversations[i].kind == .group || SlackText.mentions(m.text, me)
        if visible, selected == id {
            if !reply, thread == nil { return seen() }
            if reply, thread == m.thread { return } // read in the thread; the conversation itself is not on screen
        }
        if !reply || forMe { conversations[i].unread += 1 }
        if forMe { conversations[i].mentions += 1 }
        if forMe || defaults.bool(forKey: "slackAllAlerts") { announce(m, conversations[i]) }
    }

    /// Puts a message where it belongs. False if it was there already (an answer to a send, and its event).
    @discardableResult private func take(_ m: SlackMessage, in id: String) -> Bool {
        guard let i = index(id) else { return false }
        defer { sort() }
        guard m.isReply else { return conversations[i].add(m) }
        if selected == id, thread == m.thread, !replies.contains(where: { $0.ts == m.ts }) { replies.append(m) }
        if counted.count > 1000 { counted.removeAll() }
        guard counted.insert(id + m.ts).inserted else { return false }
        if let p = conversations[i].messages.firstIndex(where: { $0.ts == m.thread }) { conversations[i].messages[p].replies += 1 }
        return true
    }
    @ObservationIgnored private var counted: Set<String> = []

    private func announce(_ m: SlackMessage, _ c: SlackConversation) {
        guard defaults.object(forKey: "slackAlerts") as? Bool ?? true else { return }
        let who = author(m), place = c.kind == .dm ? "" : " in " + title(c)
        let words = defaults.object(forKey: "slackPreviews") as? Bool ?? true ? plain(m) : "New message"
        // the notch opens where the alert was about, unless you are reading something
        if !visible {
            selected = c.id
            thread = m.isReply ? m.thread : nil
            replies = []
        }
        AlertCenter.shared.post(NotchAlert(symbol: "bubble.left.fill", tint: Color(hex: 0x36C5F0), title: who + place, detail: String(words.prefix(140)), tab: .slack))
    }

    /// You are looking at it: it is read, here and (a little later) in Slack.
    func seen() {
        guard visible, thread == nil, let id = selected, let i = index(id) else { return }
        if conversations[i].unread != 0 { conversations[i].unread = 0 }
        if conversations[i].mentions != 0 { conversations[i].mentions = 0 }
        guard let last = conversations[i].messages.last?.ts, last.slackTime > conversations[i].lastRead.slackTime, fake == nil || marksInChecks else { return }
        marks[id]?.cancel()
        marks[id] = Task {
            try? await Task.sleep(for: .seconds(3)) // Slack asks for patience here
            guard !Task.isCancelled, let i = index(id) else { return }
            conversations[i].lastRead = last
            _ = try? await call("conversations.mark", ["channel": id, "ts": last])
        }
    }
    @ObservationIgnored var marksInChecks = false

    // MARK: Without a live connection

    private func schedulePoll() {
        poll?.cancel()
        poll = nil
        guard !live, api != nil, open || performance.background else { return }
        let every: Double = open ? 15 : performance == .high ? 30 : 60
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(every))
                if Task.isCancelled { return }
                await self?.look()
            }
        }
    }
    private func catchUp() { Task { await look() } }

    /// The conversation on screen and the few latest ones.
    private func look() async {
        guard status == .connected else { if case .failed = status { retry() }; return }
        var ids = conversations.prefix(6).map(\.id)
        if let s = selected { ids = [s] + ids.filter { $0 != s } }
        for id in ids {
            guard let i = index(id) else { continue }
            let since = conversations[i].messages.last?.ts ?? conversations[i].lastRead
            let first = !conversations[i].loaded && conversations[i].messages.isEmpty
            guard let j = try? await call("conversations.history", ["channel": id, "limit": "15", "oldest": since]) else { continue }
            for m in j["messages"].list.compactMap(SlackMessage.init).reversed() where !m.isReply {
                if first { take(m, in: id) } else { arrived(m, in: id) }
            }
        }
    }

    // MARK: Names

    func index(_ id: String?) -> Int? { id.flatMap { i in conversations.firstIndex { $0.id == i } } }
    func conversation(_ id: String?) -> SlackConversation? { index(id).map { conversations[$0] } }
    var unread: Int { conversations.reduce(0) { $0 + ($1.kind == .dm || $1.kind == .group ? $1.unread : $1.mentions) } }

    func title(_ c: SlackConversation) -> String {
        switch c.kind {
        case .dm: c.user.map { $0 == me ? "You" : users[$0]?.name ?? "Direct message" } ?? "Direct message"
        case .group: groupName(c.name)
        default: "#" + c.name
        }
    }
    /// Slack calls them mpdm-anna--ben--carl-1.
    private func groupName(_ n: String) -> String {
        guard n.hasPrefix("mpdm-") else { return n }
        let names = n.dropFirst(5).replacing(#/-\d+$/#, with: "").components(separatedBy: "--")
        return names.isEmpty ? "Group" : names.joined(separator: ", ")
    }
    func author(_ m: SlackMessage) -> String { m.user == me && !me.isEmpty ? "You" : m.user.flatMap { users[$0]?.name } ?? m.author ?? "Someone" }
    func pieces(_ m: SlackMessage) -> [SlackText.Piece] {
        SlackText.pieces(m.text, name: { $0 == self.me ? "you" : self.users[$0]?.name }, channel: { id in self.conversation(id)?.name })
    }
    func plain(_ m: SlackMessage) -> String {
        let t = pieces(m).map(\.text).joined().replacingOccurrences(of: "\n", with: " ")
        return t.isEmpty ? (m.files == 1 ? "A file" : "\(m.files) files") : t
    }

    private func learnUser(_ id: String) {
        guard users[id] == nil, asking.insert(id).inserted else { return }
        Task {
            defer { asking.remove(id) }
            if let u = SlackUser((try? await call("users.info", ["user": id]))?["user"] ?? J(nil)) { users[id] = u }
        }
    }
    private func learn(_ id: String) {
        guard asking.insert(id).inserted else { return }
        Task {
            defer { asking.remove(id) }
            guard let j = try? await call("conversations.info", ["channel": id]), let c = SlackConversation(j["channel"]), let i = index(id) else { return }
            (conversations[i].name, conversations[i].kind, conversations[i].user) = (c.name, c.kind, c.user ?? conversations[i].user)
        }
    }
    private func sort() {
        let sorted = conversations.sorted { ($0.latest.slackTime, $0.id) > ($1.latest.slackTime, $1.id) }
        if sorted.map(\.id) != conversations.map(\.id) { conversations = sorted }
    }

    // MARK: Made-up content, for checks and snapshots

    func preview(_ list: [SlackConversation], users people: [SlackUser], me id: String, team name: String, live on: Bool = true) {
        fake = fake ?? { _, _ in J(["ok": true]) }
        conversations = list
        users = Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0) })
        (me, team, live, status) = (id, name, on, .connected)
        sort()
    }
    func previewThread(_ ts: String, _ messages: [SlackMessage]) { (thread, replies) = (ts, messages) }
}
