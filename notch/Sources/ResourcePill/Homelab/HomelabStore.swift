import AppKit
import Observation
import SwiftUI

/// The homelab: its health, its drives, and projects you can change with Claude Code.
@MainActor @Observable final class HomelabStore {
    enum Status: Equatable { case unknown, needsKey, unreachable(String), ok }
    enum AIStatus: Equatable { case unknown, notSetUp, ok }

    private(set) var status = Status.unknown
    private(set) var ai = AIStatus.unknown
    private(set) var health: LabHealth?
    private(set) var history: [Double] = [] // processor, newest last
    private(set) var projects: [(name: String, changed: Date)] = []
    private(set) var chats: [String: [LabLine]] = [:]
    private(set) var running: Set<String> = []
    var project: String?
    var drafts: [String: String] = [:]
    var problem: String?
    var section = 0

    var host: String { Site.homelabHost }
    var user: String { Site.homelabUser }
    var aiUser: String { Site.homelabAIUser }
    static var folder: String { Site.homelabFolder }
    @ObservationIgnored var open = false { didSet { if open != oldValue { pace() } } }
    @ObservationIgnored var performance = Performance.medium { didSet { if performance != oldValue { pace() } } }
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var watch = LabWatch()
    @ObservationIgnored private var sessions: [String: String] = [:]
    @ObservationIgnored private var streams: [String: RemoteStream] = [:]
    @ObservationIgnored private var started = false
    @ObservationIgnored private var previewing = false


    var keyExists: Bool { FileManager.default.fileExists(atPath: Remote.key.path) }

    func start() {
        guard !started, !LiveTest.on else { return }
        started = true
        pace()
    }
    func stop() {
        started = false
        loop?.cancel()
        loop = nil
        streams.values.forEach { $0.stop() }
    }

    /// Every few seconds while open; otherwise slowly, just enough to warn in time.
    private func pace() {
        loop?.cancel()
        guard started else { return }
        let every: Double = open ? 3 : performance == .high ? 15 : performance == .medium ? 30 : 120
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.look()
                try? await Task.sleep(for: .seconds(every))
            }
        }
    }

    func look() async {
        guard !previewing else { return }
        guard Site.homelabReady else { status = .unreachable("Add the server's address and user in Settings → Features"); return }
        let r = await Remote.run(user: user, host: host, "sh -s", input: LabHealth.script, timeout: 15)
        if r.ok {
            let h = LabHealth(r.out, previous: health)
            health = h
            status = .ok
            if let c = h.cpu {
                history.append(c)
                if history.count > 60 { history.removeFirst(history.count - 60) }
            }
            warn(watch.look(h))
        } else {
            let denied = r.err.contains("Permission denied") || r.err.contains("publickey")
            status = denied ? .needsKey : r.err.contains("Host key verification failed") ? .unreachable("The homelab's host key changed. Not connecting until you check why.") : .unreachable(r.err.contains("timed out") || r.err.contains("No route") || r.err.contains("Host is down") ? "Homelab isn't answering" : "Homelab can't be reached")
            if !denied { warn(watch.look(nil)) }
        }
    }

    private func warn(_ ws: [LabWatch.Warning]) {
        guard UserDefaults.standard.object(forKey: "homelabAlerts") as? Bool ?? true else { return }
        for w in ws {
            AlertCenter.shared.post(NotchAlert(symbol: w.kind == .hot ? "thermometer.high" : w.kind == .down ? "wifi.exclamationmark" : "exclamationmark.triangle.fill",
                                               tint: .orange, title: w.title, detail: w.detail, tab: .homelab))
        }
    }

    // MARK: projects

    private func asAI(_ command: String, input: String? = nil, timeout: Double = 20) async -> Remote.Result {
        await Remote.run(user: aiUser, host: host, command, input: input, timeout: timeout)
    }

    func loadProjects() async {
        guard !previewing else { return }
        let r = await asAI("test -x ~/.local/bin/claude && echo READY; find \(Self.folder) -mindepth 1 -maxdepth 1 -type d ! -name '.*' -printf '%f\\t%T@\\n'")
        guard r.ok || r.out.contains("\t") || r.out.contains("READY") else {
            ai = .notSetUp
            return
        }
        ai = r.out.contains("READY") ? .ok : .notSetUp
        projects = r.out.split(separator: "\n").compactMap { l in
            let p = l.split(separator: "\t").map(String.init)
            guard p.count == 2, ProjectName.valid(p[0]) else { return nil }
            return (p[0], Date(timeIntervalSince1970: Double(p[1]) ?? 0))
        }.sorted { $0.changed > $1.changed }
    }

    func create(_ typed: String) async -> Bool {
        let name = ProjectName.from(typed)
        guard ProjectName.valid(name) else { problem = "Use letters, numbers and dashes"; return false }
        guard !projects.contains(where: { $0.name == name }) else { project = name; return true }
        let r = await asAI("mkdir -- " + Remote.quote(Self.folder + "/" + name))
        guard r.ok else { problem = r.err.contains("File exists") ? "That project is there already" : "The project couldn't be made"; return false }
        problem = nil
        await loadProjects()
        project = name
        return true
    }

    /// Into the trash folder on the server, not gone.
    func delete(_ name: String) async {
        guard ProjectName.valid(name), !running.contains(name) else { return }
        let to = Self.folder + "/.trash/" + name + "-" + String(Int(Date.now.timeIntervalSince1970))
        let r = await asAI("mv -- " + Remote.quote(Self.folder + "/" + name) + " " + Remote.quote(to))
        if r.ok {
            problem = nil
            if project == name { project = nil }
            chats[name] = nil
            sessions[name] = nil
        } else { problem = "It couldn't be moved to the trash" }
        await loadProjects()
    }

    // MARK: the AI terminal

    /// Claude Code works in the project's folder as the AI account: it can change that project, and
    /// nothing outside the projects folder.
    func ask(_ text: String, in name: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, ProjectName.valid(name), !running.contains(name) else { return }
        drafts[name] = nil
        chats[name, default: []].append(LabLine(kind: .you, text: t))
        var command = "cd " + Remote.quote(Self.folder + "/" + name) + " && exec ~/.local/bin/claude -p --output-format stream-json --verbose --permission-mode bypassPermissions"
        if let s = sessions[name], ClaudeStream.isSession(s) { command += " --resume " + s }
        let stream = RemoteStream()
        var other: [String] = []
        stream.onLine = { [weak self] line in
            guard let self else { return }
            switch ClaudeStream.parse(line) {
            case .session(let s): sessions[name] = s
            case .text(let s): add(name, .ai, s)
            case .tool(let s): add(name, .tool, s)
            case .result(let s, let error, let session):
                if let session { sessions[name] = session }
                if error { add(name, .problem, s.isEmpty ? "Claude Code stopped with an error" : s) }
            case .other: if !line.hasPrefix("{") { other.append(line) }
            }
        }
        stream.onEnd = { [weak self] status in
            guard let self else { return }
            running.remove(name)
            streams[name] = nil
            if status != 0 {
                let said = other.joined(separator: " ")
                add(name, .problem, said.contains("login") || said.contains("auth") || said.contains("API key") ? "Claude Code isn't signed in on the homelab yet" : said.isEmpty ? "Stopped" : String(said.prefix(300)))
            } else { add(name, .done, "Done") }
            Task { await self.loadProjects() }
        }
        do {
            try stream.start(user: aiUser, host: host, command, input: t)
            streams[name] = stream
            running.insert(name)
        } catch { add(name, .problem, "ssh couldn't start") }
    }

    func stop(_ name: String) {
        streams[name]?.stop()
        // the run on the server too; this account only ever runs these
        Task { _ = await asAI("pkill -u \(aiUser) -f 'claude -p' || true") }
    }

    private func add(_ name: String, _ kind: LabLine.Kind, _ text: String) {
        chats[name, default: []].append(LabLine(kind: kind, text: String(text.prefix(4000))))
        if chats[name]!.count > 300 { chats[name]!.removeFirst(chats[name]!.count - 300) }
    }

    // MARK: made-up content

    func preview(_ h: LabHealth, history: [Double], projects: [(String, Date)], chat: [LabLine]) {
        previewing = true
        (health, self.history, status, ai) = (h, history, .ok, .ok)
        self.projects = projects.map { (name: $0.0, changed: $0.1) }
        project = projects.first?.0
        if let p = project { chats[p] = chat }
    }
}
