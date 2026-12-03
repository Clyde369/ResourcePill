import Foundation

/// God Mode's commands, without the network: what each action sends, and what it says in chat.
enum God {
    /// You, in the game: "teleport to me".
    static var me: String { Site.minecraftName }

    nonisolated static func validName(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9_]{1,16}$"#, options: .regularExpression) != nil }
    nonisolated static func validItem(_ s: String) -> Bool { s.range(of: #"^[a-z0-9_.-]+:[a-z0-9_/.-]+$"#, options: .regularExpression) != nil }

    /// One line, no control characters: what's typed can never become a second command.
    nonisolated static func clean(_ s: String, limit: Int = 240) -> String {
        String(String(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }).trimmingCharacters(in: .whitespaces).prefix(limit))
    }

    /// `tellraw @a`: "God" in bold gold, then the rest in yellow italics. JSON-escaped, so quotes in it are just text.
    nonisolated static func say(_ rest: String) -> String {
        let parts: [[String: Any]] = [["text": "God", "color": "gold", "bold": true], ["text": " " + clean(rest, limit: 200), "color": "yellow", "italic": true]]
        let data = (try? JSONSerialization.data(withJSONObject: parts, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8)
        return "tellraw @a " + String(decoding: data, as: UTF8.self)
    }

    static let effects: [(id: String, name: String)] = [
        ("speed", "Speed"), ("slowness", "Slowness"), ("haste", "Haste"), ("mining_fatigue", "Mining fatigue"), ("strength", "Strength"),
        ("jump_boost", "Jump boost"), ("regeneration", "Regeneration"), ("resistance", "Resistance"), ("fire_resistance", "Fire resistance"),
        ("water_breathing", "Water breathing"), ("invisibility", "Invisibility"), ("night_vision", "Night vision"), ("levitation", "Levitation"),
        ("slow_falling", "Slow falling"), ("glowing", "Glowing"), ("absorption", "Absorption"), ("health_boost", "Health boost"),
        ("luck", "Luck"), ("dolphins_grace", "Dolphin's grace"), ("conduit_power", "Conduit power"), ("nausea", "Nausea"),
        ("blindness", "Blindness"), ("hunger", "Hunger"), ("weakness", "Weakness"), ("poison", "Poison"), ("wither", "Wither"),
    ]
    static let modes = ["survival", "creative", "adventure", "spectator"]

    /// "minecraft:diamond_sword" → "diamond sword"
    nonisolated static func itemName(_ id: String) -> String { (id.split(separator: ":").last.map(String.init) ?? id).replacingOccurrences(of: "_", with: " ") }
    static func roman(_ n: Int) -> String { ["", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X"][min(max(n, 0), 10)] }
}

/// Something done to one player.
enum GodAction: Equatable {
    case give(String, Int), kill, smite, heal, feed, effect(String, seconds: Int, level: Int), xp(Int), gamemode(String)
    case tp(to: String), summon, clear, kick(String), ban(String), pardon, op, deop

    /// The commands, the announcement last. Nil when something in it isn't valid.
    func commands(_ p: String) -> [String]? {
        guard God.validName(p) else { return nil }
        let main: [String], line: String
        switch self {
        case .give(let item, let n):
            guard God.validItem(item) else { return nil }
            let n = min(max(n, 1), 64)
            (main, line) = (["give \(p) \(item) \(n)"], "gave \(p) \(n == 1 ? "a" : "\(n) ×") \(God.itemName(item))")
        case .kill: (main, line) = (["kill \(p)"], "slew \(p)")
        case .smite: (main, line) = (["execute at \(p) run summon minecraft:lightning_bolt ~ ~ ~"], "smote \(p)")
        case .heal: (main, line) = (["effect give \(p) minecraft:instant_health 1 10"], "healed \(p)")
        case .feed: (main, line) = (["effect give \(p) minecraft:saturation 1 10"], "fed \(p)")
        case .effect(let id, let s, let level):
            guard God.effects.contains(where: { $0.id == id }) else { return nil }
            let s = min(max(s, 1), 3600), level = min(max(level, 1), 10)
            let name = God.effects.first { $0.id == id }?.name ?? id
            (main, line) = (["effect give \(p) minecraft:\(id) \(s) \(level - 1)"], "blessed \(p) with \(name) \(God.roman(level))")
        case .xp(let n):
            let n = min(max(n, 1), 1000)
            (main, line) = (["xp add \(p) \(n) levels"], "granted \(p) \(n) level\(n == 1 ? "" : "s")")
        case .gamemode(let m):
            guard God.modes.contains(m) else { return nil }
            (main, line) = (["gamemode \(m) \(p)"], "turned \(p) to \(m)")
        case .tp(let other):
            guard God.validName(other), other != p else { return nil }
            (main, line) = (["tp \(p) \(other)"], "moved \(p) to \(other)")
        case .summon:
            guard !God.me.isEmpty, p != God.me else { return nil }
            (main, line) = (["tp \(p) \(God.me)"], "summoned \(p)")
        case .clear: (main, line) = (["clear \(p)"], "emptied \(p)'s pockets")
        case .kick(let why):
            let why = God.clean(why, limit: 120)
            (main, line) = (["kick \(p)" + (why.isEmpty ? "" : " \(why)")], "cast out \(p)")
        case .ban(let why):
            let why = God.clean(why, limit: 120)
            (main, line) = (["ban \(p)" + (why.isEmpty ? "" : " \(why)")], "banished \(p)")
        case .pardon: (main, line) = (["pardon \(p)"], "forgave \(p)")
        case .op: (main, line) = (["op \(p)"], "raised \(p) up")
        case .deop: (main, line) = (["deop \(p)"], "humbled \(p)")
        }
        return main + [God.say(line)]
    }

    /// These ask first, showing the exact command.
    var confirm: Bool {
        switch self {
        case .kill, .clear, .ban, .op, .deop: true
        default: false
        }
    }

    var title: String {
        switch self {
        case .give: "Give"
        case .kill: "Kill"
        case .smite: "Smite"
        case .heal: "Heal"
        case .feed: "Feed"
        case .effect: "Effect"
        case .xp: "XP"
        case .gamemode: "Gamemode"
        case .tp: "Teleport"
        case .summon: "Teleport to me"
        case .clear: "Clear inventory"
        case .kick: "Kick"
        case .ban: "Ban"
        case .pardon: "Pardon"
        case .op: "Op"
        case .deop: "Deop"
        }
    }
}

/// The whole world.
enum WorldAction: String, CaseIterable {
    case day, night, clear, rain, thunder, save
    var command: String {
        switch self {
        case .day: "time set day"
        case .night: "time set night"
        case .clear: "weather clear"
        case .rain: "weather rain"
        case .thunder: "weather thunder"
        case .save: "save-all"
        }
    }
    var symbol: String {
        switch self {
        case .day: "sun.max.fill"
        case .night: "moon.stars.fill"
        case .clear: "sun.haze"
        case .rain: "cloud.rain.fill"
        case .thunder: "cloud.bolt.rain.fill"
        case .save: "square.and.arrow.down"
        }
    }
    var label: String {
        switch self {
        case .day: "Day"
        case .night: "Night"
        case .clear: "Clear sky"
        case .rain: "Rain"
        case .thunder: "Thunder"
        case .save: "Save the world"
        }
    }
    /// Said in chat; saving is silent.
    var line: String? {
        switch self {
        case .day: "brought the dawn"
        case .night: "called the night"
        case .clear: "cleared the skies"
        case .rain: "sent the rain"
        case .thunder: "summoned the storm"
        case .save: nil
        }
    }
    var commands: [String] { [command] + (line.map { [God.say($0)] } ?? []) }
}

enum GodConsole {
    /// Typed into the console: these ask first.
    static let risky: Set<String> = ["stop", "kill", "clear", "ban", "ban-ip", "op", "deop", "whitelist", "kick", "pardon", "pardon-ip", "restart", "reload", "save-off", "fill", "setblock", "execute", "summon", "difficulty", "gamerule", "forceload"]
    static func needsConfirm(_ line: String) -> Bool {
        let first = line.drop { $0 == "/" }.split(separator: " ").first.map { String($0).lowercased() } ?? ""
        return risky.contains(first)
    }
    /// What the server sends for `list`: "There are 3 of a max of 10 players online: A, B, C"
    static func players(_ reply: String) -> [String]? {
        guard reply.contains("players online") else { return nil }
        guard let colon = reply.firstIndex(of: ":") else { return [] }
        return reply[reply.index(after: colon)...].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter(God.validName)
    }
}
