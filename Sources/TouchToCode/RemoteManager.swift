import Foundation
import TouchToCodeCore

/// Remote machines over the user's own SSH (dev-docs/remote.md): one-click Set Up / Remove with
/// `ssh host '<sh>'` (+ stdin, no scp), and app-managed reverse tunnels that reconnect.
/// Uses /usr/bin/ssh with BatchMode, so keys/agent/ssh_config apply and no password is ever asked.
final class RemoteManager: ObservableObject {
    enum TunnelState: Equatable {
        case off, connecting, connected
        case failed(String)
    }

    @Published var machines: [RemoteMachine] { didSet { save() } }
    @Published var tunnels: [String: TunnelState] = [:]
    @Published var notes: [String: String] = [:]
    @Published var busy: Set<String> = []

    private let localPort: Int
    private var processes: [String: Process] = [:]
    private var attempts: [String: Int] = [:]
    private let queue = DispatchQueue(label: "touchtocode.remote")

    init(localPort: Int) {
        self.localPort = localPort
        let raw = (try? Data(contentsOf: AppConfig.file))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        machines = RemoteMachine.list(from: raw)
    }

    static func sshConfigHosts() -> [String] {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        return (try? String(contentsOf: url, encoding: .utf8)).map(SSHConfig.hosts(in:)) ?? []
    }

    private func save() {
        try? ConfigFile.save(["remotes": machines.map(\.json)], to: AppConfig.file)
    }

    // MARK: Running ssh

    struct Result { let status: Int32; let out: String; let err: String }

    /// Runs one command on the remote (blocking; call off the main thread).
    static func run(_ host: String, _ command: String, input: Data? = nil) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", host, command]
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = inp
        do { try p.run() } catch { return Result(status: -1, out: "", err: error.localizedDescription) }
        if let input { inp.fileHandleForWriting.write(input) }
        try? inp.fileHandleForWriting.close()
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, out: String(decoding: o, as: UTF8.self),
                      err: String(decoding: e, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private struct Failure: Error { let message: String }

    private static func check(_ r: Result, _ what: String) throws {
        guard r.status == 0 else {
            let detail = r.err.isEmpty ? "exit \(r.status)" : r.err
            throw Failure(message: "\(what): \(detail)")
        }
    }

    private static func settingsPath(_ tool: HookInstaller.Tool) -> String {
        tool == .claude ? "~/.claude/settings.json" : "~/.codex/hooks.json"
    }

    /// Reads a remote JSON settings file, changes it, backs it up once, writes it back.
    private static func edit(_ host: String, _ path: String, _ change: ([String: Any]) -> [String: Any]) throws {
        let r = run(host, Shell.readFile(path))
        try check(r, LF("Reading %@", path))
        var current: [String: Any] = [:]
        if !r.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(r.out.utf8))) as? [String: Any] else {
                throw Failure(message: LF("%@ on the remote isn't valid JSON, so it was left unchanged.", path))
            }
            current = obj
        }
        let data = try JSONSerialization.data(withJSONObject: change(current), options: [.prettyPrinted, .sortedKeys])
        try check(run(host, Shell.backupOnce(path)), LF("Backing up %@", path))
        try check(run(host, Shell.writeFile(path), input: data + Data("\n".utf8)), LF("Writing %@", path))
    }

    // MARK: Set Up / Remove

    func setUp(_ m: RemoteMachine) {
        perform(m) {
            guard let ttc = TtcInstaller.bundled, let data = try? Data(contentsOf: ttc) else {
                throw Failure(message: L("This build has no bundled ttc. Run `make collectors`."))
            }
            try Self.check(Self.run(m.host, Shell.writeFile("~/.touchtocode/bin/ttc", mode: "755"), input: data), L("Copying ttc"))
            var done = ["ttc"]
            for (tool, on) in [(HookInstaller.Tool.claude, m.claude), (.codex, m.codex)] where on {
                try Self.edit(m.host, Self.settingsPath(tool)) {
                    HookInstaller.install(into: $0, tool: tool, ttcPath: m.ttcCommand)
                }
                done.append(tool == .claude ? "Claude Code" : "Codex")
            }
            var note = LF("Set up: %@.", done.joined(separator: ", "))
            if m.codex { note += " " + L("Approve the new hooks once in Codex.") }
            return note
        }
    }

    func remove(_ m: RemoteMachine) {
        perform(m) {
            for tool in [HookInstaller.Tool.claude, .codex] {
                try Self.edit(m.host, Self.settingsPath(tool)) { HookInstaller.uninstall(from: $0, tool: tool) }
            }
            try Self.check(Self.run(m.host, "rm -f ~/.touchtocode/bin/ttc"), L("Removing ttc"))
            return L("Removed the hooks and ttc from this machine.")
        }
    }

    private func perform(_ m: RemoteMachine, _ work: @escaping () throws -> String) {
        busy.insert(m.host)
        notes[m.host] = L("Working…")
        queue.async {
            let note: String
            do { note = try work() } catch let f as Failure { note = f.message } catch { note = error.localizedDescription }
            DispatchQueue.main.async {
                self.busy.remove(m.host)
                self.notes[m.host] = note
            }
        }
    }

    // MARK: Tunnels

    func startAll() { machines.filter(\.enabled).forEach(startTunnel) }

    func stopAll() { Array(processes.keys).forEach(stopTunnel) }

    func startTunnel(_ m: RemoteMachine) {
        guard processes[m.host] == nil else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-N", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes",
                       "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3",
                       "-R", "\(m.port):127.0.0.1:\(localPort)", m.host]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            DispatchQueue.main.async { self?.tunnelEnded(m.host, status: proc.terminationStatus, error: e) }
        }
        do { try p.run() } catch {
            tunnels[m.host] = .failed(error.localizedDescription)
            return
        }
        processes[m.host] = p
        tunnels[m.host] = .connecting
        // ssh -N prints nothing on success; alive after a few seconds means the forward is up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.processes[m.host] === p, p.isRunning else { return }
            self.tunnels[m.host] = .connected
            self.attempts[m.host] = 0
        }
    }

    func stopTunnel(_ host: String) {
        let p = processes.removeValue(forKey: host)
        p?.terminationHandler = nil
        p?.terminate()
        tunnels[host] = .off
    }

    private func tunnelEnded(_ host: String, status: Int32, error: String) {
        guard processes[host] != nil else { return }        // stopped on purpose
        processes[host] = nil
        let message: String
        if error.contains("remote port forwarding failed") {
            message = L("The remote port is in use. Pick another port and Set Up again.")
            tunnels[host] = .failed(message)
            return                                           // retrying won't help
        }
        message = error.split(separator: "\n").last.map(String.init) ?? LF("ssh exited (%d)", Int(status))
        tunnels[host] = .failed(message)
        // Reconnect with backoff (2, 4, 8 … 60 s) while the machine stays enabled.
        let n = (attempts[host] ?? 0) + 1
        attempts[host] = n
        let delay = min(60.0, pow(2.0, Double(n)))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let m = self.machines.first(where: { $0.host == host }), m.enabled else { return }
            self.startTunnel(m)
        }
    }
}
