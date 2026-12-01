import AppKit
import SwiftUI

/// A quick question to Claude or GPT, on the subscriptions already signed in to Paseo.
struct AskPage: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    @State private var busy = false
    @State private var history = false
    @AppStorage("askProvider") private var providerID = "claude"
    @AppStorage("askModelClaude") private var claudeModel = ""
    @AppStorage("askModelCodex") private var codexModel = ""
    @FocusState private var focused: Bool
    @Namespace private var pick

    private var paseo: PaseoStore { model.paseo }
    private var text: String { get { paseo.askText } nonmutating set { paseo.askText = newValue } }
    private var chat: PaseoAgent? { paseo.agent(paseo.askChatID) }
    private var provider: PaseoProvider? { paseo.provider(current) }
    private var current: String { chat?.provider ?? providerID }
    private var modelID: String? {
        let saved = current == "codex" ? codexModel : claudeModel
        return chat?.model ?? provider?.model(saved)?.id ?? provider?.defaultModel?.id
    }

    var body: some View {
        VStack(spacing: 6) {
            if !paseo.loaded, !paseo.connected {
                Disconnected(paseo: paseo)
            } else {
                bar
                ProblemBar(paseo: paseo)
                if history {
                    historyList
                } else {
                    conversation
                    Composer(prompt: chat == nil ? "Ask \(name(current)) anything…" : "Follow up…", text: Binding(get: { paseo.askText }, set: { paseo.askText = $0 }), busy: busy, running: chat?.isRunning == true, focus: $focused, send: send) {
                        if let id = chat?.id { Task { await paseo.cancel(id) } }
                    } leading: {
                        models
                        if chat?.isRunning == true { Text("Sent when this answer is done").font(.system(size: 10)).foregroundStyle(theme.text.opacity(0.45)) }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .foregroundStyle(theme.text)
        .fluid(history)
        .fluid(paseo.problem)
        .fluid(paseo.askChatID)
        .holdsOpen(model, typing: focused)
        .onAppear { paseo.askVisible = true; focused = true }
        .onDisappear { paseo.askVisible = false }
        .background { Button("") { newChat() }.keyboardShortcut("n", modifiers: .command).opacity(0).accessibilityHidden(true) }
    }

    private func name(_ id: String) -> String { id == "codex" ? "GPT" : "Claude" }

    private var bar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(["claude", "codex"], id: \.self) { id in
                    let on = current == id
                    Button { if !on { providerID = id; newChat() } } label: {
                        Text(name(id)).font(.system(size: 11.5, weight: on ? .semibold : .regular)).padding(.horizontal, 12).frame(height: 22)
                            .foregroundStyle(theme.text.opacity(on ? 1 : 0.6))
                            .background { if on { Capsule().fill(theme.accent.opacity(0.28)).matchedGeometryEffect(id: "who", in: pick) } }
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(1).background(theme.text.opacity(0.08), in: .capsule)
            .fluid(current)
            Text(chat?.title ?? "").font(.system(size: 11)).foregroundStyle(theme.text.opacity(0.5)).lineLimit(1)
            Spacer(minLength: 4)
            if let chat {
                if let answer { CopyButton(text: answer) }
                IconButton(symbol: "arrow.up.forward.app", label: "Open in Paseo") { paseo.openInPaseo(chat.id) }
            }
            IconButton(symbol: "clock.arrow.circlepath", label: "History", tint: history ? theme.accent : nil) { history.toggle() }
            Button { newChat() } label: { Label("New chat", systemImage: "square.and.pencil") }.buttonStyle(PillButton()).help("New chat (⌘N)")
        }
    }

    private var models: some View {
        PillMenu(symbol: "cpu", title: provider?.model(modelID)?.label ?? modelID ?? "Model") {
            ForEach(provider?.models ?? []) { m in
                Toggle(m.label, isOn: Binding(get: { m.id == modelID }, set: { on in
                    guard on else { return }
                    if current == "codex" { codexModel = m.id } else { claudeModel = m.id }
                    if let id = chat?.id { Task { await paseo.setModel(id, m.id) } }
                }))
            }
        }
    }

    @ViewBuilder private var conversation: some View {
        if let chat {
            ChatView(paseo: paseo, chat: paseo.chat(chat.id), agent: chat)
                .id(chat.id)
                .onAppear { paseo.watch(chat.id) }
                .onDisappear { paseo.unwatch(chat.id) }
        } else {
            EmptyNote(symbol: "sparkles", title: "Ask \(name(current))", detail: provider == nil && !paseo.providers.isEmpty ? "\(name(current)) isn't signed in to Paseo yet." : "Uses your own subscription, set to read only.")
        }
    }

    /// The last answer, for Copy.
    private var answer: String? {
        guard let id = chat?.id else { return nil }
        for r in paseo.chat(id).log.rows.reversed() { if case .assistant(let t) = r.kind { return t } }
        return nil
    }

    private var historyList: some View {
        Group {
            if paseo.askChats.isEmpty {
                EmptyNote(symbol: "bubble.left.and.bubble.right", title: "No chats yet")
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(paseo.askChats) { a in
                            HStack(spacing: 2) {
                                Button { paseo.askChatID = a.id; history = false } label: { AgentRow(agent: a, selected: a.id == paseo.askChatID) }.buttonStyle(.plain)
                                ArchiveChat { Task { if await paseo.archive(a.id), paseo.askChatID == a.id { paseo.askChatID = nil } } }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
        .onExitCommand { history = false }
    }

    private func newChat() {
        paseo.askChatID = nil
        paseo.problem = nil
        history = false
        focused = true
    }

    private func send() {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !busy else { return }
        busy = true
        let sent = text
        Task {
            let ok = if let id = chat?.id { await paseo.message(id, message, delivery: .queue) } else { await paseo.ask(message, provider: current, model: modelID) }
            if ok, text == sent { text = "" } // not what was typed meanwhile
            busy = false
        }
    }
}

/// Copies only when clicked.
private struct CopyButton: View {
    var text: String
    @State private var done = false
    var body: some View {
        IconButton(symbol: done ? "checkmark" : "doc.on.doc", label: "Copy answer") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            done = true
            Task { try? await Task.sleep(for: .seconds(1.5)); done = false }
        }
        .contentTransition(.symbolEffect(.replace))
    }
}

/// Asks once more before a chat leaves the list.
private struct ArchiveChat: View {
    var archive: () -> Void
    @State private var sure = false
    var body: some View {
        Group {
            if sure {
                Button("Archive", action: archive).buttonStyle(PillButton(tint: .red, prominent: true))
                    .task { try? await Task.sleep(for: .seconds(3)); sure = false }
            } else {
                IconButton(symbol: "archivebox", label: "Archive chat") { sure = true }
            }
        }
        .fluid(sure)
    }
}
