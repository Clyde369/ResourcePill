import AppKit
import SwiftUI

extension MusicStore {
    /// Renders every state with made-up data to PNG files, offscreen. Nothing is shown and no player is touched.
    static func snapshots(to folder: URL) -> [URL] {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let art = sampleCover()
        let colors = ArtworkColors.dominant(in: art.tiffRepresentation ?? Data()).map(\.color)
        var song = TrackReport(source: "remote", title: "Midnight Harbour", artist: "The Paper Lanterns", album: "Low Tide", duration: 237,
                               elapsed: 83, rate: 1, timestamp: nil, playing: true, pid: 1, bundle: "com.apple.Music", parent: nil, name: "Music",
                               commands: [0, 1, 2, 4, 5, 24, 25, 26], shuffle: 3, repeat: 1).nowPlaying()
        song.artwork = art
        song.appIcon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music").map { NSWorkspace.shared.icon(forFile: $0.path) }
        var live = song
        live.title = "A very long live stream title that has to be cut off somewhere sensible"
        live.artist = "Some Channel"
        live.album = ""
        live.appName = "Safari"
        live.appIcon = nil
        live.artwork = nil
        live.duration = 0
        live.isPlaying = false
        live.position.rate = 0
        live.capabilities = [.playPause]

        let states: [(String, Status, NowPlaying?, [Color], Double?)] = [
            ("playing", .ready, song, colors, 0.6), ("live-paused", .ready, live, [], nil),
            ("empty", .ready, nil, [], 0.6), ("unavailable", .unavailable, nil, [], 0.6), ("loading", .loading, nil, [], 0.6),
        ]
        var written: [URL] = []
        for theme in Theme.all {
            for (name, status, now, tint, level) in states {
                // Not started: no helper, no listeners.
                let model = AppModel()
                model.music.preview(status: status, now: now, colors: tint, volume: level)
                let view = VStack(spacing: 14) {
                    MusicPage(model: model).frame(width: 640, height: 340)
                    HStack(spacing: 14) {
                        HStack(spacing: 120) { MusicEar(model: model); MusicBars(model: model) }
                            .frame(width: 200, height: 32).background(theme.text.opacity(0.08))
                        MusicMini(model: model).background(theme.text.opacity(0.06))
                    }
                }
                .padding(.bottom, 14)
                .frame(width: 640)
                // The glass theme has no window behind it here; a dark grey stands in.
                .background(theme.glass ? Color(white: 0.2) : theme.base)
                .environment(\.theme, theme)
                .environment(\.colorScheme, .dark)
                let url = folder.appendingPathComponent("music-\(theme.id)-\(name).png")
                if png(view, to: url) { written.append(url) }
            }
        }
        return written
    }

    private static func png(_ view: some View, to url: URL) -> Bool {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false) // never ordered on screen
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return (try? bitmap.representation(using: .png, properties: [:])?.write(to: url)) != nil
    }

    private static func sampleCover() -> NSImage {
        NSImage(size: NSSize(width: 400, height: 400), flipped: false) { rect in
            NSGradient(colors: [NSColor(red: 0.05, green: 0.2, blue: 0.5, alpha: 1), NSColor(red: 0.1, green: 0.65, blue: 0.7, alpha: 1)])?.draw(in: rect, angle: 90)
            NSColor(red: 0.98, green: 0.45, blue: 0.3, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 90, y: 130, width: 220, height: 220)).fill()
            return true
        }
    }
}
