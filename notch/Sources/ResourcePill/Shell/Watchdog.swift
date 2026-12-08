import AppKit

/// Notes when the notch stops responding: if the main thread is stuck for more than two seconds, one
/// line goes to ~/Library/Logs/ResourcePill/hangs.log with what it was doing (never any content), and
/// another when it is back. Costs one tiny wake-up a second.
final class Watchdog: @unchecked Sendable {
    static let shared = Watchdog()
    private let lock = NSLock()
    private var answered = Date()
    private var stuckSince: Date?
    var describe: @MainActor () -> String = { "" }
    private var last = ""

    func start() {
        let q = DispatchQueue(label: "notch.watchdog", qos: .utility)
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(250))
        t.setEventHandler { [self] in
            DispatchQueue.main.async { [self] in
                let what = MainActor.assumeIsolated { describe() }
                lock.withLock { (answered, last) = (Date(), what) }
            }
            let (since, what) = lock.withLock { (answered, last) }
            let gap = Date().timeIntervalSince(since)
            if gap > 2, stuckSince == nil {
                stuckSince = since
                write("stuck since \(Self.stamp(since)) (\(what))")
            } else if gap < 1.5, let s = stuckSince {
                stuckSince = nil
                write("responding again after \(String(format: "%.1f", Date().timeIntervalSince(s))) s")
            }
        }
        t.resume()
        timer = t
    }
    private var timer: DispatchSourceTimer?

    private static func stamp(_ d: Date) -> String { d.formatted(.iso8601.time(includingFractionalSeconds: true)) }
    private func write(_ line: String) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/ResourcePill")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appending(path: "hangs.log")
        let text = Date().formatted(.iso8601) + " " + line + "\n"
        if let h = try? FileHandle(forWritingTo: f) {
            h.seekToEndOfFile()
            h.write(Data(text.utf8))
            try? h.close()
        } else {
            try? Data(text.utf8).write(to: f)
        }
    }
}
