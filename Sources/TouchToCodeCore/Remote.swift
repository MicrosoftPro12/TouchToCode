import Foundation

/// A remote machine reached over the user's own SSH (dev-docs/remote.md). Stored in config.json as
/// `"remotes": [{"host": "devbox", "name": "devbox", "claude": true, "codex": true,
///               "enabled": true, "port": 47800}]`.
public struct RemoteMachine: Equatable, Identifiable, Sendable {
    /// What `ssh` connects to: a Host alias from ~/.ssh/config, or user@host.
    public var host: String
    /// Page title and TTC_ORIGIN on that machine.
    public var name: String
    public var claude = true
    public var codex = true
    /// Keep a reverse tunnel open while the app runs.
    public var enabled = true
    /// Port on the remote side that leads back to this Mac.
    public var port: Int = 47800
    public var id: String { host }

    public init(host: String, name: String? = nil) {
        self.host = host
        self.name = name ?? RemoteMachine.defaultName(for: host)
    }

    /// "me@build-01.example.com" → "build-01".
    public static func defaultName(for host: String) -> String {
        let h = host.split(separator: "@").last.map(String.init) ?? host
        return h.split(separator: ".").first.map(String.init) ?? h
    }

    public var json: [String: Any] {
        ["host": host, "name": name, "claude": claude, "codex": codex, "enabled": enabled, "port": port]
    }

    public init?(json: Any?) {
        guard let d = json as? [String: Any], let host = d["host"] as? String, !host.isEmpty else { return nil }
        self.init(host: host, name: (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        claude = d["claude"] as? Bool ?? true
        codex = d["codex"] as? Bool ?? true
        enabled = d["enabled"] as? Bool ?? true
        if let p = (d["port"] as? NSNumber)?.intValue, (1024...65535).contains(p) { port = p }
    }

    public static func list(from config: [String: Any]) -> [RemoteMachine] {
        (config["remotes"] as? [Any] ?? []).compactMap(RemoteMachine.init(json:))
    }

    /// The collector command on the remote, with its settings inline so nothing else needs
    /// configuring there. The hook installer recognizes it by "/.touchtocode/bin/ttc".
    public var ttcCommand: String {
        "TTC_ORIGIN=\(Shell.quote(name)) TTC_URL=http://127.0.0.1:\(port) ~/.touchtocode/bin/ttc"
    }
}

/// Host aliases from ~/.ssh/config (wildcard patterns skipped), for the "Add machine" picker.
public enum SSHConfig {
    public static func hosts(in text: String) -> [String] {
        var out: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#") else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
            guard parts.count >= 2, parts[0].lowercased() == "host" else { continue }
            for h in parts.dropFirst() where !h.contains("*") && !h.contains("?") && !h.hasPrefix("!") && !out.contains(h) {
                out.append(h)
            }
        }
        return out
    }
}

/// Remote shell snippets used over `ssh host '<command>'` (POSIX sh on the remote).
public enum Shell {
    /// Single-quotes a value for sh.
    public static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Writes stdin to `path` atomically, creating its folder; `mode` like "755".
    public static func writeFile(_ path: String, mode: String? = nil) -> String {
        let dir = (path as NSString).deletingLastPathComponent
        var cmd = "mkdir -p \(dir) && cat > \(path).ttc-new"
        if let mode { cmd += " && chmod \(mode) \(path).ttc-new" }
        return cmd + " && mv \(path).ttc-new \(path)"
    }

    /// Prints the file, or nothing if it doesn't exist.
    public static func readFile(_ path: String) -> String { "cat \(path) 2>/dev/null || true" }

    /// Copies the file to .ttc-backup once (never overwrites an existing backup).
    public static func backupOnce(_ path: String) -> String {
        "if [ -f \(path) ] && [ ! -f \(path).ttc-backup ]; then cp \(path) \(path).ttc-backup; fi"
    }

    /// Exits 0 if something is listening on the remote port (used to find a free one).
    public static func portInUse(_ port: Int) -> String {
        "(command -v nc >/dev/null && nc -z 127.0.0.1 \(port)) 2>/dev/null"
    }
}
