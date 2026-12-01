import AppKit
import TouchToCodeCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let config = AppConfig.load()
    private let store = Store()
    private lazy var server = HTTPServer(config: config.serverConfig)
    private lazy var touchBar = TouchBarController(store: store, usageDisplay: config.usageDisplay,
                                                       permissionSwitch: config.permissionSwitch,
                                                       cacheTTL: config.claudeCacheMinutes * 60)
    private var statusItem: NSStatusItem?
    private var serverState: HTTPServer.State = .starting
    private let settingsWindow = SettingsWindowController()
    private lazy var desktop = DesktopController(store: store)
    private lazy var remotes = RemoteManager(localPort: Int(config.port))
    private lazy var devices = DevicesManager(store: store)
    private lazy var cleanup = CleanupModel(remotes: remotes)
    private var statusMenu = NSMenu()
    private var tick: Timer?
    private var ticks = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.onChange = { [weak self] in self?.touchBar.refresh(); self?.desktop.refresh() }
        let raw = (try? Data(contentsOf: AppConfig.file))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        store.devices = DeviceList(config: raw)
        store.onNewDevice = { [weak self] in self?.devices.save(); self?.devices.refresh() }

        server.onReport = { [weak self] data in
            // Decode off the main thread; apply on main, where the store and UI live.
            guard let env = try? Envelope.decode(data) else { return }
            let now = Date()
            DispatchQueue.main.async { self?.store.apply(env, now: now) }
        }
        server.onAsk = { [weak self] data, id, respond in
            guard let env = try? Envelope.decode(data), env.kind == .ask else {
                respond(AskDecision.terminal.responseJSON(kind: .tool))
                return
            }
            let request = AskParser.request(from: env, id: id)
            DispatchQueue.main.async {
                guard let self else { respond(AskDecision.terminal.responseJSON(kind: .tool)); return }
                self.store.apply(env)              // marks the session as needing input
                self.touchBar.receiveAsk(request, respond: respond)
            }
        }
        server.onAskGone = { [weak self] id in
            DispatchQueue.main.async { self?.touchBar.askGone(id: id) }
        }
        if ProcessInfo.processInfo.environment["TTC_DEBUG"] != nil {
            server.debugAnswer = { [weak self] word in
                DispatchQueue.main.sync { self?.touchBar.debugAnswer(word) ?? false }
            }
        }
        server.stateProvider = { [weak self] in
            DispatchQueue.main.sync { self.map { StateDump.json($0.store) } ?? Data("{}".utf8) }
        }
        server.onStateChange = { [weak self] state in
            DispatchQueue.main.async {
                self?.serverState = state
                self?.rebuildMenu()
            }
        }
        do {
            try server.start()
        } catch {
            serverState = .failed(error.localizedDescription)
        }

        touchBar.enhancedDisplay = config.enhancedDisplay
        touchBar.install()
        setUpStatusItem()

        // Desktop window: mirrors the Touch Bar and its asks.
        desktop.apply(config)
        desktop.model.onAnswer = { [weak self] d in self?.touchBar.answerCurrentAsk(d) }
        touchBar.onAsksChanged = { [weak self] a, n in self?.desktop.asksChanged(current: a, count: n) }
        touchBar.onToggleDesktop = { [weak self] in self?.desktop.toggle() }
        remotes.startAll()
        HotKeys.set(.toggle, config.shortcuts.toggle, press: { [weak self] in self?.desktop.toggle() })

        // Countdowns and staleness once a second; pruning every 30 s.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.ticks += 1
            if self.ticks % 30 == 0 { self.store.prune() }
            self.touchBar.refresh()
            self.desktop.refresh()
        }
        RunLoop.main.add(t, forMode: .common)
        tick = t

        // Development: `open build/TouchToCode.app --args --show [--page N]` opens the full bar.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--show") {
            let page = args.firstIndex(of: "--page").flatMap { args.indices.contains($0 + 1) ? Int(args[$0 + 1]) : nil }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self else { return }
                self.touchBar.present()
                if let page { self.touchBar.showPage(index: page) }
            }
        }

        // Development: `--desktop` opens the desktop window; `--desktop-snapshot <png>` renders it at 6 s.
        if args.contains("--desktop") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.desktop.open() }
        }
        if let i = args.firstIndex(of: "--desktop-snapshot"), args.indices.contains(i + 1) {
            let out = URL(fileURLWithPath: args[i + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.desktop.snapshot(to: out) }
        }

        // Development: `--bar-snapshot <png>` renders the bar 6 s after launch (use with --show).
        if let i = args.firstIndex(of: "--bar-snapshot"), args.indices.contains(i + 1) {
            let out = URL(fileURLWithPath: args[i + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.touchBar.snapshot(to: out) }
        }

        // Development: `--settings` opens the Settings window at launch.
        if args.contains("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.showSettings() }
        }
        if let i = args.firstIndex(of: "--settings-snapshot"), args.indices.contains(i + 1) {
            let out = URL(fileURLWithPath: args[i + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.openSettings(activate: false)
                if let j = args.firstIndex(of: "--settings-pane"), args.indices.contains(j + 1), let n = Int(args[j + 1]) {
                    self?.settingsWindow.select(paneIndex: n)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.settingsWindow.snapshot(to: out) }
            }
        }

        if !PrivateTouchBar.isAvailable {
            NSLog("TouchToCode: system-modal Touch Bar API not found; only the menu bar item will work.")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        devices.save()                       // last-seen times; skipped after a clean-up
        touchBar.uninstall()
        remotes.stopAll()
        server.stop()
    }

    // MARK: Menu bar item (v0: status, setup snippets, quit)

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let image = NSImage(systemSymbolName: "rectangle.split.3x1", accessibilityDescription: "TouchToCode") {
            image.isTemplate = true
            item.button?.image = image
        } else {
            item.button?.title = "TTC"
        }
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
        rebuildMenu()
    }

    private func rebuildMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()
        let status: String
        switch serverState {
        case .starting: status = L("Starting listener…")
        case .ready(let port): status = LF("Listening on %@", "\(config.host):\(port)")
        case .failed(let msg): status = LF("Listener failed: %@", msg)
        }
        menu.addItem(withTitle: status, action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        addItem(menu, L("Show Window"), #selector(toggleDesktop))
        addItem(menu, L("Show on Touch Bar"), #selector(showBar))
        let settings = NSMenuItem(title: L("Settings…"), action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        addItem(menu, L("Copy Claude Code Setup"), #selector(copyClaudeSetup))
        addItem(menu, L("Copy Codex Setup"), #selector(copyCodexSetup))
        addItem(menu, L("Open ~/.touchtocode"), #selector(openFolder))
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Quit TouchToCode"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusMenu = menu
    }

    private func addItem(_ menu: NSMenu, _ title: String, _ action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func showBar() { touchBar.present() }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            statusItem?.menu = statusMenu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else {
            desktop.toggle()
        }
    }

    @objc private func toggleDesktop() { desktop.toggle() }

    @objc private func showSettings() { openSettings(activate: true) }

    private func openSettings(activate: Bool) {
        let listening: String
        switch serverState {
        case .ready(let port): listening = LF("Listening on %@", "\(config.host):\(port)")
        case .starting: listening = L("Starting listener…")
        case .failed(let msg): listening = LF("Listener failed: %@", msg)
        }
        settingsWindow.show(listening: listening, activate: activate, remotes: remotes,
                            devices: devices, cleanup: cleanup,
                            onApply: { [weak self] c in
                                self?.touchBar.apply(c)
                                self?.desktop.apply(c)
                                HotKeys.set(.toggle, c.shortcuts.toggle, press: { self?.desktop.toggle() })
                            },
                            copyClaude: { [weak self] in self?.copyClaudeSetup() },
                            copyCodex: { [weak self] in self?.copyCodexSetup() })
    }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: AppConfig.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(AppConfig.directory)
    }

    @objc private func copyClaudeSetup() { copy(SetupSnippets.claude(config: config)) }
    @objc private func copyCodexSetup() { copy(SetupSnippets.codex(config: config)) }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
