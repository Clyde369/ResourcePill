import Foundation

/// SSH to the homelab with this Mac's key, never a password. One connection is shared and kept a
/// minute, so looking every few seconds costs almost nothing on either side.
enum Remote {
    static let key = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh/homelab_ed25519")

    /// The laptop's own key, as it was set up. Anything else is refused.
    /// The host key each server must show: set in Settings → Features (optional).
    nonisolated(unsafe) static var pinOverride: [String: String]?
    static var pinned: [String: String] {
        if let o = pinOverride { return o }
        var out: [String: String] = [:]
        if !Site.homelabHostKey.isEmpty, !Site.homelabHost.isEmpty { out[Site.homelabHost] = Site.homelabHostKey }
        return out
    }
    /// This app's own list of known hosts: only keys that matched the pin get in.
    static let knownHosts = URL.applicationSupportDirectory.appending(path: "ResourcePill/known_hosts")

    enum HostKey: Equatable { case ok, changed(String), unreachable }

    /// On first contact: fetch the host's key, compare its fingerprint with the pin, keep it only if equal.
    static func trust(_ host: String) async -> HostKey {
        guard let want = pinned[host] else { return .ok }
        if let text = try? String(contentsOf: knownHosts, encoding: .utf8), text.split(separator: "\n").contains(where: { $0.hasPrefix(host + " ") }) { return .ok }
        let scan = await tool("/usr/bin/ssh-keyscan", ["-T", "5", "-t", "ed25519", host])
        let line = scan.split(separator: "\n").first { $0.hasPrefix(host + " ssh-ed25519 ") }.map(String.init)
        guard let line else { return .unreachable }
        let got = fingerprint(await tool("/usr/bin/ssh-keygen", ["-lf", "-"], input: line + "\n"))
        guard got == want else { return .changed(got ?? "unknown") }
        try? FileManager.default.createDirectory(at: knownHosts.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = (try? String(contentsOf: knownHosts, encoding: .utf8)) ?? ""
        try? (old + line + "\n").write(to: knownHosts, atomically: true, encoding: .utf8)
        return .ok
    }
    /// "256 SHA256:abc… comment (ED25519)" → "SHA256:abc…"
    static func fingerprint(_ s: String) -> String? { s.split(separator: " ").first { $0.hasPrefix("SHA256:") }.map(String.init) }

    private static func tool(_ path: String, _ args: [String], input: String? = nil) async -> String {
        await withCheckedContinuation { c in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            let out = Pipe(), inp = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.standardInput = input == nil ? FileHandle.nullDevice : inp
            p.terminationHandler = { _ in c.resume(returning: String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)) }
            do { try p.run() } catch { c.resume(returning: ""); return }
            if let input { try? inp.fileHandleForWriting.write(contentsOf: Data(input.utf8)); try? inp.fileHandleForWriting.close() }
        }
    }

    static func arguments(user: String, host: String) -> [String] {
        // the path is quoted: "Application Support" has a space, and ssh would split it
        let check: [String] = pinned[host] != nil ? ["-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile=\"" + knownHosts.path + "\""] : ["-o", "StrictHostKeyChecking=accept-new"]
        return ["-i", key.path, "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "ConnectTimeout=6"] + check + [
         "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2", "-o", "ControlMaster=auto", "-o", "ControlPersist=60",
         "-o", "ControlPath=~/.ssh/cm-notch-%C", "-o", "LogLevel=ERROR", "\(user)@\(host)"]
    }

    struct Result: Sendable {
        var status: Int32
        var out: String
        var err: String
        var ok: Bool { status == 0 }
    }

    /// Runs `command` (fixed text, never built from what someone typed) and returns what it printed.
    static func run(user: String, host: String, _ command: String, input: String? = nil, timeout: Double = 20) async -> Result {
        // a pinned host is checked before anything is sent; a different key means no connection at all
        switch await trust(host) {
        case .changed(let got): return Result(status: 255, out: "", err: "Host key verification failed: the server's key is now \(got)")
        case .unreachable: return Result(status: 255, out: "", err: "ssh: connect to host \(host) port 22: Operation timed out")
        case .ok: break
        }
        return await withCheckedContinuation { c in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            p.arguments = arguments(user: user, host: host) + [command]
            let (out, err, inp) = (Pipe(), Pipe(), Pipe())
            p.standardOutput = out
            p.standardError = err
            p.standardInput = input == nil ? FileHandle.nullDevice : inp
            let box = OnceBox(c)
            // both read to the end on their own threads, so a full pipe never stalls the process
            let collect = DispatchGroup()
            nonisolated(unsafe) var o = Data(), e = Data()
            collect.enter(); DispatchQueue.global().async { o = out.fileHandleForReading.readDataToEndOfFile(); collect.leave() }
            collect.enter(); DispatchQueue.global().async { e = err.fileHandleForReading.readDataToEndOfFile(); collect.leave() }
            p.terminationHandler = { p in
                collect.notify(queue: .global()) { box.resume(Result(status: p.terminationStatus, out: String(decoding: o, as: UTF8.self), err: String(decoding: e, as: UTF8.self))) }
            }
            do { try p.run() } catch {
                box.resume(Result(status: -1, out: "", err: "ssh could not start"))
                return
            }
            if let input {
                try? inp.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                try? inp.fileHandleForWriting.close()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        }
    }

    /// Single-quoted for the remote shell.
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

private final class OnceBox: @unchecked Sendable {
    private var c: CheckedContinuation<Remote.Result, Never>?
    private let lock = NSLock()
    init(_ c: CheckedContinuation<Remote.Result, Never>) { self.c = c }
    func resume(_ r: Remote.Result) { lock.withLock { c?.resume(returning: r); c = nil } }
}

/// A long run whose output arrives line by line (the AI terminal).
@MainActor final class RemoteStream {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    var onLine: (String) -> Void = { _ in }
    var onEnd: (Int32) -> Void = { _ in }

    func start(user: String, host: String, _ command: String, input text: String) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = Remote.arguments(user: user, host: host) + [command]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        let buffer = BridgeLines() // one reader at a time
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            let lines = buffer.append(d).map { String(decoding: $0, as: UTF8.self) }
            guard !lines.isEmpty else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { lines.forEach { self?.onLine($0) } } }
        }
        process.terminationHandler = { [weak self] p in
            let s = p.terminationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onEnd(s) } }
        }
        try process.run()
        try? input.fileHandleForWriting.write(contentsOf: Data(text.utf8))
        try? input.fileHandleForWriting.close()
    }
    func stop() { if process.isRunning { process.terminate() } }
}
