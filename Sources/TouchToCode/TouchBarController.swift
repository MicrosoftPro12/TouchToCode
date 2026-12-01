import AppKit
import TouchToCodeCore

/// Renders the store on the Touch Bar:
///  - a Control Strip item, always visible: "◔58 ▮75" (latest context · highest limit)
///  - tapping it opens the full bar on the Overview; tap a source to open its page
///  - pages: swipe or ◀ ▶; ✕ goes back to the Overview, and ✕ on the Overview closes the bar
final class TouchBarController: NSObject, NSTouchBarDelegate {
    static let stripID = NSTouchBarItem.Identifier("dev.touchtocode.strip")
    static let closeID = NSTouchBarItem.Identifier("dev.touchtocode.close")
    static let contentID = NSTouchBarItem.Identifier("dev.touchtocode.content")
    static let nextID = NSTouchBarItem.Identifier("dev.touchtocode.next")
    static let denyID = NSTouchBarItem.Identifier("dev.touchtocode.ask.deny")
    static let terminalID = NSTouchBarItem.Identifier("dev.touchtocode.ask.terminal")
    static let allowID = NSTouchBarItem.Identifier("dev.touchtocode.ask.allow")
    /// Ask buttons ignore taps this long after appearing: the bar pops up right above the
    /// number row, so a keystroke-turned-tap shouldn't answer anything.
    static let armDelay: TimeInterval = 0.7

    enum Mode: Equatable {
        case overview
        case page(SourceKey)
    }

    private let store: Store
    private(set) var mode: Mode = .overview
    private(set) var isPresented = false

    private let stripItem = NSCustomTouchBarItem(identifier: TouchBarController.stripID)
    private let stripItemView = StripItemView()
    private var stripButton: NSButton { stripItemView.button }
    private let content = NSStackView()
    private var activityLabels: [ActivityLabel] = []
    private var frameTimer: Timer?
    private let pan = NSPanGestureRecognizer()
    /// Claude's `spinnerVerbs` if set, else TouchToCode's own `spinnerVerbs`, else the bundled
    /// verbs (read at launch).
    private var claudeVerbs: [String] = TouchBarController.loadVerbs()

    /// Claude's `spinnerVerbs` if set, else TouchToCode's own, else the bundled verbs.
    static func loadVerbs() -> [String] {
        func json(_ url: URL) -> [String: Any]? {
            (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        }
        let claude = json(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json"))
        return ClaudeIndicator.verbs(claudeSettings: claude, appConfig: json(AppConfig.file))
    }

    /// Overview: buttons by source, so a refresh updates titles in place instead of rebuilding
    /// (a rebuild would interrupt a scroll in progress).
    private var overviewButtons: [SourceKey: BarButton] = [:]
    private var overviewKeys: [SourceKey] = []
    static let overviewMaxWidth: CGFloat = 880

    /// When the current page was entered. Its title shows for `titleHold` seconds, then
    /// fades out to the activity label (the sweep already says which agent it is).
    private var pageEnteredAt: Date?
    private weak var titleSlot: TitleSlotView?
    /// Enhanced display: tapping the activity shows the tool's full text ("Editing
    /// TouchBarController.swift") until this time, instead of just "Editing".
    private var revealUntil: Date?
    static let revealDuration: TimeInterval = 4
    static let titleFadeIn: TimeInterval = 0.25
    static let titleHold: TimeInterval = 1.4
    static let titleFadeOut: TimeInterval = 0.45

    private lazy var bar: NSTouchBar = {
        let b = NSTouchBar()
        b.delegate = self
        b.defaultItemIdentifiers = [Self.closeID, Self.contentID]
        return b
    }()

    private var usageDisplay: UsageDisplay

    // MARK: Permission asks

    private struct PendingAsk {
        let request: AskRequest
        let respond: (String) -> Void
    }
    private var asks: [PendingAsk] = []
    private var askArmed = false
    // Auto-scroll of a long ask command (the strip is rebuilt often, so its position comes from
    // the time since the ask armed, not from the view).
    private weak var askScroll: NSScrollView?
    private var askScrollFor: String?          // ask id the state below belongs to
    private var askScrollStart: Date?
    private var askScrollUser: CGFloat?        // set once the user swipes it: auto-scroll stops
    private var askScrollTimer: Timer?
    private var presentedBeforeAsk = false
    private lazy var denyButton = BarButton(Theme.attributed([(L("Deny"), Theme.critical)])) { [weak self] in self?.answer(.deny) }
    private lazy var terminalButton = BarButton(Theme.attributed([(L("Terminal"), Theme.dim)])) { [weak self] in self?.answer(.terminal) }
    private lazy var allowButton = BarButton(Theme.attributed([(L("Allow"), Theme.working)])) { [weak self] in self?.answer(.allow) }

    /// A permission prompt arrived from a hook. It's shown at once (queued behind any open one)
    /// and handed back to the terminal if not answered within its timeout.
    /// The desktop window mirrors the ask queue (current ask, count) and can answer it.
    var onAsksChanged: ((AskRequest?, Int) -> Void)?
    /// The Overview's window button.
    var onToggleDesktop: (() -> Void)?

    private func notifyAsks() { onAsksChanged?(asks.first?.request, asks.count) }

    /// Answer from the desktop window (which has its own arming delay). The first answer wins.
    func answerCurrentAsk(_ decision: AskDecision) {
        guard let current = asks.first else { return }
        resolve(id: current.request.id, with: decision)
    }

    func receiveAsk(_ request: AskRequest, respond: @escaping (String) -> Void) {
        asks.append(PendingAsk(request: request, respond: respond))
        let id = request.id
        DispatchQueue.main.asyncAfter(deadline: .now() + request.timeout) { [weak self] in
            self?.resolve(id: id, with: .terminal)
        }
        updateStrip()
        notifyAsks()
        if asks.count == 1 { showCurrentAsk() } else { rebuild() }
    }

    /// The hook gave up (its connection closed): drop the ask without answering.
    func askGone(id: String) {
        guard let i = asks.firstIndex(where: { $0.request.id == id }) else { return }
        asks.remove(at: i)
        notifyAsks()
        i == 0 ? afterAsk() : rebuild()
    }

    /// Development helper: answer the current ask as if its button were tapped.
    @discardableResult
    func debugAnswer(_ word: String) -> Bool {
        guard !asks.isEmpty, let d = AskDecision(rawValue: word) else { return false }
        answer(d, ignoreArming: true)
        return true
    }

    private func showCurrentAsk() {
        if asks.count == 1 { presentedBeforeAsk = isPresented }
        askArmed = false
        let id = asks.first?.request.id
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.armDelay) { [weak self] in
            guard let self, self.asks.first?.request.id == id else { return }
            self.askArmed = true
            self.rebuild()
        }
        if isPresented { rebuild() } else { present() }
    }

    private func answer(_ decision: AskDecision, ignoreArming: Bool = false) {
        guard ignoreArming || askArmed, let current = asks.first else { return }
        resolve(id: current.request.id, with: decision)
    }

    private func resolve(id: String, with decision: AskDecision) {
        guard let i = asks.firstIndex(where: { $0.request.id == id }) else { return }
        let ask = asks.remove(at: i)
        ask.respond(decision.responseJSON(kind: ask.request.kind))
        notifyAsks()
        i == 0 ? afterAsk() : rebuild()
    }

    private func afterAsk() {
        updateStrip()
        if !asks.isEmpty { showCurrentAsk(); return }
        if presentedBeforeAsk { rebuild() } else { close() }
    }

    private var permissionSwitch: Bool
    /// After a Shift+Tab: the mode it was sent from, until a hook reports a different one.
    private var modeSwitchPending: [SourceKey: (at: Date, from: String?)] = [:]
    static let modeSwitchWait: TimeInterval = 10

    private var cacheTTL: TimeInterval
    /// Experimental: the running tool, subagents, compaction, tasks, last turn's length.
    var enhancedDisplay = false

    /// Applies changed settings at once (from the Settings window).
    func apply(_ config: AppConfig) {
        usageDisplay = config.usageDisplay
        enhancedDisplay = config.enhancedDisplay
        permissionSwitch = config.permissionSwitch
        cacheTTL = config.claudeCacheMinutes * 60
        claudeVerbs = Self.loadVerbs()
        overviewKeys = []          // force a full rebuild so colors and numbers update
        updateStrip()
        if isPresented { rebuild() }
    }

    init(store: Store, usageDisplay: UsageDisplay = .agent, permissionSwitch: Bool = false,
         cacheTTL: TimeInterval = CacheCountdown.defaultTTL) {
        self.cacheTTL = cacheTTL
        self.store = store
        self.usageDisplay = usageDisplay
        self.permissionSwitch = permissionSwitch
        super.init()
        content.orientation = .horizontal
        content.spacing = 8
        content.alignment = .centerY
        // The Touch Bar hides an item wider than the space it has, so cap the width;
        // only the page title is allowed to truncate.
        content.translatesAutoresizingMaskIntoConstraints = false
        content.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxPageWidth).isActive = true
        pan.target = self
        pan.action = #selector(panned(_:))
        pan.allowedTouchTypes = .direct
        content.addGestureRecognizer(pan)
    }

    func install() {
        stripButton.target = self
        stripButton.action = #selector(stripTapped)
        stripItem.view = stripItemView          // square-cornered system button (see StripItemView)
        PrivateTouchBar.setSystemCloseBoxVisible(false)
        PrivateTouchBar.addToControlStrip(stripItem)
        refresh()
    }

    func uninstall() {
        if isPresented { PrivateTouchBar.dismiss(bar) }
        PrivateTouchBar.removeFromControlStrip(stripItem)
    }

    // MARK: Updates

    /// Call whenever the store changes, and once a second for countdowns.
    func refresh() {
        updateStrip()
        if case .page(let key) = mode, store.sources[key] == nil { mode = .overview }
        // Don't rebuild mid-crossfade: that would cut the title animation short.
        if let t = pageEnteredAt, Date().timeIntervalSince(t) < Self.titleFadeIn + Self.titleHold + Self.titleFadeOut + 0.1 {
            return
        }
        if isPresented { rebuild() }
    }

    // MARK: Control Strip item

    /// The Control Strip item is just the starburst: gray when idle, amber when something needs
    /// you, and while any session works its frames animate and it breathes gray → white → gray.
    private enum StripState { case empty, idle, working, needsInput }
    private var stripState: StripState = .empty
    private var stripTimer: Timer?

    private func updateStrip() {
        let s = PageModel.controlStrip(store.orderedSources)
        stripState = store.pageOrder.isEmpty ? .empty
            : (s.anyNeedsInput || !asks.isEmpty) ? .needsInput
            : s.anyWorking ? .working : .idle
        renderStrip()
        if stripState == .working, stripTimer == nil {
            let t = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in self?.renderStrip() }
            RunLoop.main.add(t, forMode: .common)
            stripTimer = t
        } else if stripState != .working {
            stripTimer?.invalidate()
            stripTimer = nil
        }
    }

    private func renderStrip() {
        let t = AppClock.elapsed
        let glyph: String, color: NSColor
        switch stripState {
        case .empty: glyph = ClaudeIndicator.restingGlyph; color = NSColor(white: 0.35, alpha: 1)
        case .idle: glyph = ClaudeIndicator.restingGlyph; color = ActivityLabel.rgb(Shimmer.base)
        case .needsInput: glyph = ClaudeIndicator.restingGlyph; color = Theme.warning
        case .working:
            glyph = ClaudeIndicator.glyph(elapsed: t)
            color = ActivityLabel.rgb(Shimmer.color(intensity: Shimmer.pulse(elapsed: t)))
        }
        stripButton.attributedTitle = Theme.attributed([(glyph, color)], font: Theme.stripFont)
        stripButton.needsDisplay = true
    }

    // MARK: Presenting

    @objc private func stripTapped() {
        mode = .overview
        present()
    }

    func present() {
        if case .page = mode { enterPage() }
        rebuild()
        PrivateTouchBar.present(bar, trayItem: Self.stripID)
        isPresented = true
        updateFrameTimer()
    }

    func close() {
        PrivateTouchBar.minimize(bar)
        isPresented = false
        updateFrameTimer()
        // The Control Strip item can disappear after a system-modal bar closes; put it back.
        PrivateTouchBar.setControlStripPresence(Self.stripID, true)
    }

    @objc private func closeTapped() {
        if mode == .overview { close() } else { show(.overview) }
    }

    func show(_ m: Mode) {
        let entering = m != mode || pageEnteredAt == nil
        mode = m
        if case .page = m, entering { enterPage() } else if case .overview = m { pageEnteredAt = nil }
        rebuild()
    }

    /// Starts the title → activity crossfade for a newly shown page.
    private func enterPage() {
        let entered = Date()
        pageEnteredAt = entered
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.titleFadeIn + Self.titleHold) { [weak self] in
            guard let self, self.pageEnteredAt == entered else { return }
            self.titleSlot?.showActivity(animated: true, duration: Self.titleFadeOut)
        }
    }

    /// Whether a page built now should still show its title.
    private var inTitlePhase: Bool {
        guard let t = pageEnteredAt else { return false }
        return Date().timeIntervalSince(t) < Self.titleFadeIn + Self.titleHold
    }

    // MARK: Paging (between sources only; ✕ goes back to the Overview)

    private var pageKeys: [SourceKey] { store.pageOrder }

    private var pagePosition: Int? {
        if case .page(let key) = mode { return pageKeys.firstIndex(of: key) }
        return nil
    }

    /// Development helper: 0 is the Overview, 1… are the pages.
    func showPage(index: Int) {
        guard index > 0, !pageKeys.isEmpty else { show(.overview); return }
        show(.page(pageKeys[(index - 1) % pageKeys.count]))
    }

    func next() { step(1) }
    func previous() { step(-1) }

    /// Moves between pages and wraps around at either end.
    private func step(_ delta: Int) {
        guard let i = pagePosition, !pageKeys.isEmpty else { return }
        let n = pageKeys.count
        show(.page(pageKeys[((i + delta) % n + n) % n]))
    }

    @objc private func panned(_ g: NSPanGestureRecognizer) {
        guard g.state == .ended, pagePosition != nil else { return }
        let dx = g.translation(in: content).x
        if dx < -40 { next() } else if dx > 40 { previous() }
    }

    // MARK: Building the bar

    private func rebuild() {
        if let ask = asks.first {
            buildAsk(ask.request)
            return
        }
        var onPage = false
        if case .page(let key) = mode, store.sources[key] != nil { onPage = true }

        // Pages get the next arrow (kept at the far right by the flexible space); the Overview doesn't.
        let items: [NSTouchBarItem.Identifier] = onPage
            ? [Self.closeID, Self.contentID, .flexibleSpace, Self.nextID]
            : [Self.closeID, Self.contentID]
        if bar.defaultItemIdentifiers != items { bar.defaultItemIdentifiers = items }
        pan.isEnabled = onPage

        if !onPage, updateOverviewInPlace() { return }

        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        activityLabels = []
        overviewButtons = [:]
        overviewKeys = []
        switch mode {
        case .page(let key) where onPage: buildPage(store.sources[key]!)
        default: buildOverview()
        }
        if ProcessInfo.processInfo.environment["TTC_DEBUG"] != nil {
            NSLog("TouchToCode: bar content width %.0f", content.fittingSize.width)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                let items = self.content.arrangedSubviews.map { v in
                    String(format: "%@ %.0f/%.0f", String(describing: type(of: v)), v.frame.width, v.fittingSize.width)
                }
                NSLog("TouchToCode: layout frame %.0f natural %.0f fitting %.0f | %@", self.content.frame.width,
                      self.naturalWidth, self.content.fittingSize.width, items.joined(separator: ", "))
            }
        }
        updateFrameTimer()
    }

    /// "⚠ Claude · local  Run: git push --force  (+1)". Deny sits far left, Allow far right.
    private func buildAsk(_ r: AskRequest) {
        let items: [NSTouchBarItem.Identifier] = [Self.denyID, Self.contentID, .flexibleSpace, Self.terminalID, Self.allowID]
        if bar.defaultItemIdentifiers != items { bar.defaultItemIdentifiers = items }
        pan.isEnabled = false

        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        activityLabels = []
        overviewButtons = [:]
        overviewKeys = []

        let source = store.sources[r.key]
        let page = source.map { PageModel.page($0) }
        let badge = page?.badge.rawValue ?? (r.key.origin == "local" ? "💻" : "🌐")
        // A hidden device has no page, but its asks still come through.
        let title = page?.title ?? "\(r.key.agent.displayName) · \(store.devices.name(for: r.key) ?? r.key.origin)"
        let verb: String
        switch (r.kind, r.toolName) {
        case (.plan, _): verb = L("Plan:")
        case (_, "Bash"), (_, "shell"), (_, "exec_command"), (_, "local_shell"): verb = L("Run:")
        default: verb = ""
        }
        // Who's asking stays put; only the command scrolls when it's long.
        var head: [(String, NSColor)] = [("⚠ ", Theme.warning), ("\(badge) \(title)", Theme.dim)]
        if !verb.isEmpty { head.append(("  \(verb)", Theme.dim)) }
        let headLabel = NSTextField.barLabel()
        headLabel.attributedStringValue = Theme.attributed(head)
        content.addArrangedSubview(headLabel)

        let label = NSTextField.barLabel()
        label.attributedStringValue = Theme.attributed([(r.summary, Theme.text)])
        var countLabel: NSTextField?
        if asks.count > 1 {
            let l = NSTextField.barLabel()
            l.attributedStringValue = Theme.attributed([("(+\(asks.count - 1))", Theme.dim)])
            countLabel = l
        }
        let fit = label.fittingSize
        let room = Self.askTextMaxWidth - headLabel.fittingSize.width - content.spacing
            - (countLabel.map { $0.fittingSize.width + content.spacing } ?? 0)
        if fit.width <= room {
            content.addArrangedSubview(label)
        } else {
            // A long command scrolls sideways (by itself, or swipe it), so Deny, Terminal and
            // Allow always stay on the bar.
            // A text field draws its text at the top of its frame, so center the label's own
            // height inside a 30 pt strip (or it sits above the button titles).
            let strip = NSView(frame: NSRect(x: 0, y: 0, width: ceil(fit.width), height: 30))
            label.frame = NSRect(x: 0, y: ((30 - fit.height) / 2).rounded(), width: ceil(fit.width), height: fit.height)
            strip.addSubview(label)
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasHorizontalScroller = false
            scroll.hasVerticalScroller = false
            scroll.horizontalScrollElasticity = .allowed
            scroll.verticalScrollElasticity = .none
            scroll.documentView = strip
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.widthAnchor.constraint(equalToConstant: max(room, 120)).isActive = true
            scroll.heightAnchor.constraint(equalToConstant: 30).isActive = true
            content.addArrangedSubview(scroll)
            startAutoScroll(scroll, for: r.id)
        }
        if let countLabel { content.addArrangedSubview(countLabel) }

        let plan = r.kind == .plan
        denyButton.attributedTitle = Theme.attributed([(plan ? L("Keep planning") : L("Deny"), Theme.critical)])
        allowButton.attributedTitle = Theme.attributed([(plan ? L("Approve") : L("Allow"), Theme.working)])
        for b in [denyButton, terminalButton, allowButton] { b.isEnabled = askArmed }
        updateFrameTimer()
    }

    private func overviewTitle(_ e: OverviewEntry) -> NSAttributedString {
        var parts: [(String, NSColor)] = [("\(e.badge.rawValue)\(e.shortLabel) ", Theme.text)]
        switch e.activity {
        case .working: parts.append(("• ", Theme.working))
        case .needsInput: parts.append(("! ", Theme.warning))
        case .idle: break
        }
        // Same convention as the source's page: Codex shows what's left (its tightest limit),
        // Claude what's used (its highest limit).
        let conv = usageDisplay.convention(for: e.key.agent)
        let rule = usageDisplay.levelRule(for: e.key.agent)
        let ctxLevel = rule.level(used: e.contextPercent), limitLevel = rule.level(used: e.highestLimit)
        parts.append(("◔\(Format.percent(conv.shown(e.contextPercent))) ", Theme.color(ctxLevel)))
        parts.append(("▮\(Format.percent(conv.shown(e.highestLimit)))", Theme.color(limitLevel)))
        if conv == .left { parts.append((" " + L("left"), Theme.dim)) }
        if ctxLevel == .critical || limitLevel == .critical { parts.append((" ⚠", Theme.critical)) }
        return Theme.attributed(parts)
    }

    /// Same sources as last time: only refresh the button titles. Returns false if a rebuild is needed.
    private func updateOverviewInPlace() -> Bool {
        let entries = PageModel.overview(store.orderedSources)
        guard !entries.isEmpty, entries.map(\.key) == overviewKeys else { return false }
        for e in entries { overviewButtons[e.key]?.attributedTitle = overviewTitle(e) }
        return true
    }

    private func buildOverview() {
        let entries = PageModel.overview(store.orderedSources)
        if entries.isEmpty {
            let l = NSTextField.barLabel()
            l.attributedStringValue = Theme.attributed([(L("Waiting for Claude Code / Codex reports…"), Theme.dim)])
            content.addArrangedSubview(l)
            return
        }
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        for e in entries {
            let key = e.key
            let button = BarButton(overviewTitle(e)) { [weak self] in self?.show(.page(key)) }
            overviewButtons[key] = button
            row.addArrangedSubview(button)
        }
        // Shows or hides the desktop window; a filled disc like ✕ and › at the ends of the bar.
        row.addArrangedSubview(BarButton.roundIcon("rectangle.on.rectangle.circle.fill", fallback: "▭",
                                                   label: L("Show/hide window")) { [weak self] in
            self?.onToggleDesktop?()
        })
        overviewKeys = entries.map(\.key)

        let fit = row.fittingSize
        guard fit.width > Self.overviewMaxWidth else {
            content.addArrangedSubview(row)
            return
        }
        // More sources than fit: a strip you can slide freely.
        row.frame = NSRect(origin: .zero, size: fit)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.documentView = row
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalToConstant: Self.overviewMaxWidth).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: fit.height).isActive = true
        content.addArrangedSubview(scroll)
    }

    private func buildPage(_ source: SourceState) {
        let p = PageModel.page(source)
        var titleText = Theme.attributed([("\(p.badge.rawValue) \(p.title)", Theme.text)])
        if let h = p.harnessLabel {
            let t = NSMutableAttributedString(attributedString: titleText)
            t.append(Theme.attributed([(" \(h)", Theme.dim)], font: Theme.smallFont))
            titleText = t
        }
        let activity = ActivityLabel.make()
        // nil until the session has worked at least once; then the same verb stays through
        // "Asking" and becomes past tense when idle.
        let verb: String? = p.key.agent == .codex
            ? p.workingSince.map { _ in "Working" }
            : p.sessionID.flatMap { id in p.workingSince.map { ClaudeIndicator.verb(for: id, since: $0, from: claudeVerbs) } }
        // Enhanced display: the action alone ("Editing…"); a tap shows just its subject
        // ("TouchBarController.swift") for a few seconds instead.
        let revealing = (revealUntil ?? .distantPast) > Date()
        var doing: String?, subjectShown = false
        if enhancedDisplay, p.activity == .working {
            // English on purpose: the activity spot reads like the agent's own spinner.
            if p.detail.compacting { doing = "Compacting…" }
            else if let tool = p.detail.tool {
                if revealing, let subject = tool.subject {
                    doing = subject.count > 30 ? String(subject.prefix(29)) + "…" : subject
                    subjectShown = true
                } else {
                    doing = tool.actionWord
                }
            }
        }
        activity.configure(agent: p.key.agent, activity: p.activity, verb: verb, doing: doing, plain: subjectShown)
        activityLabels.append(activity)

        let slot = TitleSlotView(title: titleText, activity: activity)
        if inTitlePhase {
            // Fade the title in only right after entering; later rebuilds just keep it shown.
            let fresh = pageEnteredAt.map { Date().timeIntervalSince($0) < 0.1 } ?? false
            slot.showTitle(animated: fresh, duration: Self.titleFadeIn)
        } else {
            slot.showActivity(animated: false, duration: 0)
        }
        titleSlot = slot
        if enhancedDisplay, p.activity == .working, !p.detail.compacting, p.detail.tool?.subject != nil {
            slot.onTap { [weak self] in self?.activityTapped() }
        }
        content.addArrangedSubview(slot)
        if enhancedDisplay, p.activity != .needsInput {
            // While working, the tool is in the activity itself ("✻ Running npm test…").
            // When idle: "Cooked" + "for 2m 10s". Counts follow: "+2 agents · 3/7 tasks".
            if p.activity == .idle, let primary = p.detail.primary(activity: .idle) {
                let l = NSTextField.barLabel()
                l.attributedStringValue = Theme.attributed([(primary, Theme.dim)], font: Theme.smallFont)
                content.addArrangedSubview(l)
            }
            let counts = p.detail.counts
            if !counts.isEmpty {
                let l = NSTextField.barLabel()
                l.attributedStringValue = Theme.attributed([(counts.joined(separator: " · "), Theme.text)], font: Theme.smallFont)
                content.addArrangedSubview(l)
            }
        }

        if let name = p.sessionName {
            let more = p.sessionCount > 1 ? " (\(p.sessionCount))" : ""
            let key = p.key
            // Plain dim text, no bezel; tapping it still switches between sessions.
            // The session's folder: reads as "Working… on my-proj".
            let session = BarButton(Theme.attributed([(LF("on %@", name) + more, Theme.dim)], font: Theme.smallFont)) { [weak self] in
                self?.store.cycleSession(for: key)
            }
            session.isBordered = false
            content.addArrangedSubview(session)
        }
        if let chip = modeChip(p) { content.addArrangedSubview(chip) }
        if p.key.agent == .claude, let cache = cacheLabel(p) { content.addArrangedSubview(cache) }

        let conv = usageDisplay.convention(for: p.key.agent)
        let rule = usageDisplay.levelRule(for: p.key.agent)
        // Claude calls its 5-hour window the "session" limit; Codex just says 5h.
        let fiveHourName = p.key.agent == .claude ? L("Session") : "5h"
        content.addArrangedSubview(metric(L("Context"), p.contextPercent, rule.level(used: p.contextPercent), conv, countdown: nil))
        // When the page is too wide, the reset times go first: Weekly's, then Session's.
        var five: NSView?, week: NSView?
        if let w = p.fiveHour { five = metric(fiveHourName, w.percent, rule.level(used: w.percent), conv, countdown: w); content.addArrangedSubview(five!) }
        if let w = p.weekly { week = metric(L("Weekly"), w.percent, rule.level(used: w.percent), conv, countdown: w); content.addArrangedSubview(week!) }
        for step in 0..<2 where naturalWidth > Self.comfortableWidth {
            if step == 0, let old = week, let w = p.weekly {
                let new = metric(L("Weekly"), w.percent, rule.level(used: w.percent), conv, countdown: nil)
                content.insertArrangedSubview(new, at: content.arrangedSubviews.firstIndex(of: old)!)
                content.removeArrangedSubview(old); old.removeFromSuperview()
            }
            if step == 1, let old = five, let w = p.fiveHour {
                let new = metric(fiveHourName, w.percent, rule.level(used: w.percent), conv, countdown: nil)
                content.insertArrangedSubview(new, at: content.arrangedSubviews.firstIndex(of: old)!)
                content.removeArrangedSubview(old); old.removeFromSuperview()
            }
        }

        if let stale = p.staleFor {
            let l = NSTextField.barLabel()
            l.attributedStringValue = Theme.attributed([(Format.age(stale), Theme.dim)], font: Theme.smallFont)
            content.addArrangedSubview(l)
        }

    }

    /// "cache 58m": time left on Claude's prompt cache since the turn ended. Amber in the last
    /// 5 minutes, "cache cold" once expired. Hidden while Claude works.
    private func cacheLabel(_ p: PageContent) -> NSView? {
        guard let state = CacheCountdown.state(workEndedAt: p.workEndedAt, ttl: cacheTTL, now: Date()) else { return nil }
        let text: String, color: NSColor
        switch state {
        case .warm(let left):
            text = LF("cache %@", Format.countdown(until: Date().addingTimeInterval(left), now: Date()) ?? "1m")
            color = left <= 5 * 60 ? Theme.warning : Theme.dim
        case .cold:
            text = L("cache cold")
            color = NSColor(white: 0.4, alpha: 1)
        }
        let l = NSTextField.barLabel()
        l.attributedStringValue = Theme.attributed([(text, color)], font: Theme.smallFont)
        return l
    }

    /// The permission mode chip. Display-only unless the experimental permission switch is on
    /// and Shift+Tab would reach exactly this session's terminal.
    private func modeChip(_ p: PageContent) -> NSView? {
        guard let label = PermissionModeLabel.label(p.permissionMode) else { return nil }
        var text = label.text
        if let pending = modeSwitchPending[p.key] {
            if p.permissionMode == pending.from, Date().timeIntervalSince(pending.at) < Self.modeSwitchWait {
                text = "…"
            } else {
                modeSwitchPending[p.key] = nil
            }
        }
        let color = label.risky ? Theme.critical : Theme.dim

        if let source = store.sources[p.key],
           PermissionSwitch.check(enabled: permissionSwitch, source: source, isLocal: p.badge == .local,
                                  frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) == nil {
            let key = p.key
            let button = BarButton(Theme.attributed([("⇧⇥ ", Theme.dim), (text, label.risky ? Theme.critical : Theme.text)],
                                                    font: Theme.smallFont)) { [weak self] in self?.switchMode(key) }
            return button
        }
        let l = NSTextField.barLabel()
        l.attributedStringValue = Theme.attributed([(text, color)], font: Theme.smallFont)
        return l
    }

    /// Experimental: sends Shift+Tab to the session's terminal (Claude cycles its modes, Codex
    /// toggles Default ↔ Plan). Checks again at tap time, since the frontmost app may have changed.
    private func switchMode(_ key: SourceKey) {
        guard let source = store.sources[key] else { return }
        let page = PageModel.page(source)
        guard PermissionSwitch.check(enabled: permissionSwitch, source: source, isLocal: page.badge == .local,
                                     frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) == nil
        else { rebuild(); return }
        guard KeySender.isTrusted(prompt: true) else { return }   // macOS asks for Accessibility once
        KeySender.shiftTab()
        modeSwitchPending[key] = (Date(), page.permissionMode)
        rebuild()
    }

    /// "ctx ━━━○── 58%", "5h ━○──── 22% ⟳1h11m": label, slider-style meter, value, countdown.
    /// `usedPct` is always the used percentage; `conv` decides whether it shows as used or left.
    static let maxPageWidth: CGFloat = 900

    // MARK: Auto-scroll (long ask commands)

    /// Glides a long command to its end and back while the ask waits (AutoScroll), from when the
    /// buttons arm. A swipe by the user stops it for that ask; Reduce Motion turns it off.
    private func startAutoScroll(_ scroll: NSScrollView, for id: String) {
        if askScrollFor != id {
            askScrollFor = id
            askScrollStart = nil
            askScrollUser = nil
        }
        askScroll = scroll
        // Only a real swipe starts a live scroll; layout nudges don't.
        let nc = NotificationCenter.default
        nc.removeObserver(self, name: NSScrollView.willStartLiveScrollNotification, object: nil)
        nc.removeObserver(self, name: NSScrollView.didEndLiveScrollNotification, object: nil)
        nc.addObserver(self, selector: #selector(askSwiped(_:)), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        nc.addObserver(self, selector: #selector(askSwiped(_:)), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        if let user = askScrollUser {
            setAskScroll(user)
            return
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        setAskScroll(autoOffset())
        if askScrollTimer == nil {
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.autoScrollTick() }
            RunLoop.main.add(t, forMode: .common)
            askScrollTimer = t
        }
    }

    private func autoOffset() -> CGFloat {
        guard let scroll = askScroll, askArmed else { return 0 }
        if askScrollStart == nil { askScrollStart = Date() }
        let distance = (scroll.documentView?.frame.width ?? 0) - scroll.contentView.bounds.width
        return CGFloat(AutoScroll.offset(at: Date().timeIntervalSince(askScrollStart!), distance: Double(distance)))
    }

    private func autoScrollTick() {
        guard askScroll != nil, askScrollUser == nil, !asks.isEmpty else { stopAutoScroll(); return }
        setAskScroll(autoOffset())
    }

    private func setAskScroll(_ x: CGFloat) {
        guard let scroll = askScroll else { return }
        scroll.contentView.scroll(to: NSPoint(x: x, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The user swiped the strip: auto-scroll stops for this ask, and rebuilds keep their position.
    @objc private func askSwiped(_ n: Notification) {
        guard let scroll = n.object as? NSScrollView else { return }
        askScrollUser = scroll.contentView.bounds.origin.x
        askScrollTimer?.invalidate()
        askScrollTimer = nil
    }

    private func stopAutoScroll() {
        askScrollTimer?.invalidate()
        askScrollTimer = nil
        askScroll = nil
    }
    /// The ask text's share of the bar, leaving room for Deny, Terminal and Allow.
    static let askTextMaxWidth: CGFloat = 600
    /// What fits beside ✕ and › without squeezing labels; past it the reset times go.
    static let comfortableWidth: CGFloat = 850

    /// Shows the tool's subject instead of its action for a few seconds (tap again to go back).
    private func activityTapped() {
        let showing = (revealUntil ?? .distantPast) > Date()
        let until = Date().addingTimeInterval(Self.revealDuration)
        revealUntil = showing ? nil : until
        rebuild()
        guard !showing else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.revealDuration + 0.05) { [weak self] in
            guard let self, self.revealUntil == until else { return }
            self.revealUntil = nil
            if self.isPresented { self.rebuild() }
        }
    }

    /// The width the page's items want (before the cap squeezes them).
    private var naturalWidth: CGFloat {
        let views = content.arrangedSubviews.filter { !$0.isHidden }
        return views.reduce(0) { $0 + $1.fittingSize.width } + content.spacing * CGFloat(max(views.count - 1, 0))
    }

    private func metric(_ name: String, _ usedPct: Double?, _ level: Level, _ conv: UsageConvention,
                        countdown w: WindowDisplay?) -> NSView {
        let pct = conv.shown(usedPct)
        let label = NSTextField.barLabel()
        label.attributedStringValue = Theme.attributed([(name, Theme.dim)], font: Theme.smallFont)

        let value = NSTextField.barLabel()
        var parts: [(String, NSColor)] = [(Format.percent(pct), Theme.color(level))]
        if conv == .left, pct != nil { parts.append((" " + L("left"), Theme.dim)) }
        if let w {
            if w.hasReset { parts.append((" " + L("reset"), Theme.dim)) }
            else if let c = w.countdown { parts.append((" ⟳\(c)", Theme.dim)) }
        }
        value.attributedStringValue = Theme.attributed(parts)

        // Enhanced display needs room for the tool and counts, so its meters are shorter.
        let meter = MeterView(percent: pct, color: Theme.color(level), width: enhancedDisplay ? 48 : 80)
        let row = NSStackView(views: [label, meter, value])
        row.orientation = .horizontal
        row.spacing = 4
        row.alignment = .centerY
        return row
    }


    // MARK: Animation

    private func updateFrameTimer() {
        let needed = isPresented && activityLabels.contains { $0.isAnimating }
        if ProcessInfo.processInfo.environment["TTC_DEBUG"] != nil {
            NSLog("TouchToCode: frame timer needed=%d presented=%d labels=%d running=%d",
                  needed ? 1 : 0, isPresented ? 1 : 0, activityLabels.count, frameTimer == nil ? 0 : 1)
        }
        if needed, frameTimer == nil {
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                self?.activityLabels.forEach { $0.render() }
                if ProcessInfo.processInfo.environment["TTC_DEBUG"] != nil, let l = self?.activityLabels.first,
                   l.attributedStringValue.length > 3 {
                    let c = l.attributedStringValue.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor
                    NSLog("TouchToCode: frame t=%.2f char3=%.0f inWindow=%d",
                          AppClock.elapsed, (c?.redComponent ?? 0) * 255, l.window == nil ? 0 : 1)
                }
            }
            RunLoop.main.add(t, forMode: .common)
            frameTimer = t
        } else if !needed {
            frameTimer?.invalidate()
            frameTimer = nil
        }
    }

    /// Development: writes the text of everything on the bar (buttons and labels, in order) to a
    /// file, to check wording and translations without a Touch Bar.
    func snapshot(to url: URL) {
        func texts(_ v: NSView) -> [String] {
            if let b = v as? NSButton { return [b.attributedTitle.string] }
            if let t = v as? NSTextField { return [t.attributedStringValue.string] }
            return v.subviews.flatMap(texts)
        }
        var line = texts(content).filter { !$0.isEmpty }
        if bar.defaultItemIdentifiers.contains(Self.denyID) {
            line = [denyButton.attributedTitle.string] + line + [terminalButton.attributedTitle.string, allowButton.attributedTitle.string]
        }
        try? (line.joined(separator: " | ") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: NSTouchBarDelegate

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        switch id {
        case Self.closeID:
            let item = NSCustomTouchBarItem(identifier: id)
            item.view = BarButton.close { [weak self] in self?.closeTapped() }
            return item
        case Self.denyID, Self.terminalID, Self.allowID:
            let item = NSCustomTouchBarItem(identifier: id)
            item.view = id == Self.denyID ? denyButton : (id == Self.allowID ? allowButton : terminalButton)
            return item
        case Self.nextID:
            let item = NSCustomTouchBarItem(identifier: id)
            item.view = BarButton.next { [weak self] in self?.next() }
            return item
        case Self.contentID:
            let item = NSCustomTouchBarItem(identifier: id)
            item.view = content
            return item
        default:
            return nil
        }
    }
}
