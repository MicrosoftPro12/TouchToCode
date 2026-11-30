import Foundation

/// Reads and writes ~/.touchtocode/config.json without losing keys it doesn't know about.
public enum ConfigFile {
    /// Applies `updates` to the existing JSON object. A nil value removes the key.
    /// Unknown keys and invalid existing content are handled gracefully: invalid JSON is replaced.
    public static func merged(existing: Data?, updates: [String: Any?]) -> Data {
        var obj = existing.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        for (key, value) in updates {
            if let value { obj[key] = value } else { obj[key] = nil }
        }
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        return data + Data("\n".utf8)
    }

    /// Writes atomically, creating the folder if needed.
    public static func save(_ updates: [String: Any?], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = merged(existing: try? Data(contentsOf: url), updates: updates)
        try data.write(to: url, options: .atomic)
    }

    /// Verbs typed one per line or separated by commas.
    public static func parseVerbs(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
