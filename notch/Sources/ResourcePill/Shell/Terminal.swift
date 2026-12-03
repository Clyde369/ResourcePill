import AppKit

/// Opens Terminal with a fixed script ready to run: for the one-off steps that need your password,
/// which the notch itself must never see.
enum Terminal {
    static func run(_ script: String, title: String) {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "ResourcePill")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: title + ".command")
        let text = "#!/bin/sh\nclear\nprintf 'ResourcePill: %s\\n\\n' \(quote(title))\n\(script)\necho\necho 'Done. You can close this window and press Check again in the notch.'\n"
        guard (try? text.write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        NSWorkspace.shared.open(file)
    }
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
