import SwiftUI

// MARK: - Page

struct MusicPage: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrubbing = false
    @State private var adjustingVolume = false

    private var music: MusicStore { model.music }

    var body: some View {
        Group {
            if let now = music.now {
                player(now).transition(.opacity)
            } else {
                placeholder.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(theme.text)
        .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.15), value: music.now == nil)
        .onChange(of: scrubbing || adjustingVolume) { _, held in model.holdOpen = held }
        // CoreAudio only while the volume is on screen: every audio change on the Mac is otherwise
        // handled here too, and a burst of them (a headset connecting, a call app starting) costs a lot
        .onAppear { model.music.volume.start() }
        .onDisappear {
            model.music.volume.stop()
            if scrubbing || adjustingVolume { model.holdOpen = false }
        }
    }

    private func player(_ now: NowPlaying) -> some View {
        HStack(spacing: 28) {
            cover(now)
            VStack(alignment: .leading, spacing: 12) {
                titles(now)
                Scrubber(now: now, dragging: $scrubbing) { music.seek(to: $0) }
                transport(now)
                volumeRow
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private func cover(_ now: NowPlaying) -> some View {
        let colors = music.dominantColors
        return ZStack {
            // Soft glow in the cover's own colours. Gradients, not blur, so it costs next to nothing.
            ForEach(Array(colors.prefix(3).enumerated()), id: \.offset) { index, color in
                let offsets: [CGSize] = [.init(width: -28, height: -20), .init(width: 30, height: 24), .init(width: 18, height: -30)]
                RadialGradient(colors: [color.opacity(index == 0 ? 0.55 : 0.4), color.opacity(0)], center: .center, startRadius: 40, endRadius: 150)
                    .frame(width: 300, height: 300)
                    .offset(offsets[index])
            }
            .frame(width: 208, height: 208)
            .allowsHitTesting(false)
            Artwork(now: now, corner: 18)
                .frame(width: 208, height: 208)
                .id(now.trackID)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.88).combined(with: .opacity))
                .scaleEffect(now.isPlaying || reduceMotion ? 1 : 0.94)
                .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
        }
        .frame(width: 208, height: 208)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.5, bounce: 0.3), value: now.trackID)
        .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.35), value: now.isPlaying)
        .animation(.easeInOut(duration: 0.6), value: colors)
        .accessibilityElement()
        .accessibilityLabel(now.album.isEmpty ? "Cover art" : "Cover of \(now.album)")
    }

    private func titles(_ now: NowPlaying) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            VStack(alignment: .leading, spacing: 3) {
                Text(now.title).font(.title2.weight(.semibold)).lineLimit(1).help(now.title)
                Text([now.artist, now.album].filter { !$0.isEmpty }.joined(separator: " — "))
                    .font(.callout).lineLimit(1).opacity(0.65)
                    .frame(minHeight: 18, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(now.trackID)
            .transition(reduceMotion ? .opacity : .push(from: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .combine)
            HStack(spacing: 5) {
                if let icon = now.appIcon { Image(nsImage: icon).resizable().frame(width: 15, height: 15).accessibilityHidden(true) }
                Text(now.appName).font(.caption).opacity(0.55).lineLimit(1)
            }
            .padding(.top, 2)
        }
        .clipped()
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.2), value: now.trackID)
    }

    private func transport(_ now: NowPlaying) -> some View {
        let can = now.capabilities
        return HStack(spacing: 0) {
            // Shuffle and repeat only appear where the player supports them; their space stays.
            TransportButton(symbol: "shuffle", label: "Shuffle", size: 15, active: now.isShuffling == true) { music.toggleShuffle() }
                .accessibilityValue(now.isShuffling == true ? "On" : "Off")
                .opacity(can.contains(.shuffle) ? 1 : 0).disabled(!can.contains(.shuffle)).accessibilityHidden(!can.contains(.shuffle))
            Spacer()
            TransportButton(symbol: "backward.fill", label: "Previous", size: 21, bounces: true) { music.previous() }
                .disabled(!can.contains(.previous))
            Spacer().frame(width: 18)
            TransportButton(symbol: now.isPlaying ? "pause.fill" : "play.fill", label: now.isPlaying ? "Pause" : "Play", size: 32) { music.playPause() }
                .disabled(!can.contains(.playPause))
            Spacer().frame(width: 18)
            TransportButton(symbol: "forward.fill", label: "Next", size: 21, bounces: true) { music.next() }
                .disabled(!can.contains(.next))
            Spacer()
            TransportButton(symbol: now.repeatMode == .one ? "repeat.1" : "repeat", label: "Repeat", size: 15,
                            active: now.repeatMode == .one || now.repeatMode == .all) { music.cycleRepeat() }
                .accessibilityValue(now.repeatMode == .one ? "One song" : now.repeatMode == .all ? "All" : "Off")
                .opacity(can.contains(.repeating) ? 1 : 0).disabled(!can.contains(.repeating)).accessibilityHidden(!can.contains(.repeating))
        }
    }

    @ViewBuilder private var volumeRow: some View {
        let volume = music.volume
        HStack(spacing: 10) {
            if let level = volume.level {
                Button { volume.setMuted(!volume.isMuted) } label: {
                    Image(systemName: volume.isMuted || level == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill", variableValue: level)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 22, height: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(volume.isMuted ? "Unmute" : "Mute")
                Track(fraction: volume.isMuted ? 0 : level, tint: theme.text.opacity(0.75), label: "Volume",
                      value: "\(Int((level * 100).rounded())) percent", step: 0.0625, dragging: $adjustingVolume,
                      change: { volume.set($0) }, commit: { volume.set($0) })
            } else {
                Image(systemName: "speaker.wave.2").frame(width: 22)
                Text("This output sets its own volume.").font(.caption)
                Spacer()
            }
        }
        .opacity(0.8)
        .frame(height: 18)
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            switch music.status {
            case .loading:
                ProgressView().controlSize(.small)
                Text("Checking what's playing…").font(.callout).opacity(0.65)
            case .ready:
                Image(systemName: "music.note").font(.system(size: 36)).opacity(0.5).accessibilityHidden(true)
                Text("Nothing playing").font(.title3.weight(.semibold))
                Text("Play something in Music, Spotify, a browser or a podcast app and it shows up here.")
                    .font(.callout).opacity(0.65)
            case .unavailable:
                Image(systemName: "exclamationmark.triangle").font(.system(size: 32)).opacity(0.6).accessibilityHidden(true)
                Text("Can't see all players").font(.title3.weight(.semibold))
                Text("macOS isn't sharing what's playing. Music and Spotify can still show here while they're open, if you allow it when macOS asks.")
                    .font(.callout).opacity(0.65)
                Button("Try again") { music.retry() }.buttonStyle(.bordered).tint(theme.accent)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 380)
        .padding()
    }
}

// MARK: - Shell views

/// Cover thumbnail for the left of the closed notch.
struct MusicEar: View {
    var model: AppModel
    var body: some View {
        if let now = model.music.now {
            Artwork(now: now, corner: 5)
                .frame(width: 22, height: 22)
                .frame(width: 32, height: 32)
                .accessibilityElement()
                .accessibilityLabel("Now playing: \(now.title)")
        }
    }
}

/// Dancing bars for the right of the closed notch. They only move while something plays and they are on screen.
struct MusicBars: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.plainMotion) private var plain

    var body: some View {
        if let now = model.music.now {
            let color = model.albumFlows ? Color.white.opacity(0.92) : model.music.dominantColors.first ?? theme.accent
            Group {
                if now.isPlaying && !reduceMotion && !plain {
                    DancingBars(color: NSColor(color).usingColorSpace(.sRGB)?.cgColor ?? .white)
                } else {
                    HStack(spacing: 10.0 / 3) {
                        ForEach([8, 14, 10, 6], id: \.self) { Capsule().fill(color).frame(width: 3, height: now.isPlaying ? $0 : 3) }
                    }
                }
            }
            .frame(width: 22, height: 16)
            .frame(width: 32, height: 32)
            .accessibilityElement()
            .accessibilityLabel(now.isPlaying ? "Playing" : "Paused")
        }
    }
}

/// The bars move in macOS's compositor: the app does nothing per picture.
struct DancingBars: NSViewRepresentable {
    var color: CGColor
    func makeNSView(context: Context) -> BarsView { BarsView() }
    func updateNSView(_ v: BarsView, context: Context) { v.color = color }
}

final class BarsView: NSView {
    private let bars = (0..<4).map { _ in CALayer() }
    var color = CGColor.white { didSet { if color != oldValue { bars.forEach { $0.backgroundColor = color } } } }

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 16))
        wantsLayer = true
        for (i, b) in bars.enumerated() {
            b.bounds = CGRect(x: 0, y: 0, width: 3, height: 4)
            b.position = CGPoint(x: 1.5 + CGFloat(i) * (19.0 / 3), y: 8)
            b.cornerRadius = 1.5
            b.backgroundColor = color
            layer?.addSublayer(b)
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    /// Layers lose their animations when they leave a window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        for (i, b) in bars.enumerated() {
            let a = CAKeyframeAnimation(keyPath: "bounds.size.height")
            // back to where it began, so that it goes round without a jump
            let heights: [[Double]] = [[4, 13, 7, 16, 5, 11, 4], [7, 15, 5, 12, 16, 6, 7], [5, 10, 16, 6, 13, 8, 5], [4, 9, 5, 14, 7, 12, 4]]
            a.values = heights[i].map { NSNumber(value: $0) }
            // eased between heights (Core Animation's own cubic mode crashes here on macOS 27)
            a.timingFunctions = heights[i].dropFirst().map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
            a.duration = [1.9, 2.3, 2.1, 1.7][i]
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            b.add(a, forKey: "dance")
        }
    }
}

/// Small player for the Home page, about 280 x 70.
struct MusicMini: View {
    var model: AppModel
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            if let now = model.music.now {
                Button { model.tab = .music } label: {
                    HStack(spacing: 10) {
                        Artwork(now: now, corner: 9).frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(now.title).font(.callout.weight(.semibold)).lineLimit(1)
                            Text(now.artist.isEmpty ? now.appName : now.artist).font(.caption).lineLimit(1).opacity(0.65)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Opens the music page")
                TransportButton(symbol: now.isPlaying ? "pause.fill" : "play.fill", label: now.isPlaying ? "Pause" : "Play", size: 18) { model.music.playPause() }
                    .disabled(!now.capabilities.contains(.playPause))
                TransportButton(symbol: "forward.fill", label: "Next", size: 14, bounces: true) { model.music.next() }
                    .disabled(!now.capabilities.contains(.next))
            } else {
                Image(systemName: "music.note").font(.title3).opacity(0.5).frame(width: 52, height: 52)
                    .background(theme.text.opacity(0.08), in: .rect(cornerRadius: 9))
                    .accessibilityHidden(true)
                Text(model.music.status == .loading ? "Checking what's playing…" : model.music.status == .ready ? "Nothing playing" : "Player info unavailable")
                    .font(.callout).opacity(0.65)
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(theme.text)
        .padding(9)
        .frame(width: 280, height: 70)
    }
}

// MARK: - Parts

/// The cover, or the player's icon on a plain tile when there is none.
private struct Artwork: View {
    var now: NowPlaying
    var corner: CGFloat
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { space in
            ZStack {
                theme.text.opacity(0.08)
                if let image = now.artwork {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "music.note").font(.system(size: space.size.width * 0.38, weight: .medium)).foregroundStyle(theme.text.opacity(0.4))
                }
            }
            .frame(width: space.size.width, height: space.size.height)
            .clipShape(.rect(cornerRadius: corner, style: .continuous))
        }
    }
}

private struct TransportButton: View {
    var symbol: String
    var label: String
    var size: CGFloat
    var active = false
    var bounces = false
    var action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presses = 0
    @State private var hovering = false

    var body: some View {
        Button {
            if bounces && !reduceMotion { presses += 1 }
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .symbolEffect(.bounce, value: presses)
                .foregroundStyle(active ? theme.accent : theme.text)
                .frame(width: size + 18, height: max(size + 12, 30))
                .background(theme.text.opacity(hovering && enabled ? 0.1 : 0), in: .rect(cornerRadius: 10))
                .contentShape(.rect)
        }
        .buttonStyle(SpringPress(still: reduceMotion))
        .opacity(enabled ? 1 : 0.3)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct SpringPress: ButtonStyle {
    var still: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !still ? 0.82 : 1)
            .opacity(configuration.isPressed && still ? 0.6 : 1)
            .animation(still ? nil : .spring(duration: 0.3, bounce: 0.5), value: configuration.isPressed)
    }
}

/// A slim slider in the theme's colours.
private struct Track: View {
    var fraction: Double
    var tint: Color
    var label: String
    var value: String
    var step: Double
    @Binding var dragging: Bool
    var change: (Double) -> Void
    var commit: (Double) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        GeometryReader { space in
            let width = space.size.width
            let at = { (x: CGFloat) in Double(min(1, max(0, x / max(1, width)))) }
            ZStack(alignment: .leading) {
                Capsule().fill(theme.text.opacity(0.18))
                Capsule().fill(tint).frame(width: width * min(1, max(0, fraction)))
            }
            .frame(height: dragging || hovering ? 8 : 5)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { dragging = true; change(at($0.location.x)) }
                .onEnded { commit(at($0.location.x)); dragging = false })
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.3), value: dragging || hovering)
        }
        .frame(height: 14)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityAdjustableAction { direction in
            commit(min(1, max(0, fraction + (direction == .increment ? step : -step))))
        }
    }
}

private struct Scrubber: View {
    var now: NowPlaying
    @Binding var dragging: Bool
    var seek: (Double) -> Void
    @Environment(\.theme) private var theme
    @State private var target: Double?

    var body: some View {
        // Ticks only while the position is moving.
        TimelineView(.animation(minimumInterval: 0.5, paused: !now.isPlaying)) { _ in
            let elapsed = target.map { $0 * now.duration } ?? now.elapsed
            let known = now.duration > 0
            VStack(spacing: 2) {
                Track(fraction: known ? elapsed / now.duration : 0, tint: theme.accent, label: "Position",
                      value: "\(formatTime(elapsed)) of \(formatTime(now.duration))", step: known ? 10 / now.duration : 0, dragging: $dragging,
                      change: { target = $0 },
                      commit: { target = nil; seek($0 * now.duration) })
                    .disabled(!known || !now.capabilities.contains(.seek))
                    .allowsHitTesting(known && now.capabilities.contains(.seek))
                HStack {
                    Text(formatTime(elapsed))
                    Spacer()
                    Text(known ? "-" + formatTime(now.duration - elapsed) : "Live")
                }
                .font(.caption.monospacedDigit())
                .opacity(0.55)
                .accessibilityHidden(true)
            }
        }
        .onChange(of: now.trackID) { target = nil; dragging = false }
    }
}
