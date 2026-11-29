import Foundation

/// Claude Code's working indicator: the starburst glyph, its orange right-to-left sweep, and a
/// verb picked once per working stretch ("✻ Clauding…").
public enum ClaudeIndicator {
    // MARK: Starburst

    /// Played forward then backward; the endpoints repeat on purpose.
    public static let frames = ["·", "✢", "✳", "✶", "✻", "✽", "✽", "✻", "✶", "✳", "✢", "·"]
    public static let frameMs = 120.0
    public static let restingGlyph = "✻"

    public static func glyph(elapsed: TimeInterval) -> String {
        frames[Int(elapsed * 1000 / frameMs) % frames.count]
    }

    // MARK: Sweep

    public static let sweepStepMs = 200.0
    public static let padding = 10
    public static let highlightRadius = 1

    /// Which characters of an `count`-character label are lit. A 3-character band moves right to
    /// left one character every 200 ms, with 10 off-screen positions on each side as a pause.
    public static func highlighted(count: Int, elapsed: TimeInterval) -> [Bool] {
        guard count > 0 else { return [] }
        let cycle = count + padding * 2
        let step = Int(elapsed * 1000 / sweepStepMs) % cycle
        let index = count + padding - step
        return (0..<count).map { abs($0 - index) <= highlightRadius }
    }

    /// RGB 0…255. The highlight is a lighter orange, not white.
    public static let base: (r: Double, g: Double, b: Double) = (215, 119, 87)
    public static let shimmer: (r: Double, g: Double, b: Double) = (235, 159, 127)

    // MARK: Verbs

    public static let bundledVerbs = ["Clauding", "Working", "Cooking"]

    /// The verb list. Claude Code's own `spinnerVerbs` (in ~/.claude/settings.json) wins; if it
    /// isn't set, TouchToCode's `spinnerVerbs` (in ~/.touchtocode/config.json) applies; otherwise
    /// the bundled verbs. Both use `{"mode":"append"|"replace","verbs":[…]}`; append adds to the
    /// bundled verbs. An empty or invalid setting counts as not set.
    public static func verbs(claudeSettings: [String: Any]?, appConfig: [String: Any]? = nil) -> [String] {
        func parse(_ v: Any?) -> (replace: Bool, verbs: [String])? {
            guard let sv = v as? [String: Any],
                  let custom = (sv["verbs"] as? [Any])?.compactMap({ $0 as? String }).filter({ !$0.isEmpty }),
                  !custom.isEmpty else { return nil }
            return ((sv["mode"] as? String) == "replace", custom)
        }
        guard let chosen = parse(claudeSettings?["spinnerVerbs"]) ?? parse(appConfig?["spinnerVerbs"]) else {
            return bundledVerbs
        }
        return chosen.replace ? chosen.verbs : bundledVerbs + chosen.verbs
    }

    /// Idle label: "Cooking" → "Cooked". Verbs that don't end in "ing" stay as they are.
    public static func pastTense(_ verb: String) -> String {
        guard verb.count > 3, verb.lowercased().hasSuffix("ing") else { return verb }
        return String(verb.dropLast(3)) + "ed"
    }

    /// The verb for one working stretch: stable for a session until its activity changes again.
    public static func verb(for sessionID: String, since: Date, from verbs: [String]) -> String {
        let list = verbs.isEmpty ? bundledVerbs : verbs
        var hash: UInt64 = 1469598103934665603          // FNV-1a, stable across launches
        for byte in "\(sessionID)|\(Int(since.timeIntervalSince1970 * 1000))".utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return list[Int(hash % UInt64(list.count))]
    }
}
