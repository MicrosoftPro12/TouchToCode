import AppKit
import TouchToCodeCore

/// Touch Bar button with an attributed title and a closure action.
final class BarButton: NSButton {
    private var handler: (() -> Void)?

    convenience init(_ title: NSAttributedString, action: @escaping () -> Void) {
        self.init(frame: .zero)
        bezelStyle = .rounded
        attributedTitle = title
        handler = action
        target = self
        self.action = #selector(fire)
    }

    /// The single paging control: a chevron that moves to the next page (wrapping to the Overview).
    static func next(_ action: @escaping () -> Void) -> BarButton {
        // Round and borderless, matching the close button at the other end.
        roundIcon("chevron.forward.circle.fill", fallback: "›", label: L("Next page"), action: action)
    }

    /// A borderless SF Symbol circle in the system close-box colors (light glyph on dark disc).
    static func roundIcon(_ symbol: String, fallback: String, label: String,
                          action: @escaping () -> Void) -> BarButton {
        let b = BarButton(Theme.attributed([("", Theme.text)]), action: action)
        b.isBordered = false
        func symbolImage(glyph: CGFloat, disc: CGFloat) -> NSImage? {
            let config = NSImage.SymbolConfiguration(pointSize: 20, weight: .regular)
                .applying(.init(paletteColors: [NSColor(white: glyph, alpha: 1), NSColor(white: disc, alpha: 1)]))
            return NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(config)
        }
        if let img = symbolImage(glyph: 0.85, disc: 0.32) {
            b.image = img
            b.imagePosition = .imageOnly
            // A borderless image button gets no pressed look on the Touch Bar: show a lighter disc
            // while it's held, like the system's buttons.
            b.setButtonType(.momentaryChange)
            b.alternateImage = symbolImage(glyph: 1, disc: 0.55)
        } else {
            b.attributedTitle = Theme.attributed([(fallback, Theme.text)])
        }
        b.setContentHuggingPriority(.required, for: .horizontal)
        b.widthAnchor.constraint(equalToConstant: 36).isActive = true
        return b
    }

    /// Round, borderless ✕ in the style of the system's close box.
    static func close(_ action: @escaping () -> Void) -> BarButton {
        roundIcon("xmark.circle.fill", fallback: "ⓧ", label: L("Close"), action: action)
    }

    @objc private func fire() { handler?() }
}

/// The Control Strip item. Apple's own strip buttons are square segments of one group; an app's
/// normal Touch Bar button has 3 pt round corners there. Square bezel styles draw no background on
/// the Touch Bar, and a hand-picked fill renders differently on real hardware than in the
/// simulator. So this keeps the system's own rounded button (its exact gray, and its press
/// highlight) but makes it a little larger than the slot, which clips the round corners off.
final class StripItemView: NSView {
    let button = NSButton(title: "", target: nil, action: nil)
    static let overhang: CGFloat = 4

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        button.bezelStyle = .rounded
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        let o = Self.overhang
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -o),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: o),
            button.topAnchor.constraint(equalTo: topAnchor, constant: -o),
            button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: o),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The slot is as wide as the button would be on its own.
    override var intrinsicContentSize: NSSize {
        let b = button.intrinsicContentSize
        return NSSize(width: b.width, height: NSView.noIntrinsicMetric)
    }
}

/// Holds a page's title and its activity label in the same spot. The title shows briefly when
/// the page is entered, then crossfades to the activity label.
final class TitleSlotView: NSView {
    private let title = NSTextField.barLabel()
    private let activity: ActivityLabel
    private var width: NSLayoutConstraint!

    init(title text: NSAttributedString, activity: ActivityLabel) {
        self.activity = activity
        super.init(frame: .zero)
        wantsLayer = true
        title.attributedStringValue = text
        for v in [title, activity] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.wantsLayer = true
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor),
                v.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        // The slot is exactly as wide as the label it shows, and narrows as the title fades out.
        width = widthAnchor.constraint(equalToConstant: title.fittingSize.width)
        width.isActive = true
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Makes the whole slot tappable (an invisible button on top; gesture recognizers don't get
    /// Touch Bar taps here).
    func onTap(_ action: @escaping () -> Void) {
        let b = BarButton(NSAttributedString(string: ""), action: action)
        b.isBordered = false
        b.isTransparent = true
        b.translatesAutoresizingMaskIntoConstraints = false
        addSubview(b)
        NSLayoutConstraint.activate([
            b.leadingAnchor.constraint(equalTo: leadingAnchor), b.trailingAnchor.constraint(equalTo: trailingAnchor),
            b.topAnchor.constraint(equalTo: topAnchor), b.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func showTitle(animated: Bool, duration: TimeInterval) {
        set(titleAlpha: 1, animated: animated, duration: duration)
    }

    func showActivity(animated: Bool, duration: TimeInterval) {
        set(titleAlpha: 0, animated: animated, duration: duration)
    }

    private func set(titleAlpha: CGFloat, animated: Bool, duration: TimeInterval) {
        let target = (titleAlpha == 1 ? title : activity as NSView).fittingSize.width
        if animated {
            if titleAlpha == 1 { title.alphaValue = 0; activity.alphaValue = 1 }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                title.animator().alphaValue = titleAlpha
                activity.animator().alphaValue = 1 - titleAlpha
                width.animator().constant = target
                superview?.layoutSubtreeIfNeeded()
            }
        } else {
            title.alphaValue = titleAlpha
            activity.alphaValue = 1 - titleAlpha
            width.constant = target
        }
    }
}

/// The animated activity indicator for one page.
///  - Codex working: the silver sweep on "Working".
///  - Claude working: the starburst in a fixed-width slot, then "Clauding…" with Claude's
///    orange right-to-left sweep.
///  - Otherwise: the agent's name (dim when idle, amber "!" when it needs input).
final class ActivityLabel: NSView {
    private let glyph = NSTextField(labelWithString: "")
    private let text = NSTextField(labelWithString: "")
    private var glyphWidth: NSLayoutConstraint!
    private var agent: Agent = .codex
    private var activity: Activity = .idle
    private var verb: String?
    /// Enhanced display: while working, what it's doing ("Running npm test") replaces the verb.
    private var doing: String?
    /// `doing` is a revealed subject (a file name…): shown as is, without Claude's "…".
    private var plain = false

    static func make() -> ActivityLabel { ActivityLabel(frame: .zero) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for l in [glyph, text] {
            l.font = Theme.monoFont
            l.translatesAutoresizingMaskIntoConstraints = false
            l.setContentCompressionResistancePriority(.required, for: .horizontal)
            addSubview(l)
        }
        glyph.alignment = .center
        glyphWidth = glyph.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            glyph.leadingAnchor.constraint(equalTo: leadingAnchor),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyphWidth,
            text.leadingAnchor.constraint(equalTo: glyph.trailingAnchor),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: 30),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var isAnimating: Bool { activity == .working }

    /// The text part, for debugging.
    var attributedStringValue: NSAttributedString { text.attributedStringValue }

    /// `verb` is the current working stretch's verb, or nil if the session hasn't worked yet.
    func configure(agent: Agent, activity: Activity, verb: String?, doing: String? = nil, plain: Bool = false) {
        self.plain = plain
        self.agent = agent
        self.activity = activity
        self.verb = verb
        // Claude's label adds its own "…"; Codex's has none, like "Working".
        self.doing = plain ? doing : doing.map { $0.hasSuffix("…") ? String($0.dropLast()) : $0 }
        // A fixed slot for the starburst (Claude only), so changing frames never move the label.
        glyphWidth.constant = agent == .claude ? 20 : 0
        render()
    }

    /// Called by the controller's frame timer while the bar is visible.
    func render() {
        let t = AppClock.elapsed
        switch (agent, activity) {
        case (.codex, .working):
            glyph.stringValue = ""
            text.attributedStringValue = Self.sweep(doing ?? "Working", elapsed: t)
        case (.claude, .working):
            glyph.attributedStringValue = Theme.attributed([(ClaudeIndicator.glyph(elapsed: t), Self.rgb(ClaudeIndicator.base))],
                                                            font: Theme.monoFont)
            let label = doing ?? verb ?? ClaudeIndicator.bundledVerbs[0]
            text.attributedStringValue = Self.claudeSweep(plain ? label : label + "…", elapsed: t)
        case (.claude, .needsInput):
            glyph.attributedStringValue = Theme.attributed([(ClaudeIndicator.restingGlyph, Theme.warning)], font: Theme.monoFont)
            text.attributedStringValue = Theme.attributed([("Asking…", Theme.warning)], font: Theme.monoFont)
        case (.claude, .idle):
            // The last verb in past tense ("Cooked"), or the name if it hasn't worked yet.
            glyph.attributedStringValue = Theme.attributed([(ClaudeIndicator.restingGlyph, Theme.dim)], font: Theme.monoFont)
            text.attributedStringValue = Theme.attributed([(verb.map(ClaudeIndicator.pastTense) ?? "Claude", Theme.dim)],
                                                          font: Theme.monoFont)
        case (.codex, .needsInput):
            glyph.stringValue = ""
            text.attributedStringValue = Theme.attributed([("Asking", Theme.warning)], font: Theme.monoFont)
        case (.codex, .idle):
            glyph.stringValue = ""
            text.attributedStringValue = Theme.attributed([(verb.map(ClaudeIndicator.pastTense) ?? "Codex", Theme.dim)],
                                                          font: Theme.monoFont)
        }
        // The Touch Bar's remote rendering doesn't always notice a color-only change.
        glyph.needsDisplay = true
        text.needsDisplay = true
    }

    static func rgb(_ c: (r: Double, g: Double, b: Double)) -> NSColor {
        NSColor(srgbRed: c.r / 255, green: c.g / 255, blue: c.b / 255, alpha: 1)
    }

    /// Claude's sweep: lit characters in the lighter orange, the rest in the base orange.
    static func claudeSweep(_ label: String, elapsed: TimeInterval) -> NSAttributedString {
        let chars = Array(label)   // Characters are grapheme clusters, so nothing gets split.
        let lit = ClaudeIndicator.highlighted(count: chars.count, elapsed: elapsed)
        let base = rgb(ClaudeIndicator.base), shimmer = rgb(ClaudeIndicator.shimmer)
        let out = NSMutableAttributedString()
        for (ch, on) in zip(chars, lit) {
            out.append(NSAttributedString(string: String(ch),
                                          attributes: [.foregroundColor: on ? shimmer : base, .font: Theme.monoFont]))
        }
        return out
    }

    static func sweep(_ text: String, elapsed: TimeInterval) -> NSAttributedString {
        let chars = Array(text)
        let levels = Shimmer.intensities(count: chars.count, elapsed: elapsed)
        let out = NSMutableAttributedString()
        for (ch, t) in zip(chars, levels) {
            let c = Shimmer.color(intensity: t)
            let color = NSColor(srgbRed: c.r / 255, green: c.g / 255, blue: c.b / 255, alpha: 1)
            out.append(NSAttributedString(string: String(ch),
                                          attributes: [.foregroundColor: color, .font: Theme.monoFont]))
        }
        return out
    }
}

/// A slider-style meter: a thin rounded track, a fill in the level color, and a round knob at
/// the current value. Read-only; it only draws.
final class MeterView: NSView {
    private let fraction: CGFloat
    private let color: NSColor
    private let width: CGFloat

    init(percent: Double?, color: NSColor, width: CGFloat = 80) {
        self.fraction = CGFloat(min(max((percent ?? 0) / 100, 0), 1))
        self.color = percent == nil ? Theme.dim : color
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: 30),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: 30) }

    override func draw(_ dirtyRect: NSRect) {
        // A slider's track and fill, without the knob.
        let trackHeight: CGFloat = 5
        let r = trackHeight / 2
        let track = NSRect(x: 0, y: bounds.midY - r, width: bounds.width, height: trackHeight)

        NSColor(white: 1, alpha: 0.18).setFill()
        NSBezierPath(roundedRect: track, xRadius: r, yRadius: r).fill()

        guard fraction > 0 else { return }
        // At least a full rounded cap, so tiny values still show as a dot.
        let fillWidth = max(track.width * fraction, trackHeight)
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: fillWidth, height: trackHeight),
                     xRadius: r, yRadius: r).fill()
    }
}
