import Foundation

extension RecorderStore {
    /// Pure logic and the state machine; no helper, no files outside a temporary folder.
    /// Returns what failed (empty means all passed).
    static func selfCheck() -> [String] {
        var failed: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { failed.append(what) } }

        let md = "# Transcript\n\nRecorded today\n\n**[00:05] Speaker 1:** Hello: there.\n\n**[101:00] You:** **bold**:** twice\n\n"
        let parsed = TranscriptLine.parse(md)
        check(parsed.map(\.who) == ["Speaker 1", "You"], "speakers are read")
        check(parsed.first?.time == "00:05" && parsed.first?.text == "Hello: there.", "time and text are read")
        check(parsed.last?.time == "101:00" && parsed.last?.text == "**bold**:** twice", "only the first separator splits")
        check(TranscriptLine.parse("**[broken").isEmpty, "a half-written line is skipped")

        var buffer = RecorderLines()
        check(buffer.add(Data("ab".utf8)).isEmpty, "half a line waits")
        check(buffer.add(Data("c\nd\ne".utf8)) == [Data("abc".utf8), Data("d".utf8)], "lines are cut")

        func event(_ json: String) -> HelperEvent { HelperEvent.decode(Data(json.utf8)) ?? HelperEvent(event: "undecodable") }
        check(event(#"{"event":"models","speech":true,"summary":false}"#).summary?.flag == false, "models event")
        check(event(#"{"event":"summary","path":"/a","summary":"/b"}"#).summary?.path == "/b", "summary event")
        check(event(#"{"event":"summary","path":"/a","status":"x","progress":null}"#).progress == nil, "null progress")

        check(Recording.date("2026-12-01 08.05.58") != nil && Recording.date("notes") == nil, "folder dates")

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("rp-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        for (name, body) in [("2026-12-01 09.00.00", "**[00:00] You:** Newer meeting\n"), ("2026-11-30 09.00.00", "Nothing was said.\n"), ("empty", "")] {
            let dir = temp.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if !body.isEmpty { try? body.write(to: dir.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8) }
        }
        try? "## Summary\nAbout budgets".write(to: temp.appendingPathComponent("2026-11-30 09.00.00/summary.md"), atomically: true, encoding: .utf8)
        let all = Recording.all(in: temp)
        check(all.map(\.title) == ["Newer meeting", "Nothing was said"], "recordings are listed newest first")
        check(all.map(\.hasSummary) == [false, true], "summaries are noticed")
        check(all.first?.matches("newer MEET") == true && all.last?.matches("budgets") == true && all.first?.matches("budgets") == false, "search")

        // the state machine, fed as the helper would; a throwaway defaults suite, nothing is posted or sent
        let suite = "rp-check-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecorderStore(defaults: defaults)
        check(store.summaries && store.captions, "both switches start on")
        store.summaries = false
        store.captions = false
        check(!RecorderStore(defaults: defaults).summaries, "switches are remembered")
        store.fakePreparing()
        store.handle(event(#"{"event":"status","text":"Downloading","progress":0.5}"#))
        check(store.phase == .preparing(0.5) && store.status == "Downloading", "download progress")
        store.handle(event(#"{"event":"level","value":0.9}"#))
        check(store.level == 0, "no level before recording")
        store.handle(event(#"{"event":"live"}"#))
        check(store.phase == .live && store.status.isEmpty, "live")
        store.handle(event(#"{"event":"level","value":0.5}"#))
        check(store.speaking && store.level == 0, "closed: only whether someone speaks")
        store.levelsWanted = true
        store.handle(event(#"{"event":"level","value":7}"#))
        check(store.level == 1 && store.levels.last == 1 && store.levels.count == RecorderStore.history, "level is clamped")
        store.handle(event(#"{"event":"line","who":"You","text":"Hi"}"#))
        check(store.lines.map(\.text) == ["Hi"], "lines arrive")
        store.handle(event("{\"event\":\"saved\",\"path\":\"\(temp.path)/2026-12-01 09.00.00/transcript.md\"}"))
        check(store.phase == .off && store.level == 0 && store.selected?.title == "Newer meeting" && store.summarising == nil, "saved")
        store.fakePreparing()
        store.handle(event(#"{"event":"failed","message":"No microphone"}"#))
        check(store.phase == .off && store.problem == "No microphone", "failure is shown")
        return failed
    }

    /// The real helper, driven through the store as the app drives it. It only runs with a test
    /// wav, so it can never record anyone: RP_TEST_WAV=<speech.wav, 25 s or more>
    /// RP_RECORDINGS=<scratch folder> NOTCH_RESOURCES=<folder holding the recorder binary>
    static func helperCheck() async -> [String] {
        let env = ProcessInfo.processInfo.environment
        guard env["RP_TEST_WAV"] != nil, env["RP_RECORDINGS"] != nil else { return ["set RP_TEST_WAV and RP_RECORDINGS first"] }
        let suite = "rp-check-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecorderStore(defaults: defaults)
        store.captions = false
        store.summaries = false
        guard store.helperURL != nil else { return ["no recorder binary: set NOTCH_RESOURCES"] }
        var failed: [String] = []
        func wait(_ what: String, _ seconds: Double, _ done: () -> Bool) async {
            let end = Date().addingTimeInterval(seconds)
            while !done() {
                if Date() > end || store.problem != nil {
                    failed.append("\(what) (\(store.problem ?? "timed out"), status: \(store.status))")
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            print("ok: \(what)")
        }

        var saved: [URL] = []
        store.onSaved = { saved.append($0) }
        var loudest: Float = 0
        store.toggleRecording()
        await wait("recording goes live", 30) { store.phase == .live }
        await wait("lines and levels arrive", 40) {
            loudest = max(loudest, store.level)
            return store.lines.count >= 2
        }
        if loudest <= 0 { failed.append("the level never moved") }
        store.toggleRecording()
        await wait("stopping saves", 60) { store.phase == .off && !saved.isEmpty }
        if let first = saved.first, (try? String(contentsOf: first, encoding: .utf8))?.contains("**[") != true { failed.append("the transcript is empty") }

        if store.summaryModelReady, let first = saved.first {
            store.summarise(first)
            let file = first.deletingLastPathComponent().appendingPathComponent("summary.md")
            await wait("a summary is written", 300) { store.summarising == nil }
            if let error = store.summaryErrors[first] { failed.append(error) }
            if !FileManager.default.fileExists(atPath: file.path) { failed.append("no summary.md") }
        }

        // quitting the app in the middle of a recording
        try? await Task.sleep(for: .seconds(1.1)) // a new folder name
        let before = Set(Recording.all(in: store.folder).map(\.id))
        store.startRecording()
        await wait("second recording hears something", 40) { !store.lines.isEmpty }
        let began = Date()
        store.stop()
        print(String(format: "stop() took %.2f s", Date().timeIntervalSince(began)))
        let new = Recording.all(in: store.folder).filter { !before.contains($0.id) }
        if new.count != 1 || (try? String(contentsOf: new[0].transcript, encoding: .utf8))?.contains("**[") != true { failed.append("quitting lost the recording") }
        if let r = new.first, FileManager.default.fileExists(atPath: r.folder.appendingPathComponent("transcript.tmp").path) { failed.append("the save was cut short") }
        return failed
    }
}
