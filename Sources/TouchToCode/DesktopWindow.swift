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
    @Published var bubble = false
    @Published var verb: String?
    @Published var holdProgress: Double = 0
    /// The hold under way is for deny (shown in red) rather than approve.
    @Published var holdingDeny = false
    @Published var approveHint: String?
    var usageDisplay: UsageDisplay = .agent
    var cacheTTL: TimeInterval = CacheCountdown.defaultTTL
    var enhancedDisplay = false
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
        let radius: CGFloat = m.bubble ? 22 : 14
        // The controller sizes the window; the content stays pinned to the top-right corner (the
        // window's anchor), so the window grows out of the bubble from there.
        return glassSurface(ZStack(alignment: .topTrailing) {
            if m.bubble {
                Text(ClaudeIndicator.restingGlyph)
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .foregroundColor(.orange)
                    .frame(width: Self.bubbleSize, height: Self.bubbleSize)
            } else {
                full.transition(.opacity)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topTrailing), radius: radius)
        .environment(\.colorScheme, .dark)
    }

    /// Liquid Glass on macOS 26+ (needs the macOS 26 SDK, i.e. Xcode 26 / Swift 6.2); otherwise the
    /// translucent HUD material. Older toolchains (Ventura's Xcode 15, older CI images) compile the
    /// fallback only.
    @ViewBuilder
    private func glassSurface<V: View>(_ content: V, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            // Tinted dark: over light backgrounds plain glass turns light and white text disappears.
            content.glassEffect(.regular.tint(Color.black.opacity(0.55)), in: shape)
        } else {
            content.background(VisualEffectBackground()).clipShape(shape)
        }
        #else
        content.background(VisualEffectBackground()).clipShape(shape)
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
    }

    override var canBecomeKey: Bool { true }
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
    private var opacity: CGFloat = 0.95
    private var claudeVerbs: [String] = TouchBarController.loadVerbs()
    private var shortcuts = DesktopShortcuts()
    private var holdStart: Date?
    private var holdTimer: Timer?
    var isOpen: Bool { panel.isVisible }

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
        opacity = CGFloat(config.desktopOpacity)
        shortcuts = config.shortcuts
        updateHint()
        claudeVerbs = TouchBarController.loadVerbs()
        if isOpen && !animating { panel.alphaValue = opacity }
        refresh()
    }

    // MARK: Show / hide

    func toggle() { isOpen ? close() : open() }

    func open() {
        guard !isOpen else { return }
        refresh()
        place(size: fitting())
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = opacity }
    }

    func close() {
        guard isOpen else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; panel.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in self?.panel.orderOut(nil) })
    }

    /// Closed window + ask: the starburst fades in on a circle, then grows into the window.
    private func openWithBubble() {
        animating = true
        let target = fitting()                       // measure the full window before it's a bubble
        model.bubble = true
        place(size: Self.bubble)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = opacity }) { [weak self] in
            guard let self else { return }
            withAnimation(.easeInOut(duration: 0.3)) { self.model.bubble = false }
            self.animate(to: target, duration: 0.3) {
                self.animating = false
                self.resize()                         // in case the content changed meanwhile
            }
        }
    }

    private static let bubble = NSSize(width: DesktopView.bubbleSize, height: DesktopView.bubbleSize)

    /// The reverse after the answer, when the window was closed before the ask.
    private func closeToBubble() {
        animating = true
        withAnimation(.easeInOut(duration: 0.25)) { model.bubble = true }
        animate(to: Self.bubble, duration: 0.25) { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; self.panel.animator().alphaValue = 0 }) {
                self.panel.orderOut(nil)
                self.model.bubble = false
                self.animating = false
            }
        }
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
                if isOpen { resize() } else { openWithBubble() }
                return
            }
        }
        refresh()
        if current == nil, previous != nil {
            if openBeforeAsk { resize() } else { closeToBubble() }
        } else {
            resize()
        }
    }

    // MARK: Content

    /// Call on store changes and once a second.
    func refresh() {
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
        if isOpen && !animating && !model.bubble { resize() }
    }

    private func leftTapped() {
        if model.showingOverview { close() } else { model.showingOverview = true; refresh(); resize() }
    }

    private func step(_ d: Int) {
        let keys = store.order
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
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, let start = self.holdStart else { return }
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

    private var topRight: NSPoint {
        if let a = UserDefaults.standard.array(forKey: Self.positionKey) as? [Double], a.count == 2 {
            return NSPoint(x: a[0], y: a[1])
        }
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: screen.maxX - 16, y: screen.maxY - 16)
    }

    static func resetPosition() { UserDefaults.standard.removeObject(forKey: positionKey) }

    private func place(size: NSSize) {
        let tr = topRight
        panel.setFrame(NSRect(x: tr.x - size.width, y: tr.y - size.height, width: size.width, height: size.height), display: true)
    }

    private func resize() { animate(to: fitting(), duration: 0.22) }

    private func animate(to size: NSSize, duration: TimeInterval, done: (() -> Void)? = nil) {
        let f = panel.frame
        guard abs(f.width - size.width) > 0.5 || abs(f.height - size.height) > 0.5 else { done?(); return }
        let target = NSRect(x: f.maxX - size.width, y: f.maxY - size.height, width: size.width, height: size.height)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(target, display: true)
        }, completionHandler: done)
    }

    func windowDidMove(_ notification: Notification) {
        guard !animating, isOpen else { return }
        UserDefaults.standard.set([Double(panel.frame.maxX), Double(panel.frame.maxY)], forKey: Self.positionKey)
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
