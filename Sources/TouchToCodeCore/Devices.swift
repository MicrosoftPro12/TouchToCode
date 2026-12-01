import Foundation

/// A place the app has seen reports from (one agent in one origin), as remembered across
/// restarts. Stored in config.json as
/// `"devices": [{"agent": "codex", "origin": "devbox", "name": "GPU box", "hidden": false,
///               "lastSeen": 1796000000}]`, in page order.
public struct Device: Equatable, Identifiable, Sendable {
    public let key: SourceKey
    /// Display name instead of the origin ("GPU box" for devbox). Only a label in the app: the
    /// machine still reports as its origin, so remote hooks don't need setting up again.
    public var name: String?
    /// Kept but not shown as a page (its asks still come through).
    public var hidden = false
    public var lastSeen: Date?
    public var id: String { key.agent.rawValue + "/" + key.origin }

    public init(key: SourceKey, name: String? = nil, hidden: Bool = false, lastSeen: Date? = nil) {
        self.key = key
        self.name = name
        self.hidden = hidden
        self.lastSeen = lastSeen
    }

    public var json: [String: Any] {
        var d: [String: Any] = ["agent": key.agent.rawValue, "origin": key.origin, "hidden": hidden]
        if let name { d["name"] = name }
        if let lastSeen { d["lastSeen"] = Int(lastSeen.timeIntervalSince1970) }
        return d
    }

    public init?(json: Any?) {
        guard let d = json as? [String: Any], let a = (d["agent"] as? String).flatMap(Agent.init(rawValue:)),
              let origin = d["origin"] as? String, !origin.isEmpty else { return nil }
        let name = (d["name"] as? String).map { $0.trimmingCharacters(in: .whitespaces) }
        self.init(key: SourceKey(agent: a, origin: origin), name: (name?.isEmpty ?? true) ? nil : name,
                  hidden: d["hidden"] as? Bool ?? false,
                  lastSeen: (d["lastSeen"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
    }
}

/// The remembered devices, in page order.
public struct DeviceList: Equatable, Sendable {
    public private(set) var devices: [Device] = []

    public init(_ devices: [Device] = []) {
        var seen = Set<SourceKey>()
        self.devices = devices.filter { seen.insert($0.key).inserted }
    }

    public init(config: [String: Any]) {
        self.init((config["devices"] as? [Any] ?? []).compactMap(Device.init(json:)))
    }

    public var json: [[String: Any]] { devices.map(\.json) }

    public func device(_ key: SourceKey) -> Device? { devices.first { $0.key == key } }
    public func name(for key: SourceKey) -> String? { device(key)?.name }
    public func isHidden(_ key: SourceKey) -> Bool { device(key)?.hidden ?? false }

    /// Remembers a newly seen device (at the end). Returns true if it was new.
    @discardableResult
    public mutating func saw(_ key: SourceKey, at date: Date) -> Bool {
        guard device(key) == nil else { return false }
        devices.append(Device(key: key, lastSeen: date))
        return true
    }

    public mutating func update(_ key: SourceKey, _ change: (inout Device) -> Void) {
        guard let i = devices.firstIndex(where: { $0.key == key }) else { return }
        change(&devices[i])
    }

    /// Used when saving: last-seen times come from the live sources.
    public mutating func updateLastSeen(_ key: SourceKey, _ date: Date) {
        guard let i = devices.firstIndex(where: { $0.key == key }) else { return }
        devices[i].lastSeen = date
    }

    public mutating func move(_ key: SourceKey, by offset: Int) {
        guard let i = devices.firstIndex(where: { $0.key == key }) else { return }
        let j = min(max(i + offset, 0), devices.count - 1)
        guard i != j else { return }
        let d = devices.remove(at: i)
        devices.insert(d, at: j)
    }

    public mutating func forget(_ key: SourceKey) { devices.removeAll { $0.key == key } }

    /// Sorts keys into page order: remembered devices first, in their order; others after.
    public func sorted(_ keys: [SourceKey]) -> [SourceKey] {
        let rank = Dictionary(uniqueKeysWithValues: devices.enumerated().map { ($1.key, $0) })
        return keys.enumerated().sorted { a, b in
            (rank[a.element] ?? Int.max, a.offset) < (rank[b.element] ?? Int.max, b.offset)
        }.map(\.element)
    }
}
