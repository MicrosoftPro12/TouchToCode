import Foundation

/// JSON view of what the bar would show, for `GET /v1/state` (`ttc doctor`, tests).
public enum StateDump {
    public static func json(_ store: Store, now: Date = Date()) -> Data {
        let pages: [[String: Any]] = store.orderedSources.map { s in
            let p = PageModel.page(s, now: now)
            var d: [String: Any] = [
                "agent": p.key.agent.rawValue,
                "origin": p.key.origin,
                "badge": p.badge.rawValue,
                "title": p.title,
                "activity": p.activity.rawValue,
                "sessions": p.sessionCount,
                "last_seen_s": Int(now.timeIntervalSince(s.lastSeen)),
            ]
            if let v = p.harnessLabel { d["harness"] = v }
            if let v = s.currentSession?.harness?.id { d["harness_id"] = v }
            if let v = p.sessionName { d["session"] = v }
            if let v = p.contextPercent { d["context_pct"] = v }
            if let w = p.fiveHour { d["five_hour"] = window(w) }
            if let w = p.weekly { d["weekly"] = window(w) }
            if let v = p.staleFor { d["stale_s"] = Int(v) }
            return d
        }
        let obj: [String: Any] = ["v": 1, "pages": pages]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    private static func window(_ w: WindowDisplay) -> [String: Any] {
        var d: [String: Any] = ["pct": w.percent, "reset": w.hasReset]
        if let c = w.countdown { d["resets_in"] = c }
        return d
    }
}
