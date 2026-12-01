import Foundation

/// What one envelope tells us, independent of which tool sent it.
public struct Update {
    public var sessionID: String?
    public var cwd: String?
    public var model: String?
    public var contextPercent: Double?
    public var contextWindow: Int?
    public var fiveHour: LimitWindow?
    public var weekly: LimitWindow?
    public var activity: Activity?
    public var permissionMode: String?
    public var endsSession = false
    public var harness: Harness?
    /// Enhanced display (collector's --enhanced): the hook event and what it was about.
    public var hookEvent: String?
    public var tool: ToolUse?
    /// Set when the event comes from a subagent (its hooks carry the main session's id).
    public var agentID: String?
    public var tasks: TaskProgress?

    public init() {}
}

public enum Parser {
    public static func update(from env: Envelope) -> Update {
        var u: Update
        switch (env.agent, env.kind) {
        case (.claude, .report): u = claudeStatusLine(env.payload)
        case (.claude, .status), (.claude, .ask): u = hookEvent(env.payload, agent: .claude)
        case (.codex, .report): u = codexTokenCount(env.payload)
        case (.codex, .status), (.codex, .ask): u = hookEvent(env.payload, agent: .codex)
        }
        if let s = env.session { u.sessionID = s }
        u.harness = HarnessDetector.detect(agent: env.agent, fields: env.harness)
        return u
    }

    // MARK: Claude Code status line JSON

    /// Fields seen in Claude Code 2.1.332: `session_id`, `cwd` / `workspace.current_dir`,
    /// `model.display_name`, `context_window.{used_percentage,context_window_size}`,
    /// `rate_limits.{five_hour,seven_day}.{used_percentage,resets_at}`.
    static func claudeStatusLine(_ p: [String: Any]) -> Update {
        var u = Update()
        u.sessionID = JSON.string(p["session_id"])
        u.cwd = JSON.string(JSON.dict(p["workspace"])?["current_dir"]) ?? JSON.string(p["cwd"])
        let model = JSON.dict(p["model"])
        u.model = JSON.string(model?["display_name"]) ?? JSON.string(model?["id"])

        if let cw = JSON.dict(p["context_window"]) {
            u.contextWindow = JSON.int(cw["context_window_size"])
            if let used = JSON.double(cw["used_percentage"]) {
                u.contextPercent = used
            } else if let remaining = JSON.double(cw["remaining_percentage"]) {
                u.contextPercent = 100 - remaining
            }
        }
        if let rl = JSON.dict(p["rate_limits"]) {
            u.fiveHour = claudeWindow(rl["five_hour"])
            u.weekly = claudeWindow(rl["seven_day"])
        }
        return u
    }

    private static func claudeWindow(_ v: Any?) -> LimitWindow? {
        guard let w = JSON.dict(v),
              let pct = JSON.double(w["used_percentage"]) ?? JSON.double(w["utilization"]) else { return nil }
        return LimitWindow(usedPercent: pct, resetsAt: JSON.date(w["resets_at"]))
    }

    // MARK: Codex rollout `token_count` line

    /// The collector sends a whole rollout line: `{"type":"event_msg","payload":{"type":
    /// "token_count","info":{…},"rate_limits":{…}}}`. A bare inner payload is accepted too.
    static func codexTokenCount(_ line: [String: Any]) -> Update {
        var u = Update()
        let p = (JSON.dict(line["payload"]).flatMap { $0["type"] as? String == "token_count" ? $0 : nil }) ?? line

        if let info = JSON.dict(p["info"]) {
            let window = JSON.int(info["model_context_window"])
            u.contextWindow = window
            if let window, let last = JSON.dict(info["last_token_usage"]),
               let total = JSON.int(last["total_tokens"]) {
                u.contextPercent = codexContextUsedPercent(tokens: total, window: window)
            }
        }
        if let rl = JSON.dict(p["rate_limits"]) {
            u.fiveHour = codexWindow(rl["primary"])
            u.weekly = codexWindow(rl["secondary"])
        }
        return u
    }

    /// Matches Codex's own "% left" (codex-rs/protocol `percent_of_context_window_remaining`):
    /// a fixed 12,000-token baseline is subtracted from both the usage and the window.
    public static func codexContextUsedPercent(tokens: Int, window: Int) -> Double {
        let baseline = 12_000
        guard window > baseline else { return 100 }
        let effective = Double(window - baseline)
        let used = Double(max(tokens - baseline, 0))
        let remaining = max(effective - used, 0)
        return 100 - (remaining / effective * 100).rounded()
    }

    private static func codexWindow(_ v: Any?) -> LimitWindow? {
        guard let w = JSON.dict(v), let pct = JSON.double(w["used_percent"]) else { return nil }
        var resets = JSON.date(w["resets_at"])
        if resets == nil, let secs = JSON.double(w["resets_in_seconds"]) {
            resets = Date().addingTimeInterval(secs)
        }
        return LimitWindow(usedPercent: pct, resetsAt: resets)
    }

    // MARK: Hook events (same shape in Claude Code and Codex)

    static func hookEvent(_ p: [String: Any], agent: Agent) -> Update {
        var u = Update()
        u.sessionID = JSON.string(p["session_id"])
        u.cwd = JSON.string(p["cwd"])
        u.model = JSON.string(p["model"])
        u.permissionMode = JSON.string(p["permission_mode"])
        u.hookEvent = JSON.string(p["hook_event_name"])
        if let id = JSON.string(p["agent_id"]), !id.isEmpty { u.agentID = id }
        if let name = JSON.string(p["tool"]), !name.isEmpty {
            u.tool = ToolUse(name: name, subject: JSON.string(p["subject"]).flatMap { $0.isEmpty ? nil : $0 })
        }
        if let total = JSON.int(p["tasks_total"]), total > 0 {
            u.tasks = TaskProgress(done: min(JSON.int(p["tasks_done"]) ?? 0, total), total: total)
        }
        switch u.hookEvent {
        case "UserPromptSubmit", "PostToolUse", "PreToolUse":
            u.activity = .working
        case "Stop", "Interrupt", "SessionStart":
            u.activity = .idle
        case "PermissionRequest":
            u.activity = .needsInput
        case "Notification":
            // Only a permission prompt or a question dialog means "Asking". Claude also notifies
            // when it has been idle for a while ("idle_prompt"), which changes nothing.
            switch JSON.string(p["notification_type"]) {
            case "permission_prompt", "elicitation_dialog": u.activity = .needsInput
            default: break
            }
        case "SessionEnd":
            u.endsSession = true
        default:
            break
        }
        return u
    }
}

/// Maps allow-listed collector fields to a harness. See dev-docs/harness.md.
public enum HarnessDetector {
    public static func detect(agent: Agent, fields f: [String: Any]) -> Harness {
        let container = JSON.bool(f["container"])
        let ssh = JSON.bool(f["ssh"])
        let (id, label): (String, String)

        switch agent {
        case .claude:
            let entry = JSON.string(f["entrypoint"])
            switch entry {
            case "cli": (id, label) = ("claude.cli", termLabel(JSON.string(f["term"])) ?? "CLI")
            case "claude-desktop": (id, label) = ("claude.desktop", "Desktop")
            case "claude-vscode": (id, label) = ("claude.vscode", "VS Code")
            case "remote": (id, label) = ("claude.remote", "Remote")
            case let e? where e.hasPrefix("sdk"): (id, label) = ("claude.sdk", "SDK")
            case let e?: (id, label) = ("claude.unknown", e)
            case nil:
                // No entrypoint: most likely a plain terminal session.
                if let t = termLabel(JSON.string(f["term"])) { (id, label) = ("claude.cli", t) }
                else { (id, label) = ("claude.unknown", "?") }
            }
        case .codex:
            let originator = JSON.string(f["originator"])
            let source = JSON.string(f["source"])
            switch (originator, source) {
            case ("Codex Desktop"?, _): (id, label) = ("codex.desktop", "Desktop")
            case ("codex_vscode"?, _), (_, "vscode"?): (id, label) = ("codex.ide", "IDE")
            case (_, "exec"?): (id, label) = ("codex.exec", "exec")
            case ("codex_cli_rs"?, _), (_, "cli"?): (id, label) = ("codex.cli", termLabel(JSON.string(f["term"])) ?? "CLI")
            case let (o?, _): (id, label) = ("codex.unknown", o)
            default: (id, label) = ("codex.unknown", "?")
            }
        }
        let bundle = JSON.string(f["host_app"]) ?? TerminalApps.bundleID(termProgram: JSON.string(f["term"]))
        return Harness(id: id, label: label, inContainer: container, overSSH: ssh, terminalBundleID: bundle)
    }

    static func termLabel(_ term: String?) -> String? {
        switch term {
        case "Apple_Terminal": return "Terminal"
        case "iTerm.app": return "iTerm"
        case "vscode": return "VS Code"
        case "ghostty": return "Ghostty"
        case "WezTerm": return "WezTerm"
        case "WarpTerminal": return "Warp"
        case let t?: return t
        case nil: return nil
        }
    }
}
