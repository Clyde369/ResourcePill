import AppKit
import Observation

/// Follows the branch this copy was built from on GitHub. When something new is pushed it pulls it,
/// builds it quietly in the background, and swaps it in once nothing would be interrupted.
/// Only the official repository; only fast-forwards; never over changes you made yourself.
@MainActor @Observable final class Updater {
    enum State: Equatable {
        case off(String), checking, upToDate, available(String), building, ready, failed(String)
    }
    struct Build: Equatable { var source = "", commit = "", branch = "", subject = "" }

    private(set) var state = State.checking
    let built: Build?
    var auto = UserDefaults.standard.object(forKey: "autoUpdate") as? Bool ?? true {
        didSet { UserDefaults.standard.set(auto, forKey: "autoUpdate"); if auto { Task { await check() } } }
    }
    /// Nothing would be interrupted (not recording, not summarising, no answer coming).
    @ObservationIgnored var idle: () -> Bool = { true }
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var busy = false

    nonisolated static let official = #"^(https://github\.com/|git@github\.com:)Clyde369/ResourcePill(\.git)?/?$"#
    nonisolated private static let staging = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "ResourcePill/update")
    nonisolated private static let log = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/ResourcePill/update.log")

    init() {
        built = Bundle.main.url(forResource: "build", withExtension: "json").flatMap { try? Data(contentsOf: $0) }.flatMap { J(line: $0) }.map {
            Build(source: $0["source"].str ?? "", commit: $0["commit"].str ?? "", branch: $0["branch"].str ?? "", subject: $0["subject"].str ?? "")
        }
    }

    /// Tells the swap script this copy really started. Called before anything else at launch.
    static func started() {
        let commit = Bundle.main.url(forResource: "build", withExtension: "json").flatMap { try? Data(contentsOf: $0) }.flatMap { J(line: $0)?["commit"].str } ?? ""
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try? Data(commit.utf8).write(to: staging.appending(path: "started"))
    }

    func start() {
        guard timer == nil else { return }
        // a swap that had to be undone: don't try that commit again
        if let failed = try? String(contentsOf: Self.staging.appending(path: "failed"), encoding: .utf8) {
            UserDefaults.standard.set(failed.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "updateFailedFor")
            try? FileManager.default.removeItem(at: Self.staging.appending(path: "failed"))
        }
        announceIfUpdated()
        Task { try? await Task.sleep(for: .seconds(60)); await check() }
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { Task { await self?.check() } } }
        timer?.tolerance = 5 * 60
    }

    var version: String {
        guard let b = built, b.commit.count >= 7 else { return "" }
        return String(b.commit.prefix(7)) + (b.branch.isEmpty ? "" : " on " + b.branch)
    }

    // MARK: checking

    func check() async {
        guard !busy else { return }
        if case .ready = state { return }
        guard let b = built, !b.commit.isEmpty, !b.branch.isEmpty, b.branch != "HEAD", Self.isRepo(b.source) else {
            state = .off("Built without its git folder: update by pulling and running run.sh")
            return
        }
        state = .checking
        let origin = await Self.git(b.source, ["remote", "get-url", "origin"])
        guard origin.ok, Self.isOfficial(origin.out) else { state = .off("Follows only github.com/Clyde369/ResourcePill"); return }
        let remote = await Self.git(b.source, ["ls-remote", "origin", "refs/heads/" + b.branch], timeout: 30)
        guard remote.ok else { state = .failed("Can't reach GitHub right now"); return }
        guard let latest = Self.head(remote.out) else { state = .off("The branch \(b.branch) isn't on GitHub"); return }
        if latest == b.commit { state = .upToDate; return }
        self.latest = latest
        if latest == UserDefaults.standard.string(forKey: "updateFailedFor") {
            state = .failed("The update to \(latest.prefix(7)) didn't work; waiting for the next one")
            return
        }
        let parent = Bundle.main.bundleURL.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parent) else {
            state = .off("Can't replace the app in \(parent): move it to a folder you own, or update by hand")
            return
        }
        state = .available(String(latest.prefix(7)))
        if auto { await install() }
    }
    @ObservationIgnored private var latest: String?

    private func fail(_ why: String) {
        state = .failed(why)
        if let latest { UserDefaults.standard.set(latest, forKey: "updateFailedFor") }
    }

    func install(manual: Bool = false) async {
        guard !busy, let b = built else { return }
        busy = true
        defer { busy = false }
        state = .building
        let src = b.source
        // your own edits are never overwritten
        let dirty = await Self.git(src, ["status", "--porcelain", "--untracked-files=no"])
        guard dirty.ok, dirty.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state = .failed("You changed files in \((src as NSString).abbreviatingWithTildeInPath): commit or undo them, or update by hand")
            return
        }
        let current = await Self.git(src, ["symbolic-ref", "--short", "HEAD"])
        guard current.ok, current.out.trimmingCharacters(in: .whitespacesAndNewlines) == b.branch else {
            state = .failed("\((src as NSString).abbreviatingWithTildeInPath) is no longer on \(b.branch): update by hand")
            return
        }
        guard await Self.git(src, ["fetch", "--quiet", "origin", b.branch], timeout: 300).ok else { state = .failed("Couldn't download the update"); return }
        guard await Self.git(src, ["merge-base", "--is-ancestor", "HEAD", "FETCH_HEAD"]).ok else {
            fail("The branch on GitHub was rewritten: update by hand")
            return
        }
        guard await Self.git(src, ["merge", "--ff-only", "--quiet", "FETCH_HEAD"]).ok else { fail("Couldn't apply the update"); return }
        try? FileManager.default.removeItem(at: Self.staging)
        try? FileManager.default.createDirectory(at: Self.staging, withIntermediateDirectories: true)
        let home = NSHomeDirectory()
        let build = await Self.run("/usr/bin/nice", ["-n", "15", src + "/notch/run.sh", "--no-open", "--out", Self.staging.path], dir: src + "/notch",
                                   env: ["PATH": "\(home)/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"], timeout: 3600, log: true)
        let app = Self.staging.appending(path: "ResourcePill.app")
        guard build.ok, FileManager.default.fileExists(atPath: app.appending(path: "Contents/MacOS/ResourcePill").path),
              await Self.run("/usr/bin/codesign", ["--verify", "--strict", app.path]).ok else {
            fail("The update didn't build: see ~/Library/Logs/ResourcePill/update.log")
            return
        }
        state = .ready
        while !idle() {
            if !auto && !manual { state = .available(String((latest ?? "").prefix(7))); return }
            try? await Task.sleep(for: .seconds(30))
        }
        if !auto && !manual { state = .available(String((latest ?? "").prefix(7))); return }
        swap(to: app)
    }

    /// Quits, puts the new app where this one is, opens it; if it doesn't start, puts the old one back.
    private func swap(to staged: URL) {
        let target = Bundle.main.bundleURL.path
        let backup = Self.staging.appending(path: "previous.app").path
        let marker = Self.staging.appending(path: "started").path
        let failed = Self.staging.appending(path: "failed").path
        let script = """
        pid=$1; target=$2; staged=$3; backup=$4; marker=$5; failed=$6; sha=$7
        while kill -0 "$pid" 2>/dev/null; do sleep 0.3; done
        rm -rf "$backup"; rm -f "$marker"
        if mv "$target" "$backup" && mv "$staged" "$target"; then :; else
            [ -d "$target" ] || mv "$backup" "$target"; echo "$sha" > "$failed"; open "$target"; exit 0
        fi
        open "$target"
        i=0; while [ $i -lt 180 ] && [ ! -f "$marker" ]; do sleep 0.5; i=$((i+1)); done
        if [ ! -f "$marker" ]; then
            pkill -x ResourcePill; sleep 1
            rm -rf "$target"; mv "$backup" "$target"; echo "$sha" > "$failed"; open "$target"
        fi
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        p.arguments = ["/bin/sh", "-c", script, "swap", String(ProcessInfo.processInfo.processIdentifier), target, staged.path, backup, marker, failed, latest ?? ""]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { state = .failed("Couldn't restart into the update"); return }
        NSApp.terminate(nil)
    }

    /// After an update: say what came in, once.
    private func announceIfUpdated() {
        guard let b = built, !b.commit.isEmpty else { return }
        let before = UserDefaults.standard.string(forKey: "lastBuild")
        UserDefaults.standard.set(b.commit, forKey: "lastBuild")
        guard let before, before != b.commit else { return }
        AlertCenter.shared.post(NotchAlert(symbol: "arrow.down.circle.fill", tint: .green, title: "Updated", detail: b.subject.isEmpty ? String(b.commit.prefix(7)) : b.subject, tab: .settings))
    }

    // MARK: helpers

    nonisolated static func isOfficial(_ url: String) -> Bool { url.trimmingCharacters(in: .whitespacesAndNewlines).range(of: official, options: .regularExpression) != nil }
    /// "<sha>\trefs/heads/x" → sha
    nonisolated static func head(_ lsRemote: String) -> String? {
        guard let first = lsRemote.split(separator: "\n").first, let sha = first.split(separator: "\t").first, sha.count == 40,
              sha.allSatisfy(\.isHexDigit) else { return nil }
        return String(sha)
    }
    private static func isRepo(_ dir: String) -> Bool {
        !dir.isEmpty && FileManager.default.fileExists(atPath: dir + "/.git") && FileManager.default.fileExists(atPath: dir + "/notch/run.sh")
    }

    struct Out { var ok: Bool; var out: String }
    private static func git(_ dir: String, _ args: [String], timeout: Double = 60) async -> Out {
        await run("/usr/bin/git", ["-C", dir] + args, env: ["GIT_TERMINAL_PROMPT": "0", "GIT_SSH_COMMAND": "ssh -o BatchMode=yes"], timeout: timeout)
    }
    private static func run(_ tool: String, _ args: [String], dir: String? = nil, env: [String: String]? = nil, timeout: Double = 60, log: Bool = false) async -> Out {
        await Task.detached {
            let p = Process(), out = Pipe()
            var logHandle: FileHandle?
            defer { try? logHandle?.close() }
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            if let dir { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
            // the user's own environment (HOME, SSH agent), with these on top
            if let env { p.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new } }
            p.standardInput = FileHandle.nullDevice
            if log {
                try? FileManager.default.createDirectory(at: Self.log.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: Self.log.path, contents: nil)
                logHandle = try? FileHandle(forWritingTo: Self.log)
                p.standardOutput = logHandle ?? FileHandle.nullDevice
                p.standardError = logHandle ?? FileHandle.nullDevice
            } else {
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
            }
            guard (try? p.run()) != nil else { return Out(ok: false, out: "") }
            let pid = p.processIdentifier
            let killer = DispatchWorkItem {
                guard p.isRunning else { return }
                // the build's own children too, deepest first
                let k = Process()
                k.executableURL = URL(fileURLWithPath: "/bin/sh")
                k.arguments = ["-c", "t(){ for c in $(pgrep -P \"$1\"); do t \"$c\"; done; kill -TERM \"$1\" 2>/dev/null; }; t \"$0\"", String(pid)]
                try? k.run()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            let data = log ? Data() : out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            killer.cancel()
            return Out(ok: p.terminationStatus == 0, out: String(decoding: data, as: UTF8.self))
        }.value
    }
}
