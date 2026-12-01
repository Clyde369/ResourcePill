import AppKit
import Observation
import SwiftUI

/// What is playing on this Mac, and the controls for it.
@MainActor @Observable final class MusicStore {
    enum Status: Equatable { case loading, ready, unavailable }

    private(set) var status = Status.loading
    /// nil when nothing is playing.
    private(set) var now: NowPlaying?
    /// From the cover, most common first. Empty without artwork.
    private(set) var dominantColors: [Color] = []
    /// All the cover's colours as they are, white and black too: for the flow.
    private(set) var coverPalette: [Color] = []
    let volume = SystemVolume()

    @ObservationIgnored private let helper = NowPlayingHelper()
    @ObservationIgnored private var report: TrackReport?
    @ObservationIgnored private var received = Date()
    @ObservationIgnored private var running = false
    /// Music and Spotify through Apple events, for when MediaRemote does not answer.
    @ObservationIgnored private var scriptMode = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var launched = Date()
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    @ObservationIgnored private var alertTask: Task<Void, Never>?
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?
    @ObservationIgnored private var fallbackTask: Task<Void, Never>?
    @ObservationIgnored private var gate = SongAlertGate()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var apps: [String: (name: String, icon: NSImage?)] = [:]
    /// Latest cover, and what it belongs to.
    @ObservationIgnored private var cover: (title: String, pid: Int32, album: String, artist: String, image: NSImage)?
    @ObservationIgnored private var colorCache: [Data: (main: [ArtworkColors.RGB], all: [ArtworkColors.RGB])] = [:]
    @ObservationIgnored private var colorTask: Task<Void, Never>?

    func start() {
        guard !running else { return }
        running = true
        volume.start()
        helper.onMessage = { [weak self] in self?.handle($0) }
        helper.onExit = { [weak self] in self?.helperExited() }
        watchPlayers()
        launch()
    }

    /// How much slower than usual it looks for changes.
    var pace: Double {
        get { helper.pace }
        set {
            guard helper.pace != newValue else { return }
            helper.pace = newValue
            if running { restartTask?.cancel(); launch() }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        for task in [restartTask, alertTask, reconcileTask, fallbackTask, colorTask] { task?.cancel() }
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers = []
        helper.stop()
        volume.stop()
        // what was playing is not known any more
        report = nil
        status = .loading
        show()
    }

    func retry() {
        failures = 0
        scriptMode = false
        status = .loading
        restartTask?.cancel()
        launch()
    }

    // MARK: Commands

    func playPause() {
        guard let now, now.capabilities.contains(.playPause) else { return }
        let playing = !now.isPlaying
        self.now?.position = PlaybackPosition(elapsed: now.elapsed, date: Date(), rate: playing ? 1 : 0)
        self.now?.isPlaying = playing
        // Explicit play or pause cannot flip the wrong way if the state is a moment old.
        send(playing ? "play" : "pause")
    }

    func next() {
        if now?.capabilities.contains(.next) == true { send("next") }
    }

    func previous() {
        if now?.capabilities.contains(.previous) == true { send("previous") }
    }

    func seek(to seconds: Double) {
        guard let now, now.capabilities.contains(.seek), now.duration > 0 else { return }
        let target = min(now.duration, max(0, seconds))
        self.now?.position = PlaybackPosition(elapsed: target, date: Date(), rate: now.position.rate)
        send("seek", value: target)
    }

    func toggleShuffle() {
        guard let now, now.capabilities.contains(.shuffle) else { return }
        let on = !(now.isShuffling ?? false)
        self.now?.isShuffling = on
        send("shuffle", value: on ? 3 : 1)
    }

    func cycleRepeat() {
        guard let now, now.capabilities.contains(.repeating) else { return }
        let mode = (now.repeatMode ?? .off).next
        self.now?.repeatMode = mode
        send("repeat", value: Double(mode.rawValue))
    }

    private func send(_ command: String, value: Double? = nil) {
        guard let pid = now?.pid else { return }
        reconcileTask?.cancel()
        helper.send(command, pid: pid, value: value, scriptMode: scriptMode) { [weak self] sent in
            self?.reconcile(after: sent ? 2.5 : 0)
        }
    }

    /// The controls move at once; if the player did not follow, show what it really says.
    private func reconcile(after seconds: Double) {
        reconcileTask?.cancel()
        reconcileTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.show() }
        }
    }

    // MARK: Helper

    private func launch() {
        guard running else { return }
        launched = Date()
        if !helper.start(scriptMode: scriptMode) {
            status = .unavailable
            report = nil
            show()
        }
    }

    private func helperExited() {
        guard running else { return }
        failures = Date().timeIntervalSince(launched) > 30 ? 1 : failures + 1
        if failures >= 3 {
            // MediaRemote keeps failing: try Music and Spotify instead.
            status = .unavailable
            scriptMode = true
            report = nil
            show()
        }
        let delay = RestartBackoff.delay(failures: failures)
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { self?.launch() }
        }
    }

    private func handle(_ message: HelperMessage) {
        switch message {
        case .unavailable:
            // The helper exits next and is relaunched.
            if scriptMode { status = .unavailable }
            scriptMode = true
        case let .state(new):
            report = new
            received = Date()
            // In fallback with nothing to show, say why other apps are missing.
            status = scriptMode && new == nil ? .unavailable : .ready
            reconcileTask?.cancel()
            show()
            announce()
        case let .artwork(title, pid, data):
            guard let image = NSImage(data: data) else { return }
            cover = (title, pid, report?.album ?? "", report?.artist ?? "", image)
            show()
            colors(for: data)
        }
    }

    private func show() {
        guard let report else {
            now = nil
            (dominantColors, coverPalette) = ([], [])
            return
        }
        var next = report.nowPlaying(received: received)
        let app = appInfo(report)
        next.appName = app.name
        next.appIcon = app.icon
        // Songs from one album share a cover, so keep it until the new one arrives.
        if let cover, cover.pid == next.pid, cover.title == next.title || (!next.album.isEmpty && cover.album == next.album && cover.artist == next.artist) {
            next.artwork = cover.image
        }
        if next.artwork == nil && next.trackID != now?.trackID { (dominantColors, coverPalette) = ([], []) }
        now = next
    }

    private func appInfo(_ report: TrackReport) -> (name: String, icon: NSImage?) {
        let key = "\(report.pid) \(report.parent ?? report.bundle ?? "")"
        if let known = apps[key] { return known }
        let workspace = NSWorkspace.shared
        let process = NSRunningApplication(processIdentifier: report.pid)
        // Web players run in a helper process; `parent` is the browser itself.
        let url = (report.parent ?? report.bundle).flatMap { workspace.urlForApplication(withBundleIdentifier: $0) } ?? process?.bundleURL
        let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? process?.localizedName ?? report.name ?? "Unknown app"
        let info = (name: name, icon: url.map { workspace.icon(forFile: $0.path) } ?? process?.icon)
        if apps.count > 20 { apps = [:] }
        apps[key] = info
        return info
    }

    private func colors(for data: Data) {
        colorTask?.cancel()
        if let known = colorCache[data] {
            (dominantColors, coverPalette) = (known.main.map(\.color), known.all.map(\.color))
            return
        }
        colorTask = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { (main: ArtworkColors.dominant(in: data), all: ArtworkColors.named(in: data)) }.value
            guard let self, !Task.isCancelled else { return }
            if colorCache.count >= 8 { colorCache = [:] }
            colorCache[data] = found
            if now?.artwork != nil { (dominantColors, coverPalette) = (found.main.map(\.color), found.all.map(\.color)) }
        }
    }

    private func announce() {
        let isNew = gate.isNewSong(now?.trackID, playing: now?.isPlaying ?? false)
        if !isNew {
            if now?.isPlaying != true { alertTask?.cancel() }
            return
        }
        alertTask?.cancel()
        // Browsers fill in a song's details in steps; wait until they settle.
        alertTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled, let self, let song = now, song.isPlaying,
                  UserDefaults.standard.object(forKey: "songAlerts") as? Bool ?? true else { return }
            AlertCenter.shared.post(NotchAlert(symbol: "music.note", tint: dominantColors.first ?? .white, title: song.title,
                                               detail: song.artist.isEmpty ? song.appName : song.artist, tab: .music))
        }
    }

    /// Music and Spotify announce playback themselves. If they say "playing" and MediaRemote shows
    /// nothing, MediaRemote has gone quiet, so switch to asking them directly.
    private func watchPlayers() {
        for name in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            observers.append(DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] note in
                let playing = note.userInfo?["Player State"] as? String == "Playing"
                MainActor.assumeIsolated { self?.playerSaid(playing: playing) }
            })
        }
    }

    private func playerSaid(playing: Bool) {
        fallbackTask?.cancel()
        guard playing, !scriptMode, report == nil else { return }
        fallbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, running, !scriptMode, report == nil else { return }
            scriptMode = true
            restartTask?.cancel()
            launch()
        }
    }

    // MARK: Snapshots

    func preview(status: Status, now: NowPlaying?, colors: [Color] = [], volume level: Double? = 0.6) {
        self.status = status
        self.now = now
        (dominantColors, coverPalette) = (colors, colors)
        volume.preview(level: level)
    }
}
