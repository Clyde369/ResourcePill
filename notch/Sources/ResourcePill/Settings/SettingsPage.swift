import SwiftUI

struct SettingsPage: View {
    enum Section: String, CaseIterable {
        case features, look, motion, notch, tabs, alerts, general
        var symbol: String {
            switch self {
            case .features: "square.grid.2x2"
            case .look: "paintpalette"
            case .motion: "wind"
            case .notch: "macbook"
            case .tabs: "rectangle.3.group"
            case .alerts: "bell"
            case .general: "switch.2"
            }
        }
    }
    @Bindable var model: AppModel
    @State var section = Section.look
    @Namespace private var space
    @Environment(\.theme) private var theme
    @Environment(\.plainMotion) private var plain

    var body: some View {
        HStack(spacing: 14) {
            VStack(spacing: 2) {
                ForEach(Section.allCases, id: \.self) { s in sideButton(s) }
                Spacer(minLength: 0)
            }
            .frame(width: 118)
            ScrollView {
                VStack(spacing: 14) { page }
                    .padding(.bottom, 10)
                    .id(section)
                    .transition(plain ? .opacity : .opacity.combined(with: .offset(y: 10)))
            }
            .scrollIndicators(.never)
            .mask(VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 12)
            })
        }
        .onAppear { if !model.settings.featuresChosen { section = .features } }
        .holdsOpen(model, typing: false)
    }

    private func sideButton(_ s: Section) -> some View {
        Button { withAnimation(plain ? nil : .spring(duration: 0.32, bounce: 0.15)) { section = s } } label: {
            HStack(spacing: 8) {
                Image(systemName: s.symbol).font(.system(size: 12, weight: .semibold)).frame(width: 18).foregroundStyle(section == s ? theme.accent : theme.secondary)
                Text(s.rawValue.capitalized).font(.system(size: 12.5, weight: section == s ? .semibold : .medium)).foregroundStyle(section == s ? theme.text : theme.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 31)
            .background {
                if section == s { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.text.opacity(0.1)).matchedGeometryEffect(id: "side", in: space) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(section == s ? .isSelected : [])
    }

    @ViewBuilder private var page: some View {
        @Bindable var s = model.settings
        @Bindable var recorder = model.recorder
        switch section {
        case .features:
            FeaturesSettings(model: model)
        case .look:
            ThemeGallery(settings: s, cover: model.coverColors)
            SettingsCard(title: "Colour") {
                SettingsRow(title: "Accent") { AccentPicker(settings: s) }
                if s.theme.glass {
                    SettingsRow(title: "Glass", note: "Darker is easier to read.") {
                        NotchSlider(label: "Glass darkness", value: $s.glassTint, range: 0...1, step: 0.05) { $0 < 0.15 ? "Light" : $0 < 0.65 ? "Medium" : "Dark" }.frame(width: 200)
                    }
                }
                ToggleRow(title: "Reduce pizzazz", note: "No moving backgrounds, no blur, short fades.", on: $s.reducePizzazz)
            }
        case .motion:
            SettingsCard(title: "How it moves") {
                SettingsRow(title: "Style") { PillPicker(options: MotionStyle.allCases.map { ($0, $0.rawValue.capitalized) }, value: $s.motion) }
                SettingsRow(title: "Speed") { NotchSlider(label: "Speed", value: $s.speed, range: 0.6...1.6, step: 0.1) { String(format: "%.1f×", $0) }.frame(width: 220) }
                SettingsRow(title: "Bounce") { NotchSlider(label: "Bounce", value: $s.bounce, range: 0...1.5, step: 0.1) { $0 == 0 ? "None" : "\(Int(($0 * 100).rounded()))%" }.frame(width: 220) }.disabled(s.motion == .calm).opacity(s.motion == .calm ? 0.45 : 1)
                MotionPreview(spring: s.openSpring(), still: plain)
            }
        case .notch:
            SettingsCard(title: "Opening") {
                SettingsRow(title: "Open with") { PillPicker(options: [(true, "Hover"), (false, "Click")], value: $s.openOnHover) }
                if s.openOnHover {
                    SettingsRow(title: "Wait before opening") { NotchSlider(label: "Wait before opening", value: $s.hoverDelay, range: 0...0.6, step: 0.03) { $0 == 0 ? "None" : "\(Int(($0 * 1000).rounded())) ms" }.frame(width: 200) }
                }
                ToggleRow(title: "Shortcut", note: "Control + Option + N opens and closes it from anywhere.", on: $s.hotkey)
                ToggleRow(title: "Trackpad tap", note: "A light tap you can feel when it opens.", on: $s.haptics)
                SettingsRow(title: "Show on") { ScreenPicker(settings: s) }
            }
            SettingsCard(title: "The closed notch") {
                ToggleRow(title: "Time", note: "Beside the closed notch.", on: $s.clock)
                ToggleRow(title: "Shrink when not in use", note: "Just the notch until you point at it. Recording keeps it wide.", on: $s.tuck)
                ToggleRow(title: "Load strip", note: "Under the notch. Green is idle, amber is working, red is working hard.", on: $s.loadStrip)
                ToggleRow(title: "Album colours", note: "While music plays, its cover's colours flow through the notch. Not in Low.", on: $s.albumFlow)
                if s.albumFlow { SettingsRow(title: "Album gradient") { PillPicker(options: AlbumStyle.allCases.map { ($0, $0.title) }, value: $s.albumStyle) } }
                SettingsRow(title: "Flourish", note: "A little light show as the time comes round.") { PillPicker(options: ChimeTimes.allCases.map { ($0, $0.title) }, value: $s.chime) }
            }
            SettingsCard(title: "Beside the closed notch") {
                ToggleRow(title: "Show ears", note: "What is going on: recording, music, agents, the processor.", on: $s.ears)
                if s.ears {
                    ForEach(EarKind.choices, id: \.self) { k in
                        ToggleRow(title: k.title, on: Binding(get: { s.earItems.contains(k) }, set: { if $0 { s.earItems.insert(k) } else { s.earItems.remove(k) } }))
                    }
                }
            }
        case .tabs:
            TabsEditor(settings: s)
        case .alerts:
            SettingsCard(title: "Drop-downs under the notch") {
                ToggleRow(title: "New songs", note: "When the music changes.", on: $s.songAlerts)
                ToggleRow(title: "Live captions", note: "What is being said while recording.", on: $recorder.captions)
                ToggleRow(title: "Agents", note: "When one finishes or fails. Requests for you always show.", on: $s.agentAlerts)
            }
            SettingsCard(title: "Slack") {
                ToggleRow(title: "Messages", note: "Direct messages and mentions of you.", on: $s.slackAlerts)
                if s.slackAlerts {
                    ToggleRow(title: "Show the words", note: "Off: only who wrote, and where.", on: $s.slackPreviews)
                    ToggleRow(title: "Every channel message", on: $s.slackAllAlerts)
                }
            }
            SettingsCard(title: "Homelab") {
                ToggleRow(title: "Minecraft beside the clock", note: "Players online, checked every 2 minutes.", on: $s.minecraft)
                ToggleRow(title: "When Minecraft changes", note: "Goes down, comes back up, or friends outside can't join.", on: $s.minecraftAlerts)
                ToggleRow(title: "When it is overworked", note: "Very busy, hot, short of memory, a drive nearly full, on battery or unreachable.", on: $s.homelabAlerts)
            }
            SettingsCard(title: "Meetings") {
                ToggleRow(title: "Summarise recordings", note: "On this Mac. Downloads about 2.6 GB once.", on: $recorder.summaries)
                ToggleRow(title: "Accurate pass", note: RecorderStore.accurateReady ? "After each recording, Fluister Turbo transcribes it again on the GPU: Afrikaans and English, also mixed." : "Needs the Fluister model: run mac/tools/setup-fluister.sh once.", on: $s.accuratePass)
                if s.accuratePass {
                    SettingsRow(title: "Spoken") { PillPicker(options: [("af", "Afrikaans + English"), ("en", "English"), ("auto", "Detect")], value: $s.speechLanguage) }
                }
                ToggleRow(title: "Keep the audio", note: "Saved as recording.wav beside the transcript, about 115 MB an hour.", on: $s.keepAudio)
            }
        case .general:
            SettingsCard(title: "Kuumba telemetry") {
                KuumbaTokenField(model: model)
            }
            SettingsCard(title: "Menu bar icons") {
                SettingsRow(title: model.menuBar.trusted ? "On: the pill keeps clear of them" : "Needs Accessibility permission",
                            note: model.menuBar.trusted ? "\(model.menuBar.icons.count) icons from other apps, shown in the open pill's header." : "So the pill can see where other apps' icons are, never cover them, and open them for you. It only reads their positions.") {
                    if !model.menuBar.trusted { Button("Allow…") { model.menuBar.openSettings() }.buttonStyle(PillButton(prominent: true)) }
                }
            }
            SettingsCard(title: "Updates") {
                UpdatesRow(updater: model.updater)
            }
            SettingsCard(title: "Performance") {
                SettingsRow(title: "Mode", note: s.performance.note) { PillPicker(options: Performance.allCases.map { ($0, $0.title) }, value: $s.performance) }
            }
            SettingsCard(title: "") {
                ToggleRow(title: "Open at login", note: s.launchProblem ?? "", on: Binding(get: { s.launchAtLogin }, set: { s.setLaunchAtLogin($0) }))
                SettingsRow(title: "Clock") { PillPicker(options: [(false, "12 hour"), (true, "24 hour")], value: $s.clock24) }
            }
            SettingsCard(title: "") {
                SettingsRow(title: "ResourcePill", note: "Version " + version) {
                    Button { NSApp.terminate(nil) } label: {
                        Text("Quit").font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.text)
                            .padding(.horizontal, 16).frame(height: 27).background(theme.text.opacity(0.12), in: Capsule()).contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                }
            }
        }
    }

    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development" }
}

// MARK: look

private struct ThemeGallery: View {
    var settings: Settings
    var cover: [Color]
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            ForEach(Theme.all) { t in
                ThemeCard(theme: t.resolved(accent: nil, coverColors: cover), selected: t.id == settings.theme.id) { settings.theme = t }
            }
        }
        .padding(2)
    }
}

private struct ThemeCard: View {
    var theme: Theme
    var selected: Bool
    var pick: () -> Void
    @State private var hover = false
    @Environment(\.theme) private var current
    @Environment(\.plainMotion) private var plain
    var body: some View {
        Button(action: pick) {
            VStack(spacing: 5) {
                preview
                    .frame(height: 62)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(current.hairline))
                    .padding(3)
                    .overlay { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(selected ? current.accent : .clear, lineWidth: 2) }
                    .scaleEffect(hover && !plain ? 1.03 : 1)
                Text(theme.name).font(.system(size: 10.5, weight: selected ? .semibold : .medium)).foregroundStyle(selected ? current.text : current.secondary).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { h in withAnimation(.spring(duration: 0.3, bounce: 0.3)) { hover = h } }
        .animation(.spring(duration: 0.3, bounce: 0.2), value: selected)
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A small open notch on a small desktop.
    private var preview: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(hex: 0x5E8FD6), Color(hex: 0xB58BC9), Color(hex: 0xE8B58F)], startPoint: .topLeading, endPoint: .bottomTrailing)
            ZStack(alignment: .top) {
                if theme.glass {
                    LinearGradient(colors: [Color(hex: 0x5E8FD6), Color(hex: 0xB58BC9), Color(hex: 0xE8B58F)], startPoint: .leading, endPoint: .trailing)
                    Color.black.opacity(theme.clear ? 0.34 : 0.5)
                    if let tint = theme.tint { tint.opacity(0.4) }
                } else {
                    ThemeFill(theme: theme, still: !hover) // the mesh moves under the pointer
                }
                LinearGradient(stops: theme.light ? [.init(color: .black, location: 0.18), .init(color: .clear, location: 0.181)] : [.init(color: .black, location: 0.14), .init(color: .clear, location: 0.5)], startPoint: .top, endPoint: .bottom)
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(theme.text.opacity(0.13))
                            .overlay(Circle().trim(from: 0, to: 0.7).stroke(theme.accents[i], style: StrokeStyle(lineWidth: 2, lineCap: .round)).frame(width: 11, height: 11))
                    }
                }
                .frame(height: 22)
                .padding(.horizontal, 9)
                .padding(.top, 17)
                Capsule().fill(theme.accent).frame(width: 22, height: 3).padding(.top, 43)
            }
            .frame(height: 51)
            .clipShape(NotchShape(radius: 9, flare: 4))
            .overlay(NotchShape(radius: 9, flare: 4).stroke(.white.opacity(theme.glass ? 0.4 : 0.14), lineWidth: 0.7))
            .padding(.horizontal, 7)
        }
    }
}

private struct AccentPicker: View {
    var settings: Settings
    @Environment(\.theme) private var theme
    private static let colors = [0x3D9BFF, 0x7A6BFF, 0xC15CFF, 0xFF5C8A, 0xFF6B4A, 0xFFB02E, 0x35C46A, 0x2BC4C9]
    var body: some View {
        HStack(spacing: 7) {
            swatch(nil, settings.theme.accent)
            ForEach(Self.colors, id: \.self) { swatch($0, Color(hex: $0)) }
        }
    }
    private func swatch(_ value: Int?, _ color: Color) -> some View {
        let on = settings.accent == value
        return Button { withAnimation(.spring(duration: 0.3, bounce: 0.3)) { settings.accent = value } } label: {
            Circle().fill(color)
                .overlay { if value == nil { Text("A").font(.system(size: 10, weight: .bold)).foregroundStyle(color.luminance > 0.36 ? .black : .white) } }
                .frame(width: 18, height: 18)
                .padding(3)
                .overlay(Circle().strokeBorder(on ? theme.text.opacity(0.85) : .clear, lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .help(value == nil ? "The theme's own" : "")
        .accessibilityLabel(value == nil ? "The theme's own accent" : "Accent colour")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: motion

/// A small notch that opens and closes with the chosen spring.
private struct MotionPreview: View {
    var spring: Spring
    var still: Bool
    @State private var open = false
    @State private var hover = false
    @Environment(\.theme) private var theme
    var body: some View {
        Button { play() } label: {
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.text.opacity(0.07))
                NotchShape(radius: open ? 16 : 6, flare: open ? 7 : 4).fill(.black)
                    .frame(width: open ? 230 : 84, height: open ? 70 : 16)
                    .overlay(NotchShape(radius: open ? 16 : 6, flare: open ? 7 : 4).stroke(.white.opacity(0.12)))
                Text("Click to try it").font(.system(size: 10.5, weight: .medium)).foregroundStyle(theme.secondary).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 8).opacity(hover || !open ? 1 : 0)
            }
            .frame(height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .onChange(of: spring) { play() }
        .accessibilityLabel("Try the animation")
    }
    private func play() {
        withAnimation(still ? .easeOut(duration: 0.18) : .spring(spring)) { open.toggle() }
    }
}

// MARK: notch

private struct ScreenPicker: View {
    var settings: Settings
    @Environment(\.theme) private var theme
    var body: some View {
        let names = NSScreen.screens.map(\.localizedName)
        let options = [("auto", "The screen with the notch"), ("main", "The main screen"), ("pointer", "Where the pointer is")] + (names.count > 1 ? names.map { ($0, $0) } : [])
        Menu {
            ForEach(options, id: \.0) { id, title in
                Button { settings.screen = id } label: { if settings.screen == id { Label(title, systemImage: "checkmark") } else { Text(title) } }
            }
        } label: {
            HStack(spacing: 6) {
                Text(options.first { $0.0 == settings.screen }?.1 ?? settings.screen).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(theme.secondary)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(theme.text)
            .padding(.horizontal, 12).frame(height: 26)
            .background(theme.text.opacity(0.1), in: Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Show on")
    }
}

// MARK: tabs

private struct TabsEditor: View {
    var settings: Settings
    @State private var dragged: NotchTab?
    @State private var offset: CGFloat = 0
    @State private var startIndex = 0
    @Environment(\.theme) private var theme
    private let row: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Drag to reorder. Command + 1 to 6 opens them in this order.").font(.system(size: 11)).foregroundStyle(theme.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(settings.tabOrder) { t in
                    line(t).offset(y: dragged == t ? offset : 0).zIndex(dragged == t ? 1 : 0)
                }
            }
            .padding(.vertical, 5)
            .tile()
        }
    }

    private func line(_ t: NotchTab) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.secondary)
                .frame(width: 22, height: row).contentShape(Rectangle())
                .gesture(drag(t))
                .accessibilityLabel("Move \(t.title)")
                .accessibilityAction(named: "Move up") { move(t, by: -1) }
                .accessibilityAction(named: "Move down") { move(t, by: 1) }
            Image(systemName: t.symbol).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(theme.accent).frame(width: 20)
            if t == .settings {
                RowText(title: t.title)
                Spacer(minLength: 0)
                Text("Always shown").font(.system(size: 10.5)).foregroundStyle(theme.secondary)
            } else {
                Toggle(isOn: Binding(get: { !settings.hiddenTabs.contains(t) }, set: { if $0 { settings.hiddenTabs.remove(t) } else { settings.hiddenTabs.insert(t) } })) { RowText(title: t.title) }
                    .toggleStyle(NotchToggle())
            }
        }
        .padding(.horizontal, 12)
        .frame(height: row)
        .background { if dragged == t { RoundedRectangle(cornerRadius: 11, style: .continuous).fill(theme.text.opacity(0.1)).padding(.horizontal, 5) } }
    }

    private func move(_ t: NotchTab, by step: Int) {
        guard let i = settings.tabOrder.firstIndex(of: t), settings.tabOrder.indices.contains(i + step) else { return }
        withAnimation(.spring(duration: 0.3, bounce: 0.2)) { settings.tabOrder.swapAt(i, i + step) }
    }

    private func drag(_ t: NotchTab) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { d in
                if dragged != t {
                    dragged = t
                    startIndex = settings.tabOrder.firstIndex(of: t) ?? 0
                }
                let want = min(max(startIndex + Int((d.translation.height / row).rounded()), 0), settings.tabOrder.count - 1)
                if let i = settings.tabOrder.firstIndex(of: t), i != want {
                    withAnimation(.spring(duration: 0.28, bounce: 0.2)) {
                        settings.tabOrder.remove(at: i)
                        settings.tabOrder.insert(t, at: want)
                    }
                }
                // stays under the finger although its place in the list changed
                offset = d.translation.height - CGFloat(want - startIndex) * row
            }
            .onEnded { _ in withAnimation(.spring(duration: 0.3, bounce: 0.2)) { (dragged, offset) = (nil, 0) } }
    }
}


/// Follows GitHub: what's running, and what's coming.
private struct UpdatesRow: View {
    @Bindable var updater: Updater
    @Environment(\.theme) private var theme
    var body: some View {
        ToggleRow(title: "Install updates automatically", note: "Built on this Mac when something new is pushed, and swapped in when you're not recording.", on: $updater.auto)
        SettingsRow(title: words, note: updater.version.isEmpty ? "" : "Running " + updater.version) {
            switch updater.state {
            case .checking, .building: ProgressView().controlSize(.small)
            case .available: Button("Update now") { Task { await updater.install(manual: true) } }.buttonStyle(PillButton(prominent: true))
            case .ready: EmptyView()
            default: Button("Check now") { Task { await updater.check() } }.buttonStyle(PillButton())
            }
        }
    }
    private var words: String {
        switch updater.state {
        case .off(let why): why
        case .checking: "Checking…"
        case .upToDate: "Up to date"
        case .available(let v): "Update available (\(v))"
        case .building: "Building the update…"
        case .ready: "Ready: restarts when you're not recording"
        case .failed(let why): why
        }
    }
}
