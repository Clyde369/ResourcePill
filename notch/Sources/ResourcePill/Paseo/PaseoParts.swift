import AppKit
import SwiftUI

extension PaseoAgent.State {
    var label: String {
        switch self {
        case .needsYou: "Needs you"
        case .error: "Error"
        case .running: "Running"
        case .starting: "Starting"
        case .unread: "Finished"
        case .idle: "Idle"
        case .closed: "Closed"
        }
    }
    func tint(_ theme: Theme) -> Color {
        switch self {
        case .needsYou: .orange
        case .error: .red
        case .running, .starting: theme.accent
        case .unread: .green
        case .idle, .closed: theme.text.opacity(0.3)
        }
    }
}

struct StateDot: View {
    var state: PaseoAgent.State
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Group {
            if state == .running || state == .starting {
                Image(systemName: "circle.dotted").symbolEffect(.rotate, options: .repeat(.continuous), isActive: !still).font(.system(size: 10, weight: .bold))
            } else if state == .needsYou {
                Image(systemName: "hand.raised.fill").font(.system(size: 9))
            } else if state == .error {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9))
            } else {
                Circle().frame(width: 6, height: 6)
            }
        }
        .foregroundStyle(state.tint(theme))
        .frame(width: 14, height: 14)
        .accessibilityLabel(state.label)
    }
}

/// A small rounded button. `prominent` fills it with the accent.
struct PillButton: ButtonStyle {
    var tint: Color?
    var prominent = false
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        let color = tint ?? (prominent ? theme.accent : theme.text)
        c.label
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .foregroundStyle(prominent ? color : color.opacity(0.9))
            .background(color.opacity(prominent ? 0.22 : 0.1), in: .capsule)
            .contentShape(.capsule)
            .opacity(enabled ? (c.isPressed ? 0.6 : 1) : 0.4)
            .scaleEffect(c.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.2, bounce: 0.3), value: c.isPressed)
    }
}

struct IconButton: View {
    var symbol: String
    var label: String
    var tint: Color?
    var action: () -> Void
    @Environment(\.theme) private var theme
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 24, height: 24).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint ?? theme.text.opacity(0.75))
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A menu that reads as a small pill.
struct PillMenu<Content: View>: View {
    var symbol: String?
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.theme) private var theme
    var body: some View {
        Menu { content } label: {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9)) }
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.6)
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .foregroundStyle(theme.text.opacity(0.85))
            .background(theme.text.opacity(0.08), in: .capsule)
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

struct Card: ViewModifier {
    var tint: Color?
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View {
        content.background((tint ?? theme.text).opacity(tint == nil ? 0.06 : 0.12), in: .rect(cornerRadius: 10, style: .continuous))
    }
}
extension View {
    func card(_ tint: Color? = nil) -> some View { modifier(Card(tint: tint)) }
    /// Fluid, unless the user asked for less motion.
    func fluid<V: Equatable>(_ value: V) -> some View { modifier(Fluid(value: value)) }
    /// Keeps the notch open while text is being typed or a menu is down.
    func holdsOpen(_ model: AppModel, typing: Bool) -> some View { modifier(HoldsOpen(model: model, typing: typing)) }
}
private struct Fluid<V: Equatable>: ViewModifier {
    var value: V
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View { content.animation(still ? nil : .spring(duration: 0.35, bounce: 0.15), value: value) }
}
private struct HoldsOpen: ViewModifier {
    var model: AppModel
    var typing: Bool
    @State private var id = UUID()
    @State private var menus = 0
    @State private var editing = false
    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in menus += 1 }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in menus = max(0, menus - 1) }
            .onReceive(NotificationCenter.default.publisher(for: NSText.didBeginEditingNotification)) { _ in editing = true }
            .onReceive(NotificationCenter.default.publisher(for: NSText.didEndEditingNotification)) { _ in editing = false }
            .onChange(of: typing || editing || menus > 0) { _, hold in set(hold) }
            .onDisappear { set(false) }
    }
    /// Counted, because the page sliding away lets go after the one sliding in has taken hold.
    private func set(_ hold: Bool) {
        if hold { model.paseo.holders.insert(id) } else { model.paseo.holders.remove(id) }
        model.holdOpen = !model.paseo.holders.isEmpty
    }
}

/// Asks once more, in place, before something that can't be taken back.
struct ConfirmBar: View {
    var question: String
    var verb: String
    var cancel: () -> Void
    var confirm: () -> Void
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 8) {
            Text(question).font(.system(size: 11)).foregroundStyle(theme.text).lineLimit(2)
            Spacer(minLength: 4)
            Button("Cancel", action: cancel).buttonStyle(PillButton()).keyboardShortcut(.cancelAction)
            Button(verb, action: confirm).buttonStyle(PillButton(tint: .red, prominent: true))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .card(.red)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

struct EmptyNote: View {
    var symbol: String
    var title: String
    var detail = ""
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 22, weight: .light)).foregroundStyle(theme.text.opacity(0.4))
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(theme.text.opacity(0.8))
            if !detail.isEmpty { Text(detail).font(.system(size: 11)).foregroundStyle(theme.text.opacity(0.5)).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct Loading: View {
    var title: String
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(title).font(.system(size: 11)).foregroundStyle(theme.text.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Why there is nothing to show, when Paseo isn't connected.
struct Disconnected: View {
    var paseo: PaseoStore
    var body: some View {
        VStack(spacing: 10) {
            switch paseo.status {
            case .connected: EmptyView()
            case .connecting: Loading(title: "Connecting to Paseo…")
            case .notInstalled: EmptyNote(symbol: "square.stack.3d.up.slash", title: "Paseo isn't installed", detail: "Install Paseo in Applications to see your agents here.")
            case .notRunning:
                EmptyNote(symbol: "moon.zzz", title: "Paseo isn't running", detail: "It connects by itself once Paseo is open.").fixedSize()
                Button("Open Paseo") { paseo.openInPaseo() }.buttonStyle(PillButton(prominent: true))
            case .failed(let why): EmptyNote(symbol: "bolt.horizontal.circle", title: why, detail: "Trying again…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The last failure, until dismissed.
struct ProblemBar: View {
    var paseo: PaseoStore
    var body: some View {
        if let p = paseo.problem {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                Text(p).lineLimit(2).textSelection(.enabled)
                Spacer(minLength: 4)
                IconButton(symbol: "xmark", label: "Dismiss") { paseo.problem = nil }
            }
            .font(.system(size: 11))
            .padding(.leading, 10)
            .card(.red)
            .transition(.opacity)
        }
    }
}

// MARK: - Text

/// Markdown: code blocks, headings, lists, quotes and inline styles.
struct MarkdownText: View, Equatable {
    var text: String
    @Environment(\.theme) private var theme
    nonisolated static func == (a: Self, b: Self) -> Bool { a.text == b.text }

    enum Block: Equatable { case text(String), heading(String), item(String, marker: String, indent: Int), quote(String), code(String), rule }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, b in
                switch b {
                case .text(let s): Text(Self.inline(s))
                case .heading(let s): Text(Self.inline(s)).font(.system(size: 13, weight: .semibold)).padding(.top, 2)
                case .item(let s, let marker, let indent):
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(marker).foregroundStyle(theme.text.opacity(0.5)).monospacedDigit()
                        Text(Self.inline(s))
                    }
                    .padding(.leading, CGFloat(indent) * 10)
                case .quote(let s):
                    Text(Self.inline(s)).foregroundStyle(theme.text.opacity(0.7)).padding(.leading, 8)
                        .overlay(alignment: .leading) { Capsule().fill(theme.text.opacity(0.25)).frame(width: 2) }
                case .code(let s):
                    ScrollView(.horizontal) { Text(s).font(.system(size: 11, design: .monospaced)).fixedSize().padding(8) }
                        .scrollIndicators(.never).card()
                case .rule: Divider()
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(theme.text)
        .tint(theme.accent)
        .textSelection(.enabled)
    }

    static func inline(_ s: String) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        // Agents write this: a disguised link must not open files or other apps.
        for (link, range) in a.runs[\.link] where link != nil && !["https", "http", "mailto"].contains(link?.scheme?.lowercased() ?? "") { a[range].link = nil }
        return a
    }

    static func blocks(_ text: String) -> [Block] {
        var out: [Block] = [], para: [String] = [], code: [String]?, table: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.text(para.joined(separator: "\n"))); para = [] }
            if !table.isEmpty { out.append(.code(table.joined(separator: "\n"))); table = [] }
        }
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code!.append(line); continue }
            if t.hasPrefix("|") { if !para.isEmpty { flush() }; table.append(t); continue }
            if t.isEmpty { flush(); continue }
            let hashes = t.prefix { $0 == "#" }.count
            let indent = line.prefix { $0 == " " }.count / 2 + line.prefix { $0 == "\t" }.count
            if (1...6).contains(hashes), t.dropFirst(hashes).first == " " {
                flush(); out.append(.heading(String(t.dropFirst(hashes + 1))))
            } else if t == "---" || t == "***" {
                flush(); out.append(.rule)
            } else if let m = t.first, "-*+".contains(m), t.dropFirst().first == " " {
                flush()
                var rest = String(t.dropFirst(2)), marker = "•"
                for (box, sign) in [("[ ] ", "○"), ("[x] ", "✓"), ("[X] ", "✓")] where rest.hasPrefix(box) { rest = String(rest.dropFirst(4)); marker = sign }
                out.append(.item(rest, marker: marker, indent: indent))
            } else if let dot = t.firstIndex(where: { !$0.isNumber }), dot != t.startIndex, ".)".contains(t[dot]), t[t.index(after: dot)...].first == " " {
                flush(); out.append(.item(String(t[t.index(dot, offsetBy: 2)...]), marker: String(t[...dot]), indent: indent))
            } else if t.hasPrefix(">") {
                flush(); out.append(.quote(t.drop { $0 == ">" || $0 == " " }.description))
            } else {
                if !table.isEmpty { flush() }
                para.append(line)
            }
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flush()
        return out
    }
}

/// Monospaced output, coloured when it is a diff.
struct OutputText: View {
    var text: String
    var diff = false
    @Environment(\.theme) private var theme
    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Text(styled).font(.system(size: 10.5, design: .monospaced)).textSelection(.enabled).fixedSize().padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: 130)
        .fixedSize(horizontal: false, vertical: true)
        .card()
    }
    private var styled: AttributedString {
        guard diff else { var a = AttributedString(text); a.foregroundColor = theme.text.opacity(0.75); return a }
        var all = AttributedString()
        for line in text.components(separatedBy: "\n") {
            var a = AttributedString(line + "\n")
            a.foregroundColor = line.hasPrefix("+") ? .green : line.hasPrefix("-") ? .red : theme.text.opacity(0.6)
            all += a
        }
        return all
    }
}

// MARK: - Composer

/// Where you type: Return sends, Shift-Return makes a new line.
struct Composer<Leading: View>: View {
    var prompt: String
    @Binding var text: String
    var busy = false
    /// Sending is possible while the agent works (the message is queued or steers).
    var running = false
    var focus: FocusState<Bool>.Binding
    var send: () -> Void
    var stop: () -> Void
    @ViewBuilder var leading: Leading
    @Environment(\.theme) private var theme

    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(prompt, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.text)
                .lineLimit(1...5)
                .focused(focus)
                .onKeyPress(keys: [.return], phases: .down) { key in
                    if key.modifiers.contains(.shift) || key.modifiers.contains(.option) {
                        NSApp.sendAction(#selector(NSTextView.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                    } else if !empty, !busy {
                        send()
                    }
                    return .handled
                }
                .accessibilityLabel(prompt)
            HStack(spacing: 5) {
                leading
                Spacer(minLength: 4)
                if running {
                    Button(action: stop) { Image(systemName: "stop.fill").font(.system(size: 9)) }
                        .buttonStyle(PillButton(tint: .red, prominent: true))
                        .keyboardShortcut(".", modifiers: .command)
                        .help("Stop (⌘.)").accessibilityLabel("Stop")
                        .transition(.scale.combined(with: .opacity))
                }
                Button(action: send) {
                    if busy { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)) }
                }
                .buttonStyle(PillButton(prominent: true))
                .disabled(empty || busy)
                .help("Send (Return)").accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .card()
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.accent.opacity(focus.wrappedValue ? 0.5 : 0), lineWidth: 1) }
        .fluid(running)
        .fluid(focus.wrappedValue)
    }
}
