import AppKit
import SwiftUI

struct RecorderPage: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var store: RecorderStore { model.recorder }
    private var motion: Animation? { reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.18) }

    var body: some View {
        VStack(spacing: 10) {
            header
            if let problem = store.problem { notice(problem) }
            Group {
                if store.recording {
                    LiveTranscript(store: store)
                } else if let recording = store.selected {
                    RecordingDetail(store: store, recording: recording).id(recording.id)
                } else {
                    RecordingList(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
        .padding(12)
        .foregroundStyle(theme.text)
        .animation(motion, value: store.phase == .off)
        .animation(motion, value: store.selected?.id)
        .onAppear { store.refresh() }
    }

    private var header: some View {
        @Bindable var store = model.recorder
        return HStack(spacing: 12) {
            RecordButton(store: store)
            switch store.phase {
            case .live:
                Text(RecorderStore.clockText(store.elapsed))
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText())
                    .animation(motion, value: store.elapsed)
                    .accessibilityLabel("Recorded \(store.elapsed / 60) minutes \(store.elapsed % 60) seconds")
                Waveform(store: store)
                    .onAppear { store.levelsWanted = true }
                    .onDisappear { store.levelsWanted = false }
            case .preparing(let progress):
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.status).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.75).truncationMode(.middle).opacity(0.75)
                    ProgressView(value: progress).progressViewStyle(.linear).tint(theme.accent)
                }
            case .finishing:
                ProgressView().controlSize(.small)
                Text(store.status.isEmpty ? "Saving the transcript…" : store.status).font(.system(size: 12)).lineLimit(1).truncationMode(.middle).opacity(0.75)
                Spacer()
            case .off:
                OpenFile(model: model)
                Text(RecorderStore.accurateReady ? "Afrikaans and English, on this Mac" : "On this Mac. Nothing is uploaded.")
                    .font(.system(size: 11)).opacity(0.55).lineLimit(1)
                Spacer(minLength: 0)
            }
            Chip(title: "Captions", symbol: "captions.bubble", on: $store.captions, help: "Show what is being said under the closed notch")
            Chip(title: "Summaries", symbol: "sparkles", on: $store.summaries, help: store.summaryModelReady ? "Summarise each recording on this Mac" : "Summarise each recording on this Mac (downloads about 2.6 GB once)")
        }
        .frame(height: 36)
    }

    private func notice(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 11.5))
            .symbolRenderingMode(.multicolor)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
            .background(.orange.opacity(0.18), in: .rect(cornerRadius: 10))
    }
}

private struct RecordButton: View {
    var store: RecorderStore
    @Environment(\.theme) private var theme

    private var word: String {
        switch store.phase {
        case .off: "Record"
        case .preparing: "Cancel"
        case .live: "Stop"
        case .finishing: "Saving"
        }
    }

    var body: some View {
        let live = store.phase == .live
        Button(action: store.toggleRecording) {
            HStack(spacing: 7) {
                Image(systemName: live ? "stop.fill" : store.phase == .off ? "record.circle.fill" : "xmark")
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(live ? .white : .red)
                Text(word).foregroundStyle(live ? .white : theme.text)
            }
            .font(.system(size: 13, weight: .semibold))
            .frame(width: 96, height: 34)
            .background(live ? AnyShapeStyle(.red) : AnyShapeStyle(theme.text.opacity(0.13)), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(!store.canRecord)
        .opacity(store.canRecord ? 1 : 0.45)
        .help(store.helperURL == nil ? "The recorder is missing from this app" : "")
        .accessibilityLabel(live ? "Stop recording" : store.phase == .off ? "Start recording" : word)
    }
}

/// Pick a voice recording to transcribe and summarise.
private struct OpenFile: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    var body: some View {
        Button(action: choose) {
            Label("Transcribe a file", systemImage: "waveform.badge.plus").font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 10).frame(height: 28).background(theme.text.opacity(0.1), in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help("A voice memo, call or meeting recording: MP3, M4A, WAV, AIFF")
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first else { return false }
            model.recorder.transcribeFile(u)
            return true
        }
    }
    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audio, .mpeg4Audio, .mp3, .wav, .aiff, .movie]
        p.allowsMultipleSelection = false
        p.message = "Choose a recording to transcribe and summarise"
        p.prompt = "Transcribe"
        model.holdOpen = true
        NSApp.activate()
        p.begin { r in
            model.holdOpen = false
            if r == .OK, let u = p.url { model.recorder.transcribeFile(u) }
        }
    }
}

private struct Chip: View {
    var title: String
    var symbol: String
    @Binding var on: Bool
    var help: String
    @Environment(\.theme) private var theme

    var body: some View {
        Button { on.toggle() } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 9).frame(height: 24)
                .foregroundStyle(on ? theme.accent : theme.text.opacity(0.5))
                .background((on ? theme.accent : theme.text).opacity(on ? 0.16 : 0.07), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(help)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(on ? "On" : "Off")
    }
}

/// How loud it has been lately, newest on the right.
private struct Waveform: View {
    var store: RecorderStore

    var body: some View {
        Bars(values: store.levels, width: 2.5, gap: 2, height: 26)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }
}

private struct Bars: View {
    var values: [Float]
    var width: CGFloat
    var gap: CGFloat
    var height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: gap) {
            ForEach(values.indices, id: \.self) { i in
                Capsule().fill(.red).frame(width: width, height: width + (height - width) * CGFloat(values[i]))
            }
        }
        .frame(height: height)
        .animation(reduceMotion ? nil : .linear(duration: 0.08), value: values)
    }
}

/// Beside the closed notch while recording: a dot and the time.
struct RecorderEar: View {
    var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let store = model.recorder
        if store.recording {
            HStack(spacing: 5) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse, isActive: store.phase == .live && !reduceMotion)
                Text(store.phase == .live ? RecorderStore.clockText(store.elapsed) : "…")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText())
                    .foregroundStyle(.white.opacity(0.92)) // always on black, also with a light theme
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(store.phase == .live ? "Recording, \(RecorderStore.clockText(store.elapsed))" : "Recorder busy")
        }
    }
}

/// The other side of the closed notch: moving bars.
struct RecorderBars: View {
    var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // moved by the compositor while someone speaks: no redraw for every sound level
        if model.recorder.recording {
            Group {
                if model.recorder.speaking && !reduceMotion { DancingBars(color: NSColor.systemRed.cgColor) }
                else { HStack(spacing: 10.0 / 3) { ForEach(0..<4, id: \.self) { _ in Capsule().fill(.red).frame(width: 3, height: 3) } } }
            }
            .frame(width: 22, height: 16)
            .accessibilityHidden(true)
        }
    }
}

private struct SpokenLine: View {
    var line: TranscriptLine
    @Environment(\.theme) private var theme

    /// You in the accent colour; each other voice keeps one of the theme's colours.
    private var tint: Color {
        if line.who == "You" { return theme.accent }
        let others = theme.accents.filter { $0 != theme.accent }
        let number = Int(line.who.split(separator: " ").last ?? "") ?? 1
        return others.isEmpty ? theme.accent : others[max(number - 1, 0) % others.count]
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(line.time).font(.system(size: 10).monospacedDigit()).opacity(0.4)
            Text("\(Text(line.who).foregroundStyle(tint).fontWeight(.semibold))  \(line.text)")
                .font(.system(size: 12.5))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct LiveTranscript: View {
    var store: RecorderStore
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 6) {
            if store.lines.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.system(size: 26))
                        .symbolEffect(.variableColor.iterative, isActive: store.phase == .live)
                    Text(store.phase == .live ? "Listening…" : "The first time, the speech model is downloaded (about 560 MB).")
                        .font(.system(size: 12.5))
                }
                .opacity(0.55)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(store.lines) { SpokenLine(line: $0).id($0.id) }
                        }
                        .padding(10)
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: store.lines.count) {
                        withAnimation(.spring(duration: 0.3)) { scroll.scrollTo(store.lines.last?.id, anchor: .bottom) }
                    }
                }
            }
            if store.phase == .live, !store.status.isEmpty {
                Text(store.status).font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding([.horizontal, .bottom], 8)
            }
        }
        .background(theme.text.opacity(0.07), in: .rect(cornerRadius: 14))
    }
}

private struct RecordingList: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    @State private var matches: [Recording]?
    @FocusState private var searching: Bool

    var body: some View {
        @Bindable var store = model.recorder
        VStack(spacing: 8) {
            if store.recordings.isEmpty {
                Group {
                    if store.loaded {
                        ContentUnavailableView("No recordings yet", systemImage: "waveform", description: Text("Press Record to transcribe a meeting or call."))
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").opacity(0.5)
                    TextField("Search recordings", text: $store.query)
                        .textFieldStyle(.plain)
                        .focused($searching)
                    if !store.query.isEmpty {
                        Button { store.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).opacity(0.5).accessibilityLabel("Clear search")
                    }
                }
                .font(.system(size: 12))
                .padding(.horizontal, 10).frame(height: 28)
                .background(theme.text.opacity(0.08), in: .capsule)
                let shown = store.query.isEmpty ? store.recordings : matches ?? []
                if shown.isEmpty {
                    Text(matches == nil ? "Searching…" : "Nothing matches “\(store.query)”.")
                        .font(.system(size: 12)).opacity(0.55)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(shown) { row($0) }
                        }
                    }
                }
            }
            if let s = store.summarising {
                SummaryProgress(store: store, label: Recording(folder: s.deletingLastPathComponent(), date: Recording.date(s.deletingLastPathComponent().lastPathComponent) ?? .now, title: "", hasSummary: false).dateText)
            }
        }
        .task(id: SearchKey(query: store.query, recordings: store.recordings)) {
            let (query, all) = (store.query, store.recordings)
            matches = nil
            guard !query.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(150)) // wait for the typing to pause
            guard !Task.isCancelled else { return }
            let found = await Task.detached { all.filter { $0.matches(query) } }.value
            if !Task.isCancelled { matches = found }
        }
        .onChange(of: searching) { model.holdOpen = searching }
        .onDisappear { if searching { model.holdOpen = false } }
    }

    private struct SearchKey: Equatable {
        var query: String
        var recordings: [Recording]
    }

    private func row(_ r: Recording) -> some View {
        Button { model.recorder.selected = r } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(r.dateText).font(.system(size: 10.5)).opacity(0.55)
                }
                Spacer(minLength: 0)
                if model.recorder.isSummarising(r.transcript) {
                    ProgressView().controlSize(.mini)
                } else if r.hasSummary {
                    Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(theme.accent).accessibilityLabel("Has a summary")
                }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).opacity(0.35)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(theme.text.opacity(0.07), in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct SummaryProgress: View {
    var store: RecorderStore
    var label: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(theme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(label.isEmpty ? store.summaryStatus : "\(label): \(store.summaryStatus)").lineLimit(1)
                if let p = store.summaryProgress {
                    ProgressView(value: p).progressViewStyle(.linear).tint(theme.accent)
                }
            }
            Spacer(minLength: 0)
            if !store.recording {
                Button("Cancel", action: store.cancelSummaries).buttonStyle(.plain).foregroundStyle(theme.accent)
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(theme.text.opacity(0.07), in: .rect(cornerRadius: 10))
    }
}

/// One past recording, read inside the notch.
private struct RecordingDetail: View {
    var store: RecorderStore
    var recording: Recording
    @Environment(\.theme) private var theme
    @State private var lines: [TranscriptLine]?
    @State private var transcript = ""
    @State private var summary: String?
    @State private var showTranscript = false
    @State private var copied = false

    private var showingSummary: Bool { summary != nil && !showTranscript }
    private var shownText: String { showingSummary ? summary ?? "" : transcript }

    var body: some View {
        VStack(spacing: 8) {
            toolbar
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.text.opacity(0.07), in: .rect(cornerRadius: 14))
            if store.summarising == recording.transcript {
                SummaryProgress(store: store, label: "")
            } else if store.waiting.contains(recording.transcript) {
                Text("Waiting for another summary to finish.").font(.system(size: 11)).opacity(0.6)
            } else if let error = store.summaryErrors[recording.transcript] {
                Text(error).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        // read again once a summary has been written
        .task(id: "\(recording.hasSummary) \(store.isSummarising(recording.transcript))") { await load() }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button { store.selected = nil } label: { Image(systemName: "chevron.left").frame(width: 24, height: 24).contentShape(.rect) }
                .accessibilityLabel("Back to recordings")
            Text(recording.dateText).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 0)
            if summary != nil {
                Picker("Show", selection: $showTranscript) {
                    Text("Summary").tag(false)
                    Text("Transcript").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
            }
            if !store.isSummarising(recording.transcript), lines?.isEmpty == false {
                action(summary == nil ? "Summarise" : "Summarise again", "sparkles", titled: summary == nil) {
                    showTranscript = false
                    store.summarise(recording.transcript)
                }
            }
            action(copied ? "Copied" : "Copy", copied ? "checkmark" : "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(shownText, forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            }
            let audio = recording.transcript.deletingLastPathComponent().appendingPathComponent("recording.wav")
            if FileManager.default.fileExists(atPath: audio.path) {
                action("Play the audio", "play.circle") { NSWorkspace.shared.open(audio) }
            }
            action("Reveal in Finder", "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([showingSummary ? recording.summary : recording.transcript])
            }
            if let ask = store.onAsk {
                action("Ask about this", "bubble.left.and.text.bubble.right") { ask(shownText) }
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
    }

    private func action(_ title: String, _ symbol: String, titled: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 4) {
                Image(systemName: symbol).contentTransition(.symbolEffect(.replace))
                if titled { Text(title) }
            }
            .padding(.horizontal, titled ? 9 : 0)
            .frame(minWidth: 24, minHeight: 24)
            .background(theme.accent.opacity(titled ? 0.18 : 0), in: .capsule)
            .contentShape(.rect)
        }
        .help(title)
        .accessibilityLabel(title)
    }

    @ViewBuilder private var content: some View {
        if let lines {
            ScrollView {
                Group {
                    if showingSummary {
                        SummaryText(markdown: summary ?? "")
                    } else if lines.isEmpty {
                        Text(transcript.isEmpty ? "The transcript could not be read." : "Nothing was said.")
                            .font(.system(size: 12.5)).opacity(0.6)
                    } else {
                        LazyVStack(spacing: 6) { ForEach(lines) { SpokenLine(line: $0) } }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func load() async {
        let r = recording
        let (t, s) = await Task.detached {
            (try? String(contentsOf: r.transcript, encoding: .utf8), try? String(contentsOf: r.summary, encoding: .utf8))
        }.value
        // a recording shown with fake data has no files
        transcript = t ?? ""
        summary = s
        lines = t.map(TranscriptLine.parse) ?? []
    }
}

/// The headings and bullets a summary is made of.
private struct SummaryText: View {
    var markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(markdown.split(separator: "\n").enumerated()), id: \.offset) { _, row in
                let line = row.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#") {
                    Text(inline(String(line.drop { $0 == "#" || $0 == " " })))
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.top, 6)
                        .accessibilityAddTraits(.isHeader)
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").opacity(0.5)
                        Text(inline(String(line.dropFirst(2))))
                    }
                    .padding(.leading, row.first == " " ? 14 : 0)
                } else if !line.isEmpty {
                    Text(inline(line))
                }
            }
        }
        .font(.system(size: 12.5))
        .textSelection(.enabled)
    }

    /// Bold and italics only: links in a summary are not made clickable.
    private func inline(_ s: String) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for run in a.runs where run.link != nil { a[run.range].link = nil }
        return a
    }
}
