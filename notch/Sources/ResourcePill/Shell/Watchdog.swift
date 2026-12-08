import AppKit

/// Notes when the notch stops responding: if the main thread is stuck for more than two seconds, one
/// line goes to ~/Library/Logs/ResourcePill/hangs.log with what it was doing (never any content), and
/// another when it is back. Costs one tiny wake-up a second. Time asleep (lid closed, screen off) never
/// counts: the clock it uses stops while the Mac sleeps, and it rests while the screens are dark.
final class Watchdog: @unchecked Sendable {
    static let shared = Watchdog()
    private let lock = NSLock()
    /// Seconds since boot, not counting sleep.
    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
    private var answered = Watchdog.now()
    private var stuckSince: (at: Double, wall: Date)?
    private var dark = false
    var describe: @MainActor () -> String = { "" }
    private var last = ""

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        for (n, isDark) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.willSleepNotification, true),
                            (NSWorkspace.screensDidWakeNotification, false), (NSWorkspace.didWakeNotification, false)] {
            ws.addObserver(forName: n, object: nil, queue: nil) { [self] _ in
                lock.withLock { dark = isDark; answered = Self.now() }
                if isDark { stuckSince = nil }
            }
        }
        let q = DispatchQueue(label: "notch.watchdog", qos: .utility)
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(250))
        t.setEventHandler { [self] in
            DispatchQueue.main.async { [self] in
                let what = MainActor.assumeIsolated { describe() }
                lock.withLock { (answered, last) = (Self.now(), what) }
            }
            let (since, what, isDark) = lock.withLock { (answered, last, dark) }
            guard !isDark else { return }
            let gap = Self.now() - since
            if gap > 2, stuckSince == nil {
                let wall = Date().addingTimeInterval(-gap)
                stuckSince = (since, wall)
                write("stuck since \(Self.stamp(wall)) (\(what))")
            } else if gap < 1.5, let s = stuckSince {
                stuckSince = nil
                write("responding again after \(String(format: "%.1f", Self.now() - s.at)) s")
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
