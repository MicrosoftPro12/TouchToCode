import Foundation

public enum Agent: String, CaseIterable, Sendable {
    case claude, codex

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }
}

/// One page on the Touch Bar: a tool running in one place.
public struct SourceKey: Hashable, Sendable {
    public let agent: Agent
    public let origin: String

    public init(agent: Agent, origin: String) {
        self.agent = agent
        self.origin = origin
    }
}

/// A usage-limit window (5-hour or weekly).
public struct LimitWindow: Equatable, Sendable {
    public var usedPercent: Double
    public var resetsAt: Date?

    public init(usedPercent: Double, resetsAt: Date?) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }

    /// Once the reset time has passed, the window is empty even if no new report arrived.
    public func effectivePercent(now: Date) -> Double {
        if let resetsAt, now >= resetsAt { return 0 }
        return usedPercent
    }

    public func hasReset(now: Date) -> Bool {
        guard let resetsAt else { return false }
        return now >= resetsAt
    }
}

public enum Activity: String, Sendable {
    case idle, working, needsInput
}

/// Where and how a session runs, built only from allow-listed collector fields.
public struct Harness: Equatable, Sendable {
    public var id: String          // e.g. "claude.cli", "codex.desktop", "claude.unknown"
    public var label: String       // e.g. "Terminal", "Desktop", "VS Code"
    public var inContainer: Bool
    public var overSSH: Bool
    /// The app hosting the session: `__CFBundleIdentifier`, else from `TERM_PROGRAM`.
    public var terminalBundleID: String?

    public init(id: String, label: String, inContainer: Bool = false, overSSH: Bool = false,
                terminalBundleID: String? = nil) {
        self.id = id
        self.label = label
        self.inContainer = inContainer
        self.overSSH = overSSH
        self.terminalBundleID = terminalBundleID
    }
}

public struct SessionState: Sendable {
    public let id: String
    public var cwd: String?
    public var model: String?
    public var contextPercent: Double?
    public var contextWindow: Int?
    public var harness: Harness?
    /// As reported by the latest hook: default, acceptEdits, plan, auto, dontAsk, bypassPermissions…
    public var permissionMode: String?
    public var activity: Activity = .idle
    public var activitySince: Date
    /// Start of the latest working stretch. Picks the verb, which stays for the idle label after.
    public var workingSince: Date?
    /// When the session last stopped working (its last request). Starts the cache countdown.
    public var workEndedAt: Date?
    public var lastSeen: Date
    /// Enhanced display: the main agent's running tool, live subagents (id → last heard),
    /// compaction in progress, and the latest task list's progress.
    public var tool: ToolUse?
    public var subagents: [String: Date] = [:]
    public var compacting = false
    public var tasks: TaskProgress?

    public init(id: String, now: Date) {
        self.id = id
        self.activitySince = now
        self.lastSeen = now
    }

    /// Short name for the session: the last path component of its working directory.
    public var shortName: String {
        guard let cwd, !cwd.isEmpty else { return String(id.prefix(6)) }
        return (cwd as NSString).lastPathComponent
    }
}

/// A tool call as the collector reports it: the tool's name and a short subject
/// ("npm test", "Store.swift", "github.com"), never the whole input.
public struct ToolUse: Equatable, Sendable {
    public let name: String
    public let subject: String?
    public init(name: String, subject: String?) { self.name = name; self.subject = subject }
}

public struct TaskProgress: Equatable, Sendable {
    public let done: Int
    public let total: Int
    public init(done: Int, total: Int) { self.done = done; self.total = total }
}

public struct EndedSession: Equatable, Sendable {
    public let id: String
    public let workingSince: Date
}

public struct SourceState: Sendable {
    public let key: SourceKey
    public var sessions: [String: SessionState] = [:]
    public var fiveHour: LimitWindow?
    public var weekly: LimitWindow?
    public var limitsUpdatedAt: Date?
    public var lastSeen: Date
    /// The session the page shows. Defaults to the most recently active one.
    public var pinnedSessionID: String?
    /// The last session that ended after working, so the page can still say "Worked".
    public var lastEnded: EndedSession?
    /// Display name from Settings ▸ Devices, shown instead of the origin.
    public var displayName: String?

    public init(key: SourceKey, now: Date) {
        self.key = key
        self.lastSeen = now
    }

    public var sessionsByRecency: [SessionState] {
        sessions.values.sorted { $0.lastSeen > $1.lastSeen }
    }

    public var currentSession: SessionState? {
        if let pinnedSessionID, let s = sessions[pinnedSessionID] { return s }
        return sessionsByRecency.first
    }
}
