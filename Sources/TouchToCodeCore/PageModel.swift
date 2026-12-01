import Foundation

/// Presenter-agnostic content of the Touch Bar: the Touch Bar code only renders this,
/// so a later desktop panel or Live Activity can reuse it.
public enum Level: Sendable {
    case normal, warning, critical

    public static func of(_ percent: Double?) -> Level {
        guard let p = percent else { return .normal }
        if p >= 90 { return .critical }
        if p >= 70 { return .warning }
        return .normal
    }
}

public enum OriginBadge: String, Sendable {
    case local = "💻", docker = "🐳", remote = "🌐"
}

public struct WindowDisplay: Sendable {
    public let percent: Double
    public let level: Level
    public let countdown: String?   // "1h12m", "3d", or nil when unknown
    public let hasReset: Bool
}

public struct PageContent: Sendable {
    public let key: SourceKey
    public let badge: OriginBadge
    public let title: String            // "Claude · local"
    public let harnessLabel: String?    // "Terminal", "Desktop"…
    public let sessionName: String?     // project folder
    public let sessionCount: Int
    public let contextPercent: Double?
    public let contextLevel: Level
    public let fiveHour: WindowDisplay?
    public let weekly: WindowDisplay?
    public let activity: Activity
    public let workingSince: Date?      // start of the latest working stretch (keeps the verb stable)
    public let sessionID: String?
    public let permissionMode: String?
    /// When the current session stopped working; nil while it works.
    public let workEndedAt: Date?
    public let staleFor: TimeInterval?  // set when the data is older than the stale threshold
    /// Enhanced display (experimental): shown only when that setting is on.
    public let detail: StatusDetail
}

/// The enhanced display's extra status: the running tool, compaction, subagents, task progress
/// and how long the last turn took. `line(activity:)` is what goes right after the activity.
public struct StatusDetail: Equatable, Sendable {
    public var tool: ToolUse?
    public var compacting = false
    public var subagents = 0
    public var tasks: TaskProgress?
    public var turnDuration: TimeInterval?

    public init(tool: ToolUse? = nil, compacting: Bool = false, subagents: Int = 0,
                tasks: TaskProgress? = nil, turnDuration: TimeInterval? = nil) {
        self.tool = tool; self.compacting = compacting; self.subagents = subagents
        self.tasks = tasks; self.turnDuration = turnDuration
    }

    /// "Running npm test · +2 agents · 3/7 tasks" while working; "for 2m 10s" when idle, so it
    /// reads "Cooked for 2m 10s". nil when there's nothing to add.
    public func line(activity: Activity, maxLength: Int? = nil) -> String? {
        let parts = [primary(activity: activity, maxLength: maxLength)].compactMap { $0 } + counts
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// What it's doing: "Compacting…", the tool ("Running npm test"), or when idle "for 2m 10s".
    /// Past `maxLength` the tool drops its subject: "Editing" rather than a cut-off file name.
    public func primary(activity: Activity, maxLength: Int? = nil) -> String? {
        if compacting { return L("Compacting…") }
        if activity == .working, let tool {
            if let maxLength, tool.label.count > maxLength { return tool.shortLabel }
            return tool.label
        }
        if activity == .idle, let d = turnDuration { return LF("for %@", Format.duration(d)) }
        return nil
    }

    /// "+2 agents", "3/7 tasks" (unfinished lists only).
    public var counts: [String] {
        var c: [String] = []
        if subagents > 0 { c.append(subagents == 1 ? L("+1 agent") : LF("+%d agents", subagents)) }
        if let t = tasks, t.done < t.total { c.append(LF("%d/%d tasks", t.done, t.total)) }
        return c
    }
}

extension ToolUse {
    /// The label without its subject: "Running", "Editing"…
    public var shortLabel: String { L(actionWord) }

    /// The same word in English, for the activity spot, which (like Claude's "Clauding…" and
    /// Codex's "Working") always reads like the agent's own spinner.
    public var actionWord: String {
        switch name {
        case "Bash": return "Running"
        case "Edit", "MultiEdit", "NotebookEdit", "apply_patch": return "Editing"
        case "Write": return "Writing"
        case "Read": return "Reading"
        case "Grep", "Glob": return "Searching"
        case "WebFetch": return "Fetching"
        case "WebSearch", "web_search": return "Searching the web"
        case "Task", "Agent", "spawn_agent": return "Starting an agent"
        case "TodoWrite", "update_plan": return "Updating tasks"
        default: return "Using a tool"
        }
    }

    /// "Running npm test", "Editing Store.swift", "Using github: search"…
    public var label: String {
        let s = subject
        switch name {
        case "Bash": return s.map { LF("Running %@", $0) } ?? L("Running a command")
        case "Edit", "MultiEdit", "NotebookEdit", "apply_patch": return s.map { LF("Editing %@", $0) } ?? L("Editing files")
        case "Write": return s.map { LF("Writing %@", $0) } ?? L("Writing a file")
        case "Read": return s.map { LF("Reading %@", $0) } ?? L("Reading a file")
        case "Grep", "Glob": return s.map { LF("Searching %@", $0) } ?? L("Searching")
        case "WebFetch": return s.map { LF("Fetching %@", $0) } ?? L("Fetching a page")
        case "WebSearch", "web_search": return L("Searching the web")
        case "Task", "Agent", "spawn_agent": return s.map { LF("Starting agent %@", $0) } ?? L("Starting an agent")
        case "TodoWrite", "update_plan": return L("Updating tasks")
        default:
            if name.hasPrefix("mcp__") {
                let parts = name.dropFirst(5).components(separatedBy: "__")
                return LF("Using %@", parts.count >= 2 ? "\(parts[0]): \(parts.dropFirst().joined(separator: "__"))" : name)
            }
            return LF("Using %@", name)
        }
    }
}

public struct OverviewEntry: Sendable {
    public let key: SourceKey
    public let badge: OriginBadge
    public let shortLabel: String       // "C", "X", "X·devbox"
    public let contextPercent: Double?
    public let highestLimit: Double?
    public let level: Level             // worst of context and limits
    public let activity: Activity
}

public struct ControlStripContent: Sendable {
    public let contextPercent: Double?
    public let highestLimit: Double?
    public let level: Level
    public let anyWorking: Bool
    public let anyNeedsInput: Bool
}

public enum PageModel {
    public static var staleAfter: TimeInterval = 15 * 60

    public static func localHostNames() -> Set<String> {
        var names: Set<String> = ["local", "localhost"]
        let host = ProcessInfo.processInfo.hostName.lowercased()
        names.insert(host)
        if let short = host.split(separator: ".").first { names.insert(String(short)) }
        return names
    }

    public static func badge(for source: SourceState, localNames: Set<String>) -> OriginBadge {
        if let h = source.currentSession?.harness {
            if h.inContainer { return .docker }
            if h.overSSH { return .remote }
        }
        return localNames.contains(source.key.origin.lowercased()) ? .local : .remote
    }

    public static func page(_ source: SourceState, now: Date = Date(),
                            localNames: Set<String> = localHostNames()) -> PageContent {
        let badge = badge(for: source, localNames: localNames)
        let originText = source.displayName ?? (badge == .local ? L("local") : source.key.origin)
        let session = source.currentSession
        let age = now.timeIntervalSince(source.lastSeen)
        return PageContent(
            key: source.key,
            badge: badge,
            title: "\(source.key.agent.displayName) · \(originText)",
            harnessLabel: session?.harness?.label,
            sessionName: session?.shortName,
            sessionCount: source.sessions.count,
            contextPercent: session?.contextPercent,
            contextLevel: Level.of(session?.contextPercent),
            fiveHour: source.fiveHour.map { display($0, now: now) },
            weekly: source.weekly.map { display($0, now: now) },
            activity: session?.activity ?? .idle,
            // With no session left, the last one that worked still names the verb ("Worked").
            workingSince: session?.workingSince ?? (session == nil ? source.lastEnded?.workingSince : nil),
            sessionID: session?.id ?? source.lastEnded?.id,
            permissionMode: session?.permissionMode,
            workEndedAt: session?.workEndedAt,
            staleFor: age >= staleAfter ? age : nil,
            detail: detail(session, now: now)
        )
    }

    static func detail(_ s: SessionState?, now: Date) -> StatusDetail {
        guard let s else { return StatusDetail() }
        var d = StatusDetail(tool: s.tool, compacting: s.compacting, tasks: s.tasks)
        d.subagents = s.subagents.values.filter { now.timeIntervalSince($0) < 10 * 60 }.count
        if let since = s.workingSince, let ended = s.workEndedAt, ended > since { d.turnDuration = ended.timeIntervalSince(since) }
        return d
    }

    public static func overview(_ sources: [SourceState], now: Date = Date(),
                                localNames: Set<String> = localHostNames()) -> [OverviewEntry] {
        sources.map { s in
            let badge = badge(for: s, localNames: localNames)
            let letter = s.key.agent == .claude ? "C" : "X"
            let label = s.displayName.map { "\(letter)·\($0)" } ?? (badge == .local ? letter : "\(letter)·\(s.key.origin)")
            let ctx = s.currentSession?.contextPercent
            let lim = highestLimit(s, now: now)
            return OverviewEntry(key: s.key, badge: badge, shortLabel: label,
                                 contextPercent: ctx, highestLimit: lim,
                                 level: worst(Level.of(ctx), Level.of(lim)),
                                 activity: s.currentSession?.activity ?? .idle)
        }
    }

    public static func controlStrip(_ sources: [SourceState], now: Date = Date()) -> ControlStripContent {
        let sessions = sources.flatMap { $0.sessions.values }
        let latest = sessions.max { $0.lastSeen < $1.lastSeen }
        let highest = sources.compactMap { highestLimit($0, now: now) }.max()
        return ControlStripContent(
            contextPercent: latest?.contextPercent,
            highestLimit: highest,
            level: worst(Level.of(latest?.contextPercent), Level.of(highest)),
            anyWorking: sessions.contains { $0.activity == .working },
            anyNeedsInput: sessions.contains { $0.activity == .needsInput }
        )
    }

    static func highestLimit(_ s: SourceState, now: Date) -> Double? {
        [s.fiveHour, s.weekly].compactMap { $0?.effectivePercent(now: now) }.max()
    }

    static func display(_ w: LimitWindow, now: Date) -> WindowDisplay {
        let pct = w.effectivePercent(now: now)
        return WindowDisplay(percent: pct, level: Level.of(pct),
                             countdown: w.resetsAt.flatMap { Format.countdown(until: $0, now: now) },
                             hasReset: w.hasReset(now: now))
    }

    static func worst(_ a: Level, _ b: Level) -> Level {
        func rank(_ l: Level) -> Int { l == .critical ? 2 : (l == .warning ? 1 : 0) }
        return rank(a) >= rank(b) ? a : b
    }
}

public enum Format {
    /// "45m", "1h12m", "3d" (days only once more than 24h remain). nil if already passed.
    public static func countdown(until date: Date, now: Date) -> String? {
        let secs = Int(date.timeIntervalSince(now))
        guard secs > 0 else { return nil }
        let mins = secs / 60, hours = mins / 60, days = hours / 24
        if days >= 1 { return "\(days)d" }
        if hours >= 1 { return mins % 60 == 0 ? "\(hours)h" : "\(hours)h\(mins % 60)m" }
        return "\(max(mins, 1))m"
    }

    /// "1", "1.5": seconds without a needless ".0".
    public static func seconds(_ s: Double) -> String {
        s == s.rounded() ? String(Int(s)) : String(format: "%.1f", s)
    }

    /// "45s", "2m 10s", "1h 3m".
    public static func duration(_ secs: TimeInterval) -> String {
        let t = max(0, Int(secs.rounded()))
        if t < 60 { return "\(t)s" }
        if t < 3600 { return t % 60 == 0 ? "\(t / 60)m" : "\(t / 60)m \(t % 60)s" }
        return (t / 60) % 60 == 0 ? "\(t / 3600)h" : "\(t / 3600)h \((t / 60) % 60)m"
    }

    public static func percent(_ p: Double?) -> String {
        guard let p else { return "–" }
        return "\(Int(p.rounded()))%"
    }

    /// Five-cell bar like "▰▰▰▱▱".
    public static func bar(_ p: Double?, cells: Int = 5) -> String {
        guard let p else { return String(repeating: "▱", count: cells) }
        let filled = min(cells, max(0, Int((p / 100 * Double(cells)).rounded())))
        return String(repeating: "▰", count: filled) + String(repeating: "▱", count: cells - filled)
    }

    public static func age(_ secs: TimeInterval) -> String {
        let m = Int(secs / 60)
        if m < 60 { return LF("%dm ago", m) }
        if m < 60 * 24 { return LF("%dh ago", m / 60) }
        return LF("%dd ago", m / 60 / 24)
    }
}

/// How each tool states its own numbers, so a page matches what its terminal shows:
/// Claude Code shows how much is used, Codex shows how much is left.
/// Colors always follow usage, so amber and red mean the same thing on every page.
public enum UsageConvention: Sendable {
    case used, left

    public static func of(_ agent: Agent) -> UsageConvention { agent == .codex ? .left : .used }

    /// The number to display, from a used percentage.
    public func shown(_ usedPercent: Double?) -> Double? {
        guard let p = usedPercent else { return nil }
        return self == .left ? max(0, 100 - p) : p
    }
}

/// The `usageDisplay` setting in ~/.touchtocode/config.json.
///   "agent"     — each tool's own way (default): Claude used, Codex left
///   "remaining" — everything as what's left
///   "used"      — everything as what's used
/// Colors don't change with it: red is always "nearly out" (low remaining = high used).
public enum UsageDisplay: String, Sendable {
    case agent, remaining, used

    public init(setting: Any?) {
        self = (setting as? String).flatMap { UsageDisplay(rawValue: $0.lowercased()) } ?? .agent
    }

    public func convention(for agent: Agent) -> UsageConvention {
        switch self {
        case .agent: return .of(agent)
        case .remaining: return .left
        case .used: return .used
        }
    }

    /// The Control Strip mixes sources, so "agent" shows used there.
    public var controlStripConvention: UsageConvention { self == .remaining ? .left : .used }
}

/// When a value turns yellow (warning) or red (critical). Always judged from the used percentage.
///   claude    — Claude Code's own: yellow from 75% used, red from 90% used
///   codex     — Codex's own: red below 15% left (15% itself is yellow, the last warning)
///   remaining — yellow at 20% left or less, red at 10% left or less
public enum LevelRule: Sendable {
    case claude, codex, remaining

    public func level(used: Double?) -> Level {
        guard let u = used else { return .normal }
        let left = 100 - u
        switch self {
        case .claude: return u >= 90 ? .critical : (u >= 75 ? .warning : .normal)
        case .codex:
            // Judged on the whole number shown, so "15% left" is yellow and "14% left" red.
            let shown = left.rounded()
            return shown < 15 ? .critical : (shown == 15 ? .warning : .normal)
        case .remaining: return left <= 10 ? .critical : (left <= 20 ? .warning : .normal)
        }
    }
}

extension UsageDisplay {
    /// "agent": each tool's own rule. "remaining": the remaining rule. "used": Claude's rule.
    public func levelRule(for agent: Agent) -> LevelRule {
        switch self {
        case .agent: return agent == .codex ? .codex : .claude
        case .remaining: return .remaining
        case .used: return .claude
        }
    }

    /// The Control Strip mixes sources; it uses the rule that matches how it shows numbers.
    public var controlStripRule: LevelRule { self == .remaining ? .remaining : .claude }
}

/// Claude Code's prompt cache: kept for a while after the last request (1 hour with a Claude
/// account, 5 minutes with an API key). Resuming before it expires is cheaper and faster.
public enum CacheCountdown {
    public static let defaultTTL: TimeInterval = 60 * 60

    public enum State: Equatable, Sendable {
        case warm(remaining: TimeInterval)
        case cold
    }

    /// nil while working (or before the first turn ends): nothing to count down.
    public static func state(workEndedAt: Date?, ttl: TimeInterval, now: Date) -> State? {
        guard let ended = workEndedAt, ttl > 0 else { return nil }
        let left = ended.addingTimeInterval(ttl).timeIntervalSince(now)
        return left > 0 ? .warm(remaining: left) : .cold
    }
}
