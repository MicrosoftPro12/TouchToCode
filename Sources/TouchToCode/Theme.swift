import AppKit
import TouchToCodeCore

enum Theme {
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular)
    static let boldFont = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
    static let monoFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .bold)
    static let smallFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    static let stripFont = NSFont.monospacedSystemFont(ofSize: 17, weight: .bold)

    static let text = NSColor.white
    static let dim = NSColor(white: 0.55, alpha: 1)
    static let warning = NSColor.systemOrange
    static let critical = NSColor.systemRed
    static let working = NSColor.systemGreen

    static func color(_ level: Level) -> NSColor {
        switch level {
        case .normal: return text
        case .warning: return warning
        case .critical: return critical
        }
    }

    /// Bar text is always one line. Wrappable text measured its narrow two-line size, so the bar
    /// gave the page too little room and squeezed labels (and could push a meter out entirely).
    static let singleLine: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        p.alignment = .center      // button titles stay centered; labels are sized to their text
        return p
    }()

    static func attributed(_ parts: [(String, NSColor)], font: NSFont = Theme.font) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (s, c) in parts {
            out.append(NSAttributedString(string: s, attributes: [.foregroundColor: c, .font: font,
                                                                  .paragraphStyle: singleLine]))
        }
        return out
    }
}

/// Seconds since the app started; the sweep's clock, like Codex's process-start clock.
enum AppClock {
    static let start = ProcessInfo.processInfo.systemUptime
    static var elapsed: TimeInterval { ProcessInfo.processInfo.systemUptime - start }
}

extension NSTextField {
    static func barLabel() -> NSTextField {
        let l = NSTextField(labelWithString: "")
        l.font = Theme.font
        l.textColor = Theme.text
        l.lineBreakMode = .byTruncatingTail
        // Keep labels at their natural width; a low priority let the stack squeeze them to zero.
        l.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return l
    }
}
