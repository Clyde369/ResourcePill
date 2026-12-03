import AppKit
import Observation
import SwiftUI

/// Meeting recording. The work happens in the Rust `recorder` helper (microphone and Mac sound,
/// transcribed on this Mac, summaries with a local model); this starts it only when needed, talks
/// to it in JSON lines and lets it quit when there is nothing left to do.
@MainActor @Observable final class RecorderStore {
    enum Phase: Equatable {
        case off
        case preparing(Double?) // 0...1 while models download
        case live
        case finishing
    }

    private(set) var phase = Phase.off
    private(set) var elapsed = 0 // seconds
    private(set) var level: Float = 0 // 0 (quiet) to 1 (loud)
    /// Someone is speaking right now.
    private(set) var speaking = false
    /// The waveform is on screen.
    @ObservationIgnored var levelsWanted = false
    private(set) var levels = [Float](repeating: 0, count: RecorderStore.history) // newest last
    private(set) var lines: [TranscriptLine] = []
    /// Progress or a warning from the recorder.
    private(set) var status = ""
    /// Why the last recording failed.
    private(set) var problem: String?
    private(set) var recordings: [Recording] = []
    private(set) var loaded = false // the recordings folder has been read at least once

    /// The transcript being summarised now, and those waiting.
    private(set) var summarising: URL?
    private(set) var waiting: [URL] = []
    private(set) var summaryStatus = ""
    private(set) var summaryProgress: Double?
    private(set) var summaryErrors: [URL: String] = [:]
    private(set) var summaryModelReady = true

    /// The recording being read, kept here so it survives the notch closing.
    var selected: Recording?
    var query = ""

    /// Summarise each recording once it is saved.
    var summaries: Bool { didSet { defaults.set(summaries, forKey: "summaries") } }
    /// Show what is being said under the closed notch.
    var captions: Bool { didSet { defaults.set(captions, forKey: "captions") } }

    /// "Ask about this": receives the summary or transcript. The button shows only when set.
    var onAsk: ((String) -> Void)?

    static let history = 48

    let helperURL: URL?
    let folder: URL
    private let defaults: UserDefaults
    @ObservationIgnored private var helper: Helper?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var showingFake = false
    /// Called with each saved transcript (used by the self-check).
    @ObservationIgnored var onSaved: ((URL) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        summaries = defaults.object(forKey: "summaries") as? Bool ?? true
        captions = defaults.object(forKey: "captions") as? Bool ?? true
        let env = ProcessInfo.processInfo.environment
        helperURL = [Bundle.main.executableURL?.deletingLastPathComponent(), env["NOTCH_RESOURCES"].map { URL(fileURLWithPath: $0) }]
            .compactMap { $0?.appendingPathComponent("recorder") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        // RP_RECORDINGS is for tests; the helper honours the same variable
        folder = env["RP_RECORDINGS"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/ResourcePill/Recordings")
    }

    /// Nothing to do until the user records or opens the page.
    func start() {}

    /// The app is quitting. Closing the helper's input makes it stop, save and exit; wait a moment
    /// for that. If saving takes longer it carries on by itself after we are gone.
    func stop() {
        helper?.close(waiting: 5)
        helper = nil
        reset()
    }

    var recording: Bool { phase != .off }
    var canRecord: Bool { helperURL != nil && phase != .finishing }

    // MARK: Commands

    func toggleRecording() {
        switch phase {
        case .off: startRecording()
        case .preparing, .live: stopRecording()
        case .finishing: break
        }
    }

    func startRecording() {
        guard phase == .off else { return }
        problem = nil
        guard send(["cmd": "start"].merging(passOptions) { a, _ in a }) else { return }
        lines = []
        selected = nil
        elapsed = 0
        status = "Getting ready…"
        setPhase(.preparing(nil))
    }

    /// What the helper is told with every recording and file.
    private var passOptions: [String: String] {
        ["audio": defaults.object(forKey: "keepAudio") as? Bool ?? true ? "1" : "0",
         "accurate": defaults.object(forKey: "accuratePass") as? Bool ?? true ? "1" : "0",
         "language": ["af", "en", "auto"].contains(defaults.string(forKey: "speechLanguage") ?? "") ? defaults.string(forKey: "speechLanguage")! : "af"]
    }

    /// Fluister and whisper.cpp are installed, so recordings get the accurate pass.
    static var accurateReady: Bool {
        let m = URL.applicationSupportDirectory.appending(path: "ResourcePill/models/fluister-turbo/ggml-fluister-turbo-q5_0.bin")
        return FileManager.default.fileExists(atPath: m.path) && ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"].contains { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// A voice recording you chose: transcribed and summarised like a meeting.
    func transcribeFile(_ url: URL) {
        guard phase == .off, url.isFileURL else { return }
        problem = nil
        guard send(["cmd": "file", "path": url.path].merging(passOptions) { a, _ in a }) else { return }
        lines = []
        selected = nil
        status = "Reading \(url.lastPathComponent)…"
        setPhase(.finishing)
    }

    func stopRecording() {
        guard phase != .off, phase != .finishing else { return }
        status = "Saving…"
        setPhase(.finishing)
        send(["cmd": "stop"])
    }

    func summarise(_ transcript: URL) {
        guard summarising != transcript, !waiting.contains(transcript) else { return }
        summaryErrors[transcript] = nil
        waiting.append(transcript)
        nextSummary()
    }

    func isSummarising(_ transcript: URL) -> Bool { summarising == transcript || waiting.contains(transcript) }

    /// Stops the summaries (and their download, which carries on next time). Not while recording:
    /// they share the helper.
    func cancelSummaries() {
        guard phase == .off else { return }
        waiting = []
        summarising = nil
        helper?.close(waiting: 0)
        helper = nil
    }

    private func nextSummary() {
        guard summarising == nil, !waiting.isEmpty else { return }
        let next = waiting.removeFirst()
        summarising = next
        summaryStatus = "Starting the summary…"
        summaryProgress = nil
        if !send(["cmd": "summarise", "path": next.path]) {
            summarising = nil
            waiting = []
            summaryErrors[next] = problem ?? "The recorder could not start."
        }
    }

    // MARK: The helper

    @discardableResult private func send(_ command: [String: String]) -> Bool {
        if helper == nil {
            guard let helperURL else {
                problem = "The recorder is missing from this app."
                return false
            }
            do {
                let new = try Helper(url: helperURL)
                new.listen { [weak self, weak new] event in
                    guard let self, let new, self.helper === new else { return } // an old one, on its way out
                    if let event { self.handle(event) } else { self.helperDied() }
                }
                helper = new
            } catch {
                problem = "The recorder could not start: \(error.localizedDescription)"
                return false
            }
        }
        helper?.send(command)
        return true
    }

    private func helperDied() {
        helper = nil
        let message = "The recorder stopped unexpectedly. Lines heard so far are saved."
        if phase != .off { fail(message) }
        if let s = summarising { summaryErrors[s] = "The summary stopped unexpectedly. Please try again." }
        summarising = nil
        waiting = []
        refresh()
    }

    /// Nothing left to do: let the helper go, so idle costs nothing.
    private func quitIfIdle() {
        guard phase == .off, summarising == nil, waiting.isEmpty else { return }
        helper?.close(waiting: 0)
        helper = nil
    }

    func handle(_ e: HelperEvent) {
        switch e.event {
        case "models":
            summaryModelReady = e.summary?.flag ?? summaryModelReady
        case "status":
            status = e.text ?? ""
            if case .preparing = phase { setPhase(.preparing(e.progress)) }
        case "live":
            if case .preparing = phase {
                status = ""
                setPhase(.live)
            }
        case "level":
            guard phase == .live else { return }
            let v = min(max(Float(e.value ?? 0), 0), 1)
            // the closed notch only needs to know whether someone is speaking; it changes rarely
            let now = v > 0.04
            if now != speaking { speaking = now }
            // the page's waveform, only while it is on screen, and not for silence after silence
            guard levelsWanted, !(v < 0.01 && levels.last ?? 0 < 0.01) else { return }
            level = v
            levels.removeFirst()
            levels.append(v)
        case "line":
            guard let who = e.who, let text = e.text else { return }
            lines.append(TranscriptLine(id: lines.count, time: Self.clockText(elapsed), who: who, text: text))
            if phase == .live {
                status = "" // a warning has been up long enough
                if captions { alert("captions.bubble", Self.tint(who), who, text) }
            }
        case "saved":
            guard let path = e.path else { return }
            let transcript = URL(fileURLWithPath: path)
            let saved = Recording(transcript: transcript)
            recordings.removeAll { $0.id == saved.id }
            recordings.insert(saved, at: 0)
            selected = saved
            status = ""
            setPhase(.off)
            alert("checkmark.circle.fill", .green, "Transcript saved", saved.dateText)
            let spoke = !lines.isEmpty
            if summaries, spoke { summarise(transcript) }
            onSaved?(transcript)
            quitIfIdle()
        case "failed":
            let message = e.message ?? "Recording failed."
            // stopping before it started is not a failure
            if phase == .finishing, message == "Cancelled" || message.hasPrefix("Download stopped") {
                status = ""
                setPhase(.off)
            } else {
                fail(message)
            }
            refresh()
            quitIfIdle()
        case "summary":
            guard let path = e.path else { return }
            let transcript = URL(fileURLWithPath: path)
            guard transcript == summarising else { return }
            if let error = e.error {
                summaryErrors[transcript] = error
                alert("exclamationmark.triangle.fill", .orange, "No summary", error)
            } else if e.summary?.path != nil {
                alert("sparkles", .purple, "Summary ready", Recording(transcript: transcript).dateText)
            } else {
                summaryStatus = e.status ?? ""
                summaryProgress = e.progress
                return
            }
            summarising = nil
            refresh()
            nextSummary()
            quitIfIdle()
        default:
            break
        }
    }

    private func fail(_ message: String) {
        problem = message
        status = ""
        setPhase(.off)
        alert("exclamationmark.triangle.fill", .orange, "Recording stopped", message)
    }

    private func alert(_ symbol: String, _ tint: Color, _ title: String, _ detail: String) {
        AlertCenter.shared.post(NotchAlert(symbol: symbol, tint: tint, title: title, detail: detail, tab: .recorder))
    }

    private static func tint(_ who: String) -> Color { who == "You" ? .cyan : .yellow }

    private func setPhase(_ new: Phase) {
        let was = phase
        phase = new
        if new == .off {
            reset()
            return
        }
        // keep the Mac awake from the first moment until the transcript is saved
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting")
        }
        if new == .live, was != .live {
            let began = ContinuousClock.now
            clock = Task { [weak self] in
                while !Task.isCancelled {
                    self?.elapsed = Int((ContinuousClock.now - began).components.seconds)
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        } else if new != .live {
            clock?.cancel()
            level = 0
            speaking = false
        }
    }

    private func reset() {
        phase = .off
        clock?.cancel()
        clock = nil
        level = 0
        speaking = false
        levels = Array(repeating: 0, count: Self.history)
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    static func clockText(_ seconds: Int) -> String { String(format: "%02d:%02d", seconds / 60, seconds % 60) }

    // MARK: Past recordings

    /// Reads the folder again, off the main thread.
    func refresh() {
        if showingFake { return }
        let folder = folder
        Task {
            let found = await Task.detached { Recording.all(in: folder) }.value
            recordings = found
            loaded = true
            if let s = selected { selected = found.first { $0.id == s.id } }
        }
    }

    // MARK: Fake data for snapshots and checks

    func fakePreparing() {
        problem = nil
        lines = []
        phase = .preparing(nil)
    }

    /// Fills the page with made-up content. Never starts the helper.
    func showFake(_ scene: String) {
        showingFake = true
        let base = folder.appendingPathComponent("2026-12-01 09.30.00")
        let said = [
            ("Speaker 1", "Okay, let's start. We need to pick a launch date."),
            ("You", "Testing is nearly done, but Settings still has two bugs."),
            ("Speaker 2", "I can fix both of those by Wednesday."),
            ("Speaker 1", "Then I suggest we ship on Friday the eleventh."),
            ("You", "Agreed. I'll write the release notes and send them round on Thursday, so everyone has a chance to read them before it goes out."),
        ]
        lines = said.enumerated().map { TranscriptLine(id: $0.offset, time: Self.clockText($0.offset * 9), who: $0.element.0, text: $0.element.1) }
        recordings = [
            Recording(folder: base, date: Date(timeIntervalSince1970: 1_796_117_400), title: "Okay, let's start. We need to pick a launch date.", hasSummary: true),
            Recording(folder: folder.appendingPathComponent("b"), date: Date(timeIntervalSince1970: 1_796_031_000), title: "Morning all, quick stand-up before the demo.", hasSummary: false),
            Recording(folder: folder.appendingPathComponent("c"), date: Date(timeIntervalSince1970: 1_795_771_800), title: "Thanks for joining the design review.", hasSummary: true),
        ]
        loaded = true
        selected = nil
        phase = .off
        switch scene {
        case "live":
            phase = .live
            elapsed = 754
            levels = (0..<Self.history).map { Float(0.15 + 0.7 * abs(sin(Double($0) * 0.55) * cos(Double($0) * 0.21))) }
        case "preparing":
            phase = .preparing(0.38)
            status = "Downloading Parakeet TDT 0.6B v3 (once) · 177 of about 465 MB"
            lines = []
        case "empty":
            recordings = []
        case "failed":
            problem = "No sound to record: allow this app under System Settings → Privacy & Security → Microphone, then press record again"
        case "detail", "summarising":
            selected = recordings[scene == "detail" ? 0 : 1]
            if scene == "summarising" {
                summarising = selected?.transcript
                summaryStatus = "Downloading Qwen 3.5 4B (once) · 1204 of about 2614 MB"
                summaryProgress = 0.46
            }
        default:
            break
        }
    }
}

struct TranscriptLine: Identifiable, Equatable {
    var id: Int
    var time: String
    var who: String
    var text: String

    /// Lines of a transcript.md: `**[mm:ss] Who:** text`.
    static func parse(_ markdown: String) -> [TranscriptLine] {
        var out: [TranscriptLine] = []
        for row in markdown.split(separator: "\n") where row.hasPrefix("**[") {
            guard let close = row.firstIndex(of: "]"), let end = row.range(of: ":** ", range: close..<row.endIndex) else { continue }
            out.append(TranscriptLine(
                id: out.count,
                time: String(row[row.index(row.startIndex, offsetBy: 3)..<close]),
                who: row[row.index(after: close)..<end.lowerBound].trimmingCharacters(in: .whitespaces),
                text: String(row[end.upperBound...])))
        }
        return out
    }
}

/// One folder in Recordings. The transcript and summary are read only when asked for.
struct Recording: Identifiable, Hashable, Sendable {
    var folder: URL
    var date: Date
    var title: String
    var hasSummary: Bool

    var id: String { folder.path }
    var transcript: URL { folder.appendingPathComponent("transcript.md") }
    var summary: URL { folder.appendingPathComponent("summary.md") }
    var dateText: String { date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()) }

    init(folder: URL, date: Date, title: String, hasSummary: Bool) {
        (self.folder, self.date, self.title, self.hasSummary) = (folder, date, title, hasSummary)
    }

    init(transcript: URL) {
        let folder = transcript.deletingLastPathComponent()
        // the first thing said is the title; the head of the file is enough for that
        let handle = try? FileHandle(forReadingFrom: transcript)
        let head = (try? handle?.read(upToCount: 4096)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        try? handle?.close()
        self.init(
            folder: folder,
            date: Self.date(folder.lastPathComponent)
                ?? (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast,
            title: TranscriptLine.parse(head).first?.text ?? "Nothing was said",
            hasSummary: FileManager.default.fileExists(atPath: folder.appendingPathComponent("summary.md").path))
    }

    /// Folders are named `2026-12-01 09.30.00`.
    static func date(_ name: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f.date(from: name)
    }

    static func all(in folder: URL) -> [Recording] {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return found
            .map { $0.appendingPathComponent("transcript.md") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .map(Recording.init(transcript:))
            .sorted { $0.date > $1.date }
    }

    /// Searches the date, what was said and the summary.
    func matches(_ query: String) -> Bool {
        if query.isEmpty || title.localizedStandardContains(query) || dateText.localizedStandardContains(query) { return true }
        return [transcript, summary].contains { (try? String(contentsOf: $0, encoding: .utf8))?.localizedStandardContains(query) == true }
    }
}

/// One line from the helper.
struct HelperEvent: Decodable {
    /// `summary` is true/false in a "models" event and the file's path in a "summary" event.
    enum Summary: Decodable {
        case flag(Bool), file(String)
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let b = try? c.decode(Bool.self) { self = .flag(b) } else { self = .file(try c.decode(String.self)) }
        }
        var flag: Bool? { if case .flag(let b) = self { b } else { nil } }
        var path: String? { if case .file(let p) = self { p } else { nil } }
    }

    var event: String
    var text: String?
    var progress: Double?
    var value: Double?
    var who: String?
    var path: String?
    var message: String?
    var status: String?
    var error: String?
    var summary: Summary?

    static func decode(_ line: Data) -> HelperEvent? { try? JSONDecoder().decode(HelperEvent.self, from: line) }
}

/// Cuts a byte stream into lines.
struct RecorderLines {
    private var data = Data()
    mutating func add(_ more: Data) -> [Data] {
        data.append(more)
        var lines: [Data] = []
        while let end = data.firstIndex(of: 0x0A) {
            lines.append(data.subdata(in: data.startIndex..<end))
            data.removeSubrange(data.startIndex...end)
        }
        return lines
    }
}

/// The running helper process and its two pipes.
private final class Helper: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let exited = DispatchSemaphore(value: 0)

    init(url: URL) throws {
        process.executableURL = url
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [exited] _ in exited.signal() }
        // writing to a helper that has just died must be an error, not a signal that kills the app
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }

    /// `receive` gets each event in order on the main thread, then nil once the helper has gone.
    /// It keeps reading even if nobody listens, so the helper never blocks on a full pipe.
    func listen(_ receive: @escaping @MainActor (HelperEvent?) -> Void) {
        var buffer = RecorderLines() // only ever touched by the handler, which runs one call at a time
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            let events: [HelperEvent?] = data.isEmpty ? [nil] : buffer.add(data).compactMap(HelperEvent.decode)
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { events.forEach(receive) }
            }
        }
    }

    func send(_ command: [String: String]) {
        guard var line = try? JSONSerialization.data(withJSONObject: command) else { return }
        line.append(0x0A)
        try? input.fileHandleForWriting.write(contentsOf: line)
    }

    /// Closing its input tells the helper to stop, save and exit. It is never killed.
    func close(waiting seconds: Double) {
        try? input.fileHandleForWriting.close()
        if seconds > 0 { _ = exited.wait(timeout: .now() + seconds) }
    }
}
