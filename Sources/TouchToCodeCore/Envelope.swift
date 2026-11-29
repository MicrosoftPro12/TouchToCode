import Foundation

/// What a collector sends: `{"v":1,"kind":"report"|"status","agent":…,"origin":…,"ts":…,
/// "session":…?, "harness":{…}, "payload":<raw tool JSON>}`.
public struct Envelope {
    public enum Kind: String { case report, status, ask }

    public let version: Int
    public let kind: Kind
    public let agent: Agent
    public let origin: String
    public let timestamp: Date?
    public let session: String?
    public let harness: [String: Any]
    public let payload: [String: Any]
    /// The whole envelope object, for fields only some kinds use (e.g. an ask's `timeout`).
    public let extra: [String: Any]

    public enum DecodeError: Error, Equatable {
        case notJSONObject
        case unsupportedVersion(Int)
        case missingField(String)
        case unknownAgent(String)
        case unknownKind(String)
    }

    public static func decode(_ data: Data) throws -> Envelope {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DecodeError.notJSONObject
        }
        let version = JSON.int(obj["v"]) ?? 1
        guard version == 1 else { throw DecodeError.unsupportedVersion(version) }

        guard let kindRaw = obj["kind"] as? String else { throw DecodeError.missingField("kind") }
        guard let kind = Kind(rawValue: kindRaw) else { throw DecodeError.unknownKind(kindRaw) }
        guard let agentRaw = obj["agent"] as? String else { throw DecodeError.missingField("agent") }
        guard let agent = Agent(rawValue: agentRaw) else { throw DecodeError.unknownAgent(agentRaw) }

        let origin = (obj["origin"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        let ts = JSON.double(obj["ts"]).map { Date(timeIntervalSince1970: $0) }
        let session = (obj["session"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let harness = obj["harness"] as? [String: Any] ?? [:]
        let payload = obj["payload"] as? [String: Any] ?? [:]

        return Envelope(version: version, kind: kind, agent: agent, origin: origin,
                        timestamp: ts, session: session, harness: harness, payload: payload, extra: obj)
    }
}

/// Small helpers for loosely typed JSON. Every field is optional and never throws.
enum JSON {
    static func double(_ v: Any?) -> Double? {
        switch v {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    static func int(_ v: Any?) -> Int? {
        double(v).map { Int($0) }
    }

    static func dict(_ v: Any?) -> [String: Any]? { v as? [String: Any] }

    static func string(_ v: Any?) -> String? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        return s
    }

    static func bool(_ v: Any?) -> Bool {
        switch v {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String: return s == "1" || s.lowercased() == "true"
        default: return false
        }
    }

    /// Epoch seconds (number or numeric string) or an ISO 8601 string.
    static func date(_ v: Any?) -> Date? {
        if let d = double(v) {
            // Treat very large values as milliseconds.
            return Date(timeIntervalSince1970: d > 10_000_000_000 ? d / 1000 : d)
        }
        if let s = v as? String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        }
        return nil
    }
}
