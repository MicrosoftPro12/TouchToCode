import Foundation
import TouchToCodeCore

/// Remote machines (dev-docs/remote.md): one-click Set Up / Remove with `ssh host '<sh>'` or
/// `docker exec -i <container> sh -c '<sh>'` (+ stdin, no scp). SSH machines get app-managed reverse
/// tunnels that reconnect; Docker containers reach the Mac at host.docker.internal, so they get a
/// Check instead. ssh runs with BatchMode, so keys/agent/ssh_config apply and no password is asked.
final class RemoteManager: ObservableObject {
    enum TunnelState: Equatable {
        case off, connecting, connected
        case failed(String)
    }

    @Published var machines: [RemoteMachine] { didSet { save() } }
    @Published var tunnels: [String: TunnelState] = [:]
    @Published var notes: [String: String] = [:]
    @Published var busy: Set<String> = []
    /// Running containers, for the Add picker (refreshContainers()).
    @Published var containers: [String] = []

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

    /// The docker CLI. An app opened from Finder doesn't get the shell's PATH, so look where Docker
    /// Desktop (and Homebrew) put it.
    static let dockerPath: String? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", home + "/.docker/bin/docker",
                "/Applications/Docker.app/Contents/Resources/bin/docker"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    func refreshContainers() {
        queue.async {
            let r = Self.launch(Self.dockerPath, ["ps", "--format", "{{.Names}}"])
            let names = r.status == 0 ? r.out.split(whereSeparator: \.isNewline).map(String.init).sorted() : []
            DispatchQueue.main.async { self.containers = names }
        }
    }

    private func save() {
        try? ConfigFile.save(["remotes": machines.map(\.json)], to: AppConfig.file)
    }

    // MARK: Running ssh

    struct Result { let status: Int32; let out: String; let err: String }

    /// Runs one sh command on the machine (blocking; call off the main thread).
    static func run(_ m: RemoteMachine, _ command: String, input: Data? = nil) -> Result {
        switch m.kind {
        case .ssh: return launch("/usr/bin/ssh", m.runArguments(command), input: input)
        case .docker: return launch(dockerPath, m.runArguments(command), input: input)
        }
    }

    static func launch(_ tool: String?, _ arguments: [String], input: Data? = nil) -> Result {
        guard let tool else {
            return Result(status: -1, out: "", err: L("Docker isn't installed (no docker command found)."))
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        // docker looks for its helpers on PATH.
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ((tool as NSString).deletingLastPathComponent) + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        p.environment = env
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
    private static func edit(_ m: RemoteMachine, _ path: String, _ change: ([String: Any]) -> [String: Any]) throws {
        let r = run(m, Shell.readFile(path))
        try check(r, LF("Reading %@", path))
        var current: [String: Any] = [:]
        if !r.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(r.out.utf8))) as? [String: Any] else {
                throw Failure(message: LF("%@ on the remote isn't valid JSON, so it was left unchanged.", path))
            }
            current = obj
        }
        let data = try JSONSerialization.data(withJSONObject: change(current), options: [.prettyPrinted, .sortedKeys])
        try check(run(m, Shell.backupOnce(path)), LF("Backing up %@", path))
        try check(run(m, Shell.writeFile(path), input: data + Data("\n".utf8)), LF("Writing %@", path))
    }

    // MARK: Set Up / Remove

    func setUp(_ m: RemoteMachine) {
        let appPort = localPort
        let enhanced = AppConfig.load().enhancedDisplay
        perform(m) {
            guard let ttc = TtcInstaller.bundled, let data = try? Data(contentsOf: ttc) else {
                throw Failure(message: L("This build has no bundled ttc. Run `make collectors`."))
            }
            if m.kind == .docker {
                let r = Self.run(m, Shell.hasCurl + " || exit 11")
                if r.status != 0 {
                    throw Failure(message: r.status == 11 ? L("This container has no curl, which ttc needs. Install curl there, then Set Up again.")
                                                         : LF("Couldn't run in the container: %@", r.err))
                }
            }
            try Self.check(Self.run(m, Shell.writeFile("~/.touchtocode/bin/ttc", mode: "755"), input: data), L("Copying ttc"))
            var done = ["ttc"], skipped: [String] = []
            for (tool, on) in [(HookInstaller.Tool.claude, m.claude), (.codex, m.codex)] where on {
                let label = tool == .claude ? "Claude Code" : "Codex"
                if m.kind == .docker, Self.sharedWithMac(m, tool) { skipped.append(label); continue }
                try Self.edit(m, Self.settingsPath(tool)) {
                    HookInstaller.install(into: $0, tool: tool, ttcPath: m.ttcCommand(appPort: appPort), enhanced: enhanced)
                }
                done.append(label)
            }
            var note = LF("Set up: %@.", done.joined(separator: ", "))
            if !skipped.isEmpty {
                note += " " + LF("Skipped %@: its settings folder is shared with this Mac, so set it up there instead.",
                                 skipped.joined(separator: ", "))
            }
            if m.codex && done.contains("Codex") { note += " " + L("Approve the new hooks once in Codex.") }
            if m.kind == .docker { note += " " + Self.checkNote(m, appPort: appPort) }
            return note
        }
    }

    /// True if the container's ~/.claude (or ~/.codex) is this Mac's folder mounted in: a file made
    /// there shows up here. Editing it would point the Mac's own hooks at a path only the container has.
    private static func sharedWithMac(_ m: RemoteMachine, _ tool: HookInstaller.Tool) -> Bool {
        let dir = tool == .claude ? ".claude" : ".codex"
        let name = ".ttc-probe-" + UUID().uuidString
        guard run(m, Shell.probe(dir: "~/" + dir, name: name)).status == 0 else { return false }
        let local = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(dir).appendingPathComponent(name)
        let shared = FileManager.default.fileExists(atPath: local.path)
        _ = run(m, "rm -f ~/\(dir)/\(name)")
        try? FileManager.default.removeItem(at: local)
        return shared
    }

    // MARK: Check (Docker)

    /// Docker has no tunnel; Check runs the health request from inside the container.
    func check(_ m: RemoteMachine) {
        let appPort = localPort
        tunnels[m.id] = .connecting
        queue.async {
            let r = Self.run(m, Shell.check(url: m.reportURL(appPort: appPort)))
            DispatchQueue.main.async {
                self.tunnels[m.id] = r.status == 0 ? .connected : .failed(Self.checkMessage(r))
            }
        }
    }

    private static func checkNote(_ m: RemoteMachine, appPort: Int) -> String {
        let r = run(m, Shell.check(url: m.reportURL(appPort: appPort)))
        return r.status == 0 ? L("It can reach this Mac.") : checkMessage(r)
    }

    private static func checkMessage(_ r: Result) -> String {
        switch r.status {
        case 10: return L("Not set up in this container (a recreated container starts fresh). Set Up again.")
        case 11: return L("This container has no curl, which ttc needs. Install curl there, then Set Up again.")
        case 12: return L("It can't reach this Mac at host.docker.internal. Is the app's token set? Tokens aren't passed to containers yet.")
        default: return r.err.split(separator: "\n").last.map(String.init) ?? LF("docker exited (%d)", Int(r.status))
        }
    }

    func remove(_ m: RemoteMachine) {
        perform(m) { try Self.uninstall(m) }
    }

    /// Takes our hooks and ttc off the machine (blocking).
    private static func uninstall(_ m: RemoteMachine) throws -> String {
        for tool in [HookInstaller.Tool.claude, .codex] {
            if m.kind == .docker, sharedWithMac(m, tool) { continue }
            try edit(m, settingsPath(tool)) { HookInstaller.uninstall(from: $0, tool: tool) }
        }
        try check(run(m, "rm -f ~/.touchtocode/bin/ttc"), L("Removing ttc"))
        return L("Removed the hooks and ttc from this machine.")
    }

    /// Clean Up: removes our hooks and ttc from every machine, then forgets the ones that worked.
    /// `done` gets "name: reason" for each that failed (those stay in the list).
    func removeAllAndForget(done: @escaping ([String]) -> Void) {
        let list = machines
        list.forEach { stopTunnel($0.id); busy.insert($0.id); notes[$0.id] = L("Working…") }
        queue.async {
            var removed: [String] = [], failed: [String] = []
            for m in list {
                do { _ = try Self.uninstall(m); removed.append(m.id) }
                catch let f as Failure { failed.append("\(m.name): \(f.message)") }
                catch { failed.append("\(m.name): \(error.localizedDescription)") }
            }
            DispatchQueue.main.async {
                list.forEach { self.busy.remove($0.id); self.notes[$0.id] = nil }
                self.machines.removeAll { removed.contains($0.id) }
                done(failed)
            }
        }
    }

    private func perform(_ m: RemoteMachine, _ work: @escaping () throws -> String) {
        busy.insert(m.id)
        notes[m.id] = L("Working…")
        queue.async {
            let note: String
            do { note = try work() } catch let f as Failure { note = f.message } catch { note = error.localizedDescription }
            DispatchQueue.main.async {
                self.busy.remove(m.id)
                self.notes[m.id] = note
            }
        }
    }

    // MARK: Tunnels

    func startAll() {
        machines.filter { $0.kind == .ssh && $0.enabled }.forEach(startTunnel)
        machines.filter { $0.kind == .docker }.forEach(check)
    }

    func stopAll() { Array(processes.keys).forEach(stopTunnel) }

    func startTunnel(_ m: RemoteMachine) {
        guard m.kind == .ssh, processes[m.id] == nil else { return }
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
            DispatchQueue.main.async { self?.tunnelEnded(m.id, status: proc.terminationStatus, error: e) }
        }
        do { try p.run() } catch {
            tunnels[m.id] = .failed(error.localizedDescription)
            return
        }
        processes[m.id] = p
        tunnels[m.id] = .connecting
        // ssh -N prints nothing on success; alive after a few seconds means the forward is up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.processes[m.id] === p, p.isRunning else { return }
            self.tunnels[m.id] = .connected
            self.attempts[m.id] = 0
        }
    }

    func stopTunnel(_ id: String) {
        let p = processes.removeValue(forKey: id)
        p?.terminationHandler = nil
        p?.terminate()
        tunnels[id] = .off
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
            guard let self, let m = self.machines.first(where: { $0.id == host }), m.enabled else { return }
            self.startTunnel(m)
        }
    }
}
