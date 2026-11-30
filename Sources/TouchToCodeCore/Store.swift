import Foundation

/// All sources and sessions. Not thread-safe: use it from one thread (the app uses main).
public final class Store {
    public struct Settings {
        public var sessionIdleTimeout: TimeInterval = 30 * 60
        public var sourceHideAfter: TimeInterval = 24 * 60 * 60
        public init() {}
    }

    public private(set) var sources: [SourceKey: SourceState] = [:]
    /// Page order: sources in the order they first appeared.
    public private(set) var order: [SourceKey] = []
    public var settings = Settings()
    public var onChange: (() -> Void)?

    public init() {}

    public var orderedSources: [SourceState] {
        order.compactMap { sources[$0] }
    }

    public func apply(_ env: Envelope, now: Date = Date()) {
        apply(Parser.update(from: env), key: SourceKey(agent: env.agent, origin: env.origin), now: now)
    }

    public func apply(_ u: Update, key: SourceKey, now: Date = Date()) {
        var source = sources[key] ?? SourceState(key: key, now: now)
        if sources[key] == nil { order.append(key) }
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
                source.sessions[id] = s
            }
        }
        sources[key] = source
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
