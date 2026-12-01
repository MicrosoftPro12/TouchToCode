import Foundation

/// All sources and sessions. Not thread-safe: use it from one thread (the app uses main).
public final class Store {
    public struct Settings {
        public var sessionIdleTimeout: TimeInterval = 30 * 60
        public var sourceHideAfter: TimeInterval = 24 * 60 * 60
        /// A subagent nothing was heard from for this long counts as gone (a missed SubagentStop).
        public var subagentTimeout: TimeInterval = 10 * 60
        public init() {}
    }

    public private(set) var sources: [SourceKey: SourceState] = [:]
    /// Page order: sources in the order they first appeared.
    public private(set) var order: [SourceKey] = []
    public var settings = Settings()
    public var onChange: (() -> Void)?
    /// A device was seen for the first time (the app saves the list).
    public var onNewDevice: (() -> Void)?

    /// Remembered devices: page order, display names, hidden ones (Settings ▸ Devices).
    public var devices = DeviceList() {
        didSet { syncNames(); onChange?() }
    }

    public init() {}

    /// Shown sources in page order: the remembered order, hidden devices left out.
    public var orderedSources: [SourceState] {
        devices.sorted(order).filter { !devices.isHidden($0) }.compactMap { sources[$0] }
    }

    /// The keys pages step through, in order.
    public var pageOrder: [SourceKey] { orderedSources.map(\.key) }

    /// The device list to save, with last-seen times from the live sources.
    public var devicesForSaving: DeviceList {
        var d = devices
        for (k, s) in sources { d.updateLastSeen(k, s.lastSeen) }
        return d
    }

    private func syncNames() {
        for k in sources.keys { sources[k]?.displayName = devices.name(for: k) }
    }

    public func apply(_ env: Envelope, now: Date = Date()) {
        apply(Parser.update(from: env), key: SourceKey(agent: env.agent, origin: env.origin), now: now)
    }

    public func apply(_ u: Update, key: SourceKey, now: Date = Date()) {
        var source = sources[key] ?? SourceState(key: key, now: now)
        if sources[key] == nil {
            order.append(key)
            if devices.saw(key, at: now) { onNewDevice?() }
            source.displayName = devices.name(for: key)
        }
        source.lastSeen = now

        // Limits belong to the source. The newest report wins.
        if u.fiveHour != nil || u.weekly != nil {
            if let w = u.fiveHour { source.fiveHour = w }
            if let w = u.weekly { source.weekly = w }
            source.limitsUpdatedAt = now
        }

        if let id = u.sessionID {
            if u.endsSession {
                if let since = source.sessions[id]?.workingSince {
                    source.lastEnded = EndedSession(id: id, workingSince: since)
                }
                source.sessions[id] = nil
                if source.pinnedSessionID == id { source.pinnedSessionID = nil }
            } else {
                var s = source.sessions[id] ?? SessionState(id: id, now: now)
                s.lastSeen = now
                if let v = u.cwd { s.cwd = v }
                if let v = u.model { s.model = v }
                if let v = u.permissionMode { s.permissionMode = v }
                if let v = u.contextPercent { s.contextPercent = v }
                if let v = u.contextWindow { s.contextWindow = v }
                if let v = u.harness, v.id.hasSuffix(".unknown") == false || s.harness == nil { s.harness = v }
                if let a = u.activity, a != s.activity {
                    // A new stretch (and verb) starts only from idle; coming back from
                    // "needs input" continues the same one.
                    if a == .working, s.activity == .idle || s.workingSince == nil { s.workingSince = now }
                    if s.activity == .working, a != .working { s.workEndedAt = now }   // turn ended or paused
                    if a == .working { s.workEndedAt = nil }
                    s.activity = a
                    s.activitySince = now
                }
                if let ev = u.hookEvent { applyDetail(ev, u, to: &s, now: now) }
                source.sessions[id] = s
            }
        }
        sources[key] = source
        onChange?()
    }

    /// Enhanced display state. Subagent hooks carry the main session's id plus their own agent id:
    /// they keep that subagent alive but never replace the main agent's tool.
    private func applyDetail(_ ev: String, _ u: Update, to s: inout SessionState, now: Date) {
        if let a = u.agentID {
            if ev == "SubagentStop" { s.subagents[a] = nil } else { s.subagents[a] = now }
        }
        s.subagents = s.subagents.filter { now.timeIntervalSince($0.value) < settings.subagentTimeout }
        guard u.agentID == nil || ev == "PreCompact" || ev == "PostCompact" else { return }
        switch ev {
        case "PreToolUse":
            s.tool = u.tool
            s.compacting = false
            if let t = u.tasks { s.tasks = t }
        case "PostToolUse":
            s.tool = nil
        case "PreCompact":
            if u.agentID == nil { s.compacting = true }
        case "PostCompact":
            if u.agentID == nil { s.compacting = false }
        case "UserPromptSubmit", "Stop", "Interrupt":
            s.tool = nil
            s.compacting = false
        case "SessionStart":
            s.tool = nil
            s.compacting = false
            s.subagents = [:]
            s.tasks = nil
        default:
            break
        }
    }

    /// Drops a source until it reports again (Settings ▸ Devices ▸ Forget).
    public func forget(_ key: SourceKey) {
        sources[key] = nil
        order.removeAll { $0 == key }
        onChange?()
    }

    /// Drops idle sessions and long-silent sources. Call it periodically.
    public func prune(now: Date = Date()) {
        var changed = false
        for (key, var source) in sources {
            let before = source.sessions.count
            source.sessions = source.sessions.filter { now.timeIntervalSince($0.value.lastSeen) < settings.sessionIdleTimeout }
            if source.sessions.count != before { changed = true }
            if let pin = source.pinnedSessionID, source.sessions[pin] == nil { source.pinnedSessionID = nil }
            if now.timeIntervalSince(source.lastSeen) >= settings.sourceHideAfter {
                sources[key] = nil
                order.removeAll { $0 == key }
                changed = true
            } else {
                sources[key] = source
            }
        }
        if changed { onChange?() }
    }

    /// Moves the page to the next session of that source (wraps around).
    public func cycleSession(for key: SourceKey) {
        guard var source = sources[key] else { return }
        let ids = source.sessionsByRecency.map(\.id)
        guard ids.count > 1 else { return }
        let current = source.currentSession?.id
        let idx = current.flatMap { ids.firstIndex(of: $0) } ?? 0
        source.pinnedSessionID = ids[(idx + 1) % ids.count]
        sources[key] = source
        onChange?()
    }
}
