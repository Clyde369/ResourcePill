import Darwin
import Foundation
import IOKit
import IOKit.ps
import Observation

/// The Mac's numbers, straight from the kernel. Only runs while someone is looking.
@MainActor @Observable final class StatsStore {
    enum Pace { case off, slow, live }
    struct Memory: Equatable {
        var used: UInt64 = 0, total: UInt64 = ProcessInfo.processInfo.physicalMemory
        var pressure = Pressure.normal
        var fraction: Double { total == 0 ? 0 : Double(used) / Double(total) }
    }
    enum Pressure: Int { case normal = 1, warning = 2, critical = 4 }
    struct Battery: Equatable {
        var level = 0.0, charging = false, plugged = false
        /// Until empty or full; nil while macOS is still working it out.
        var minutes: Int?
    }
    static let length = 60
    /// Asked for once: each call takes another reference to the port.
    private static let host = mach_host_self()

    // 0...1
    private(set) var cpu = 0.0
    private(set) var gpu: Double?
    private(set) var cpuHistory: [Double] = []
    private(set) var cores: [[Double]] = []
    private(set) var memory = Memory()
    private(set) var diskFree: Int64 = 0
    private(set) var diskTotal: Int64 = 0
    /// Bytes per second.
    private(set) var down = 0.0
    private(set) var up = 0.0
    private(set) var downHistory: [Double] = []
    private(set) var upHistory: [Double] = []
    private(set) var battery: Battery?
    /// How hard the Mac works, 0...1, and in words.
    private(set) var score = 0.0
    private(set) var load = Load.idle

    @ObservationIgnored var pace = Pace.off { didSet { if pace != oldValue { restart() } } }
    @ObservationIgnored var every = (live: 1.0, slow: 5.0) { didSet { if every != oldValue { restart() } } }
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastTicks: [(busy: UInt32, total: UInt32)] = []
    @ObservationIgnored private var lastNet: (down: UInt64, up: UInt64, at: TimeInterval)?
    @ObservationIgnored private var count = 0
    @ObservationIgnored private var smooth = 0.0
    /// Snapshots bring their own numbers.
    @ObservationIgnored private var frozen = false

    func start() { sample(all: true) }
    func stop() { pace = .off }

    private func restart() {
        timer?.invalidate()
        timer = nil
        guard pace != .off, !frozen else { return }
        let every: TimeInterval = pace == .live ? self.every.live : self.every.slow
        sample(all: pace == .live)
        let t = Timer(timeInterval: every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample(all: false) } }
        t.tolerance = every * 0.2 // lets macOS fire it together with others
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func sample(all: Bool) {
        guard !frozen else { return }
        count += 1
        readCPU()
        readMemory()
        let graphics = Self.readGPU()
        // smoothed, and written only when the strip would visibly change
        let raw = Load.score(cpu: cpu, gpu: graphics, pressure: memory.pressure)
        smooth += (raw - smooth) * (count < 3 ? 1 : pace == .live ? 0.3 : 0.6)
        if abs(smooth - score) >= 0.03 { score = smooth }
        let level = Load.next(load, score: smooth)
        if level != load { load = level }
        guard pace == .live || all else { return }
        gpu = graphics
        readNetwork()
        if all || count % 20 == 0 {
            readDisk()
            battery = Self.readBattery()
        }
    }

    /// Only writes what changed visibly: a write redraws its readers.
    private func push(_ v: Double, _ list: inout [Double]) {
        list.append(v)
        if list.count > Self.length { list.removeFirst(list.count - Self.length) }
    }

    private func readCPU() {
        var n: natural_t = 0, info: processor_info_array_t?, size: mach_msg_type_number_t = 0
        guard host_processor_info(Self.host, PROCESSOR_CPU_LOAD_INFO, &n, &info, &size) == KERN_SUCCESS, let info else { return }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(size) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        let ticks = (0..<Int(n)).map { i -> (busy: UInt32, total: UInt32) in
            func t(_ s: Int32) -> UInt32 { UInt32(bitPattern: info[i * Int(CPU_STATE_MAX) + Int(s)]) }
            let busy = t(CPU_STATE_USER) &+ t(CPU_STATE_SYSTEM) &+ t(CPU_STATE_NICE)
            return (busy, busy &+ t(CPU_STATE_IDLE))
        }
        defer { lastTicks = ticks }
        guard lastTicks.count == ticks.count, !ticks.isEmpty else { return }
        var load: [Double] = [], busy = 0.0, total = 0.0
        for (a, b) in zip(lastTicks, ticks) {
            let d = Double(b.total &- a.total), u = Double(b.busy &- a.busy)
            load.append(d > 0 ? min(u / d, 1) : 0)
            busy += u
            total += d
        }
        guard total > 0 else { return }
        let now = busy / total
        // the closed ring shows whole percents: less than one is not worth a redraw
        if abs(now - cpu) >= 0.01 || pace == .live { cpu = now }
        guard pace == .live else { return }
        push(now, &cpuHistory)
        if cores.count != load.count { cores = load.map { _ in [] } }
        for i in load.indices { push(load[i], &cores[i]) }
    }

    private func readMemory() {
        var s = vm_statistics64(), size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &s) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(Self.host, HOST_VM_INFO64, $0, &size) } }
        guard ok == KERN_SUCCESS else { return }
        // what Activity Monitor calls "Memory Used": apps, wired, compressed
        let apps = UInt64(s.internal_page_count), purgeable = UInt64(s.purgeable_count) // counted at different moments: either can be the larger
        let pages = (apps > purgeable ? apps - purgeable : 0) + UInt64(s.wire_count) + UInt64(s.compressor_page_count)
        var m = Memory()
        m.used = min(pages * UInt64(getpagesize()), m.total)
        var level: Int32 = 1, len = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &len, nil, 0) == 0 { m.pressure = Pressure(rawValue: Int(level)) ?? .normal }
        if m.pressure != memory.pressure || abs(m.fraction - memory.fraction) >= 0.004 { memory = m }
    }

    private static func readGPU() -> Double? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var best: Double?
        while case let dev = IOIteratorNext(it), dev != 0 {
            defer { IOObjectRelease(dev) }
            if let p = IORegistryEntryCreateCFProperty(dev, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let u = p["Device Utilization %"] as? Int { best = max(best ?? 0, Double(u) / 100) }
        }
        return best
    }

    /// The physical links only: a VPN's traffic also passes through one of those.
    private func readNetwork() {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return }
        var rx: UInt64 = 0, tx: UInt64 = 0, at = 0
        buf.withUnsafeBytes { raw in
            while at + MemoryLayout<if_msghdr>.size <= len {
                let h = raw.loadUnaligned(fromByteOffset: at, as: if_msghdr.self)
                guard h.ifm_msglen > 0 else { break }
                if Int32(h.ifm_type) == RTM_IFINFO2, at + MemoryLayout<if_msghdr2>.size <= len {
                    let m = raw.loadUnaligned(fromByteOffset: at, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(m.ifm_index), &name) != nil, name[0] == 101, name[1] == 110 { // "en"
                        rx &+= m.ifm_data.ifi_ibytes
                        tx &+= m.ifm_data.ifi_obytes
                    }
                }
                at += Int(h.ifm_msglen)
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        defer { lastNet = (rx, tx, now) }
        guard let last = lastNet, now - last.at > 0.2, now - last.at < 10, rx >= last.down, tx >= last.up else { return }
        down = Double(rx - last.down) / (now - last.at)
        up = Double(tx - last.up) / (now - last.at)
        push(down, &downHistory)
        push(up, &upHistory)
    }

    private func readDisk() {
        let v = try? URL(fileURLWithPath: "/System/Volumes/Data").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        diskTotal = Int64(v?.volumeTotalCapacity ?? 0)
        diskFree = v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    private static func readBattery() -> Battery? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for s in list {
            guard let d = IOPSGetPowerSourceDescription(blob, s)?.takeUnretainedValue() as? [String: Any], d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let now = d[kIOPSCurrentCapacityKey] as? Int, let full = d[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let left = d[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1
            return Battery(level: Double(now) / Double(full), charging: charging, plugged: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue, minutes: left > 0 ? left : nil)
        }
        return nil
    }

    /// Believable numbers for pictures.
    func fake(score s: Double = 0.37) {
        frozen = true
        (score, load) = (s, Load.next(.idle, score: s))
        func wave(_ seed: Double, _ base: Double, _ amp: Double) -> [Double] {
            (0..<Self.length).map { i in
                let x = Double(i)
                return min(max(base + amp * (0.55 * sin(x * 0.19 + seed) + 0.3 * sin(x * 0.53 + seed * 2.3) + 0.25 * sin(x * 1.37 + seed * 4)), 0.02), 1)
            }
        }
        cpuHistory = wave(1, 0.34, 0.24)
        cpu = 0.37
        gpu = 0.18
        cores = (0..<10).map { wave(Double($0) * 1.7, $0 < 4 ? 0.42 : 0.2, $0 < 4 ? 0.36 : 0.2) }
        memory = Memory(used: 10_900_000_000, total: 17_179_869_184, pressure: .normal)
        (diskFree, diskTotal) = (212_000_000_000, 494_000_000_000)
        (down, up) = (4_360_000, 412_000)
        downHistory = wave(2, 0.3, 0.4).map { $0 * 6_000_000 }
        upHistory = wave(5, 0.2, 0.25).map { $0 * 1_400_000 }
        battery = Battery(level: 0.82, charging: false, plugged: false, minutes: 312)
    }

    func selfCheck() {
        sample(all: true)
        usleep(300_000)
        pace = .live
        precondition(memory.used > 0 && memory.fraction < 1, "memory")
        precondition(!cores.isEmpty && cores.allSatisfy { $0.allSatisfy { (0...1).contains($0) } }, "cores")
        precondition(cpu >= 0 && cpu <= 1, "cpu")
        precondition(diskTotal > diskFree && diskFree > 0, "disk")
        print("stats: cpu \(Int(cpu * 100))%, gpu \(gpu.map { "\(Int($0 * 100))%" } ?? "none"), memory \(Int(memory.fraction * 100))% \(memory.pressure), disk free \(diskFree / 1_000_000_000) GB, net \(Int(down))/\(Int(up)) B/s, battery \(battery.map { "\(Int($0.level * 100))%" } ?? "none")")
        stop()
    }
}

/// "4.2 MB", "850 KB": short and steady.
func shortBytes(_ b: Double) -> (value: String, unit: String) {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var v = max(b, 0), i = 0
    while v >= 999.5, i < units.count - 1 { (v, i) = (v / 1000, i + 1) }
    return (i < 2 || v >= 99.95 ? String(format: "%.0f", v) : String(format: "%.1f", v), units[i])
}
