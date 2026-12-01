import AppKit

// The now-playing model and the pure logic around it (parsing, time maths, alert rules).

/// What the player app says it can do.
struct MusicCapabilities: OptionSet, Equatable {
    let rawValue: Int
    static let playPause = MusicCapabilities(rawValue: 1 << 0)
    static let next = MusicCapabilities(rawValue: 1 << 1)
    static let previous = MusicCapabilities(rawValue: 1 << 2)
    static let seek = MusicCapabilities(rawValue: 1 << 3)
    static let shuffle = MusicCapabilities(rawValue: 1 << 4)
    static let repeating = MusicCapabilities(rawValue: 1 << 5)

    /// From MediaRemote command numbers.
    init(commands: [Int]) {
        let has = Set(commands)
        var c: MusicCapabilities = []
        if has.contains(2) || (has.contains(0) && has.contains(1)) { c.insert(.playPause) }
        if has.contains(4) { c.insert(.next) }
        if has.contains(5) { c.insert(.previous) }
        if has.contains(24) { c.insert(.seek) }
        if has.contains(26) { c.insert(.shuffle) }
        if has.contains(25) { c.insert(.repeating) }
        self = c
    }
    init(rawValue: Int) { self.rawValue = rawValue }
}

/// MediaRemote's numbers.
enum RepeatMode: Int {
    case off = 1, one = 2, all = 3
    var next: RepeatMode { self == .off ? .all : self == .all ? .one : .off }
}

struct NowPlaying {
    var title: String
    var artist: String
    var album: String
    var artwork: NSImage?
    var appName: String
    var appIcon: NSImage?
    var isPlaying: Bool
    /// Seconds; 0 when unknown (live streams).
    var duration: Double
    var capabilities: MusicCapabilities
    /// nil when the app does not say.
    var isShuffling: Bool?
    var repeatMode: RepeatMode?
    var position: PlaybackPosition
    var pid: Int32
    var bundleID: String

    /// Live position, computed from when it was last reported.
    var elapsed: Double { position.elapsed(at: Date(), duration: duration) }
    /// Changes exactly when the song changes.
    var trackID: String { [bundleID, title, artist].joined(separator: "\u{1f}") }
}

struct PlaybackPosition: Equatable {
    var elapsed: Double
    var date: Date
    /// 0 while paused.
    var rate: Double

    func elapsed(at now: Date, duration: Double) -> Double {
        let t = max(0, elapsed + max(0, now.timeIntervalSince(date)) * rate)
        return duration > 0 ? min(t, duration) : t
    }
}

/// One "state" line from the helper.
struct TrackReport: Decodable, Equatable {
    var source: String
    var title: String
    var artist: String?
    var album: String?
    var duration: Double?
    var elapsed: Double?
    var rate: Double?
    var timestamp: Double?
    var playing: Bool
    var pid: Int32
    var bundle: String?
    var parent: String?
    var name: String?
    var commands: [Int]
    var shuffle: Int?
    var `repeat`: Int?

    func position(received: Date) -> PlaybackPosition {
        let speed = rate.flatMap { $0 > 0 ? $0 : nil } ?? 1
        return PlaybackPosition(elapsed: elapsed ?? 0, date: timestamp.map { Date(timeIntervalSince1970: $0) } ?? received, rate: playing ? speed : 0)
    }

    func nowPlaying(received: Date = Date()) -> NowPlaying {
        let length = duration ?? 0
        return NowPlaying(
            title: title, artist: artist ?? "", album: album ?? "", artwork: nil, appName: name ?? "", appIcon: nil,
            isPlaying: playing, duration: length.isFinite && length > 0 ? length : 0, capabilities: MusicCapabilities(commands: commands),
            isShuffling: shuffle.map { $0 > 1 }, repeatMode: `repeat`.flatMap(RepeatMode.init(rawValue:)),
            position: position(received: received), pid: pid, bundleID: parent ?? bundle ?? "")
    }
}

enum HelperMessage: Equatable {
    /// nil means nothing is playing.
    case state(TrackReport?)
    case artwork(title: String, pid: Int32, data: Data)
    case unavailable

    private struct Envelope: Decodable {
        var type: String
        var empty: Bool?
        var title: String?
        var pid: Int32?
        var data: String?
    }

    static func parse(_ line: Data) -> HelperMessage? {
        let decoder = JSONDecoder()
        guard let e = try? decoder.decode(Envelope.self, from: line) else { return nil }
        switch e.type {
        case "unavailable": return .unavailable
        case "state":
            if e.empty == true { return .state(nil) }
            return (try? decoder.decode(TrackReport.self, from: line)).map { .state($0) }
        case "art":
            guard let title = e.title, let pid = e.pid, let data = e.data.flatMap({ Data(base64Encoded: $0) }) else { return nil }
            return .artwork(title: title, pid: pid, data: data)
        default: return nil
        }
    }
}

/// Splits a byte stream into lines.
struct LineBuffer {
    private var pending = Data()
    mutating func append(_ chunk: Data) -> [Data] {
        pending.append(chunk)
        var lines: [Data] = []
        while let end = pending.firstIndex(of: 0x0a) {
            lines.append(Data(pending[pending.startIndex..<end]))
            pending = Data(pending[pending.index(after: end)...])
        }
        if pending.count > 20_000_000 { pending = Data() }
        return lines
    }
}

/// Alert on a new song only: never for what was already on at launch, never for pause or resume.
struct SongAlertGate {
    private var hasBaseline = false
    private var lastTrack: String?
    mutating func isNewSong(_ trackID: String?, playing: Bool) -> Bool {
        defer {
            hasBaseline = true
            if let trackID { lastTrack = trackID }
        }
        guard hasBaseline, playing, let trackID else { return false }
        return trackID != lastTrack
    }
}

enum RestartBackoff {
    static func delay(failures: Int) -> Double { min(60, pow(2, Double(max(0, min(failures, 10) - 1)))) }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds), h = s / 3600
    return h > 0 ? String(format: "%d:%02d:%02d", h, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Self-check

extension MusicStore {
    /// Assert-based check of parsing, time maths, alert rules and artwork colours. Returns the failures.
    static func selfCheck() -> [String] {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }

        let line = #"{"type":"state","source":"remote","title":"Song","artist":"A","album":null,"duration":200,"elapsed":10,"rate":1,"timestamp":1000,"playing":true,"pid":42,"bundle":"com.apple.WebKit.GPU","parent":"com.apple.Safari","name":null,"commands":[0,1,4,24,26],"shuffle":3,"repeat":1,"artKey":null}"#
        if case let .state(report?)? = HelperMessage.parse(Data(line.utf8)) {
            let now = report.nowPlaying()
            check(now.title == "Song" && now.artist == "A" && now.album == "" && now.pid == 42, "parse fields")
            check(now.bundleID == "com.apple.Safari", "parent app wins")
            check(now.capabilities == [.playPause, .next, .seek, .shuffle], "capabilities")
            check(now.isShuffling == true && now.repeatMode == .off, "modes")
            check(now.position == PlaybackPosition(elapsed: 10, date: Date(timeIntervalSince1970: 1000), rate: 1), "position")
            var paused = report
            paused.playing = false
            check(paused.position(received: Date()).rate == 0, "paused does not advance")
            paused.playing = true; paused.rate = 0; paused.timestamp = nil
            check(paused.position(received: Date(timeIntervalSince1970: 5)) == PlaybackPosition(elapsed: 10, date: Date(timeIntervalSince1970: 5), rate: 1), "missing rate and time")
        } else { failures.append("parse state") }
        check(HelperMessage.parse(Data(#"{"type":"state","empty":true}"#.utf8)) == .state(nil), "parse empty")
        check(HelperMessage.parse(Data(#"{"type":"unavailable"}"#.utf8)) == .unavailable, "parse unavailable")
        check(HelperMessage.parse(Data(#"{"type":"art","title":"S","pid":1,"data":"aGk="}"#.utf8)) == .artwork(title: "S", pid: 1, data: Data("hi".utf8)), "parse art")
        check(HelperMessage.parse(Data("nonsense".utf8)) == nil && HelperMessage.parse(Data(#"{"type":"state"}"#.utf8)) == nil, "rejects junk")

        let at = { Date(timeIntervalSince1970: $0) }
        let p = PlaybackPosition(elapsed: 10, date: at(100), rate: 1)
        check(p.elapsed(at: at(105), duration: 200) == 15, "elapsed advances")
        check(p.elapsed(at: at(1000), duration: 200) == 200, "elapsed clamps to duration")
        check(p.elapsed(at: at(1000), duration: 0) == 910, "live stream not clamped")
        check(p.elapsed(at: at(90), duration: 200) == 10, "clock skew")
        check(PlaybackPosition(elapsed: 10, date: at(100), rate: 0).elapsed(at: at(500), duration: 200) == 10, "paused stays")
        check(PlaybackPosition(elapsed: 10, date: at(100), rate: 1.5).elapsed(at: at(110), duration: 200) == 25, "playback speed")
        check(formatTime(0) == "0:00" && formatTime(65.9) == "1:05" && formatTime(3661) == "1:01:01" && formatTime(.nan) == "0:00", "time text")

        var buffer = LineBuffer()
        check(buffer.append(Data("ab".utf8)).isEmpty, "partial line")
        check(buffer.append(Data("c\nd\ne".utf8)) == [Data("abc".utf8), Data("d".utf8)], "split lines")

        var gate = SongAlertGate()
        check(!gate.isNewSong("a", playing: true), "no alert at launch")
        check(!gate.isNewSong("a", playing: false) && !gate.isNewSong("a", playing: true), "no alert on pause or resume")
        check(gate.isNewSong("b", playing: true), "alert on new song")
        check(!gate.isNewSong(nil, playing: false) && !gate.isNewSong("b", playing: true), "no alert after a gap")
        var empty = SongAlertGate()
        check(!empty.isNewSong(nil, playing: false) && empty.isNewSong("a", playing: true), "first song after silence alerts")

        check([1, 2, 3, 7, 50].map { RestartBackoff.delay(failures: $0) } == [1, 2, 4, 60, 60], "backoff")
        check(RepeatMode.off.next == .all && RepeatMode.all.next == .one && RepeatMode.one.next == .off, "repeat cycle")

        let swatch = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<40 { for y in 0..<40 { swatch.setColor(NSColor(deviceRed: x < 26 ? 0.9 : 0.1, green: 0.1, blue: x < 26 ? 0.1 : 0.9, alpha: 1), atX: x, y: y) } }
        let colors = ArtworkColors.dominant(in: swatch.representation(using: .png, properties: [:])!)
        check(colors.count == 2 && colors[0].r > colors[0].b && colors[1].b > colors[1].r, "dominant colours, biggest first")
        check(ArtworkColors.dominant(in: Data("x".utf8)).isEmpty, "bad artwork")
        return failures
    }
}
