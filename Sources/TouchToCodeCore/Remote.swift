import Foundation

/// A remote machine reached over the user's own SSH, or a local Docker container reached with
/// `docker exec` (dev-docs/remote.md). Stored in config.json as
/// `"remotes": [{"kind": "ssh", "host": "devbox", "name": "devbox", "claude": true, "codex": true,
///               "enabled": true, "port": 47800},
///              {"kind": "docker", "host": "node@web", "name": "web", "url": "http://…:47800"}]`.
public struct RemoteMachine: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case ssh, docker }

    public var kind: Kind = .ssh
    /// SSH: what `ssh` connects to, a Host alias from ~/.ssh/config or user@host.
    /// Docker: the container name, or user@container to run as that user.
    public var host: String
    /// Page title and TTC_ORIGIN on that machine.
    public var name: String
    public var claude = true
    public var codex = true
    /// SSH: keep a reverse tunnel open while the app runs. (Docker needs no tunnel.)
    public var enabled = true
    /// SSH: port on the remote side that leads back to this Mac.
    public var port: Int = 47800
    /// Docker: how the container reaches this Mac; nil means host.docker.internal and the app's port.
    public var url: String?
    public var id: String { kind == .ssh ? host : "docker:" + host }

    public init(host: String, name: String? = nil, kind: Kind = .ssh) {
        self.kind = kind
        self.host = host
        self.name = name ?? RemoteMachine.defaultName(for: host)
    }

    /// "me@build-01.example.com" → "build-01".
    public static func defaultName(for host: String) -> String {
        let h = host.split(separator: "@").last.map(String.init) ?? host
        return h.split(separator: ".").first.map(String.init) ?? h
    }

    /// Docker: the container and the optional user from "user@container".
    public var container: String { host.split(separator: "@").last.map(String.init) ?? host }
    public var dockerUser: String? {
        let parts = host.split(separator: "@", maxSplits: 1)
        return parts.count == 2 ? String(parts[0]) : nil
    }

    public var json: [String: Any] {
        var d: [String: Any] = ["kind": kind.rawValue, "host": host, "name": name, "claude": claude,
                                "codex": codex, "enabled": enabled, "port": port]
        if let url { d["url"] = url }
        return d
    }

    public init?(json: Any?) {
        guard let d = json as? [String: Any], let host = d["host"] as? String, !host.isEmpty else { return nil }
        self.init(host: host, name: (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                  kind: (d["kind"] as? String).flatMap(Kind.init(rawValue:)) ?? .ssh)
        claude = d["claude"] as? Bool ?? true
        codex = d["codex"] as? Bool ?? true
        enabled = d["enabled"] as? Bool ?? true
        if let p = (d["port"] as? NSNumber)?.intValue, (1024...65535).contains(p) { port = p }
        url = (d["url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    public static func list(from config: [String: Any]) -> [RemoteMachine] {
        (config["remotes"] as? [Any] ?? []).compactMap(RemoteMachine.init(json:))
    }

    /// Where the collector on that machine sends reports. SSH goes through the reverse tunnel;
    /// Docker Desktop forwards host.docker.internal to this Mac's localhost.
    public func reportURL(appPort: Int) -> String {
        switch kind {
        case .ssh: return "http://127.0.0.1:\(port)"
        case .docker: return url ?? "http://host.docker.internal:\(appPort)"
        }
    }

    /// The collector command on the remote, with its settings inline so nothing else needs
    /// configuring there. The hook installer recognizes it by "/.touchtocode/bin/ttc".
    public func ttcCommand(appPort: Int) -> String {
        "TTC_ORIGIN=\(Shell.quote(name)) TTC_URL=\(Shell.quote(reportURL(appPort: appPort))) ~/.touchtocode/bin/ttc"
    }

    /// Arguments that run one sh command there: for /usr/bin/ssh, or for the docker CLI.
    public func runArguments(_ command: String) -> [String] {
        switch kind {
        case .ssh:
            return ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", host, command]
        case .docker:
            var a = ["exec", "-i"]
            if let u = dockerUser { a += ["-u", u] }
            return a + [container, "sh", "-c", command]
        }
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

    /// Exits 0 if curl is there (ttc needs it).
    public static let hasCurl = "command -v curl >/dev/null 2>&1"

    /// Health check from inside the machine: exit 10 = ttc not installed, 11 = no curl,
    /// 12 = can't reach the app at `url`.
    public static func check(url: String) -> String {
        "test -x ~/.touchtocode/bin/ttc || exit 10; \(hasCurl) || exit 11; " +
        "curl -fsS -m 5 \(quote(url + "/v1/health")) >/dev/null 2>&1 || exit 12"
    }

    /// Creates `name` in `dir` if that folder exists (used to spot a folder shared with this Mac).
    public static func probe(dir: String, name: String) -> String {
        "if [ -d \(dir) ]; then touch \(dir)/\(name); fi"
    }

    /// Exits 0 if something is listening on the remote port (used to find a free one).
    public static func portInUse(_ port: Int) -> String {
        "(command -v nc >/dev/null && nc -z 127.0.0.1 \(port)) 2>/dev/null"
    }
}
