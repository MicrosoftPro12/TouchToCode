import AppKit
import Carbon
import SwiftUI
import TouchToCodeCore

/// Desktop mode: one floating, translucent window that mirrors the Touch Bar (dev-docs/desktop-mode.md).
/// Opened from the menu bar item, a global shortcut or the Touch Bar; closed only by the user
/// (☰ → Overview, ✕ there closes). An ask opens it (starburst bubble grows into the window) and
/// closes it again afterwards if it was closed before.
final class DesktopModel: ObservableObject {
    @Published var page: PageContent?
    @Published var overview: [OverviewEntry] = []
    @Published var showingOverview = false
    @Published var ask: AskRequest?
    @Published var askCount = 0
    @Published var askArmed = false
    /// What the window shows: the ✻ bubble, the "Asking…" banner, or everything.
    enum Stage { case bubble, banner, full }
    @Published var stage: Stage = .full
    /// The screen corner the window is anchored at; it grows away from it.
    @Published var corner: WindowCorner = .topRight
    @Published var verb: String?
    @Published var holdProgress: Double = 0
    /// The hold under way is for deny (shown in red) rather than approve.
    @Published var holdingDeny = false
    @Published var approveHint: String?
    var usageDisplay: UsageDisplay = .agent
    var cacheTTL: TimeInterval = CacheCountdown.defaultTTL
    var enhancedDisplay = false
    /// How dark the glass is (0–0.8).
    @Published var tint: Double = 0.3
    /// Tapping the detail shows the tool's full text for a few seconds.
    @Published var revealDetail = false

    var onLeft: () -> Void = {}
    var onNext: () -> Void = {}
    var onOpen: (SourceKey) -> Void = { _ in }
    var onAnswer: (AskDecision) -> Void = { _ in }
}

// MARK: - View

struct DesktopView: View {
    @ObservedObject var m: DesktopModel
    static let bubbleSize: CGFloat = 44

    var body: some View {
        let radius: CGFloat = m.stage == .full ? 14 : 22
        // The controller sizes the window; the content stays pinned to the top-right corner (the
        // window's anchor), so the window grows out of the bubble from there. Both layers stay in
        // the tree and cross-fade: a view removed with a transition is frozen where it was laid out
        // (top-left based) and slides to the window's left edge while the window resizes.
        let align = m.corner.alignment
        return glassSurface(ZStack(alignment: align) {
            full
                .opacity(m.stage == .full ? 1 : 0)
                .allowsHitTesting(m.stage == .full)
                .accessibilityHidden(m.stage != .full)
            AskBanner(m: m)
                .opacity(m.stage == .banner ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(m.stage != .banner)
            // The starburst turns like Claude's spinner and pulses gray → white like Codex's shimmer.
            TimelineView(.animation) { _ in
                Text(ClaudeIndicator.glyph(elapsed: AppClock.elapsed))
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .foregroundColor(Self.rgb(Shimmer.color(intensity: Shimmer.pulse(elapsed: AppClock.elapsed))))
            }
            .frame(width: Self.bubbleSize, height: Self.bubbleSize)
            .opacity(m.stage == .bubble ? 1 : 0)
            .allowsHitTesting(false)           // never cover the Next button underneath
            .accessibilityHidden(m.stage != .bubble)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: align), radius: radius)
        .environment(\.colorScheme, .dark)
    }

    /// Before macOS 26: the HUD material, darkened by the same Background setting (no shadows: the
    /// material is already fairly opaque).
    private func frosted<V: View, S: Shape>(_ content: V, _ shape: S) -> some View {
        content
            .background(Color.black.opacity(m.tint * 0.6))
            .background(VisualEffectBackground())
            .clipShape(shape)
    }

    /// Liquid Glass on macOS 26+ (needs the macOS 26 SDK, i.e. Xcode 26 / Swift 6.2); otherwise the
    /// translucent HUD material. Older toolchains (Ventura's Xcode 15, older CI images) compile the
    /// fallback only.
    @ViewBuilder
    private func glassSurface<V: View>(_ content: V, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            // Tinted dark (Settings ▸ Desktop ▸ Background), and a soft shadow under the text and
            // parts so white text stays readable when lighter glass sits over a bright window.
            content
                .shadow(color: .black.opacity(0.4), radius: 1.5, x: 0, y: 0.5)
                .glassEffect(.regular.tint(Color.black.opacity(m.tint)), in: shape)
        } else {
            frosted(content, shape)
        }
        #else
        frosted(content, shape)
        #endif
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                icon(m.showingOverview ? "xmark.circle.fill" : "line.3.horizontal.circle.fill",
                     L(m.showingOverview ? "Close" : "Overview"), m.onLeft)
                if m.showingOverview {
                    overviewRow
                } else if let p = m.page {
                    statusRow(p)
                } else {
                    Text(L("Waiting for Claude Code / Codex reports…")).foregroundColor(.secondary)
                }
                Spacer(minLength: 8)
                if !m.showingOverview, m.page != nil { icon("chevron.forward.circle.fill", L("Next page"), m.onNext) }
            }
            if !m.showingOverview, let p = m.page { metrics(p).padding(.leading, 34) }
            if let ask = m.ask { Divider(); askPanel(ask) }
        }
        .padding(12)
        .frame(width: 560, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Rows

    private func statusRow(_ p: PageContent) -> some View {
        HStack(spacing: 8) {
            TimelineView(.animation) { ctx in activity(p, elapsed: AppClock.elapsed + 0 * ctx.date.timeIntervalSince1970) }
            if m.enhancedDisplay, p.activity != .needsInput,
               let line = p.detail.line(activity: p.activity, maxLength: m.revealDetail ? nil : 26) {
                let full = p.detail.line(activity: p.activity) ?? line
                Text(line).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.tail)
                    .layoutPriority(-1)
                    .help(full)
                    .onTapGesture {
                        guard full != line || m.revealDetail else { return }
                        m.revealDetail.toggle()
                        if m.revealDetail {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { m.revealDetail = false }
                        }
                    }
            }
            if let name = p.sessionName { Text(LF("on %@", name)).font(.caption).foregroundColor(.secondary) }
            if let mode = PermissionModeLabel.label(p.permissionMode) {
                Text(mode.text).font(.caption).foregroundColor(mode.risky ? .red : .secondary)
            }
            if p.key.agent == .claude, let c = CacheCountdown.state(workEndedAt: p.workEndedAt, ttl: m.cacheTTL, now: Date()) {
                switch c {
                case .warm(let left):
                    Text(LF("cache %@", Format.countdown(until: Date().addingTimeInterval(left), now: Date()) ?? "1m"))
                        .font(.caption).foregroundColor(left <= 300 ? .orange : .secondary)
                case .cold: Text(L("cache cold")).font(.caption).foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 4)
            Text("\(p.badge.rawValue) \(p.title)").font(.caption).foregroundColor(.secondary).lineLimit(1)
        }
    }

    private func metrics(_ p: PageContent) -> some View {
        let conv = m.usageDisplay.convention(for: p.key.agent)
        let rule = m.usageDisplay.levelRule(for: p.key.agent)
        return HStack(spacing: 14) {
            metric(L("Context"), p.contextPercent, conv, rule, nil)
            if let w = p.fiveHour { metric(p.key.agent == .claude ? L("Session") : "5h", w.percent, conv, rule, w) }
            if let w = p.weekly { metric(L("Weekly"), w.percent, conv, rule, w) }
        }
    }

    private func metric(_ name: String, _ used: Double?, _ conv: UsageConvention, _ rule: LevelRule,
                        _ w: WindowDisplay?) -> some View {
        let shown = conv.shown(used)
        let color = Color(Theme.color(rule.level(used: used)))
        return HStack(spacing: 5) {
            Text(name).font(.caption).foregroundColor(.secondary)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule().fill(color).frame(width: max(5, 70 * CGFloat(min(max((shown ?? 0) / 100, 0), 1))))
                    .opacity(shown == nil ? 0 : 1)
            }
            .frame(width: 70, height: 5)
            Text(Format.percent(shown) + (conv == .left && shown != nil ? " " + L("left") : ""))
                .font(.system(.caption, design: .monospaced)).foregroundColor(color)
            if let w {
                if w.hasReset { Text(L("reset")).font(.caption2).foregroundColor(.secondary) }
                else if let c = w.countdown { Text("⟳\(c)").font(.caption2).foregroundColor(.secondary) }
            }
        }
    }

    private var overviewRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(m.overview, id: \.key) { e in
                    let conv = m.usageDisplay.convention(for: e.key.agent)
                    let rule = m.usageDisplay.levelRule(for: e.key.agent)
                    Button { m.onOpen(e.key) } label: {
                        HStack(spacing: 4) {
                            Text("\(e.badge.rawValue)\(e.shortLabel)")
                            if e.activity == .working { Text("•").foregroundColor(.green) }
                            if e.activity == .needsInput { Text("!").foregroundColor(.orange) }
                            Text("◔" + Format.percent(conv.shown(e.contextPercent)))
                                .foregroundColor(Color(Theme.color(rule.level(used: e.contextPercent))))
                            Text("▮" + Format.percent(conv.shown(e.highestLimit)))
                                .foregroundColor(Color(Theme.color(rule.level(used: e.highestLimit))))
                        }
                        .font(.system(.caption, design: .monospaced))
                    }
                }
            }
        }
    }

    private func askPanel(_ a: AskRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("⚠").foregroundColor(.orange)
                Text(a.kind == .plan ? L("Plan ready") : L("Permission request")).font(.headline)
                if m.askCount > 1 { Text("(+\(m.askCount - 1))").foregroundColor(.secondary) }
            }
            Text(a.summary)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(a.kind == .plan ? L("Keep planning") : L("Deny")) { m.onAnswer(.deny) }
                Spacer()
                Button(L("Terminal")) { m.onAnswer(.terminal) }
                // No Return shortcut: one stray keypress must never approve anything.
                Button(a.kind == .plan ? L("Approve") : L("Allow")) { m.onAnswer(.allow) }
            }
            .disabled(!m.askArmed)
            if m.holdProgress > 0 {
                ProgressView(value: m.holdProgress).tint(m.holdingDeny ? .red : .green)
            } else if let hint = m.approveHint {
                Text(hint).font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    // MARK: Pieces

    /// Same skins as the Touch Bar: starburst + orange right-to-left sweep for Claude, silver sweep
    /// for Codex, "Asking" in amber, the past-tense verb (or the name) dimmed when idle.
    private func activity(_ p: PageContent, elapsed t: TimeInterval) -> some View {
        let mono = Font.system(size: 14, weight: .bold, design: .monospaced)
        let text: Text
        switch (p.key.agent, p.activity) {
        case (.claude, .working):
            let label = Array("\(m.verb ?? ClaudeIndicator.bundledVerbs[0])…")
            let lit = ClaudeIndicator.highlighted(count: label.count, elapsed: t)
            text = zip(label, lit).reduce(Text(ClaudeIndicator.glyph(elapsed: t) + " ").foregroundColor(rgb(ClaudeIndicator.base))) {
                $0 + Text(String($1.0)).foregroundColor(rgb($1.1 ? ClaudeIndicator.shimmer : ClaudeIndicator.base))
            }
        case (.codex, .working):
            let label = Array("Working")
            let levels = Shimmer.intensities(count: label.count, elapsed: t)
            text = zip(label, levels).reduce(Text("")) { $0 + Text(String($1.0)).foregroundColor(rgb(Shimmer.color(intensity: $1.1))) }
        case (.claude, .needsInput): text = Text("✻ " + "Asking…").foregroundColor(.orange)
        case (.codex, .needsInput): text = Text(verbatim: "Asking").foregroundColor(.orange)
        case (.claude, .idle): text = Text("✻ " + (m.verb.map(ClaudeIndicator.pastTense) ?? "Claude")).foregroundColor(.secondary)
        case (.codex, .idle): text = Text(m.verb.map(ClaudeIndicator.pastTense) ?? "Codex").foregroundColor(.secondary)
        }
        return text.font(mono)
    }

    static func rgb(_ c: (r: Double, g: Double, b: Double)) -> Color {
        Color(.sRGB, red: c.r / 255, green: c.g / 255, blue: c.b / 255)
    }

    private func rgb(_ c: (r: Double, g: Double, b: Double)) -> Color {
        Color(.sRGB, red: c.r / 255, green: c.g / 255, blue: c.b / 255)
    }

    private func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundColor(.white.opacity(0.85))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Which screen corner the desktop window is anchored at (the one nearest to where it was
/// dragged). It grows away from it: from the top-right, left then down; from the bottom-left,
/// right then up.
enum WindowCorner: Int {
    case topRight, topLeft, bottomRight, bottomLeft
    var right: Bool { self == .topRight || self == .bottomRight }
    var top: Bool { self == .topRight || self == .topLeft }
    var alignment: Alignment {
        switch self {
        case .topRight: return .topTrailing
        case .topLeft: return .topLeading
        case .bottomRight: return .bottomTrailing
        case .bottomLeft: return .bottomLeading
        }
    }
    /// That corner's point of `frame`.
    func point(of f: NSRect) -> NSPoint { NSPoint(x: right ? f.maxX : f.minX, y: top ? f.maxY : f.minY) }
    /// A frame of `size` whose corner is at `p`.
    func frame(_ size: NSSize, at p: NSPoint) -> NSRect {
        NSRect(x: right ? p.x - size.width : p.x, y: top ? p.y - size.height : p.y,
               width: size.width, height: size.height)
    }
}

/// The middle stage of the Fluent pop-up: as wide as the window, "✻ Asking… on my-proj" at one
/// end and "💻 Claude · local" at the other, the asking text sweeping gray → white like Codex's
/// shimmer.
struct AskBanner: View {
    @ObservedObject var m: DesktopModel
    static let height: CGFloat = 44

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.animation) { _ in sweep }
            Spacer(minLength: 12)
            if let p = m.page {
                Text(verbatim: "\(p.badge.rawValue) \(p.title)").font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
    }

    private var label: String {
        // The starburst turns like the bubble's; English, like the activity spot.
        var s = ClaudeIndicator.glyph(elapsed: AppClock.elapsed) + " " + (m.ask?.key.agent == .codex ? "Asking" : "Asking…")
        if let name = m.page?.sessionName { s += " " + LF("on %@", name) }
        return s
    }

    private var sweep: Text {
        let chars = Array(label)
        let levels = Shimmer.intensities(count: chars.count, elapsed: AppClock.elapsed)
        return zip(chars, levels).reduce(Text("")) {
            $0 + Text(String($1.0)).foregroundColor(DesktopView.rgb(Shimmer.color(intensity: $1.1)))
        }
        .font(.system(size: 14, weight: .bold, design: .monospaced))
    }
}

struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Panel

/// Floats above everything, on every Space and over full-screen apps. It never activates the app;
/// it only takes key focus when clicked, so ← → Esc work then and typing elsewhere is never captured.
final class DesktopPanel: NSPanel {
    var onKey: (NSEvent, Bool) -> Bool = { _, _ in false }   // (event, isDown) → handled

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 80),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        animationBehavior = .none          // the controller animates; no system zoom on order out
    }

    override var canBecomeKey: Bool { true }

    /// macOS keeps windows below the menu bar; Drop down and Notification start off-screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if !onKey(event, true) { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if !onKey(event, false) { super.keyUp(with: event) }
    }
}

// MARK: - Controller

final class DesktopController: NSObject, NSWindowDelegate {
    static let positionKey = "desktopTopRight"
    static let armDelay: TimeInterval = 0.7

    let model = DesktopModel()
    private let store: Store
    private let panel = DesktopPanel()
    private lazy var host = NSHostingView(rootView: DesktopView(m: model))
    private var key: SourceKey?
    private var openBeforeAsk = false
    private var animating = false
    /// What the user sees or is about to see: true from open() until close() starts. The panel stays
    /// visible during a fade-out, so panel.isVisible would still say open there.
    private var shown = false
    /// Bumped by every show/hide transition; completions of a superseded one do nothing. (An
    /// NSAnimationContext completion also runs when its animation is interrupted.)
    private var generation = 0
    /// The window's alpha when shown. Always 1: a translucent window loses the glass blur; how see-
    /// through it looks is the glass tint (DesktopModel.tint, Settings ▸ Desktop ▸ Background).
    private let opacity: CGFloat = 1
    /// How long the bubble stays before growing into the window (Settings ▸ Desktop).
    private var bubbleHold: TimeInterval = 1
    /// How the window appears for an ask while it's closed (Settings ▸ Desktop ▸ Pop-up style).
    private var popupStyle: PopupStyle = .bubble
    /// The style in effect: Reduce Motion (System Settings ▸ Accessibility) turns every one into a fade.
    private var effectiveStyle: PopupStyle {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && popupStyle != .instant ? .fade : popupStyle
    }
    private var claudeVerbs: [String] = TouchBarController.loadVerbs()
    private var shortcuts = DesktopShortcuts()
    private var holdStart: Date?
    private var holdTimer: Timer?
    var isOpen: Bool { shown }

    init(store: Store) {
        self.store = store
        super.init()
        // The hosting view would size the window to its content and override the grow animation,
        // so it sits in a plain container and the controller alone sets the window's frame.
        let container = NSView()
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container
        panel.delegate = self
        panel.onKey = { [weak self] e, down in self?.handleKey(e, down: down) ?? false }
        model.onLeft = { [weak self] in self?.leftTapped() }
        model.onNext = { [weak self] in self?.step(1) }
        model.onOpen = { [weak self] k in self?.key = k; self?.model.showingOverview = false; self?.refresh() }
    }

    func apply(_ config: AppConfig) {
        model.usageDisplay = config.usageDisplay
        model.cacheTTL = config.claudeCacheMinutes * 60
        model.enhancedDisplay = config.enhancedDisplay
        model.tint = config.desktopTint
        bubbleHold = config.bubbleHoldSeconds
        popupStyle = config.popupStyle
        shortcuts = config.shortcuts
        updateHint()
        claudeVerbs = TouchBarController.loadVerbs()
        if isOpen && !animating { panel.alphaValue = opacity }
        refresh()
    }

    // MARK: Show / hide

    func toggle() { isOpen ? close() : open() }

    func open() {
        guard !shown else { return }
        shown = true
        generation += 1
        let gen = generation
        updateModel()
        if panel.isVisible {
            // Reopened during a fade-out (or a shrink into the bubble): turn it around from where it is.
            animating = true
            withAnimation(.easeInOut(duration: 0.2)) { model.stage = .full }
            fade(to: opacity, duration: 0.2)
            animateFrame(to: anchored(fitting()), duration: 0.2) { [weak self] in self?.finish(gen) }
            return
        }
        animating = false
        model.stage = .full
        place(size: fitting())
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        fade(to: opacity, duration: 0.2)
    }

    func close() {
        guard shown else { return }
        shown = false
        generation += 1
        let gen = generation
        animating = false
        fade(to: 0, duration: 0.2) { [weak self] in self?.hide(gen) }
    }

    /// Closed window + ask: appears in the chosen pop-up style.
    private func openForAsk() {
        shown = true
        generation += 1
        let gen = generation
        animating = true
        let target = fitting()                       // the full window (all stages stay in the view tree)
        if panel.isVisible {
            // Still fading, shrinking or sliding out: turn it around from where it is.
            withAnimation(.easeInOut(duration: 0.3)) { model.stage = .full }
            fade(to: opacity, duration: 0.2)
            animateFrame(to: anchored(target), duration: 0.3) { [weak self] in self?.finish(gen) }
            return
        }
        switch effectiveStyle {
        case .bubble, .fluent:
            // ✻ bubble → (Fluent: "Asking…" banner →) the whole window, each stage held a moment.
            let fluent = effectiveStyle == .fluent
            model.stage = .bubble
            place(size: Self.bubble)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            fade(to: opacity, duration: 0.25) { [weak self] in
                guard let self else { return }
                self.after(self.bubbleHold, gen) {
                    if fluent {
                        withAnimation(.easeInOut(duration: 0.3)) { self.model.stage = .banner }
                        self.animate(to: self.bannerSize(), duration: 0.3) {
                            self.after(max(self.bubbleHold, 1), gen) { self.grow(gen) }
                        }
                    } else {
                        self.grow(gen)
                    }
                }
            }
        case .notification, .dropDown:
            // Slides in from beyond the screen's right edge (or its top), like a notification banner.
            model.stage = .full
            let end = anchored(target)
            panel.setFrame(offscreen(end, style: effectiveStyle), display: true)
            panel.alphaValue = opacity
            panel.orderFrontRegardless()
            animateFrame(to: end, duration: 0.4, timing: CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)) {
                [weak self] in self?.finish(gen)
            }
        case .fade:
            model.stage = .full
            place(size: target)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            fade(to: opacity, duration: 0.25) { [weak self] in self?.finish(gen) }
        case .instant:
            model.stage = .full
            place(size: target)
            panel.alphaValue = opacity
            panel.orderFrontRegardless()
            finish(gen)
        }
    }

    /// The last step of Bubble and Fluent: everything, re-measured (content may have changed).
    /// Bubble expands straight to it; Fluent unfolds from the banner (width, then height).
    private func grow(_ gen: Int) {
        guard gen == generation else { return }
        withAnimation(.easeInOut(duration: 0.3)) { model.stage = .full }
        if effectiveStyle == .fluent {
            unfold(to: fitting(), duration: 0.45) { [weak self] in self?.finish(gen) }
        } else {
            animate(to: fitting(), duration: 0.3) { [weak self] in self?.finish(gen) }
        }
    }

    /// Runs `work` after `delay` unless a newer transition has started.
    private func after(_ delay: TimeInterval, _ gen: Int, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, gen == self.generation else { return }
            work()
        }
    }

    private static let bubble = NSSize(width: DesktopView.bubbleSize, height: DesktopView.bubbleSize)

    /// The banner: the full window's width, one row high. Fluent widens to it, then grows taller.
    private func bannerSize() -> NSSize {
        NSSize(width: fitting().width, height: AskBanner.height)
    }

    /// The reverse after the answer, when the window was closed before the ask.
    private func closeAfterAsk() {
        shown = false
        generation += 1
        let gen = generation
        animating = true
        switch effectiveStyle {
        case .bubble:
            withAnimation(.easeInOut(duration: 0.25)) { model.stage = .bubble }
            animate(to: Self.bubble, duration: 0.25) { [weak self] in
                guard let self, gen == self.generation else { return }
                self.fade(to: 0, duration: 0.2) { self.hide(gen) }
            }
        case .fluent:
            withAnimation(.easeInOut(duration: 0.2)) { model.stage = .banner }
            unfold(to: bannerSize(), duration: 0.3) { [weak self] in
                guard let self, gen == self.generation else { return }
                withAnimation(.easeInOut(duration: 0.2)) { self.model.stage = .bubble }
                self.animate(to: Self.bubble, duration: 0.2) {
                    guard gen == self.generation else { return }
                    self.fade(to: 0, duration: 0.2) { self.hide(gen) }
                }
            }
        case .notification, .dropDown:
            animateFrame(to: offscreen(panel.frame, style: effectiveStyle), duration: 0.3,
                         timing: CAMediaTimingFunction(name: .easeIn)) { [weak self] in self?.hide(gen) }
        case .fade:
            fade(to: 0, duration: 0.2) { [weak self] in self?.hide(gen) }
        case .instant:
            hide(gen)
        }
    }

    /// End of a transition that leaves the window open (unless a newer transition took over).
    private func finish(_ gen: Int) {
        guard gen == generation else { return }
        animating = false
        resize()                                     // in case the content changed meanwhile
    }

    /// End of a transition that leaves the window closed (unless a newer one reopened it).
    private func hide(_ gen: Int) {
        guard gen == generation, !shown else { return }
        panel.orderOut(nil)
        model.stage = .full
        animating = false
    }

    private func fade(to alpha: CGFloat, duration: TimeInterval, done: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ $0.duration = duration; panel.animator().alphaValue = alpha },
                                             completionHandler: done)
    }

    // MARK: Asks (shared with the Touch Bar, which owns the queue)

    func asksChanged(current: AskRequest?, count: Int) {
        let previous = model.ask
        if current == nil { cancelHold(); HotKeys.clear(.approve); HotKeys.clear(.deny) }
        else if previous == nil {
            // Captured system-wide while the ask shows, plain keys too: Return and Esc reach the
            // ask from any app (and no other app gets them until it's answered). Each needs its
            // hold there, so typing elsewhere (or vim's Esc before :wq) can't answer by accident;
            // an action set to Instant only works in the focused window.
            if let a = shortcuts.approve, shortcuts.approveHoldSeconds > 0 {
                HotKeys.set(.approve, a, press: { [weak self] in self?.startHold(.allow) },
                            release: { [weak self] in self?.cancelHold() })
            }
            if let d = shortcuts.deny, shortcuts.denyHoldSeconds > 0 {
                HotKeys.set(.deny, d, press: { [weak self] in self?.startHold(.deny) },
                            release: { [weak self] in self?.cancelHold() })
            }
        }
        if previous?.id != current?.id { cancelHold() }
        model.ask = current
        model.askCount = count
        if let current, previous?.id != current.id {
            key = current.key                       // jump to the asking session
            model.showingOverview = false
            model.askArmed = false
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.armDelay) { [weak self] in
                if self?.model.ask?.id == current.id { self?.model.askArmed = true }
            }
            if previous == nil {
                openBeforeAsk = isOpen
                refresh()
                if isOpen { resize() } else { openForAsk() }
                return
            }
        }
        if current == nil, previous != nil, !openBeforeAsk, shown {
            closeAfterAsk()                         // before refresh(), so it doesn't start a resize first
            refresh()
            return
        }
        refresh()
        resize()
    }

    // MARK: Content

    /// Call on store changes and once a second.
    func refresh() {
        updateModel()
        resize()
    }

    private func updateModel() {
        let sources = store.orderedSources
        if let k = key, store.sources[k] == nil { key = nil }
        if key == nil { key = sources.max { $0.lastSeen < $1.lastSeen }?.key }
        model.overview = PageModel.overview(sources)
        if let k = key, let s = store.sources[k] {
            let p = PageModel.page(s)
            model.page = p
            model.verb = p.key.agent == .codex
                ? p.workingSince.map { _ in "Working" }
                : p.sessionID.flatMap { id in p.workingSince.map { ClaudeIndicator.verb(for: id, since: $0, from: claudeVerbs) } }
        } else {
            model.page = nil
        }
    }

    private func leftTapped() {
        if model.showingOverview { close() } else { model.showingOverview = true; refresh(); resize() }
    }

    private func step(_ d: Int) {
        let keys = store.pageOrder
        guard !keys.isEmpty else { return }
        let i = key.flatMap { keys.firstIndex(of: $0) } ?? 0
        key = keys[((i + d) % keys.count + keys.count) % keys.count]
        model.showingOverview = false
        refresh()
    }

    private static func matches(_ e: NSEvent, _ s: KeyShortcut?) -> Bool {
        guard let s, e.keyCode == s.keyCode else { return false }
        let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return f.contains(.command) == s.command && f.contains(.control) == s.control
            && f.contains(.option) == s.option && f.contains(.shift) == s.shift
    }

    /// Keys while the window has focus: approve (held), deny, hide, ← →.
    private func handleKey(_ e: NSEvent, down: Bool) -> Bool {
        if model.ask != nil {
            if Self.matches(e, shortcuts.approve) {
                if down { if !e.isARepeat { startHold(.allow) } } else { cancelHold() }
                return true
            }
            if Self.matches(e, shortcuts.deny) {
                if down { if !e.isARepeat { startHold(.deny) } } else { cancelHold() }
                return true
            }
        } else if down, Self.matches(e, shortcuts.hide) {
            close(); return true
        }
        guard down else { return false }
        switch e.keyCode {
        case 123: step(-1); return true                    // ←
        case 124: step(1); return true                     // →
        default: return false
        }
    }

    // MARK: Hold to approve

    private func answer(_ d: AskDecision) {
        guard model.ask != nil, model.askArmed else { return }
        cancelHold()
        model.onAnswer(d)
    }

    /// Answers after holding the key for that action's hold time (0 = at once); letting go early
    /// cancels.
    private func startHold(_ decision: AskDecision) {
        guard model.ask != nil, model.askArmed, holdStart == nil else { return }
        let seconds = decision == .deny ? shortcuts.denyHoldSeconds : shortcuts.approveHoldSeconds
        guard seconds > 0 else { answer(decision); return }
        model.holdingDeny = decision == .deny
        holdStart = Date()
        let keyCode = (decision == .deny ? shortcuts.deny : shortcuts.approve)?.keyCode
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, let start = self.holdStart else { return }
            // Never rely on the release event alone: if it's lost, a hold would finish by itself.
            // The key has to be physically down on every tick (a short grace for the first one).
            if let keyCode, Date().timeIntervalSince(start) > 0.1,
               !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(keyCode)) {
                if ProcessInfo.processInfo.environment["TTC_DEBUG"] != nil {
                    NSLog("TouchToCode: hold cancelled, key %d no longer down", keyCode)
                }
                self.cancelHold()
                return
            }
            let p = Date().timeIntervalSince(start) / seconds
            self.model.holdProgress = min(p, 1)
            if p >= 1 { self.answer(decision) }
        }
        RunLoop.main.add(t, forMode: .common)
        holdTimer = t
    }

    private func cancelHold() {
        holdTimer?.invalidate()
        holdTimer = nil
        holdStart = nil
        model.holdProgress = 0
    }

    private func updateHint() {
        var parts: [String] = []
        if let a = shortcuts.approve {
            parts.append(shortcuts.approveHoldSeconds > 0
                         ? LF("Hold %@ for %d s to approve", a.display, Int(shortcuts.approveHoldSeconds))
                         : LF("Press %@ to approve", a.display))
        }
        if let d = shortcuts.deny {
            parts.append(shortcuts.denyHoldSeconds > 0
                         ? LF("hold %@ for %d s to deny", d.display, Int(shortcuts.denyHoldSeconds))
                         : LF("press %@ to deny", d.display))
        }
        model.approveHint = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Geometry (anchored at the top-right corner, which is remembered)

    private func fitting() -> NSSize {
        host.layoutSubtreeIfNeeded()
        let s = host.fittingSize
        return NSSize(width: max(s.width, 200), height: max(s.height, 44))
    }

    /// The saved anchor: a point and the corner it belongs to. Older saves were just the top-right.
    private var anchor: (point: NSPoint, corner: WindowCorner) {
        if let a = UserDefaults.standard.array(forKey: Self.positionKey) as? [Double], a.count >= 2 {
            let corner = a.count >= 3 ? WindowCorner(rawValue: Int(a[2])) ?? .topRight : .topRight
            return (NSPoint(x: a[0], y: a[1]), corner)
        }
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return (NSPoint(x: screen.maxX - 16, y: screen.maxY - 16), .topRight)
    }

    static func resetPosition() { UserDefaults.standard.removeObject(forKey: positionKey) }

    private func place(size: NSSize) {
        panel.setFrame(anchored(size), display: true)
    }

    private func resize() {
        guard shown, !animating else { return }
        animate(to: fitting(), duration: 0.22)
    }

    /// A frame of `size` with its anchor corner at the saved point.
    private func anchored(_ size: NSSize) -> NSRect {
        let a = anchor
        model.corner = a.corner
        return a.corner.frame(size, at: a.point)
    }

    /// `frame` moved just past the nearest screen edge: sideways for Notification (right or left,
    /// by the corner), up or down for Drop down (the top or bottom edge).
    private func offscreen(_ frame: NSRect, style: PopupStyle) -> NSRect {
        let a = anchor
        let screen = (NSScreen.screens.first { $0.frame.contains(a.point) } ?? NSScreen.main)?.frame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var f = frame
        if style == .dropDown {
            f.origin.y = a.corner.top ? screen.maxY + 8 : screen.minY - f.height - 8
        } else {
            f.origin.x = a.corner.right ? screen.maxX + 8 : screen.minX - f.width - 8
        }
        return f
    }

    private func animateFrame(to target: NSRect, duration: TimeInterval,
                              timing: CAMediaTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut),
                              done: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = timing
            panel.animator().setFrame(target, display: true)
        }, completionHandler: done)
    }

    private func animate(to size: NSSize, duration: TimeInterval, done: (() -> Void)? = nil) {
        let f = panel.frame
        guard abs(f.width - size.width) > 0.5 || abs(f.height - size.height) > 0.5 else { done?(); return }
        let c = model.corner
        let target = c.frame(size, at: c.point(of: f))          // the anchor corner stays put
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(target, display: true)
        }, completionHandler: done)
    }

    func windowDidMove(_ notification: Notification) {
        guard !animating, shown, panel.isVisible else { return }
        // Anchor at the screen corner nearest to where it was dragged.
        let f = panel.frame
        let screen = (panel.screen ?? NSScreen.main)?.visibleFrame ?? f
        let right = f.midX >= screen.midX, top = f.midY >= screen.midY
        let corner: WindowCorner = top ? (right ? .topRight : .topLeft) : (right ? .bottomRight : .bottomLeft)
        model.corner = corner
        let p = corner.point(of: f)
        UserDefaults.standard.set([Double(p.x), Double(p.y), Double(corner.rawValue)], forKey: Self.positionKey)
    }

    /// Grows (width, then height) or shrinks (height, then width) in two steps, like a sheet
    /// unfolding from the anchor corner.
    private func unfold(to size: NSSize, duration: TimeInterval, done: (() -> Void)? = nil) {
        let f = panel.frame
        let growing = size.width * size.height >= f.width * f.height
        let mid = growing ? NSSize(width: size.width, height: f.height) : NSSize(width: f.width, height: size.height)
        animate(to: mid, duration: duration / 2) { [weak self] in
            self?.animate(to: size, duration: duration / 2, done: done)
        }
    }

    /// Development: renders the window to a PNG, and writes its window number next to it
    /// (`<png>.wid`) so `screencapture -l` can capture the real, composited window (Liquid Glass).
    func snapshot(to url: URL) {
        try? String(panel.windowNumber).write(to: url.appendingPathExtension("wid"), atomically: true, encoding: .utf8)
        guard let view = panel.contentView else { return }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

// MARK: - Global shortcuts

/// System-wide shortcuts via Carbon's RegisterEventHotKey (no Accessibility permission needed).
/// Each slot has a press and an optional release handler, so held keys can be timed.
enum HotKeys {
    enum Slot: UInt32 { case toggle = 1, approve = 2, deny = 3 }

    private struct Entry { var ref: EventHotKeyRef?; var press: () -> Void; var release: (() -> Void)? }
    private static var entries: [UInt32: Entry] = [:]
    private static var installed = false

    static func set(_ slot: Slot, _ shortcut: KeyShortcut?, press: @escaping () -> Void, release: (() -> Void)? = nil) {
        clear(slot)
        guard let shortcut else { return }
        install()
        var mods: UInt32 = 0
        if shortcut.command { mods |= UInt32(cmdKey) }
        if shortcut.control { mods |= UInt32(controlKey) }
        if shortcut.option { mods |= UInt32(optionKey) }
        if shortcut.shift { mods |= UInt32(shiftKey) }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x54544344), id: slot.rawValue)   // "TTCD"
        let status = RegisterEventHotKey(UInt32(shortcut.keyCode), mods, id, GetApplicationEventTarget(), 0, &ref)
        if ProcessInfo.processInfo.environment["TTC_DEBUG"] != nil || status != noErr {
            NSLog("TouchToCode: hotkey %@ (%@) registration status %d", "\(slot)", shortcut.display, status)
        }
        entries[slot.rawValue] = Entry(ref: ref, press: press, release: release)
    }

    static func clear(_ slot: Slot) {
        if let ref = entries[slot.rawValue]?.ref { UnregisterEventHotKey(ref) }
        entries[slot.rawValue] = nil
    }

    private static func install() {
        guard !installed else { return }
        installed = true
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            if ProcessInfo.processInfo.environment["TTC_DEBUG"] != nil {
                NSLog("TouchToCode: hotkey event id=%d pressed=%d", id.id, pressed ? 1 : 0)
            }
            DispatchQueue.main.async {
                guard let e = HotKeys.entries[id.id] else { return }
                if pressed { e.press() } else { e.release?() }
            }
            return noErr
        }, 2, &specs, nil, nil)
    }
}
