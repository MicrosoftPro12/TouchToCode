import Foundation

/// The "Working" silver sweep, re-implemented from Codex's TUI
/// (openai/codex `codex-rs/tui/src/shimmer.rs`, Apache-2.0). See NOTICE.
public enum Shimmer {
    public static let padding = 10
    public static let sweepSeconds = 2.0
    public static let bandHalfWidth = 5.0

    /// Gray → white, Codex's fallback colors, which suit the black Touch Bar.
    public static let base: (r: Double, g: Double, b: Double) = (128, 128, 128)
    public static let highlight: (r: Double, g: Double, b: Double) = (255, 255, 255)

    /// Band intensity (0…1) for each of `count` characters, `elapsed` seconds after start.
    public static func intensities(count: Int, elapsed: TimeInterval) -> [Double] {
        guard count > 0 else { return [] }
        let period = Double(count + padding * 2)
        let phase = elapsed.truncatingRemainder(dividingBy: sweepSeconds) / sweepSeconds
        let pos = Double(Int(phase * period))          // Codex truncates to a whole character
        return (0..<count).map { i in
            let dist = abs(Double(i + padding) - pos)
            guard dist <= bandHalfWidth else { return 0 }
            return 0.5 * (1 + cos(Double.pi * dist / bandHalfWidth))
        }
    }

    /// A whole-glyph pulse on the sweep's 2-second rhythm: 0 (gray) → 1 (white) → 0.
    public static func pulse(elapsed: TimeInterval) -> Double {
        0.5 * (1 - cos(2 * Double.pi * elapsed / sweepSeconds))
    }

    /// RGB (0…255) for one intensity: `highlight * a + base * (1 - a)` with `a = 0.9 * t`.
    public static func color(intensity t: Double) -> (r: Double, g: Double, b: Double) {
        let a = 0.9 * min(max(t, 0), 1)
        return (highlight.r * a + base.r * (1 - a),
                highlight.g * a + base.g * (1 - a),
                highlight.b * a + base.b * (1 - a))
    }
}

/// Where a long ask command on the Touch Bar should be scrolled, `t` seconds after the ask became
/// answerable: wait, glide to the end at a reading pace, hold, ease back to the start, hold, repeat.
public enum AutoScroll {
    public static let wait: TimeInterval = 1.2
    public static let speed: Double = 40          // points per second
    public static let holdEnd: TimeInterval = 1.5
    public static let back: TimeInterval = 0.5
    public static let holdStart: TimeInterval = 1.2

    public static func offset(at t: TimeInterval, distance: Double) -> Double {
        guard distance > 0, t > wait else { return 0 }
        let glide = distance / speed
        let cycle = glide + holdEnd + back + holdStart
        let u = (t - wait).truncatingRemainder(dividingBy: cycle)
        if u < glide { return u * speed }
        if u < glide + holdEnd { return distance }
        if u < glide + holdEnd + back {
            let p = (u - glide - holdEnd) / back
            let eased = p * p * (3 - 2 * p)          // smoothstep
            return distance * (1 - eased)
        }
        return 0
    }
}
