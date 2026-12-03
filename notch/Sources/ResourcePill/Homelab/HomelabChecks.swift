import Foundation

/// The logic, without the server.
@MainActor enum HomelabChecks {
    private static var count = 0
    private static func check(_ ok: Bool, _ what: String) {
        count += 1
        guard !ok else { return }
        print("FAILED homelab: \(what)")
        exit(1)
    }

    /// What the script prints on an IdeaPad like yours.
    static func sample(busy: UInt64 = 2000, idle: UInt64 = 8000, temp: Int = 61000, avail: Int = 12_000_000, used: Int = 12_000_000, battery: String = "100 Not charging", ac: String = "1") -> String {
        """
        STAT cpu  \(busy) 0 0 \(idle) 0 0 0 0 0 0
        LOAD 0.42 0.30 0.20 1/300 1234
        CPUS 8
        UP 93784.12
        MEM MemTotal:       20000000 kB
        MEM MemAvailable:   \(avail) kB
        MEM SwapTotal:       8388604 kB
        MEM SwapFree:        8388604 kB
        TEMP acpitz 48000
        TEMP coretemp \(temp)
        TEMP coretemp 58000
        TEMP nvme 41850
        BAT \(battery)
        AC \(ac)
        DF /dev/mapper/ubuntu--vg-ubuntu--lv ext4 145000000 \(used) 120000000 9% /
        DF /dev/mapper/ubuntu--vg-home_alice ext4 134000000 2000000 125000000 2% /home/alice
        DF /dev/nvme0n1p2 ext4 2000000 200000 1700000 10% /boot
        DISK nvme0n1 512110190592 0 nvme SAMSUNG MZVL2512HCJQ-00BL2
        DISK loop0 4096 0 - -
        CT caddy\tUp 2 days
        CT beszel\tUp 2 days
        CT game\tRestarting (1) 3 seconds ago
        """
    }

    static func run() {
        let a = LabHealth(sample())
        check(a.cpu == nil && a.cores == 8 && abs(a.uptime - 93784.12) < 0.01, "first look")
        let b = LabHealth(sample(busy: 2500, idle: 8500), previous: a)
        check(abs((b.cpu ?? 0) - 0.5) < 0.001, "processor from the change: \(String(describing: b.cpu))")
        check(b.cpuTemp == 61 && b.diskTemp == 41.85 && abs(b.memory - 0.4) < 0.001 && b.swap == 0, "heat and memory")
        check(b.drives.map(\.mount) == ["/", "/boot", "/home/alice"] && b.disks.map(\.name) == ["nvme0n1"] && b.disks[0].model.hasPrefix("SAMSUNG"), "drives")
        check(b.containers.count == 3 && b.containers[2].up == false && b.battery == 100 && b.charging == "Not charging" && b.onPower == true, "containers and battery")
        check(LabHealth("nonsense\nSTAT\nMEM x\nDF a b\n").drives.isEmpty, "odd text")

        var w = LabWatch()
        var prev = a
        func step(_ busy: UInt64, _ idle: UInt64, temp: Int = 60000, avail: Int = 12_000_000, used: Int = 12_000_000, battery: String = "100 Charging", ac: String = "1") -> [LabWatch.Kind] {
            let h = LabHealth(sample(busy: busy, idle: idle, temp: temp, avail: avail, used: used, battery: battery, ac: ac), previous: prev)
            prev = h
            return w.look(h).map(\.kind)
        }
        var t: UInt64 = 10_000
        func busy(_ f: Double, temp: Int = 60000, avail: Int = 12_000_000) -> [LabWatch.Kind] {
            t += 1000
            return step(prev.busy + UInt64(f * 1000), prev.total - prev.busy + UInt64((1 - f) * 1000), temp: temp, avail: avail)
        }
        check(busy(0.95).isEmpty && busy(0.95).isEmpty, "a moment of work is fine")
        check(busy(0.95) == [.cpu], "busy for a while")
        check(busy(0.95).isEmpty && busy(0.85).isEmpty, "said once, and not again while it stays busy")
        check(busy(0.5).isEmpty && busy(0.95).isEmpty && busy(0.95).isEmpty && busy(0.95) == [.cpu], "again after it calmed down")
        check(busy(0.2, temp: 93000).isEmpty && busy(0.2, temp: 93000) == [.hot], "hot")
        check(busy(0.2, temp: 88000).isEmpty && busy(0.2, temp: 80000).isEmpty, "cooling")
        check(busy(0.2, avail: 900_000) == [.memory], "memory")
        check(step(prev.busy + 100, prev.total - prev.busy + 900, used: 140_000_000) == [.disk], "a full drive")
        check(step(prev.busy + 100, prev.total - prev.busy + 900, used: 140_000_000, battery: "25 Discharging", ac: "0") == [.battery], "on battery")
        check(w.look(nil).isEmpty && w.look(nil).isEmpty && w.look(nil).map(\.kind) == [.down], "gone for a while")

        check(ProjectName.valid("my-shop") && !ProjectName.valid("-x") && !ProjectName.valid("a b") && !ProjectName.valid("../etc") && !ProjectName.valid(".trash") && !ProjectName.valid("x;rm -rf ~"), "project names")
        check(ProjectName.from("My Shop!! 2") == "my-shop-2" && ProjectName.from("../../etc") == "etc" && ProjectName.from("!!!") == "", "names from typing")
        check(Remote.quote("a'b") == #"'a'\''b'"#, "quoting")
        check(ClaudeStream.parse(#"{"type":"system","subtype":"init","session_id":"0b8e-11"}"#) == .session("0b8e-11"), "session")
        check(ClaudeStream.parse(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"npm init -y"}}]}}"#) == .tool("Runs npm init -y"), "a tool")
        check(ClaudeStream.parse(#"{"type":"result","subtype":"success","is_error":false,"result":"ok","session_id":"ab12cd34"}"#) == .result("ok", error: false, session: "ab12cd34"), "result")
        check(ClaudeStream.parse("Invalid API key · Please run /login") == .other && !ClaudeStream.isSession("x; rm -rf /") && ClaudeStream.isSession("3f2a9c1e-77aa-4b1b-9a0e-0c1d2e3f4a5b"), "odd lines and sessions")

        // Minecraft
        check(MinecraftStore.validName("Steve") && MinecraftStore.validName("steve") && !MinecraftStore.validName("ab") && !MinecraftStore.validName("a;rm -rf ~") && !MinecraftStore.validName("seventeen_chars_x") && !MinecraftStore.validName("Bob Smith"), "player names")
        check(SLP.varint(0) == [0] && SLP.varint(300) == [0xAC, 0x02] && SLP.varint(754) == [0xF2, 0x05] && SLP.varint(-1) == [0xFF, 0xFF, 0xFF, 0xFF, 0x0F], "varints")
        var i = 0
        check(SLP.readVarint([0xAC, 0x02], &i) == 300 && i == 2, "reading varints")
        let req = [UInt8](SLP.request(host: "10.0.0.5", port: 25565))
        check(req.first == UInt8(req.count - 3) && req.suffix(2) == [1, 0] && req[1] == 0 && req[2...3] == [0xF2, 0x05], "status request")
        let json = Array(#"{"version":{"name":"1.16.5","protocol":754},"players":{"max":20,"online":3}}"#.utf8)
        let body = SLP.varint(0) + SLP.varint(json.count) + json
        let answer = Data(SLP.varint(body.count) + body)
        check(SLP.answer(answer).map { $0 == (3, 20) } == true && SLP.answer(answer.prefix(10)) == nil, "status answer, whole and partial")
        check(SLP.srv("0 5 17688 play.example.net.\n").map { $0 == ("play.example.net", 17688) } == true && SLP.srv("") == nil && SLP.srv("garbage") == nil, "SRV")
        let st = MCStatus(J(line: Data(#"{"ok":true,"world":"Overworld","server":{"state":"active","uptime":125,"memory":3221225472},"playit":{"state":"active"},"rcon":true,"players":["Steve","Alex","bad name"]}"#.utf8))!)
        check(st?.active == true && st?.playit == true && st?.uptime == 125 && st?.players == ["Steve", "Alex"], "kc status")
        check(MCStatus(J(line: Data(#"{"ok":false,"error":"x"}"#.utf8))!) == nil, "kc failure")
        func r(_ status: Int32, _ err: String, _ out: String = "") -> Remote.Result { Remote.Result(status: status, out: out, err: err) }
        check(MinecraftStore.sshProblem(r(0, "")) == nil, "fine")
        check(MinecraftStore.sshProblem(r(255, "alice@10.0.0.5: Permission denied (publickey).")) == .sshKey, "key refused")
        check(MinecraftStore.sshProblem(r(255, "Host key verification failed.")) == .hostKey("changed"), "host key")
        check(MinecraftStore.sshProblem(r(127, "bash: /home/alice/bin/kc: No such file or directory")) == .helperMissing, "no kc")
        check(MinecraftStore.sshProblem(r(255, "ssh: connect to host 10.0.0.5 port 22: Operation timed out")) == .unreachable, "away")
        check(MinecraftStore.sshProblem(r(1, "", #"{"ok":false,"error":"Names are case-sensitive"}"#)) == nil, "kc's own error is read, not ssh's")
        check(MCState.starting(30).kind == MCState.starting(90).kind && MCState.up.kind != MCState.stopped.kind, "state changes")
        check(Remote.fingerprint("256 SHA256:abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ 10.0.0.5 (ED25519)") == "SHA256:abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ", "fingerprints")
        Remote.pinOverride = ["10.0.0.5": "SHA256:abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ"]
        check(Remote.arguments(user: "alice", host: "10.0.0.5").contains("StrictHostKeyChecking=yes") && !Remote.arguments(user: "alice", host: "10.0.0.6").contains("StrictHostKeyChecking=yes"), "pinned host checked strictly")
        Remote.pinOverride = nil


        // God Mode, with a made-up player name of your own
        let realSite = Site.store
        Site.store = UserDefaults(suiteName: "com.resourcepill.selfcheck")!
        Site.store.removePersistentDomain(forName: "com.resourcepill.selfcheck")
        Site.set("minecraftName", "Alex")
        defer { Site.store.removePersistentDomain(forName: "com.resourcepill.selfcheck"); Site.store = realSite }
        check(God.validName("Steve") && God.validName("x") && !God.validName("a b") && !God.validName("a;b") && !God.validName("") && !God.validName("seventeen_chars_x") && !God.validName("@a"), "god names")
        check(God.validItem("minecraft:diamond") && God.validItem("mekanism:atomic_disassembler") && !God.validItem("diamond") && !God.validItem("minecraft:Diamond") && !God.validItem("minecraft:diamond 64") && !God.validItem("a:b\nstop"), "item ids")
        check(God.clean("hi\nstop\r") == "hi stop" && !God.clean("a\u{0}b\u{1b}c").contains("\u{0}"), "one line only")
        check(GodAction.give("minecraft:diamond", 64).commands("Alex")?.first == "give Alex minecraft:diamond 64", "give")
        check(GodAction.give("minecraft:diamond", 500).commands("Alex")?.first == "give Alex minecraft:diamond 64" && GodAction.give("bad id", 1).commands("Alex") == nil, "give limits")
        check(GodAction.smite.commands("Bob")?.first == "execute at Bob run summon minecraft:lightning_bolt ~ ~ ~", "smite")
        check(GodAction.heal.commands("Bob")?.first == "effect give Bob minecraft:instant_health 1 10" && GodAction.feed.commands("Bob")?.first == "effect give Bob minecraft:saturation 1 10", "heal and feed")
        check(GodAction.effect("speed", seconds: 30, level: 2).commands("Bob")?.first == "effect give Bob minecraft:speed 30 1" && GodAction.effect("op", seconds: 1, level: 1).commands("Bob") == nil, "effects")
        check(GodAction.xp(10).commands("Bob")?.first == "xp add Bob 10 levels" && GodAction.gamemode("creative").commands("Bob")?.first == "gamemode creative Bob" && GodAction.gamemode("god").commands("Bob") == nil, "xp and gamemode")
        check(GodAction.summon.commands("Bob")?.first == "tp Bob Alex" && GodAction.summon.commands("Alex") == nil && GodAction.tp(to: "Builder_3").commands("Bob")?.first == "tp Bob Builder_3", "teleports")
        check(GodAction.kick("spam\nop Bob").commands("Bob")?.first == "kick Bob spam op Bob" && GodAction.kill.commands("a;b") == nil, "nothing sneaks in")
        check(GodAction.kill.confirm && GodAction.clear.confirm && GodAction.ban("").confirm && GodAction.op.confirm && GodAction.deop.confirm && !GodAction.heal.confirm && !GodAction.smite.confirm, "what asks first")
        let said = God.say(#"gave Bob "a" \ thing"#)
        let told = J(line: Data(said.dropFirst("tellraw @a ".count).utf8))
        check(said.hasPrefix("tellraw @a [") && told?.list.first?["text"].str == "God" && told?.list.first?["color"].str == "gold" && told?.list.first?["bold"].bool == true
              && told?.list.last?["text"].str == #" gave Bob "a" \ thing"# && told?.list.last?["italic"].bool == true && !said.contains("\n"), "tellraw stays valid JSON")
        check(GodAction.heal.commands("Bob")?.last?.hasPrefix("tellraw @a") == true, "announced")
        check(GodConsole.players("There are 3 of a max of 10 players online: Steve, Alex, Bob") == ["Steve", "Alex", "Bob"] && GodConsole.players("There are 0 of a max of 10 players online: ") == [] && GodConsole.players("Unknown command") == nil, "list")
        check(GodConsole.needsConfirm("stop") && GodConsole.needsConfirm("/op Bob") && !GodConsole.needsConfirm("time set day") && !GodConsole.needsConfirm("list"), "console asks for risky ones")
        func gr(_ s: Int32, _ e: String) -> Remote.Result { Remote.Result(status: s, out: "", err: e) }
        check(GodStore.problem(gr(1, "Traceback…\nConnectionRefusedError: [Errno 111] Connection refused"))?.hasPrefix("RCON refused") == true, "rcon refused")
        check(GodStore.problem(gr(255, "ssh: connect to host 10.0.0.5 port 22: Operation timed out"))?.hasPrefix("Laptop offline") == true, "laptop offline")
        check(GodStore.problem(gr(1, "socket.timeout: timed out"))?.hasPrefix("RCON didn't answer") == true && GodStore.problem(gr(0, "")) == nil, "rcon silent")


        // the desktop PC
        let pcBody = #"{"host":"DESKTOP-TEST","version":"0.3.4","ready":true,"uptime":7200,"cpu":{"use":0.23,"temp":55.5,"detail":"4.20 GHz"},"gpu":{"use":0.61,"temp":null,"detail":"VRAM 3.1 GB","vram":3300000000},"ram":{"use":0.5,"used":17179869184,"total":34359738368},"disk":{"use":0.04,"detail":"R 1 MB/s · W 0 B/s"},"disks":[{"name":"Disk 0 (C:)","use":0.04,"temp":38}],"volumes":[{"letter":"C:","label":"Windows","used":500000000000,"total":1000000000000},{"letter":"bad","label":"","used":1,"total":2}],"net":{"down":"1.2 Mb/s","up":"80 kb/s"}}"#
        func http(_ status: String, _ body: String) -> Data { Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\n\r\n\(body)".utf8) }
        if case .ok(let pcs) = DesktopStore.parse(http("200 OK", pcBody)) {
            check(pcs.host == "DESKTOP-TEST" && pcs.cpu == 0.23 && pcs.gpu == 0.61 && pcs.gpuTemp == nil && pcs.cpuTemp == 55.5 && pcs.ramTotal == 34359738368, "PC numbers")
            check(pcs.volumes.map(\.letter) == ["C:"] && pcs.volumes[0].fraction == 0.5 && pcs.disks.first?.temp == 38 && pcs.load == 0.61, "PC drives")
        } else { check(false, "PC answer read") }
        if case .refused = DesktopStore.parse(http("401 Unauthorized", "{}")) {} else { check(false, "wrong code") }
        if case .failed = DesktopStore.parse(http("200 OK", "not json")) {} else { check(false, "odd answer") }
        if case .failed = DesktopStore.parse(Data("garbage".utf8)) {} else { check(false, "no header") }
        check(DesktopStats(J(line: Data(#"{"cpu":{"use":7}}"#.utf8))!)?.cpu == 1, "values kept to 0…1")
        check(DesktopStore.normalise("k7qf 2mxd 9pra") == "K7QF-2MXD-9PRA" && DesktopStore.validCode("K7QF-2MXD-9PRA") && !DesktopStore.validCode("K7QF2MXD9PRA") && !DesktopStore.validCode("K7QF-2MXD-9PR\nA"), "pairing codes")
        check(DesktopStore.validHost("10.0.0.2") && DesktopStore.validHost("DESKTOP-HOME") && DesktopStore.validHost("desktop-home.local") && !DesktopStore.validHost("8.8.8.8") && !DesktopStore.validHost("evil.com") && !DesktopStore.validHost("a b"), "PC addresses: home network only")

        let mb = MenuBarIcons()
        check(mb.cap(120) == 120, "nothing measured: unchanged")
        mb.preview(room: 90)
        check(mb.cap(120) == 90 && mb.cap(60) == 60, "never past the first icon")
        // your servers are settings, and odd values never get through
        Site.set("homelabHost", "10.0.0.5; rm -rf ~")
        Site.set("homelabUser", "alice")
        Site.set("homelabFolder", "/srv/../etc")
        Site.set("homelabHostKey", "SHA256:short")
        Site.set("kuumbaURL", "http://plain.example/mcp")
        check(Site.homelabHost.isEmpty && !Site.homelabReady && Site.homelabFolder == "/srv/projects" && Site.homelabHostKey.isEmpty && Site.kuumbaURL == nil, "bad settings read as empty")
        Site.set("homelabHost", "10.0.0.5")
        Site.set("homelabFolder", "/srv/my-projects")
        Site.set("kuumbaURL", "https://telemetry.example.com/mcp")
        check(Site.homelabReady && Site.homelabAIUser == "alice-ai" && Site.minecraftHost == "10.0.0.5" && Site.minecraftUser == "alice" && Site.homelabFolder == "/srv/my-projects" && Site.kuumbaURL?.host() == "telemetry.example.com", "good settings, and Minecraft follows the server")
        print("homelab: \(count) checks passed")
    }
}
