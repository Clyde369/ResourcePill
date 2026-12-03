import SwiftUI

/// Pick what the pill does. Each choice starts or stops its part at once; servers are set up right here.
struct FeaturesSettings: View {
    @Bindable var model: AppModel
    @Environment(\.theme) private var theme
    var body: some View {
        let s = model.settings
        VStack(alignment: .leading, spacing: 10) {
            if !s.featuresChosen {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome. What should the pill do?").font(.system(size: 15, weight: .semibold))
                    Text("The clock, CPU, memory, disk and battery are always there. Everything below is optional, and anything off doesn't run at all. You can change this any time here.")
                        .font(.system(size: 11)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
            }
            ForEach(Feature.groups, id: \.0) { group in
                SettingsCard(title: group.0) {
                    ForEach(group.1) { f in
                        ToggleRow(title: f.title, note: f.note, on: Binding(get: { s.has(f) }, set: { on in
                            if on { s.features.insert(f) } else { s.features.remove(f) }
                            model.sync()
                        }))
                        if s.has(f) { setup(f) }
                    }
                }
            }
            if !s.featuresChosen {
                Button("Start the pill") {
                    s.featuresChosen = true
                    if let a = AlertCenter.shared.current, a.tab == .settings { AlertCenter.shared.clear(a.id) }
                    model.tab = .home
                }
                .buttonStyle(PillButton(prominent: true))
                .padding(.leading, 4)
            }
        }
    }

    /// The few details a feature needs, kept on this Mac only.
    @ViewBuilder private func setup(_ f: Feature) -> some View {
        switch f {
        case .homelab:
            field("Address", "homelabHost", "192.168.1.20 or server.local", Site.validHost)
            field("User", "homelabUser", "your login on it", Site.validUser)
            field("Projects folder", "homelabFolder", "/srv/projects", Site.validFolder)
            field("Host key (optional)", "homelabHostKey", "SHA256:… from ssh-keyscan | ssh-keygen -lf -", Site.validFingerprint)
        case .minecraft:
            if !Site.homelabReady || !Site.raw("minecraftHost").isEmpty {
                field("Address", "minecraftHost", "the server's address", Site.validHost)
                field("User", "minecraftUser", "your login on it", Site.validUser)
            }
            field("Public address (optional)", "minecraftPublic", "what friends type to join", Site.validHost)
        case .god:
            field("Your player name", "minecraftName", "for \"teleport to me\"", Site.validPlayer)
        case .kuumba:
            field("Telemetry server", "kuumbaURL", "https://…/telemetry/mcp") { URL(string: $0)?.scheme == "https" && Site.kuumbaURL != nil }
            field("MCP name in Claude Code", "kuumbaMCPName", "for the copied prompts (optional)") { $0.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression) != nil }
        default:
            EmptyView()
        }
    }

    private func field(_ title: String, _ key: String, _ prompt: String, _ valid: @escaping (String) -> Bool) -> some View {
        SiteField(title: title, key: key, prompt: prompt, valid: valid)
    }
}

private struct SiteField: View {
    var title: String
    var key: String
    var prompt: String
    var valid: (String) -> Bool
    @State private var text = ""
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11)).foregroundStyle(theme.secondary).frame(width: 138, alignment: .leading)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 11.5, design: .monospaced))
                .padding(.horizontal, 8).frame(height: 24).background(theme.text.opacity(0.08), in: .rect(cornerRadius: 7))
                .onChange(of: text) { _, v in Site.set(key, v) }
            Image(systemName: text.isEmpty ? "circle" : valid(text.trimmingCharacters(in: .whitespaces)) ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.system(size: 11)).foregroundStyle(text.isEmpty ? theme.secondary : valid(text.trimmingCharacters(in: .whitespaces)) ? .green : .orange)
                .frame(width: 14)
        }
        .padding(.leading, 12).padding(.vertical, 2)
        .onAppear { text = Site.raw(key) }
    }
}
