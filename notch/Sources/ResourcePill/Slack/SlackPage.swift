import AppKit
import SwiftUI

/// Slack in the notch: who wrote what, and a small answer.
struct SlackPage: View {
    var model: AppModel
    @Environment(\.theme) private var theme
    private var slack: SlackStore { model.slack }

    var body: some View {
        VStack(spacing: 6) {
            if slack.signedIn || slack.status == .connected { inbox } else { SlackSetup(model: model) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .foregroundStyle(theme.text)
        .fluid(slack.status)
        .onAppear { slack.visible = true; if let id = slack.selected, slack.conversation(id)?.loaded != true { slack.openConversation(id) } }
        .onDisappear { slack.visible = false }
    }

    @ViewBuilder private var inbox: some View {
        SlackProblem(slack: slack)
        if case .failed(let why) = slack.status, slack.conversations.isEmpty {
            EmptyNote(symbol: "wifi.exclamationmark", title: "Slack isn't connected", detail: why)
            Button("Try again") { slack.retry() }.buttonStyle(PillButton(prominent: true))
        } else if slack.conversations.isEmpty {
            if slack.status == .connected { EmptyNote(symbol: "bubble.left.and.bubble.right", title: "No conversations yet") } else { Loading(title: "Opening Slack…") }
        } else {
            HStack(spacing: 10) {
                ConversationList(model: model).frame(width: 190)
                Rectangle().fill(theme.text.opacity(0.09)).frame(width: 1)
                if let id = slack.selected, slack.conversation(id) != nil {
                    ConversationView(model: model, id: id).id(id).transition(.opacity)
                } else {
                    EmptyNote(symbol: "bubble.left.and.bubble.right", title: "Choose a conversation", detail: slack.live ? "New messages arrive by themselves." : "New messages are looked for every minute.")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .fluid(slack.selected)
        }
    }
}

private struct SlackProblem: View {
    var slack: SlackStore
    var body: some View {
        if let p = slack.problem {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                Text(p).font(.system(size: 11)).lineLimit(2)
                Spacer(minLength: 4)
                IconButton(symbol: "xmark", label: "Dismiss") { slack.problem = nil }
            }
            .padding(.horizontal, 9).padding(.vertical, 4).card(.orange)
        }
    }
}

// MARK: the list

private struct ConversationList: View {
    var model: AppModel
    @State private var search = ""
    @State private var confirm = false
    @FocusState private var searching: Bool
    @Environment(\.theme) private var theme
    private var slack: SlackStore { model.slack }

    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let hits = slack.conversations.filter { q.isEmpty || slack.title($0).localizedCaseInsensitiveContains(q) }
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                Circle().fill(slack.live ? .green : slack.status == .connected ? theme.accent : .orange).frame(width: 6, height: 6)
                    .accessibilityLabel(slack.live ? "Live" : "Connected")
                Text(slack.team.isEmpty ? "Slack" : slack.team).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 2)
                Menu {
                    Button("Reload") { slack.retry() }
                    Button("Open Slack") { openSlack() }
                    if slack.hasAppToken { Button("Forget the app-level token") { slack.forgetAppToken() } }
                    Divider()
                    Button("Sign out…") { confirm = true }
                } label: { Image(systemName: "ellipsis").frame(width: 22, height: 20) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
            }
            if confirm {
                ConfirmBar(question: "Sign out of Slack?", verb: "Sign out", cancel: { confirm = false }) {
                    confirm = false
                    slack.signOut()
                }
            }
            if !slack.hasAppToken { LiveTip(model: model) }
            SearchField(prompt: "Find", text: $search, focus: $searching)
                .onKeyPress(.return) { if let c = hits.first { slack.openConversation(c.id) }; return .handled }
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(hits) { c in
                        Button { slack.openConversation(c.id) } label: { Row(slack: slack, c: c, selected: slack.selected == c.id) }.buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .holdsOpen(model, typing: searching)
        .fluid(confirm)
    }

    private struct Row: View {
        var slack: SlackStore
        var c: SlackConversation
        var selected: Bool
        @State private var hover = false
        @Environment(\.theme) private var theme
        var body: some View {
            HStack(spacing: 7) {
                if c.kind == .dm { Avatar(user: c.user.flatMap { slack.users[$0] }, size: 24) }
                else { Image(systemName: c.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.secondary).frame(width: 24, height: 24).background(theme.text.opacity(0.07), in: .rect(cornerRadius: 6)) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(c.kind.rawValue >= 2 ? c.name : slack.title(c)).font(.system(size: 11.5, weight: c.unread > 0 ? .semibold : .regular)).lineLimit(1)
                    if let m = c.messages.last {
                        Text((c.kind == .dm && m.user != slack.me ? "" : slack.author(m) + ": ") + slack.plain(m)).font(.system(size: 10)).foregroundStyle(theme.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                if c.unread > 0 {
                    let loud = c.mentions > 0 || c.kind == .dm || c.kind == .group
                    Text("\(min(c.unread, 99))").font(.system(size: 9.5, weight: .bold)).monospacedDigit().foregroundStyle(loud ? theme.onAccent : theme.text)
                        .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16).background(loud ? theme.accent : theme.text.opacity(0.16), in: Capsule())
                        .contentTransition(.numericText()).transition(.scale)
                }
            }
            .padding(.horizontal, 5).frame(height: 33)
            .background(theme.text.opacity(selected ? 0.12 : hover ? 0.06 : 0), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
            .onHover { hover = $0 }
            .fluid(c.unread)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

/// Small, from where Slack keeps them, and without being sent elsewhere.
@MainActor enum SlackPictures {
    private static let cache = NSCache<NSURL, NSImage>()
    static func get(_ url: URL?) async -> NSImage? {
        guard let url, SlackUser.picture(url.absoluteString) != nil else { return nil }
        if let i = cache.object(forKey: url as NSURL) { return i }
        guard let (data, r) = try? await SlackAPI.plain.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200, data.count < 1 << 20, let i = NSImage(data: data) else { return nil }
        cache.countLimit = 200
        cache.setObject(i, forKey: url as NSURL)
        return i
    }
}

struct Avatar: View {
    var user: SlackUser?
    var size: CGFloat
    @State private var picture: NSImage?
    @Environment(\.theme) private var theme
    var body: some View {
        ZStack {
            if let picture { Image(nsImage: picture).resizable().scaledToFill() } else {
                theme.accent.opacity(0.3)
                Text((user?.name.first).map { String($0).uppercased() } ?? "?").font(.system(size: size * 0.45, weight: .semibold))
            }
        }
        .task(id: user?.avatar) { picture = await SlackPictures.get(user?.avatar) }
        .frame(width: size, height: size).clipShape(.rect(cornerRadius: size * 0.28)).accessibilityHidden(true)
    }
}

// MARK: one conversation

private struct ConversationView: View {
    var model: AppModel
    var id: String
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme
    private var slack: SlackStore { model.slack }
    private var key: String { SlackStore.draft(id, slack.thread) }
    private var text: String { get { slack.drafts[key] ?? "" } nonmutating set { slack.drafts[key] = newValue.isEmpty ? nil : newValue } }

    var body: some View {
        if let c = slack.conversation(id) {
            VStack(spacing: 5) {
                HStack(spacing: 6) {
                    if slack.thread != nil { IconButton(symbol: "chevron.left", label: "Back to the conversation") { slack.openConversation(id) } }
                    Text(slack.thread == nil ? slack.title(c) : "Thread in " + slack.title(c)).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Spacer()
                    IconButton(symbol: "arrow.up.forward.app", label: "Open in Slack") { openSlack(channel: id) }
                }
                messages(c)
                Composer(prompt: slack.thread == nil ? "Message \(slack.title(c))" : "Reply in the thread", text: Binding(get: { text }, set: { text = $0 }), busy: slack.sending.contains(key), focus: $focused, send: send, stop: {}) { EmptyView() }
            }
            .holdsOpen(model, typing: focused)
            .onAppear { focused = true }
            .onExitCommand { if slack.thread != nil { slack.openConversation(id) } else { focused = false } }
        }
    }

    private func messages(_ c: SlackConversation) -> some View {
        let list = slack.thread == nil ? c.messages : slack.replies
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 7) {
                if list.isEmpty { Text(c.loaded && slack.thread == nil ? "No messages yet" : "Loading…").font(.system(size: 11)).foregroundStyle(theme.secondary) }
                ForEach(list) { m in MessageRow(slack: slack, m: m, inThread: slack.thread != nil) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
        .fluid(list.last?.ts)
    }

    private func send() {
        let sent = text, to = id, ts = slack.thread
        Task { await slack.send(sent, to: to, thread: ts) }
    }
}

private struct MessageRow: View {
    var slack: SlackStore
    var m: SlackMessage
    var inThread: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Avatar(user: m.user.flatMap { slack.users[$0] } ?? SlackUser(id: "", name: slack.author(m)), size: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(slack.author(m)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(m.user == slack.me ? theme.accent : theme.text)
                    Text(when).font(.system(size: 9.5)).foregroundStyle(theme.secondary)
                    if m.edited { Text("edited").font(.system(size: 9.5)).foregroundStyle(theme.secondary) }
                }
                if !m.text.isEmpty { Text(Self.styled(slack.pieces(m), theme.accent)).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                if m.files > 0 { Label(m.files == 1 ? "1 file, open Slack to see it" : "\(m.files) files, open Slack to see them", systemImage: "paperclip").font(.system(size: 10.5)).foregroundStyle(theme.secondary) }
                if !inThread {
                    Button { slack.openThread(m.ts) } label: {
                        Text(m.replies == 0 ? "Reply in thread" : m.replies == 1 ? "1 reply" : "\(m.replies) replies").font(.system(size: 10, weight: .medium)).foregroundStyle(m.replies == 0 ? theme.secondary : theme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
    }
    private var when: String {
        Calendar.current.isDateInToday(m.date) ? m.date.formatted(date: .omitted, time: .shortened) : m.date.formatted(.dateTime.day().month().hour().minute())
    }
    static func styled(_ pieces: [SlackText.Piece], _ accent: Color) -> AttributedString {
        pieces.reduce(into: AttributedString()) { out, p in
            var a = AttributedString(p.text)
            if let l = p.link {
                a.link = l
                a.underlineStyle = .single
            }
            if p.mention { a.foregroundColor = accent }
            out += a
        }
    }
}

@MainActor private func openSlack(channel: String? = nil) {
    // Slack's own link; only plain ids go in
    let safe = channel.flatMap { $0.range(of: #"^[A-Z0-9]+$"#, options: .regularExpression) != nil ? $0 : nil }
    if let u = URL(string: safe.map { "https://slack.com/app_redirect?channel=" + $0 } ?? "slack://open") { NSWorkspace.shared.open(u) }
}

// MARK: setting up

/// Three steps, once.
private struct SlackSetup: View {
    @Bindable var model: AppModel
    @FocusState private var typing: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var slack = model.slack
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Connect Slack").font(.system(size: 16, weight: .semibold))
                Text("You make a small private app in your own workspace, so nobody else is in between. It can read what you can see and write as you. Messages stay on this Mac.")
                    .font(.system(size: 11)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            step(1, "Make the app", "Opens Slack with everything filled in: choose your workspace, then Next and Create.") {
                Button("Make it…") { if let u = SlackAuth.createAppURL { NSWorkspace.shared.open(u) } }.buttonStyle(PillButton())
            }
            step(2, "Paste its Client ID", "On the app's Basic Information page. It isn't a secret; the Client Secret is never needed.") {
                TextField("1234567890.1234567890", text: $slack.clientID)
                    .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).focused($typing)
                    .padding(.horizontal, 8).frame(width: 220, height: 26).card()
                    .onSubmit { slack.signIn() }
            }
            step(3, "Sign in", "In your browser, on Slack's own page. Your workspace may ask an admin first.") {
                if slack.status == .signingIn {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { slack.cancelSignIn() }.buttonStyle(PillButton())
                    }
                } else {
                    Button("Sign in with Slack") { slack.signIn() }.buttonStyle(PillButton(prominent: true)).disabled(slack.clientID.isEmpty)
                }
            }
            if case .failed(let why) = slack.status {
                HStack {
                    Text(why).font(.system(size: 11)).foregroundStyle(.orange)
                    Button("Try again") { slack.start() }.buttonStyle(PillButton())
                }
            }
            SlackProblem(slack: slack)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .holdsOpen(model, typing: typing)
        .fluid(slack.problem)
    }

    private func step<C: View>(_ n: Int, _ title: String, _ note: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 10) {
            Text("\(n)").font(.system(size: 12, weight: .bold, design: .rounded)).frame(width: 24, height: 24).background(theme.accent.opacity(0.22), in: Circle())
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(note).font(.system(size: 10.5)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 10).padding(.vertical, 8).card()
    }
}

/// Optional: an app-level token makes messages arrive at once.
private struct LiveTip: View {
    var model: AppModel
    @State private var open = false
    @State private var token = ""
    @FocusState private var typing: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { open.toggle() } label: { Label(open ? "Instant messages" : "Make messages instant", systemImage: "bolt.fill").font(.system(size: 10.5, weight: .medium)).foregroundStyle(theme.accent) }.buttonStyle(.plain)
            if open {
                Text("In your Slack app: Basic Information, App-Level Tokens, Generate, scope connections:write.").font(.system(size: 9.5)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
                SecureField("xapp-…", text: $token).textFieldStyle(.plain).font(.system(size: 11)).focused($typing).padding(.horizontal, 7).frame(height: 24).card()
                    .onSubmit {
                        model.slack.keepAppToken(token)
                        token = ""
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .holdsOpen(model, typing: typing)
        .fluid(open)
    }
}
