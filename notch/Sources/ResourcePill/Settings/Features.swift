import Foundation

/// The optional parts. Anything switched off doesn't run at all: no helpers, no polling, no tab.
enum Feature: String, CaseIterable, Identifiable {
    case music, meetings, menuBar, paseo, ask, slack, kuumba, homelab, minecraft, god, desktop
    var id: String { rawValue }
    var title: String {
        switch self {
        case .music: "Music"
        case .meetings: "Meetings"
        case .menuBar: "Menu bar icons"
        case .paseo: "Paseo agents"
        case .ask: "Ask Claude or GPT"
        case .slack: "Slack"
        case .kuumba: "Kuumba telemetry"
        case .homelab: "Home server"
        case .minecraft: "Minecraft server"
        case .god: "Minecraft God Mode"
        case .desktop: "Windows PC stats"
        }
    }
    var note: String {
        switch self {
        case .music: "What's playing, controls, album colours."
        case .meetings: "Record, transcribe and summarise on this Mac. About 2.6 GB of models."
        case .menuBar: "Keeps clear of other apps' icons and shows them in the pill. Needs Accessibility."
        case .paseo: "Your Paseo agents, chats and workflows. Needs the Paseo app."
        case .ask: "Questions through your Claude or ChatGPT subscription, via Paseo."
        case .slack: "Messages and mentions, with replies. Sign in to your workspace."
        case .kuumba: "Kuumba issues from a telemetry server, with an operator token."
        case .homelab: "Health, drives and an AI terminal on a Linux server, over SSH."
        case .minecraft: "A Minecraft server on that machine: status, players, whitelist, start and stop."
        case .god: "Gifts, effects, weather and a console for that Minecraft server, over RCON."
        case .desktop: "CPU, GPU, RAM and drives of a Windows PC running ResourcePill."
        }
    }
    var symbol: String {
        switch self {
        case .music: "music.note"
        case .meetings: "waveform"
        case .menuBar: "menubar.rectangle"
        case .paseo: "square.stack.3d.up"
        case .ask: "sparkles"
        case .slack: "bubble.left.and.bubble.right"
        case .kuumba: "stethoscope"
        case .homelab: "server.rack"
        case .minecraft: "cube.fill"
        case .god: "bolt.fill"
        case .desktop: "desktopcomputer"
        }
    }
    static let groups: [(String, [Feature])] = [
        ("Everyday", [.music, .meetings, .menuBar]),
        ("Agents", [.paseo, .ask]),
        ("Work", [.slack, .kuumba]),
        ("Your machines", [.homelab, .minecraft, .god, .desktop]),
    ]
    /// What a new install starts with.
    static let starter: Set<Feature> = [.music]
}

extension NotchTab {
    /// The features that bring this tab; nil: always there.
    var features: Set<Feature>? {
        switch self {
        case .home, .settings: nil
        case .music: [.music]
        case .recorder: [.meetings]
        case .paseo: [.paseo]
        case .ask: [.ask]
        case .slack: [.slack]
        case .kuumba: [.kuumba]
        case .homelab: [.homelab, .minecraft, .god, .desktop]
        }
    }
}

/// This Mac's own servers and names. Saved on this Mac only; nothing personal lives in the code.
/// Values that aren't plainly safe read as empty, so they can never reach a shell or an address bar odd.
enum Site {
    nonisolated(unsafe) static var store: UserDefaults = .standard

    static func raw(_ key: String) -> String { (store.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    static func set(_ key: String, _ value: String) { store.set(value.trimmingCharacters(in: .whitespacesAndNewlines), forKey: key) }

    nonisolated static func validHost(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$"#, options: .regularExpression) != nil }
    nonisolated static func validUser(_ s: String) -> Bool { s.range(of: #"^[a-z_][a-z0-9_-]{0,31}$"#, options: .regularExpression) != nil }
    /// Two levels at least, and never a system folder: the set-up script takes ownership of it.
    nonisolated static func validFolder(_ s: String) -> Bool {
        guard s.range(of: #"^/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)+$"#, options: .regularExpression) != nil, !s.contains("..") else { return false }
        let top = s.split(separator: "/").first.map(String.init) ?? ""
        return ["srv", "home", "opt", "data", "mnt", "media", "var"].contains(top) && !["/var/lib", "/var/log", "/var/run", "/var/cache", "/var/spool", "/home/" + (s.split(separator: "/").dropFirst().first.map(String.init) ?? "")].contains(s)
    }
    nonisolated static func validFingerprint(_ s: String) -> Bool { s.range(of: #"^SHA256:[A-Za-z0-9+/]{43}$"#, options: .regularExpression) != nil }
    nonisolated static func validPlayer(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9_]{1,16}$"#, options: .regularExpression) != nil }

    private static func checked(_ key: String, _ ok: (String) -> Bool) -> String { let v = raw(key); return ok(v) ? v : "" }

    static var homelabHost: String { checked("homelabHost", validHost) }
    static var homelabUser: String { checked("homelabUser", validUser) }
    static var homelabAIUser: String {
        let v = checked("homelabAIUser", validUser)
        return v.isEmpty && !homelabUser.isEmpty ? homelabUser + "-ai" : v
    }
    static var homelabFolder: String { let v = checked("homelabFolder", validFolder); return v.isEmpty ? "/srv/projects" : v }
    /// Optional: when set, the server must show exactly this key.
    static var homelabHostKey: String { checked("homelabHostKey", validFingerprint) }
    static var minecraftHost: String { let v = checked("minecraftHost", validHost); return v.isEmpty ? homelabHost : v }
    static var minecraftUser: String { let v = checked("minecraftUser", validUser); return v.isEmpty ? homelabUser : v }
    /// The address friends use, e.g. a playit.gg tunnel. Optional.
    static var minecraftPublic: String { checked("minecraftPublic", validHost) }
    /// Your own player name: "teleport to me".
    static var minecraftName: String { checked("minecraftName", validPlayer) }
    static var kuumbaURL: URL? {
        let v = raw("kuumbaURL")
        guard let u = URL(string: v), u.scheme == "https", let h = u.host(), validHost(h), u.user == nil, u.query == nil else { return nil }
        return u
    }
    static var homelabReady: Bool { !homelabHost.isEmpty && !homelabUser.isEmpty }
    static var minecraftReady: Bool { !minecraftHost.isEmpty && !minecraftUser.isEmpty }
}
