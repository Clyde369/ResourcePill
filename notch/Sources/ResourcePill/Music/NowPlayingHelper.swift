import Foundation

/// Runs `Resources/nowplaying.js` under osascript: one long-lived watcher, plus a short run per command.
@MainActor final class NowPlayingHelper {
    var onMessage: ((HelperMessage) -> Void)?
    /// The watcher ended by itself.
    var onExit: (() -> Void)?
    /// How much slower than usual it looks; used from the next start.
    var pace = 1.0
    private var process: Process?

    static var scriptURL: URL? {
        if let bundled = Bundle.main.url(forResource: "nowplaying", withExtension: "js") { return bundled }
        // `swift run` has no resource bundle: use the file in the source tree.
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Resources/nowplaying.js").standardized
        return FileManager.default.fileExists(atPath: source.path) ? source : nil
    }

    private static func osascript(_ arguments: [String], scriptMode: Bool) -> Process? {
        guard let script = scriptURL else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", script.path] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["RP_SCRIPT"] = scriptMode ? "1" : "0"
        process.environment = environment
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        return process
    }

    /// Returns false if the helper could not be launched at all.
    func start(scriptMode: Bool) -> Bool {
        stop()
        guard let process = Self.osascript(scriptMode ? ["watch", "script"] : ["watch"], scriptMode: scriptMode) else { return false }
        process.environment?["RP_PACE"] = String(pace)
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { return false }
        self.process = process
        // Reads to the end of the stream, in order, so no line is lost when the helper exits.
        let reader = pipe.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            var buffer = LineBuffer()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                for message in buffer.append(chunk).compactMap(HelperMessage.parse) {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if self?.process === process { self?.onMessage?(message) }
                        }
                    }
                }
            }
            process.waitUntilExit()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.process === process else { return }
                    self.process = nil
                    self.onExit?()
                }
            }
        }
        return true
    }

    func stop() {
        let old = process
        process = nil
        old?.terminate()
    }

    /// The helper checks `pid` is still what is playing before it sends. `done(false)` if nothing was sent.
    func send(_ command: String, pid: Int32, value: Double? = nil, scriptMode: Bool, done: @escaping @MainActor (Bool) -> Void) {
        let arguments = ["send", command, String(pid)] + (value.map { [String($0)] } ?? [])
        guard let process = Self.osascript(arguments, scriptMode: scriptMode) else { return done(false) }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.terminationHandler = { process in
            let reply = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
            let sent = process.terminationStatus == 0 && reply.hasPrefix("sent")
            DispatchQueue.main.async { MainActor.assumeIsolated { done(sent) } }
        }
        do { try process.run() } catch { done(false) }
    }
}
