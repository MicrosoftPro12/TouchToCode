import Foundation

/// Adds TouchToCode's hooks to (and removes them from) a Claude Code settings file or a Codex
/// hooks.json, as JSON objects. Other hooks and settings are left as they are. Our entries are
/// recognized by their command (`…/.touchtocode/bin/ttc …`), so installing twice updates them.
public enum HookInstaller {
    public enum Tool: String, Sendable { case claude, codex }

    public static let marker = "/.touchtocode/bin/ttc"
    public static let chainKey = "TTC_CHAIN_STATUSLINE"

    public static func events(_ tool: Tool) -> [String] {
        switch tool {
        case .claude: return ["SessionStart", "UserPromptSubmit", "PostToolUse", "Notification", "Stop", "SessionEnd"]
        case .codex: return ["SessionStart", "UserPromptSubmit", "PostToolUse", "Stop", "Interrupt", "SessionEnd"]
        }
    }

    /// Extra events for the enhanced display (experimental). Codex also reports when compaction
    /// ends; for Claude the next event clears it.
    public static func enhancedEvents(_ tool: Tool) -> [String] {
        switch tool {
        case .claude: return ["PreToolUse", "SubagentStart", "SubagentStop", "PreCompact"]
        case .codex: return ["PreToolUse", "SubagentStart", "SubagentStop", "PreCompact", "PostCompact"]
        }
    }

    static func entry(_ command: String, ask: Bool) -> [String: Any] {
        var hook: [String: Any] = ["type": "command", "command": command]
        if ask {
            hook["timeout"] = 30
            hook["statusMessage"] = "Waiting for Touch Bar…"
        }
        return ["hooks": [hook]]
    }

    public static func isOurs(_ entry: Any) -> Bool {
        guard let hooks = (entry as? [String: Any])?["hooks"] as? [Any] else { return false }
        return hooks.contains { (($0 as? [String: Any])?["command"] as? String)?.contains(marker) == true }
    }

    static func isOurCommand(_ command: String?) -> Bool { command?.contains(marker) == true }

    /// Whether our hooks there send the enhanced display's details.
    public static func isEnhanced(_ settings: [String: Any]) -> Bool {
        guard let hooks = settings["hooks"] as? [String: Any] else { return false }
        return (hooks["PreToolUse"] as? [Any])?.contains { entry in
            isOurs(entry) && ((entry as? [String: Any])?["hooks"] as? [Any])?.contains {
                (($0 as? [String: Any])?["command"] as? String)?.hasSuffix("--enhanced") == true
            } == true
        } == true
    }

    public static func isInstalled(_ settings: [String: Any]) -> Bool {
        guard let hooks = settings["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { ($0 as? [Any])?.contains(where: isOurs) == true }
    }

    /// `enhanced` adds the enhanced display's events and has ttc send their details.
    public static func install(into settings: [String: Any], tool: Tool, ttcPath: String,
                               enhanced: Bool = false) -> [String: Any] {
        var s = uninstallHooks(from: settings)
        var hooks = s["hooks"] as? [String: Any] ?? [:]
        let agent = tool.rawValue
        let command = "\(ttcPath) hook --agent \(agent)" + (enhanced ? " --enhanced" : "")
        for event in events(tool) + (enhanced ? enhancedEvents(tool) : []) {
            hooks[event] = (hooks[event] as? [Any] ?? []) + [entry(command, ask: false)]
        }
        hooks["PermissionRequest"] = (hooks["PermissionRequest"] as? [Any] ?? []) + [entry("\(ttcPath) ask --agent \(agent)", ask: true)]
        s["hooks"] = hooks

        if tool == .claude {
            // Keep an existing status line working by chaining to it.
            let current = (s["statusLine"] as? [String: Any])?["command"] as? String
            if let current, !isOurCommand(current) {
                var env = s["env"] as? [String: Any] ?? [:]
                env[chainKey] = current
                s["env"] = env
            }
            s["statusLine"] = ["type": "command", "command": "\(ttcPath) statusline"]
        }
        return s
    }

    public static func uninstall(from settings: [String: Any], tool: Tool) -> [String: Any] {
        var s = uninstallHooks(from: settings)
        if tool == .claude, isOurCommand((s["statusLine"] as? [String: Any])?["command"] as? String) {
            var env = s["env"] as? [String: Any] ?? [:]
            if let previous = env[chainKey] as? String, !previous.isEmpty {
                s["statusLine"] = ["type": "command", "command": previous]
            } else {
                s["statusLine"] = nil
            }
            env[chainKey] = nil
            s["env"] = env.isEmpty ? nil : env
        }
        return s
    }

    /// Removes our entries from every event; drops events (and "hooks") left empty.
    static func uninstallHooks(from settings: [String: Any]) -> [String: Any] {
        var s = settings
        guard var hooks = s["hooks"] as? [String: Any] else { return s }
        for (event, value) in hooks {
            guard let list = value as? [Any] else { continue }
            let kept = list.filter { !isOurs($0) }
            hooks[event] = kept.isEmpty ? nil : kept
        }
        s["hooks"] = hooks.isEmpty ? nil : hooks
        return s
    }
}

/// Where hooks go, and the file work around HookInstaller: backup, invalid-JSON refusal, and
/// keeping project files out of git.
public enum HookFiles {
    public enum Scope: Equatable, Sendable {
        case everywhere
        case project(URL)
    }

    public struct Failure: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// Everywhere: ~/.claude/settings.json, ~/.codex/hooks.json.
    /// Project (personal, not committed): .claude/settings.local.json, .codex/hooks.json.
    public static func file(for tool: HookInstaller.Tool, scope: Scope, home: URL) -> URL {
        switch (tool, scope) {
        case (.claude, .everywhere): return home.appendingPathComponent(".claude/settings.json")
        case (.codex, .everywhere): return home.appendingPathComponent(".codex/hooks.json")
        case (.claude, .project(let dir)): return dir.appendingPathComponent(".claude/settings.local.json")
        case (.codex, .project(let dir)): return dir.appendingPathComponent(".codex/hooks.json")
        }
    }

    public static func isEnhanced(_ tool: HookInstaller.Tool, scope: Scope, home: URL) -> Bool {
        (try? read(file(for: tool, scope: scope, home: home))).map(HookInstaller.isEnhanced) ?? false
    }

    public static func isInstalled(_ tool: HookInstaller.Tool, scope: Scope, home: URL) -> Bool {
        (try? read(file(for: tool, scope: scope, home: home))).map(HookInstaller.isInstalled) ?? false
    }

    /// Installs (or with `remove`, removes) the hooks. Returns the file it changed.
    @discardableResult
    public static func apply(_ tool: HookInstaller.Tool, scope: Scope, home: URL, ttcPath: String,
                             remove: Bool = false, enhanced: Bool = false) throws -> URL {
        let url = file(for: tool, scope: scope, home: home)
        let current = try read(url)
        if remove, !HookInstaller.isInstalled(current), (current["statusLine"] as? [String: Any]) == nil { return url }
        let updated = remove
            ? HookInstaller.uninstall(from: current, tool: tool)
            : HookInstaller.install(into: current, tool: tool, ttcPath: ttcPath, enhanced: enhanced)

        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // One backup of the original, never overwritten.
        let backup = url.appendingPathExtension("ttc-backup")
        if fm.fileExists(atPath: url.path), !fm.fileExists(atPath: backup.path) {
            try fm.copyItem(at: url, to: backup)
        }
        let data = try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .sortedKeys])
        try (data + Data("\n".utf8)).write(to: url, options: .atomic)

        if case .project(let dir) = scope, !remove { excludeFromGit(url, project: dir) }
        return url
    }

    /// Missing file → empty settings. Invalid JSON → refuse, rather than overwrite it.
    static func read(_ url: URL) throws -> [String: Any] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [:] }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure(message: "\(url.path) isn't valid JSON, so it was left unchanged.")
        }
        return obj
    }

    /// Adds the file to the repo's local exclude list (.git/info/exclude), which is never
    /// committed, so personal hooks stay out of the project's history.
    static func excludeFromGit(_ file: URL, project: URL) {
        let gitInfo = project.appendingPathComponent(".git/info")
        guard FileManager.default.fileExists(atPath: project.appendingPathComponent(".git").path) else { return }
        let relative = file.path.replacingOccurrences(of: project.path + "/", with: "")
        let exclude = gitInfo.appendingPathComponent("exclude")
        let existing = (try? String(contentsOf: exclude, encoding: .utf8)) ?? ""
        let line = "/\(relative)"
        guard !existing.split(separator: "\n").contains(where: { $0 == line }) else { return }
        try? FileManager.default.createDirectory(at: gitInfo, withIntermediateDirectories: true)
        let text = existing + (existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n")
            + "# TouchToCode hooks (personal)\n\(line)\n"
        try? text.write(to: exclude, atomically: true, encoding: .utf8)
    }
}
