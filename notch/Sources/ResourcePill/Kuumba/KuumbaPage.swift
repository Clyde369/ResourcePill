import AppKit
import SwiftUI

struct KuumbaPage: View {
    var model: AppModel
    @State private var copied: String?
    @Environment(\.theme) private var theme
    private var k: KuumbaStore { model.kuumba }

    var body: some View {
        VStack(spacing: 8) {
            if !k.hasToken {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sign in to Kuumba telemetry").font(.system(size: 15, weight: .semibold))
                    Text("Paste your operator token (it starts with ktel_). It stays in this Mac's Keychain. Every look is written to the company's audit log under your name, so the notch looks only every 15 minutes.")
                        .font(.system(size: 11)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
                    KuumbaTokenField(model: model)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            } else {
                HStack(spacing: 8) {
                    Text(k.issues.isEmpty ? "No issues" : k.issues.count == 1 ? "1 issue" : "\(k.issues.count) issues").font(.system(size: 13, weight: .semibold))
                    Text("last 24 hours").font(.system(size: 10.5)).foregroundStyle(theme.secondary)
                    Spacer()
                    if let u = k.updated { Text("Updated " + Self.time(u)).font(.system(size: 10.5)).foregroundStyle(theme.secondary).monospacedDigit() }
                    if k.loading { ProgressView().controlSize(.small) } else {
                        IconButton(symbol: "arrow.clockwise", label: "Refresh") { Task { await k.refresh() } }.disabled(!k.canRefresh).help(k.canRefresh ? "Refresh" : "At most once a minute")
                    }
                }
                if let p = k.problem { Label(p, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading) }
                if k.issues.isEmpty {
                    EmptyNote(symbol: "checkmark.seal", title: k.updated == nil ? "Looking…" : "Nothing went wrong", detail: "Tap an issue to copy a prompt for Claude Code.").frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) { ForEach(k.issues) { row($0) } }
                    }
                    .scrollIndicators(.never)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .foregroundStyle(theme.text)
        .onAppear { k.opened() }
        .fluid(k.issues.count)
    }

    private func row(_ i: KuumbaIssue) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(i.prompt, forType: .string)
            copied = i.id
            Task { try? await Task.sleep(for: .seconds(1.5)); if copied == i.id { copied = nil } }
        } label: {
            HStack(spacing: 10) {
                Text(i.sizeText).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit().frame(width: 74, alignment: .leading).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text(i.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(([i.people.isEmpty ? nil : i.people.joined(separator: ", "), i.note].compactMap { $0 }).joined(separator: " · ")).font(.system(size: 10.5)).foregroundStyle(theme.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if copied == i.id { Label("Prompt copied", systemImage: "checkmark").font(.system(size: 10.5)).foregroundStyle(.green) }
                else if let l = i.last { Text(Self.time(l, day: true)).font(.system(size: 10.5)).foregroundStyle(theme.secondary).monospacedDigit() }
                else { Text("time unknown").font(.system(size: 10.5)).foregroundStyle(theme.secondary.opacity(0.7)) }
            }
            .padding(.horizontal, 10).frame(height: 40).card().contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Copy a prompt for Claude Code")
        .accessibilityHint("Copies a prompt for Claude Code")
    }

    /// The company works in Johannesburg time.
    static let zone = TimeZone(identifier: "Africa/Johannesburg")!
    static func time(_ d: Date, day: Bool = false) -> String {
        var f = Date.FormatStyle(timeZone: zone).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        if day, !Calendar.current.isDateInToday(d) { f = f.day().month(.abbreviated) }
        return d.formatted(f)
    }
}

/// Pasting the token. Never shown again once kept.
struct KuumbaTokenField: View {
    var model: AppModel
    @State private var text = ""
    @FocusState private var typing: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 6) {
            if model.kuumba.hasToken {
                Label("Token saved in the Keychain", systemImage: "checkmark.seal.fill").font(.system(size: 11.5)).foregroundStyle(.green)
                Spacer()
                Button("Remove token") { model.kuumba.removeToken() }.buttonStyle(PillButton(tint: .red))
            } else {
                SecureField("ktel_…", text: $text).textFieldStyle(.plain).font(.system(size: 12)).focused($typing)
                    .padding(.horizontal, 8).frame(height: 26).card()
                    .onSubmit(save)
                Button("Save", action: save).buttonStyle(PillButton(prominent: true)).disabled(text.isEmpty)
            }
        }
        .holdsOpen(model, typing: typing)
        if let p = model.kuumba.problem, !model.kuumba.hasToken { Text(p).font(.system(size: 10.5)).foregroundStyle(.orange) }
    }
    private func save() {
        model.kuumba.saveToken(text)
        text = ""
    }
}

/// "Kuumba 5" beside the closed notch's stats.
struct KuumbaChip: View {
    var model: AppModel
    static let width: CGFloat = 62
    var body: some View {
        let n = model.kuumba.issues.count
        Text("Kuumba \(n)").font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
            .foregroundStyle(n > 0 ? .black : .white.opacity(0.8))
            .padding(.horizontal, 6).frame(height: 16)
            .background(n > 0 ? Color(hex: 0xFFB340) : .white.opacity(0.14), in: Capsule())
            .fixedSize()
            .accessibilityLabel("Kuumba, \(n) issues")
    }
}
