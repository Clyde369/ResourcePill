import Foundation

/// One look at the server.
struct LabHealth: Equatable {
    struct Drive: Equatable, Identifiable {
        var id: String { mount }
        var device, kind, mount: String
        var size, used: Int64 // bytes
        var fraction: Double { size > 0 ? Double(used) / Double(size) : 0 }
    }
    struct Disk: Equatable, Identifiable {
        var id: String { name }
        var name, model, link: String
        var size: Int64
        var spinning: Bool
    }
    struct Container: Equatable, Identifiable {
        var id: String { name }
        var name, status: String
        var up: Bool { status.hasPrefix("Up") }
    }
    var busy: UInt64 = 0, total: UInt64 = 0 // processor ticks, for the next look
    var cpu: Double? // 0...1, from the change since the last look
    var load = 0.0
    var cores = 1
    var uptime = 0.0
    var memTotal: Int64 = 0, memAvailable: Int64 = 0, swapTotal: Int64 = 0, swapFree: Int64 = 0
    var cpuTemp: Double?, diskTemp: Double? // °C
    var battery: Int?, charging: String?, onPower: Bool?
    var drives: [Drive] = []
    var disks: [Disk] = []
    var containers: [Container] = []

    var memory: Double { memTotal > 0 ? 1 - Double(memAvailable) / Double(memTotal) : 0 }
    var swap: Double { swapTotal > 0 ? 1 - Double(swapFree) / Double(swapTotal) : 0 }

    /// What the script below printed. Unknown lines are ignored, so a different server can't break it.
    init(_ text: String, previous: LabHealth? = nil) {
        var temps: [(String, Double)] = []
        for line in text.split(separator: "\n") {
            let p = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard let tag = p.first else { continue }
            switch tag {
            case "STAT" where p.count >= 6:
                let n = p.dropFirst(2).compactMap { UInt64($0) } // cpu user nice system idle iowait irq softirq steal
                guard n.count >= 4 else { continue }
                total = n.prefix(8).reduce(0, +)
                busy = total - n[3] - (n.count > 4 ? n[4] : 0)
                if let prev = previous, total > prev.total, busy >= prev.busy { cpu = min(Double(busy - prev.busy) / Double(total - prev.total), 1) }
            case "LOAD" where p.count > 1: load = Double(p[1]) ?? 0
            case "CPUS" where p.count > 1: cores = max(Int(p[1]) ?? 1, 1)
            case "UP" where p.count > 1: uptime = Double(p[1]) ?? 0
            case "MEM" where p.count > 2:
                let kb = (Int64(p[2]) ?? 0) * 1024
                switch p[1] {
                case "MemTotal:": memTotal = kb
                case "MemAvailable:": memAvailable = kb
                case "SwapTotal:": swapTotal = kb
                case "SwapFree:": swapFree = kb
                default: break
                }
            case "TEMP" where p.count > 2: if let m = Double(p[2]), m > 0, m < 150_000 { temps.append((p[1], m / 1000)) }
            case "BAT" where p.count > 1: (battery, charging) = (Int(p[1]), p.count > 2 ? p[2...].joined(separator: " ") : nil)
            case "AC" where p.count > 1: onPower = p[1] == "1"
            case "DF" where p.count >= 8:
                // device type size used available percent mount
                let mount = p[7...].joined(separator: " ")
                guard let size = Int64(p[3]), let used = Int64(p[4]), size > 0, !mount.hasPrefix("/boot") || mount == "/boot" else { continue }
                drives.append(Drive(device: p[1], kind: p[2], mount: mount, size: size * 1024, used: used * 1024))
            case "DISK" where p.count >= 3:
                guard let size = Int64(p[2]), size > 0, !p[1].hasPrefix("loop"), !p[1].hasPrefix("zram") else { continue }
                let rota = p.count > 3 && p[3] == "1"
                let link = p.count > 4 ? p[4] : ""
                disks.append(Disk(name: p[1], model: p.count > 5 ? p[5...].joined(separator: " ") : "", link: link, size: size, spinning: rota))
            case "CT" where p.count > 2:
                let rest = String(line.dropFirst(3))
                let parts = rest.split(separator: "\t", maxSplits: 1).map(String.init)
                if parts.count == 2 { containers.append(Container(name: parts[0], status: parts[1])) }
            default: break
            }
        }
        cpuTemp = temps.filter { $0.0 == "coretemp" || $0.0 == "k10temp" || $0.0 == "zenpower" }.map(\.1).max() ?? temps.filter { $0.0 == "acpitz" }.map(\.1).max()
        diskTemp = temps.filter { $0.0 == "nvme" || $0.0 == "drivetemp" }.map(\.1).max()
        drives.sort { $0.mount < $1.mount }
    }

    /// Only reads: nothing here can change the server.
    static let script = """
    printf 'STAT %s\\n' "$(head -1 /proc/stat)"
    printf 'LOAD %s\\n' "$(cat /proc/loadavg)"
    printf 'CPUS %s\\n' "$(nproc)"
    printf 'UP %s\\n' "$(cut -d' ' -f1 /proc/uptime)"
    grep -E '^(MemTotal|MemAvailable|SwapTotal|SwapFree):' /proc/meminfo | sed 's/^/MEM /'
    for h in /sys/class/hwmon/hwmon*; do n=$(cat "$h/name" 2>/dev/null); for t in "$h"/temp*_input; do [ -r "$t" ] && echo "TEMP $n $(cat "$t")"; done; done
    for b in /sys/class/power_supply/BAT*; do [ -r "$b/capacity" ] && echo "BAT $(cat "$b/capacity") $(cat "$b/status")"; done
    for a in /sys/class/power_supply/A*; do [ -r "$a/online" ] && echo "AC $(cat "$a/online")"; done
    df -PkT -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | tail -n +2 | sed 's/^/DF /'
    lsblk -dbno NAME,SIZE,ROTA,TRAN,MODEL 2>/dev/null | awk '{ if (NF < 4) $4 = "-"; print "DISK " $0 }'
    docker ps --format '{{.Names}}\t{{.Status}}' 2>/dev/null | sed 's/^/CT /'
    """
}

/// Warnings when the server is overworked, once per episode: no repeats while it stays that way, and
/// a little room before it counts as over, so a number sitting on the line does not flicker.
struct LabWatch {
    enum Kind: String, CaseIterable { case cpu, hot, memory, swap, disk, battery, down }
    struct Warning: Equatable { var kind: Kind; var title, detail: String }
    private(set) var active: Set<Kind> = []
    private var hotLooks = 0, busyLooks = 0, missed = 0

    mutating func look(_ h: LabHealth?) -> [Warning] {
        var now: Set<Kind> = [], say: [Kind: (String, String)] = [:]
        guard let h else {
            missed += 1
            if missed >= 3 { now.insert(.down); say[.down] = ("Homelab isn't answering", "Off, asleep or off the Wi-Fi") }
            return settle(now, say)
        }
        missed = 0
        // the processor: busy for a while, not a moment
        busyLooks = (h.cpu ?? 0) >= (active.contains(.cpu) ? 0.8 : 0.9) ? busyLooks + 1 : 0
        if busyLooks >= 3 { now.insert(.cpu); say[.cpu] = ("Homelab is working very hard", "Processor at \(Int((h.cpu ?? 0) * 100))%") }
        if let t = h.cpuTemp {
            hotLooks = t >= (active.contains(.hot) ? 85 : 90) ? hotLooks + 1 : 0
            if hotLooks >= 2 { now.insert(.hot); say[.hot] = ("Homelab is running hot", "Processor at \(Int(t))°C") }
        }
        if h.memory >= (active.contains(.memory) ? 0.88 : 0.93) { now.insert(.memory); say[.memory] = ("Homelab is almost out of memory", "\(Int(h.memory * 100))% in use") }
        if h.swapTotal > 0, h.swap >= (active.contains(.swap) ? 0.6 : 0.7) { now.insert(.swap); say[.swap] = ("Homelab is short of memory", "Swap is \(Int(h.swap * 100))% full, so it slows down") }
        if let d = h.drives.max(by: { $0.fraction < $1.fraction }), d.fraction >= (active.contains(.disk) ? 0.88 : 0.9) { now.insert(.disk); say[.disk] = ("A homelab drive is nearly full", "\(d.mount) is \(Int(d.fraction * 100))% full") }
        if let b = h.battery, h.onPower == false || h.charging == "Discharging", b <= (active.contains(.battery) ? 35 : 30) { now.insert(.battery); say[.battery] = ("Homelab is on battery", "\(b)% left: is it plugged in?") }
        return settle(now, say)
    }
    private mutating func settle(_ now: Set<Kind>, _ say: [Kind: (String, String)]) -> [Warning] {
        let new = now.subtracting(active)
        active = now
        return Kind.allCases.filter(new.contains).compactMap { k in say[k].map { Warning(kind: k, title: $0.0, detail: $0.1) } }
    }
}

/// A project folder name the server will accept as is: no quoting games, no hidden or odd names.
enum ProjectName {
    static func valid(_ s: String) -> Bool { s.range(of: #"^[a-z0-9][a-z0-9-]{0,40}$"#, options: .regularExpression) != nil }
    /// What someone typed, made into one.
    static func from(_ s: String) -> String {
        let t = s.lowercased().replacing(#/[^a-z0-9]+/#, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return String(t.prefix(41)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

/// One line of an AI terminal conversation.
struct LabLine: Identifiable, Equatable {
    enum Kind: Equatable { case you, ai, tool, problem, done }
    let id = UUID()
    var kind: Kind
    var text: String
}

/// Claude Code's stream-json, line by line.
enum ClaudeStream {
    enum Event: Equatable { case session(String), text(String), tool(String), result(String, error: Bool, session: String?), other }
    static func parse(_ line: String) -> Event {
        guard let j = J(line: Data(line.utf8)), let type = j["type"].str else { return .other }
        switch type {
        case "system": return j["session_id"].str.map(Event.session) ?? .other
        case "assistant":
            for c in j["message"]["content"].list {
                if c["type"].str == "text", let t = c["text"].str, !t.isEmpty { return .text(t) }
                if c["type"].str == "tool_use" { return .tool(describe(c["name"].str ?? "a tool", c["input"])) }
            }
            return .other
        case "result": return .result(j["result"].str ?? "", error: j["is_error"].bool, session: j["session_id"].str)
        default: return .other
        }
    }
    private static func describe(_ name: String, _ input: J) -> String {
        switch name {
        case "Bash": "Runs " + String((input["command"].str ?? "").prefix(160))
        case "Edit", "MultiEdit": "Edits " + (input["file_path"].str.map { ($0 as NSString).lastPathComponent } ?? "a file")
        case "Write": "Writes " + (input["file_path"].str.map { ($0 as NSString).lastPathComponent } ?? "a file")
        case "Read": "Reads " + (input["file_path"].str.map { ($0 as NSString).lastPathComponent } ?? "a file")
        default: name
        }
    }
    static func isSession(_ s: String) -> Bool { s.range(of: #"^[0-9a-fA-F-]{8,64}$"#, options: .regularExpression) != nil }
}
