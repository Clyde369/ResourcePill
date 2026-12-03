import SwiftUI
import Foundation
import Observation

struct GodEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var time: Date
    var command: String
    var reply: String
    var ok: Bool
}

/// God Mode's connection to the server: RCON through ~/rcon.py on the laptop, commands on stdin only.
@MainActor @Observable final class GodStore {
    enum Status: Equatable { case unknown, ok, unreachable(String) }
    private(set) var status = Status.unknown
    private(set) var players: [String] = []
    private(set) var log: [GodEntry] = []
    private(set) var items: [String] = []
    private(set) var busy = false
    var selected: String?

    @ObservationIgnored var open = false { didSet { if open != oldValue { open ? begin() : loop?.cancel() } } }
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var previewing = false

    static var host: String { MinecraftStore.host }
    static var user: String { MinecraftStore.user }
    private static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "ResourcePill")
    private static let logFile = dir.appending(path: "god-log.jsonl")
    private static let modItemsFile = dir.appending(path: "minecraft-items-mods.txt")

    init() { log = Self.readLog() }

    /// Every 10 s while open; every 30 s while it can't be reached.
    private func begin() {
        guard !previewing else { return }
        loop?.cancel()
        loop = Task { [weak self] in
            await self?.loadItems()
            while !Task.isCancelled {
                await self?.refresh()
                let ok = self?.status == .ok
                try? await Task.sleep(for: .seconds(ok ? 10 : 30))
            }
        }
    }

    func refresh() async {
        guard let reply = await send(["list"], logging: false)?.first, let names = GodConsole.players(reply) else { return }
        players = names
        if let s = selected, !names.contains(s) { selected = nil }
    }

    /// Sends commands; nil (and the reason in `status`) when it couldn't reach the server.
    @discardableResult
    func send(_ commands: [String], logging: Bool = true) async -> [String]? {
        let lines = commands.map { God.clean($0, limit: 1000) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return [] }
        let r = await Remote.run(user: Self.user, host: Self.host, "python3 ~/rcon.py -", input: lines.joined(separator: "\n") + "\n", timeout: 20)
        if let why = Self.problem(r) {
            status = .unreachable(why)
            if logging { remember(lines.joined(separator: "\n"), "Not sent: " + why, ok: false) }
            return nil
        }
        status = .ok
        var replies = r.out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if replies.last == "" { replies.removeLast() }
        if logging {
            for (i, c) in lines.enumerated() { remember(c, replies.indices.contains(i) ? replies[i] : "", ok: true) }
        }
        return replies
    }

    /// Plain words for what went wrong.
    nonisolated static func problem(_ r: Remote.Result) -> String? {
        if r.ok { return nil }
        let e = r.err
        if e.contains("ConnectionRefused") || e.contains("Connection refused") && !e.contains("port 22") { return "RCON refused: the server is down or still starting." }
        if e.contains("rcon.py") && e.contains("No such file") { return "rcon.py is missing on the laptop." }
        if e.contains("timed out") && !e.contains("port 22") || e.contains("socket.timeout") { return "RCON didn't answer: the server may be frozen." }
        if let state = MinecraftStore.sshProblem(r) {
            switch state {
            case .unreachable: return "Laptop offline: it's off, asleep or off Wi-Fi, or you're away from home."
            case .sshKey: return "SSH login failed: the laptop doesn't accept this Mac's key."
            case .hostKey: return "SSH refused: the laptop's host key has changed."
            default: break
            }
        }
        return String((e.split(separator: "\n").last.map(String.init) ?? "Unknown error").prefix(140))
    }

    // MARK: doing things

    func perform(_ action: GodAction, on player: String) async {
        guard let cmds = action.commands(player) else { return toast("Not sent", "That isn't valid for \(player).", ok: false) }
        await run(cmds, title: action.title)
    }
    func world(_ action: WorldAction) async { await run(action.commands, title: action.label) }
    func announce(_ text: String) async {
        let t = God.clean(text, limit: 200)
        guard !t.isEmpty else { return }
        await run(["tellraw @a " + Self.announcement(t)], title: "Announced")
    }
    func console(_ line: String) async {
        let l = God.clean(line, limit: 1000).drop { $0 == "/" }
        guard !l.isEmpty else { return }
        await run([String(l)], title: "Console")
    }

    private func run(_ cmds: [String], title: String) async {
        busy = true
        defer { busy = false }
        guard let replies = await send(cmds) else {
            if case .unreachable(let why) = status { toast("Server unreachable", why, ok: false) }
            return
        }
        // the first reply is the one that matters; the announcement's is empty
        let reply = replies.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "Done"
        toast(title, reply, ok: true)
        if cmds.contains(where: { $0.hasPrefix("kick ") || $0.hasPrefix("ban ") || $0.hasPrefix("kill ") }) { await refresh() }
    }

    /// The whole line from God, for announcements: [{"God"}, {": what you typed"}].
    nonisolated static func announcement(_ text: String) -> String {
        let parts: [[String: Any]] = [["text": "God", "color": "gold", "bold": true], ["text": ": " + text, "color": "yellow", "italic": true]]
        let data = (try? JSONSerialization.data(withJSONObject: parts, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private func toast(_ title: String, _ detail: String, ok: Bool) {
        AlertCenter.shared.post(NotchAlert(symbol: ok ? "bolt.fill" : "exclamationmark.triangle.fill", tint: ok ? Color.yellow : .orange, title: title, detail: String(detail.prefix(160)), tab: .homelab))
    }

    // MARK: the log, on this Mac only

    private func remember(_ command: String, _ reply: String, ok: Bool) {
        let e = GodEntry(time: .now, command: command, reply: reply, ok: ok)
        log.insert(e, at: 0)
        if log.count > 300 { log.removeLast(log.count - 300) }
        guard !previewing, var line = try? JSONEncoder.god.encode(e) else { return }
        line.append(0x0A)
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: Self.logFile) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: line)
            try? h.close()
        } else {
            try? line.write(to: Self.logFile)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.logFile.path)
        }
    }
    private static func readLog() -> [GodEntry] {
        guard let d = try? Data(contentsOf: logFile) else { return [] }
        return d.split(separator: 0x0A).suffix(300).compactMap { try? JSONDecoder.god.decode(GodEntry.self, from: Data($0)) }.reversed()
    }
    static var logPath: String { logFile.path }

    // MARK: items

    /// Vanilla from the app, the mods' from their jars on the laptop (looked at once a day).
    func loadItems() async {
        var all = Set<String>()
        if let url = Bundle.main.url(forResource: "minecraft-items", withExtension: "txt"), let t = try? String(contentsOf: url, encoding: .utf8) {
            all.formUnion(t.split(separator: "\n").map(String.init))
        }
        let age = (try? Self.modItemsFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { Date.now.timeIntervalSince($0) } ?? .infinity
        if age > 86400 {
            let r = await Remote.run(user: Self.user, host: Self.host, "nice -n 19 python3 -", input: Self.scanScript, timeout: 60)
            if r.ok, r.out.count > 100 {
                try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
                try? r.out.write(to: Self.modItemsFile, atomically: true, encoding: .utf8)
            }
        }
        if let t = try? String(contentsOf: Self.modItemsFile, encoding: .utf8) { all.formUnion(t.split(separator: "\n").map(String.init)) }
        items = all.filter(God.validItem).sorted()
    }

    /// Item models in each mod jar: a fair list of what can be given. Read-only.
    private static let scanScript = #"""
    import zipfile, glob, re, sys, os
    d = os.path.expanduser("~/minecraft")
    try:
        for l in open(os.path.expanduser("~/.config/kc.conf")):
            k, _, v = l.strip().partition("=")
            if k == "DIR": d = os.path.expanduser(v.strip())
    except OSError:
        pass
    ok = re.compile(r"^[a-z0-9_.-]+:[a-z0-9_.-]+$")
    found = set()
    for jar in glob.glob(os.path.join(d, "mods", "*.jar")):
        try:
            for n in zipfile.ZipFile(jar).namelist():
                m = re.match(r"^assets/([a-z0-9_.-]+)/models/item/([a-z0-9_.-]+)\.json$", n)
                if m and m.group(1) != "minecraft" and ok.match(m.group(1) + ":" + m.group(2)):
                    found.add(m.group(1) + ":" + m.group(2))
        except Exception:
            pass
    sys.stdout.write("\n".join(sorted(found)) + "\n")
    """#

    /// Best matches first: exact name, then starts with, then contains.
    func search(_ q: String, limit: Int = 60) -> [String] {
        let q = q.lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "_")
        guard !q.isEmpty else { return Array(items.lazy.filter { $0.hasPrefix("minecraft:") }.prefix(limit)) }
        var exact: [String] = [], starts: [String] = [], has: [String] = []
        for i in items {
            let name = i.split(separator: ":").last.map(String.init) ?? i
            if name == q || i == q { exact.append(i) } else if name.hasPrefix(q) { starts.append(i) } else if i.contains(q) { has.append(i) }
            if exact.count + starts.count >= limit { break }
        }
        return Array((exact + starts + has).prefix(limit))
    }

    /// Made-up players for snapshots.
    func preview(players: [String], items: [String], log: [GodEntry]) {
        previewing = true
        status = .ok
        self.players = players
        self.items = items
        self.log = log
        selected = players.first
    }
}

extension JSONEncoder { static let god: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }() }
extension JSONDecoder { static let god: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }() }
