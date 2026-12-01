import Foundation

/// Loosely read JSON: a missing or unexpected field is simply nil, so a newer Paseo can't break us.
struct J: @unchecked Sendable {
    let v: Any?
    init(_ v: Any?) { self.v = v is NSNull ? nil : v }
    init?(line: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) else { return nil }
        self.init(o)
    }
    subscript(_ key: String) -> J { J((v as? [String: Any])?[key]) }
    var str: String? { v as? String }
    var int: Int? { (v as? NSNumber)?.intValue }
    var dbl: Double? { (v as? NSNumber)?.doubleValue }
    var bool: Bool { (v as? NSNumber)?.boolValue ?? false }
    var list: [J] { (v as? [Any])?.map(J.init) ?? [] }
    var date: Date? { str.flatMap(Self.parse) }

    private static func parse(_ s: String) -> Date? {
        (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(s, strategy: .iso8601))
    }
}

struct PaseoError: LocalizedError {
    var text: String
    var errorDescription: String? { text }
}

/// One run of `bridge.mjs` inside Paseo's own bundled runtime.
@MainActor final class PaseoBridge {
    static let app = URL(fileURLWithPath: "/Applications/Paseo.app")
    static let helper = app.appending(path: "Contents/Frameworks/Paseo Helper.app/Contents/MacOS/Paseo Helper")
    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: helper.path) }

    /// The script: next to the app's resources, or where `NOTCH_RESOURCES` says during development.
    static var script: URL? {
        let dirs = [Bundle.main.resourceURL, ProcessInfo.processInfo.environment["NOTCH_RESOURCES"].map { URL(fileURLWithPath: $0) }]
        return dirs.compactMap { $0?.appending(path: "bridge.mjs") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    var onEvent: (_ name: String, _ data: J) -> Void = { _, _ in }
    var onExit: () -> Void = {}

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "paseo.bridge.write")
    private var waiting: [Int: CheckedContinuation<J, Error>] = [:]
    private var nextID = 0

    var pid: Int32 { process.processIdentifier }

    func start(script: URL, batch: Int) throws {
        let env = ProcessInfo.processInfo.environment
        var child = env.filter { ["HOME", "PATH", "TMPDIR", "USER", "LANG", "PASEO_HOME"].contains($0.key) }
        child["ELECTRON_RUN_AS_NODE"] = "1"
        child["RP_BATCH"] = String(batch)
        child["PASEO_NODE_ENV"] = "production"
        child["PASEO_MODULES"] = Self.app.appending(path: "Contents/Resources/app.asar/node_modules").path
        process.executableURL = Self.helper
        process.arguments = [script.path]
        process.environment = child
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A write to a bridge that just died must fail, not end the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let lines = BridgeLines()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            // Parsed here, off the main thread.
            let parsed = lines.append(data).compactMap(J.init(line:))
            guard !parsed.isEmpty else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { parsed.forEach { self?.receive($0) } } }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended() } }
        }
        try process.run()
    }

    /// Closing its input is how the bridge is told to leave; it also leaves if this app dies.
    func stop() {
        onEvent = { _, _ in }
        onExit = {}
        try? input.fileHandleForWriting.close()
        ended()
    }

    func call(_ method: String, _ params: [Any]) async throws -> J {
        guard process.isRunning else { throw PaseoError(text: "Paseo isn't connected") }
        nextID += 1
        let id = nextID
        var line = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        line.append(10)
        let handle = input.fileHandleForWriting
        return try await withCheckedThrowingContinuation { c in
            waiting[id] = c
            writer.async { try? handle.write(contentsOf: line) }
        }
    }

    private func receive(_ m: J) {
        if let id = m["id"].int {
            guard let c = waiting.removeValue(forKey: id) else { return }
            if let e = m["error"].str { c.resume(throwing: PaseoError(text: e)) } else { c.resume(returning: m["result"]) }
        } else if let event = m["event"].str {
            onEvent(event, m["data"])
        }
    }

    private func ended() {
        let all = waiting
        waiting = [:]
        for c in all.values { c.resume(throwing: PaseoError(text: "Paseo isn't connected")) }
        onExit()
    }
}

/// Splits a byte stream into lines. Used from one reader at a time.
final class BridgeLines: @unchecked Sendable {
    private var rest = Data()
    func append(_ data: Data) -> [Data] {
        rest.append(data)
        var lines: [Data] = []
        while let i = rest.firstIndex(of: 10) {
            lines.append(Data(rest[rest.startIndex..<i]))
            rest = Data(rest[(i + 1)...])
        }
        return lines
    }
}
