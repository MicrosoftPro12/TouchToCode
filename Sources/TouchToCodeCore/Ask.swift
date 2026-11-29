import Foundation

/// A permission prompt forwarded from a `PermissionRequest` hook (Claude Code or Codex), to be
/// answered on the Touch Bar. Both tools accept the same answer:
/// `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"|"deny"}}}`.
public struct AskRequest: Sendable {
    public enum Kind: Sendable { case tool, plan }

    public let id: String
    public let key: SourceKey
    public let sessionID: String?
    public let toolName: String
    public let kind: Kind
    /// What is being approved, shortened for the bar: a command, a file path, a plan's first line.
    public let summary: String
    /// How long the hook waits before giving the question back to the terminal.
    public let timeout: TimeInterval
    public let receivedAt: Date
}

/// The answer sent back to the hook. `terminal` means "no answer": the tool shows its own prompt.
public enum AskDecision: String, Sendable {
    case allow, deny, terminal

    /// Body of the `/v1/ask` response; the collector turns it into the hook's output.
    public func responseJSON(kind: AskRequest.Kind) -> String {
        switch self {
        case .allow: return #"{"decision":"allow"}"#
        case .deny:
            let message = kind == .plan ? "Keep planning. Answered on the Touch Bar." : "Denied on the Touch Bar."
            return #"{"decision":"deny","message":"\#(message)"}"#
        case .terminal: return #"{"decision":"ask"}"#
        }
    }
}

public enum AskParser {
    public static let defaultTimeout: TimeInterval = 20
    public static let maxSummary = 160

    public static func request(from env: Envelope, id: String = UUID().uuidString, now: Date = Date()) -> AskRequest {
        let p = env.payload
        let tool = JSON.string(p["tool_name"]) ?? "Tool"
        let input = p["tool_input"]
        let isPlan = tool == "ExitPlanMode"
        let timeout = JSON.double(env.extra["timeout"]).map { min(max($0, 3), 120) } ?? defaultTimeout
        return AskRequest(
            id: id,
            key: SourceKey(agent: env.agent, origin: env.origin),
            sessionID: env.session ?? JSON.string(p["session_id"]),
            toolName: tool,
            kind: isPlan ? .plan : .tool,
            summary: summary(tool: tool, input: input),
            timeout: timeout,
            receivedAt: now
        )
    }

    /// "git push --force", "Edit Sources/App.swift", "Add OAuth login…" (plan), or the tool name.
    public static func summary(tool: String, input: Any?) -> String {
        let d = input as? [String: Any] ?? [:]
        let text: String
        if tool == "ExitPlanMode", let plan = JSON.string(d["plan"]) {
            text = firstLine(plan)
        } else if let cmd = JSON.string(d["command"]) {
            text = cmd
        } else if let parts = d["command"] as? [Any] {
            text = parts.compactMap { $0 as? String }.joined(separator: " ")    // Codex: argv array
        } else if let path = JSON.string(d["file_path"]) ?? JSON.string(d["path"]) {
            text = "\(tool) \((path as NSString).lastPathComponent)"
        } else if let url = JSON.string(d["url"]) {
            text = "\(tool) \(url)"
        } else {
            text = tool
        }
        return shorten(text)
    }

    static func firstLine(_ s: String) -> String {
        let line = s.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.drop { $0 == "#" || $0 == " " || $0 == "-" || $0 == "*" }.description
    }

    static func shorten(_ s: String) -> String {
        let flat = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > maxSummary ? String(flat.prefix(maxSummary - 1)) + "…" : flat
    }
}
