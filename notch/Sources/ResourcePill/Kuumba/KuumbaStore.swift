import AppKit
import Observation
import SwiftUI

/// Kuumba's problems, from its telemetry. Every read is written to the client's audit log, so it asks
/// gently: at launch, every 15 minutes, and when the tab opens (at most once a minute). Memory only.
@MainActor @Observable final class KuumbaStore {
    private(set) var hasToken: Bool
    private(set) var issues: [KuumbaIssue] = []
    private(set) var updated: Date?
    private(set) var loading = false
    var problem: String?
    /// A new issue since the tab was last looked at.
    var unseen = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var client: KuumbaClient?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var asked: Date?
    @ObservationIgnored private var lastIDs: Set<String>?
    @ObservationIgnored private var told: Set<String> = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var previewing = false
    static let every: Double = 15 * 60

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hasToken = defaults.bool(forKey: "kuumbaToken") // only whether there is one
    }

    func start() {
        guard !running, !previewing, !LiveTest.on else { return }
        running = true
        let center = NSWorkspace.shared.notificationCenter
        observers = [center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.pause() } },
                     center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.resume() } }]
        resume()
    }
    func stop() {
        running = false
        pause()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
    }
    private func pause() { loop?.cancel(); loop = nil }
    private func resume() {
        pause()
        guard running, hasToken else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let wait = asked.map { Self.every - Date.now.timeIntervalSince($0) } ?? 0
                if wait > 1 { try? await Task.sleep(for: .seconds(wait)) } else { await refresh() }
                if Task.isCancelled { return }
                if wait <= 1 { try? await Task.sleep(for: .seconds(Self.every)) }
            }
        }
    }

    /// The tab was opened.
    func opened() {
        unseen = false
        if asked.map({ Date.now.timeIntervalSince($0) >= 60 }) ?? true { Task { await refresh() } }
    }
    var canRefresh: Bool { !loading && (asked.map { Date.now.timeIntervalSince($0) >= 60 } ?? true) }

    func refresh() async {
        guard hasToken, !loading, !previewing else { return }
        guard Site.kuumbaURL != nil else { problem = "Add your telemetry server's address in Settings → Features."; return }
        loading = true
        asked = .now
        defer { loading = false }
        do {
            if client == nil {
                guard let t = try await Task.detached(operation: { try KuumbaVault.load() }).value else { return forgetToken() }
                client = KuumbaClient(token: t)
            }
            guard let client else { return }
            let summary = try await client.call("failures_summary", ["since": "24h"])
            let health = try await client.call("routine_health", ["only_problems": true])
            take(KuumbaIssues.from(summary: summary, health: health))
            problem = nil
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    private func take(_ now: [KuumbaIssue]) {
        let new = KuumbaIssues.fresh(now, last: lastIDs, told: told)
        lastIDs = Set(now.map(\.id))
        issues = now
        updated = .now
        guard !new.isEmpty else { return }
        told.formUnion(new.map(\.id))
        unseen = true
        AlertCenter.shared.post(NotchAlert(symbol: "stethoscope", tint: .orange, title: new.count == 1 ? "New Kuumba issue" : "\(new.count) new Kuumba issues", detail: new[0].title, tab: .kuumba))
    }

    // MARK: the token

    func saveToken(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard KuumbaVault.looksRight(t) else { problem = "That isn't a telemetry token. It starts with ktel_."; return }
        do {
            try KuumbaVault.save(t)
            client = KuumbaClient(token: t)
            hasToken = true
            defaults.set(true, forKey: "kuumbaToken")
            problem = nil
            asked = nil
            resume()
        } catch { problem = error.localizedDescription }
    }
    func removeToken() {
        if !KuumbaVault.delete() { problem = "The token is still in the Keychain: delete com.resourcepill.kuumba-telemetry in Keychain Access" }
        forgetToken()
    }
    private func forgetToken() {
        pause()
        (client, hasToken, issues, updated, lastIDs, unseen) = (nil, false, [], nil, nil, false)
        defaults.set(false, forKey: "kuumbaToken")
    }

    func preview(_ list: [KuumbaIssue]) {
        previewing = true
        (hasToken, issues, updated, unseen) = (true, list, .now, true)
    }
}
