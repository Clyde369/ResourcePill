import Foundation
import Observation
import Security

/// What the Windows ResourcePill shares: read-only numbers.
struct DesktopStats: Equatable {
    struct Disk: Equatable, Identifiable { var name: String; var use: Double; var temp: Double?; var id: String { name } }
    struct Volume: Equatable, Identifiable { var letter: String; var label: String; var used: Int64; var total: Int64; var id: String { letter }
        var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 } }
    var host = "", version = ""
    var uptime = 0
    var cpu = 0.0, gpu = 0.0, ram = 0.0, disk = 0.0
    var cpuTemp: Double?, gpuTemp: Double?
    var cpuDetail = "", gpuDetail = "", diskDetail = ""
    var ramUsed: Int64 = 0, ramTotal: Int64 = 0, vram: Int64 = 0
    var down = "", up = ""
    var disks: [Disk] = []
    var volumes: [Volume] = []

    init() {}
    init?(_ j: J) {
        guard j["cpu"]["use"].dbl != nil else { return nil }
        let f = { (v: Double?) in min(max(v ?? 0, 0), 1) }
        host = String((j["host"].str ?? "").prefix(40)); version = String((j["version"].str ?? "").prefix(20))
        uptime = j["uptime"].int ?? 0
        cpu = f(j["cpu"]["use"].dbl); gpu = f(j["gpu"]["use"].dbl); ram = f(j["ram"]["use"].dbl); disk = f(j["disk"]["use"].dbl)
        cpuTemp = j["cpu"]["temp"].dbl; gpuTemp = j["gpu"]["temp"].dbl
        cpuDetail = String((j["cpu"]["detail"].str ?? "").prefix(60)); gpuDetail = String((j["gpu"]["detail"].str ?? "").prefix(60)); diskDetail = String((j["disk"]["detail"].str ?? "").prefix(60))
        ramUsed = Int64(j["ram"]["used"].dbl ?? 0); ramTotal = Int64(j["ram"]["total"].dbl ?? 0); vram = Int64(j["gpu"]["vram"].dbl ?? 0)
        down = String((j["net"]["down"].str ?? "").prefix(20)); up = String((j["net"]["up"].str ?? "").prefix(20))
        disks = j["disks"].list.prefix(16).compactMap { d in d["name"].str.map { Disk(name: String($0.prefix(30)), use: f(d["use"].dbl), temp: d["temp"].dbl) } }
        volumes = j["volumes"].list.prefix(26).compactMap { v in
            guard let l = v["letter"].str, l.count == 2 else { return nil }
            return Volume(letter: l, label: String((v["label"].str ?? "").prefix(32)), used: Int64(v["used"].dbl ?? 0), total: Int64(v["total"].dbl ?? 0))
        }
    }
    /// The busiest of processor, graphics, memory and the fullest drive.
    var load: Double { max(cpu, gpu, ram > 0.85 ? ram : 0) }
}

/// The Windows PC's own stats, asked over the home network with the pairing code it shows.
@MainActor @Observable final class DesktopStore {
    enum Status: Equatable { case unpaired, unknown, ok, unreachable(String), refused }
    private(set) var status = Status.unknown
    private(set) var stats: DesktopStats?
    private(set) var history: [Double] = []
    private(set) var paired = DesktopVault.load() != nil
    var host = UserDefaults.standard.string(forKey: "desktopHost") ?? "" { didSet { UserDefaults.standard.set(host, forKey: "desktopHost") } }
    nonisolated static let port: UInt16 = 47_123

    /// 2 s while its page is open, 5 s while it's on the closed notch, 30 s otherwise.
    @ObservationIgnored var open = false { didSet { if open != oldValue { pace() } } }
    @ObservationIgnored var onEar = false { didSet { if onEar != oldValue { pace() } } }
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var previewing = false

    init() { if !paired { status = .unpaired } }

    func start() {
        guard !running, !LiveTest.on, !previewing else { return }
        running = true
        pace()
    }
    func stop() { running = false; loop?.cancel() }

    private func pace() {
        loop?.cancel()
        guard running, paired else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.look()
                guard let self else { return }
                let every: Double = open ? 2 : onEar ? 5 : 30
                try? await Task.sleep(for: .seconds(status == .ok ? every : max(every, 15)))
            }
        }
    }

    func look() async {
        guard let code = DesktopVault.load() else { status = .unpaired; return }
        guard Self.validHost(host) else { status = .unreachable("That address isn't valid"); return }
        switch await Self.fetch(host: host, code: code) {
        case .ok(let s):
            stats = s
            status = .ok
            history.append(s.load)
            if history.count > 60 { history.removeFirst(history.count - 60) }
        case .refused: status = .refused
        case .failed(let why): status = .unreachable(why)
        }
    }

    func pair(code raw: String) async -> Bool {
        let code = Self.normalise(raw)
        guard Self.validCode(code) else { status = .refused; return false }
        guard (try? DesktopVault.save(code)) != nil else { return false }
        paired = true
        status = .unknown
        await look()
        if status == .refused { forget(); status = .refused; return false }
        pace()
        return true
    }
    func forget() {
        DesktopVault.delete()
        paired = false
        stats = nil
        history = []
        status = .unpaired
        loop?.cancel()
    }

    /// "abcd 2345 wxyz" → "ABCD-2345-WXYZ"
    nonisolated static func normalise(_ s: String) -> String {
        let c = s.uppercased().filter { $0.isLetter || $0.isNumber }
        guard c.count == 12 else { return s.uppercased().trimmingCharacters(in: .whitespaces) }
        let a = Array(c)
        return String(a[0..<4]) + "-" + String(a[4..<8]) + "-" + String(a[8..<12])
    }
    nonisolated static func validCode(_ s: String) -> Bool { s.range(of: #"^[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}$"#, options: .regularExpression) != nil }
    /// Home-network addresses and plain names only.
    nonisolated static func validHost(_ s: String) -> Bool {
        if s.range(of: #"^(192\.168|10|172\.(1[6-9]|2[0-9]|3[01]))(\.\d{1,3}){2,3}$"#, options: .regularExpression) != nil { return true }
        return s.range(of: #"^[A-Za-z0-9-]{1,63}(\.local)?$"#, options: .regularExpression) != nil
    }

    enum Answer { case ok(DesktopStats), refused, failed(String) }

    /// A plain GET over TCP: home network only, no redirects, nothing kept.
    nonisolated static func fetch(host: String, code: String) async -> Answer {
        let request = "GET /stats HTTP/1.1\r\nHost: \(host)\r\nAuthorization: Bearer \(code)\r\nConnection: close\r\n\r\n"
        let raw: Data? = await Task.detached {
            var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
            var res: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, String(port), &hints, &res) == 0, let ai = res else { return nil }
            defer { freeaddrinfo(res) }
            let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var tv = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            // a short connect: a sleeping PC shouldn't hold things up
            let flags = fcntl(fd, F_GETFL)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            if connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) != 0 {
                guard errno == EINPROGRESS else { return nil }
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                guard poll(&p, 1, 2500) == 1 else { return nil }
                var err: Int32 = 0, len = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                guard err == 0 else { return nil }
            }
            _ = fcntl(fd, F_SETFL, flags)
            guard request.utf8.count == request.withCString({ send(fd, $0, strlen($0), 0) }) else { return nil }
            var data = Data(), buf = [UInt8](repeating: 0, count: 16384)
            while data.count < 512 * 1024 {
                let n = recv(fd, &buf, buf.count, 0)
                if n <= 0 { break }
                data.append(contentsOf: buf[..<n])
            }
            return data
        }.value
        guard let raw else { return .failed("The PC isn't answering. It's off, asleep, or sharing is off.") }
        return parse(raw)
    }

    nonisolated static func parse(_ raw: Data) -> Answer {
        guard let split = raw.range(of: Data("\r\n\r\n".utf8)) else { return .failed("The PC sent something odd") }
        let head = String(decoding: raw[..<split.lowerBound], as: UTF8.self)
        let status = head.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
        if status == 401 { return .refused }
        guard status == 200, let j = J(line: Data(raw[split.upperBound...])), let s = DesktopStats(j) else { return .failed("The PC sent something odd (\(status))") }
        return .ok(s)
    }

    func preview(_ s: DesktopStats) {
        previewing = true
        paired = true
        stats = s
        status = .ok
        history = (0..<60).map { 0.25 + 0.2 * abs(sin(Double($0) / 6)) }
    }
}

/// The pairing code, in the Keychain only.
enum DesktopVault {
    private static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.resourcepill.desktop-pairing", kSecAttrAccount: "pc"]
    static func save(_ code: String) throws {
        let data = Data(code.utf8)
        var s = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if s == errSecItemNotFound {
            var q = query
            q[kSecValueData] = data
            q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            q[kSecAttrSynchronizable] = false
            s = SecItemAdd(q as CFDictionary, nil)
        }
        guard s == errSecSuccess else { throw KuumbaError("The Keychain refused to keep the code") }
    }
    static func load() -> String? {
        var q = query, out: CFTypeRef?
        q[kSecReturnData] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }
    static func delete() { SecItemDelete(query as CFDictionary) }
}
