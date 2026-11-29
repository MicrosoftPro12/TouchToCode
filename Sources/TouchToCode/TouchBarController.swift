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

    enum Mode: Equatable {
        case overview
        case page(SourceKey)
    }

    private let store: Store
    private(set) var mode: Mode = .overview
    private(set) var isPresented = false

    private let stripItem = NSCustomTouchBarItem(identifier: TouchBarController.stripID)
    private let stripButton = NSButton(title: "TTC", target: nil, action: nil)
    private let content = NSStackView()
    private var activityLabels: [ActivityLabel] = []
    private var frameTimer: Timer?
    private let pan = NSPanGestureRecognizer()
    /// Claude's `spinnerVerbs` if set, else TouchToCode's own `spinnerVerbs`, else the bundled
    /// verbs (read at launch).
    private let claudeVerbs: [String] = {
        func json(_ url: URL) -> [String: Any]? {
            (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        }
        let claude = json(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json"))
        return ClaudeIndicator.verbs(claudeSettings: claude, appConfig: json(AppConfig.file))
    }()

    /// Overview: buttons by source, so a refresh updates titles in place instead of rebuilding
    /// (a rebuild would interrupt a scroll in progress).
    private var overviewButtons: [SourceKey: BarButton] = [:]
    private var overviewKeys: [SourceKey] = []
    static let overviewMaxWidth: CGFloat = 880

    /// When the current page was entered. Its title shows for `titleHold` seconds, then
    /// fades out to the activity label (the sweep already says which agent it is).
    private var pageEnteredAt: Date?
    private weak var titleSlot: TitleSlotView?
    static let titleFadeIn: TimeInterval = 0.25
    static let titleHold: TimeInterval = 1.4
    static let titleFadeOut: TimeInterval = 0.45

    private lazy var bar: NSTouchBar = {
        let b = NSTouchBar()
        b.delegate = self
        b.defaultItemIdentifiers = [Self.closeID, Self.contentID]
        return b
    }()

    private let usageDisplay: UsageDisplay

    init(store: Store, usageDisplay: UsageDisplay = .agent) {
        self.store = store
        self.usageDisplay = usageDisplay
        super.init()
        content.orientation = .horizontal
        content.spacing = 8
        content.alignment = .centerY
        // The Touch Bar hides an item wider than the space it has, so cap the width;
        // only the page title is allowed to truncate.
        content.translatesAutoresizingMaskIntoConstraints = false
        content.widthAnchor.constraint(lessThanOrEqualToConstant: 900).isActive = true
        pan.target = self
        pan.action = #selector(panned(_:))
        pan.allowedTouchTypes = .direct
        content.addGestureRecognizer(pan)
    }

    func install() {
        stripButton.target = self
        stripButton.action = #selector(stripTapped)
        stripButton.bezelStyle = .rounded
        stripItem.view = stripButton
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
        let strip = PageModel.controlStrip(store.orderedSources)
        stripButton.attributedTitle = Self.stripTitle(strip, hasSources: !store.order.isEmpty,
                                                      conv: usageDisplay.controlStripConvention,
                                                      rule: usageDisplay.controlStripRule)
        if case .page(let key) = mode, store.sources[key] == nil { mode = .overview }
        // Don't rebuild mid-crossfade: that would cut the title animation short.
        if let t = pageEnteredAt, Date().timeIntervalSince(t) < Self.titleFadeIn + Self.titleHold + Self.titleFadeOut + 0.1 {
            return
        }
        if isPresented { rebuild() }
    }

    /// Values come in as used; `conv` decides whether they show as used or left. Colors follow usage.
    static func stripTitle(_ s: ControlStripContent, hasSources: Bool, conv: UsageConvention = .used,
                           rule: LevelRule = .claude) -> NSAttributedString {
        guard hasSources else { return Theme.attributed([("TTC", Theme.dim)], font: Theme.smallFont) }
        // Control Strip slots are narrow (~60 pt): "•58 ▮75" — state dot, context, highest limit.
        var parts: [(String, NSColor)] = []
        if s.anyNeedsInput { parts.append(("!", Theme.warning)) }
        else if s.anyWorking { parts.append(("•", Theme.working)) }
        parts.append((short(conv.shown(s.contextPercent)), Theme.color(rule.level(used: s.contextPercent))))
        parts.append((" ▮" + short(conv.shown(s.highestLimit)), Theme.color(rule.level(used: s.highestLimit))))
        return Theme.attributed(parts, font: Theme.smallFont)
    }

    private static func short(_ p: Double?) -> String { p.map { "\(Int($0.rounded()))" } ?? "–" }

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

    private var pageKeys: [SourceKey] { store.order }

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
        }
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
        if conv == .left { parts.append((" left", Theme.dim)) }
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
            l.attributedStringValue = Theme.attributed([("Waiting for Claude Code / Codex reports…", Theme.dim)])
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
        activity.configure(agent: p.key.agent, activity: p.activity, verb: verb)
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
        content.addArrangedSubview(slot)

        if let name = p.sessionName {
            let more = p.sessionCount > 1 ? " (\(p.sessionCount))" : ""
            let key = p.key
            // Plain dim text, no bezel; tapping it still switches between sessions.
            let session = BarButton(Theme.attributed([("\(name)\(more)", Theme.dim)], font: Theme.smallFont)) { [weak self] in
                self?.store.cycleSession(for: key)
            }
            session.isBordered = false
            content.addArrangedSubview(session)
        }

        let conv = usageDisplay.convention(for: p.key.agent)
        let rule = usageDisplay.levelRule(for: p.key.agent)
        content.addArrangedSubview(metric("ctx", p.contextPercent, rule.level(used: p.contextPercent), conv, countdown: nil))
        if let w = p.fiveHour { content.addArrangedSubview(metric("5h", w.percent, rule.level(used: w.percent), conv, countdown: w)) }
        if let w = p.weekly { content.addArrangedSubview(metric("7d", w.percent, rule.level(used: w.percent), conv, countdown: w)) }

        if let stale = p.staleFor {
            let l = NSTextField.barLabel()
            l.attributedStringValue = Theme.attributed([(Format.age(stale), Theme.dim)], font: Theme.smallFont)
            content.addArrangedSubview(l)
        }

    }

    /// "ctx ━━━○── 58%", "5h ━○──── 22% ⟳1h11m": label, slider-style meter, value, countdown.
    /// `usedPct` is always the used percentage; `conv` decides whether it shows as used or left.
    private func metric(_ name: String, _ usedPct: Double?, _ level: Level, _ conv: UsageConvention,
                        countdown w: WindowDisplay?) -> NSView {
        let pct = conv.shown(usedPct)
        let label = NSTextField.barLabel()
        label.attributedStringValue = Theme.attributed([(name, Theme.dim)], font: Theme.smallFont)

        let value = NSTextField.barLabel()
        var parts: [(String, NSColor)] = [(Format.percent(pct), Theme.color(level))]
        if conv == .left, pct != nil { parts.append((" left", Theme.dim)) }
        if let w {
            if w.hasReset { parts.append((" reset", Theme.dim)) }
            else if let c = w.countdown { parts.append((" ⟳\(c)", Theme.dim)) }
        }
        value.attributedStringValue = Theme.attributed(parts)

        let meter = MeterView(percent: pct, color: Theme.color(level))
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

    // MARK: NSTouchBarDelegate

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        switch id {
        case Self.closeID:
            let item = NSCustomTouchBarItem(identifier: id)
            item.view = BarButton.close { [weak self] in self?.closeTapped() }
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
