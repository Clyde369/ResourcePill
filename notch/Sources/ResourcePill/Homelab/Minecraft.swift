import AppKit
import Network
import Observation
import SwiftUI
import UserNotifications

/// What is wrong, the first thing in the chain that fails. Each says what to do.
enum MCState: Equatable {
    case unknown
    case unreachable, sshKey, hostKey(String), helperMissing, helperFailed(String)
    case stopped, starting(Int?), frozen(Int?), playitOff, publicDown
    case up

    var ok: Bool { self == .up }
    var words: String {
        switch self {
        case .unknown: "Looking…"
        case .unreachable: "Can't reach the server laptop. It's off, asleep or off Wi-Fi, or you're away from home."
        case .sshKey: "Laptop is on, but SSH login failed: it doesn't accept this Mac's key. Run ssh-copy-id once (Homelab, Health)."
        case .hostKey(let got): "Laptop is on, but SSH login failed: its host key has changed (\(got.prefix(20))…). Not connecting until you check why."
        case .helperMissing: "Laptop is on, but the kc helper isn't installed (~/bin/kc)."
        case .helperFailed(let why): "Laptop is on, but kc failed: \(why)"
        case .stopped: "Minecraft server is stopped."
        case .starting(let up): "Starting…" + (up.map { " (\($0)s)" } ?? "")
        case .frozen(let up): "Server is starting or frozen: it has been running \(up.map(Self.time) ?? "a while") without answering."
        case .playitOff: "Server is up, but the public link is off. Friends outside can't join."
        case .publicDown: "Public link not responding. Friends outside can't join right now."
        case .up: "Server is up"
        }
    }
    var color: Color {
        switch self {
        case .up: .green
        case .starting, .unknown: .yellow
        default: .orange
        }
    }
    /// The same kind of trouble, whatever its numbers: for "did it change?".
    var kind: String {
        switch self {
        case .hostKey: "hostKey"
        case .helperFailed: "helperFailed"
        case .starting: "starting"
        case .frozen: "frozen"
        default: words
        }
    }
    static func time(_ s: Int) -> String { s >= 3600 ? "\(s / 3600)h \(s % 3600 / 60)m" : s >= 60 ? "\(s / 60)m \(s % 60)s" : "\(s)s" }
}

struct MCStatus: Equatable {
    var active = false, playit = false, rcon = false
    var uptime: Int?
    var memory: Int64?
    var players: [String] = []
    var world = "world"
    init() {}
    init?(_ j: J) {
        guard j["ok"].bool else { return nil }
        active = j["server"]["state"].str == "active"
        playit = j["playit"]["state"].str == "active"
        rcon = j["rcon"].bool
        uptime = j["server"]["uptime"].int
        memory = j["server"]["memory"].dbl.map { Int64($0) }
        players = j["players"].list.compactMap(\.str).filter { MinecraftStore.validName($0) }
        world = j["world"].str.flatMap { $0.isEmpty ? nil : $0 } ?? "world"
    }
}

/// A Minecraft server: everything goes through ~/bin/kc there.
@MainActor @Observable final class MinecraftStore {
    private(set) var state = MCState.unknown
    private(set) var status = MCStatus()
    private(set) var whitelist: [(name: String, offline: Bool)] = []
    private(set) var registered: Set<String> = []
    private(set) var busy: String?
    private(set) var checked: Date?
    /// kc ever answered: the chip shows from then on.
    private(set) var known = UserDefaults.standard.bool(forKey: "minecraftKnown")
    var problem: String?
    var note: String?

    static var host: String { Site.minecraftHost }
    static var user: String { Site.minecraftUser }
    static var publicName: String { Site.minecraftPublic }
    @ObservationIgnored var open = false { didSet { if open != oldValue { pace() } } }
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var publicFailingSince: Date?
    @ObservationIgnored private var running = false

    nonisolated static func validName(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9_]{3,16}$"#, options: .regularExpression) != nil }

    func start() {
        guard !running, !LiveTest.on else { return }
        running = true
        pace()
    }
    func stop() { running = false; loop?.cancel() }

    /// Every 30 s while it is on screen, every 2 minutes otherwise.
    private func pace() {
        loop?.cancel()
        guard running else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                let every: Double = self?.open == true ? 30 : 120
                try? await Task.sleep(for: .seconds(every))
            }
        }
    }

    private func kc(_ args: [String], timeout: Double = 25) async -> Remote.Result {
        // every argument is a fixed word or a checked name: nothing for a shell to interpret
        await Remote.run(user: Self.user, host: Self.host, (["~/bin/kc"] + args + ["--json"]).joined(separator: " "), timeout: timeout)
    }

    /// The first thing that fails, in order.
    func check() async {
        let before = state
        let next = await diagnose()
        state = next
        checked = .now
        if next.kind != before.kind, before != .unknown { announce(next, was: before) }
    }

    private func diagnose() async -> MCState {
        guard Site.minecraftReady else { return .helperFailed("add the server in Settings → Features") }
        guard await Self.answers(Self.host, 22) else { return .unreachable }
        if case .changed(let got) = await Remote.trust(Self.host) { return .hostKey(got) }
        let r = await kc(["status"])
        if let why = Self.sshProblem(r) { return why }
        guard let s = MCStatus(J(line: Data(r.out.utf8)) ?? J(nil)) else {
            let e = J(line: Data(r.out.utf8))?["error"].str
            return .helperFailed(e ?? "no answer")
        }
        status = s
        if !known { known = true; UserDefaults.standard.set(true, forKey: "minecraftKnown") }
        let justStarted = startedAt.map { Date.now.timeIntervalSince($0) < 180 } ?? false
        guard s.active else { return justStarted ? .starting(nil) : .stopped }
        guard await Self.ping(Self.host, 25565) != nil else {
            // it takes a minute or two to load the mods: not a failure yet
            return justStarted || (s.uptime ?? 0) < 180 ? .starting(s.uptime) : .frozen(s.uptime)
        }
        startedAt = nil
        guard s.playit || Self.publicName.isEmpty else { return .playitOff }
        if await publicAnswers() {
            publicFailingSince = nil
        } else {
            // the tunnel drops briefly after restarts: only after two minutes is it news
            let since = publicFailingSince ?? .now
            publicFailingSince = since
            if Date.now.timeIntervalSince(since) >= 120 { return .publicDown }
        }
        return .up
    }

    nonisolated static func sshProblem(_ r: Remote.Result) -> MCState? {
        if r.ok { return nil }
        let e = r.err
        if e.contains("Host key verification failed") || e.contains("IDENTIFICATION HAS CHANGED") { return .hostKey(e.components(separatedBy: "is now ").last.flatMap { $0.hasPrefix("SHA256") ? $0 : nil } ?? "changed") }
        if e.contains("Permission denied") { return .sshKey }
        if r.status == 127 || e.contains("No such file") || e.contains("not found") { return .helperMissing }
        if e.contains("timed out") || e.contains("No route") || e.contains("Host is down") || e.contains("refused") { return .unreachable }
        return r.out.contains("{") ? nil : .helperFailed("ssh: " + String(e.split(separator: "\n").last ?? "failed").prefix(120))
    }

    private func publicAnswers() async -> Bool {
        guard !Self.publicName.isEmpty else { return true } // no public address: nothing to check
        let (h, p) = await Self.srv(Self.publicName) ?? (Self.publicName, 17688)
        return await Self.ping(h, p) != nil
    }

    // MARK: actions

    private func act(_ label: String, _ args: [String], timeout: Double = 25, then: (() -> Void)? = nil) async {
        busy = label
        defer { busy = nil }
        let r = await kc(args, timeout: timeout)
        if let why = Self.sshProblem(r) { problem = why.words; return }
        let j = J(line: Data(r.out.utf8))
        if j?["ok"].bool == true {
            problem = nil
            note = j?["note"].str
            then?()
        } else {
            problem = j?["error"].str ?? "kc didn't answer"
        }
        await check()
    }

    func startServer() async {
        startedAt = .now
        state = .starting(nil)
        await act("Starting", ["start"])
    }
    /// Players see a 30-second warning first, so this takes a while when anyone is online.
    func stopServer() async { await act("Stopping", ["stop"], timeout: 90) }
    func restartServer() async {
        startedAt = .now
        await act("Restarting", ["restart"], timeout: 90) { self.state = .starting(nil) }
    }
    func restartPlayit() async { await act("Restarting playit", ["restart-playit"]) }

    func loadWhitelist() async {
        let r = await kc(["whitelist", "list"])
        guard let j = J(line: Data(r.out.utf8)), j["ok"].bool else { return }
        whitelist = j["whitelist"].list.compactMap { e in e["name"].str.map { (name: $0, offline: e["offline"].bool) } }
        let p = await kc(["players"])
        if let j = J(line: Data(p.out.utf8)), j["ok"].bool { registered = Set(j["registered"].list.compactMap(\.str)) }
    }
    func add(_ name: String) async -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard Self.validName(n) else { problem = "Names are 3 to 16 letters, numbers or _"; return false }
        await act("Adding \(n)", ["whitelist", "add", n])
        await loadWhitelist()
        return problem == nil
    }
    func remove(_ name: String) async {
        guard Self.validName(name) else { return }
        await act("Removing \(name)", ["whitelist", "remove", name])
        await loadWhitelist()
    }
    func player(_ verb: String, _ name: String) async {
        guard ["kick", "op", "deop", "resetpassword"].contains(verb), Self.validName(name) else { return }
        await act(verb.capitalized, [verb, name])
    }

    /// Made-up values for snapshots: never the real server.
    func preview(_ state: MCState, players: [String]) {
        self.state = state
        status = MCStatus()
        status.active = state != .stopped
        status.playit = true
        status.uptime = 4210
        status.players = players
        known = true
        whitelist = ["Steve_01", "Alex_02", "Builder_03"].map { (name: $0, offline: true) } + [(name: "OldName", offline: false)]
    }

    // MARK: telling you

    private func announce(_ now: MCState, was: MCState) {
        guard UserDefaults.standard.object(forKey: "minecraftAlerts") as? Bool ?? true else { return }
        let title = now.ok ? "Minecraft is back up" : now.kind == "starting" ? "Minecraft is starting" : "Minecraft: " + (now.words.split(separator: ".").first.map(String.init) ?? "")
        AlertCenter.shared.post(NotchAlert(symbol: "cube.fill", tint: now.color, title: title, detail: now.ok ? "\(status.world) · \(status.players.count) online" : now.words, tab: .homelab))
        // only inside the app: without a bundle the notification centre stops the process
        guard Bundle.main.bundleIdentifier != nil else { return }
        let body = now.words
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let n = UNMutableNotificationContent()
            n.title = title
            n.body = body
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "minecraft-\(UUID())", content: n, trigger: nil))
        }
    }

    // MARK: the network, from the Mac

    /// Something listens on that port.
    static func answers(_ host: String, _ port: UInt16, timeout: Double = 3) async -> Bool {
        await withCheckedContinuation { c in
            let conn = NWConnection(host: .init(host), port: .init(rawValue: port)!, using: .tcp)
            let once = Once()
            conn.stateUpdateHandler = { s in
                switch s {
                case .ready: once.run { c.resume(returning: true) }; conn.cancel()
                case .failed, .cancelled: once.run { c.resume(returning: false) }
                case .waiting: once.run { c.resume(returning: false) }; conn.cancel()
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.run { c.resume(returning: false) }; conn.cancel() }
        }
    }

    /// A Minecraft status ping: (online, max), or nil.
    static func ping(_ host: String, _ port: Int) async -> (Int, Int)? {
        await Task.detached { () -> (Int, Int)? in
            var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
            var res: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, String(port), &hints, &res) == 0, let ai = res else { return nil }
            defer { freeaddrinfo(res) }
            let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var tv = timeval(tv_sec: 4, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            guard connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 else { return nil }
            let request = SLP.request(host: host, port: port)
            guard request.withUnsafeBytes({ send(fd, $0.baseAddress, $0.count, 0) }) == request.count else { return nil }
            var data = Data(), buf = [UInt8](repeating: 0, count: 8192)
            while data.count < 65536 {
                let n = recv(fd, &buf, buf.count, 0)
                if n <= 0 { break }
                data.append(contentsOf: buf[..<n])
                if let r = SLP.answer(data) { return r }
            }
            return SLP.answer(data)
        }.value
    }

    /// _minecraft._tcp SRV record, read with macOS's own dig.
    static func srv(_ name: String) async -> (String, Int)? {
        await Task.detached {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/dig")
            p.arguments = ["+short", "+time=3", "+tries=1", "SRV", "_minecraft._tcp." + name]
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            p.waitUntilExit()
            return SLP.srv(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }.value
    }
}

private final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func run(_ f: () -> Void) { lock.withLock { if !done { done = true; f() } } }
}

/// The Minecraft status protocol, for 1.16.5 (protocol 754).
enum SLP {
    static func varint(_ v: Int) -> [UInt8] {
        var n = UInt32(truncatingIfNeeded: v), out: [UInt8] = []
        repeat {
            var b = UInt8(n & 0x7F)
            n >>= 7
            if n != 0 { b |= 0x80 }
            out.append(b)
        } while n != 0
        return out
    }
    static func readVarint(_ d: [UInt8], _ i: inout Int) -> Int? {
        var n = 0, shift = 0
        while i < d.count, shift < 35 {
            let b = d[i]
            i += 1
            n |= Int(b & 0x7F) << shift
            if b & 0x80 == 0 { return n }
            shift += 7
        }
        return nil
    }
    static func request(host: String, port: Int) -> Data {
        let h = Array(host.utf8)
        let body = varint(0) + varint(754) + varint(h.count) + h + [UInt8(port >> 8 & 0xFF), UInt8(port & 0xFF)] + varint(1)
        return Data(varint(body.count) + body + [1, 0])
    }
    /// (online, max) from a full answer; nil while incomplete or wrong.
    static func answer(_ data: Data) -> (Int, Int)? {
        let d = [UInt8](data)
        var i = 0
        guard let len = readVarint(d, &i), d.count >= i + len, readVarint(d, &i) == 0, let n = readVarint(d, &i), d.count >= i + n,
              let j = J(line: Data(d[i..<(i + n)])) else { return nil }
        return (j["players"]["online"].int ?? 0, j["players"]["max"].int ?? 0)
    }
    /// "0 5 17688 play.example.net." → ("play.example.net", 17688)
    static func srv(_ s: String) -> (String, Int)? {
        guard let line = s.split(separator: "\n").first else { return nil }
        let p = line.split(separator: " ")
        guard p.count == 4, let port = Int(p[2]), port > 0, port < 65536 else { return nil }
        return (String(p[3].hasSuffix(".") ? p[3].dropLast() : p[3]), port)
    }
}
