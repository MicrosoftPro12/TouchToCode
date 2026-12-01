import AppKit
import SwiftUI
import TouchToCodeCore

/// Everything in ~/.touchtocode/config.json, editable without touching the file.
/// Changes are saved at once (text fields on Return or "Save") and applied to the bar live;
/// only the port needs a restart.
final class SettingsModel: ObservableObject {
    enum CacheChoice: String, CaseIterable, Identifiable {
        case account, apiKey, custom, off
        var id: String { rawValue }
        var title: String {
            switch self {
            case .account: return L("60 min (Claude account)")
            case .apiKey: return L("5 min (API key)")
            case .custom: return L("Custom")
            case .off: return L("Off")
            }
        }
    }

    @Published var usageDisplay: UsageDisplay { didSet { save(["usageDisplay": usageDisplay.rawValue]) } }
    @Published var language: AppLanguage {
        didSet {
            save(["language": language == .system ? nil : language.rawValue])
            if !loading { note = L("Restart TouchToCode to change the language.") }
        }
    }
    @Published var permissionSwitch: Bool { didSet { save(["permissionSwitch": permissionSwitch]) } }
    @Published var enhancedDisplay: Bool {
        didSet {
            save(["enhancedDisplay": enhancedDisplay])
            refreshHookStatus()
            if !loading { note = L("Install the hooks again (Hooks tab, and Set Up for remote machines) to apply this.") }
        }
    }
    @Published var cacheChoice: CacheChoice { didSet { saveCache() } }
    @Published var customMinutes: Int { didSet { if cacheChoice == .custom { saveCache() } } }
    @Published var desktopTint: Double { didSet { save(["desktopTint": desktopTint, "desktopOpacity": nil]) } }
    @Published var bubbleHold: Double { didSet { save(["bubbleHoldSeconds": bubbleHold]) } }
    @Published var popupStyle: PopupStyle { didSet { save(["desktopPopup": popupStyle.rawValue]) } }
    @Published var shortcuts: DesktopShortcuts {
        didSet {
            save(["shortcuts": shortcuts.json, "approveHoldSeconds": shortcuts.approveHoldSeconds,
                  "denyHoldSeconds": shortcuts.denyHoldSeconds, "desktopShortcut": nil])
        }
    }
    @Published var verbsReplace: Bool
    @Published var verbsText: String
    @Published var port: String
    @Published var token: String

    @Published var accessibilityGranted = KeySender.isTrusted(prompt: false)
    @Published var claudeOverridesVerbs = false
    @Published var ttcStatus = ""
    @Published var note = ""
    /// Selected tab (development: TTC_SETTINGS_TAB picks the first one shown).
    @Published var tab = Int(ProcessInfo.processInfo.environment["TTC_SETTINGS_TAB"] ?? "") ?? 0
    let listening: String

    // Hook install
    @Published var hooksForProject = false { didSet { refreshHookStatus() } }
    @Published var projectFolder: URL? { didSet { refreshHookStatus() } }
    @Published var hookClaude = true
    @Published var hookCodex = true
    @Published var claudeHookStatus = ""
    @Published var codexHookStatus = ""
    private let home = FileManager.default.homeDirectoryForCurrentUser

    private var scope: HookFiles.Scope? {
        if !hooksForProject { return .everywhere }
        return projectFolder.map { .project($0) }
    }

    func refreshHookStatus() {
        guard let scope else { claudeHookStatus = ""; codexHookStatus = ""; return }
        func status(_ t: HookInstaller.Tool) -> String {
            let file = HookFiles.file(for: t, scope: scope, home: home).path.replacingOccurrences(of: home.path, with: "~")
            guard HookFiles.isInstalled(t, scope: scope, home: home) else { return LF("Not installed · %@", file) }
            let enhanced = HookFiles.isEnhanced(t, scope: scope, home: home)
            var text = LF("Installed in %@", file)
            if enhanced { text += " · " + L("enhanced") }
            if enhanced != enhancedDisplay { text += " · " + L("install again to match Enhanced display") }
            return text
        }
        claudeHookStatus = status(.claude)
        codexHookStatus = status(.codex)
    }

    func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("Choose")
        panel.message = L("Choose the project folder to install TouchToCode's hooks in.")
        if panel.runModal() == .OK, let url = panel.url { projectFolder = url }
    }

    func applyHooks(remove: Bool) {
        guard let scope else { note = L("Choose a project folder first."); return }
        let tools = [hookClaude ? HookInstaller.Tool.claude : nil, hookCodex ? .codex : nil].compactMap { $0 }
        guard !tools.isEmpty else { note = L("Pick Claude Code, Codex, or both."); return }
        do {
            if !remove, TtcInstaller.state() == .notInstalled { try TtcInstaller.install() }
            var changed: [String] = []
            for t in tools {
                let url = try HookFiles.apply(t, scope: scope, home: home, ttcPath: TtcInstaller.installed.path,
                                              remove: remove, enhanced: enhancedDisplay)
                changed.append(url.path.replacingOccurrences(of: home.path, with: "~"))
            }
            if case .project(let dir) = scope {
                // Remembered so Clean Up can find it later.
                let still = [HookInstaller.Tool.claude, .codex].contains { HookFiles.isInstalled($0, scope: scope, home: home) }
                CleanupModel.recordProject(dir, installed: still)
            }
            let files = changed.joined(separator: L(" and "))
            if remove {
                note = LF("Removed from %@.", files)
            } else {
                var n = LF("Installed in %@.", files)
                if tools.contains(.codex) { n += " " + L("Approve the new hooks once in Codex.") }
                if hooksForProject { n += " " + L("Restart sessions in that folder to use them.") }
                note = n
            }
        } catch {
            note = error.localizedDescription
        }
        refreshStatus()
        refreshHookStatus()
    }

    private var loading = true
    private let onApply: (AppConfig) -> Void

    init(listening: String, onApply: @escaping (AppConfig) -> Void) {
        self.listening = listening
        self.onApply = onApply
        let c = AppConfig.load()
        let raw = (try? Data(contentsOf: AppConfig.file))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        usageDisplay = c.usageDisplay
        language = c.language
        desktopTint = c.desktopTint
        bubbleHold = c.bubbleHoldSeconds
        popupStyle = c.popupStyle
        shortcuts = c.shortcuts
        permissionSwitch = c.permissionSwitch
        enhancedDisplay = c.enhancedDisplay
        switch c.claudeCacheMinutes {
        case 60: cacheChoice = .account
        case 5: cacheChoice = .apiKey
        case 0: cacheChoice = .off
        default: cacheChoice = .custom
        }
        customMinutes = max(1, Int(c.claudeCacheMinutes == 0 ? 60 : c.claudeCacheMinutes))
        let sv = raw["spinnerVerbs"] as? [String: Any]
        verbsReplace = (sv?["mode"] as? String) == "replace"
        verbsText = ((sv?["verbs"] as? [Any])?.compactMap { $0 as? String } ?? []).joined(separator: "\n")
        port = String(c.port)
        token = c.token ?? ""
        loading = false
        refreshStatus()
    }

    /// Re-reads things that change outside the app: Accessibility, Claude's own verbs, ttc.
    func refreshStatus() {
        accessibilityGranted = KeySender.isTrusted(prompt: false)
        let claude = (try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json")))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        claudeOverridesVerbs = ClaudeIndicator.verbs(claudeSettings: claude) != ClaudeIndicator.bundledVerbs
        ttcStatus = TtcInstaller.state().text
        refreshHookStatus()
    }

    func saveVerbs() {
        let verbs = ConfigFile.parseVerbs(verbsText)
        save(["spinnerVerbs": verbs.isEmpty ? nil : ["mode": verbsReplace ? "replace" : "append", "verbs": verbs]])
        note = verbs.isEmpty ? L("Using the bundled verbs.") : L("Verbs saved.")
    }

    func saveConnection() {
        var updates: [String: Any?] = ["token": token.isEmpty ? nil : token]
        if let p = UInt16(port), p > 0 { updates["port"] = Int(p) }
        save(updates)
        note = L("Saved. Restart TouchToCode to use a new port or token.")
    }

    private func saveCache() {
        switch cacheChoice {
        case .account: save(["claudeCacheMinutes": 60])
        case .apiKey: save(["claudeCacheMinutes": 5])
        case .off: save(["claudeCacheMinutes": 0])
        case .custom: save(["claudeCacheMinutes": max(1, customMinutes)])
        }
    }

    private func save(_ updates: [String: Any?]) {
        guard !loading else { return }
        do {
            try ConfigFile.save(updates, to: AppConfig.file)
            onApply(AppConfig.load())
        } catch {
            note = LF("Couldn't save: %@", error.localizedDescription)
        }
    }
}

/// Installs the copy of `ttc` bundled in the app to ~/.touchtocode/bin/ttc.
enum TtcInstaller {
    static var bundled: URL? { Bundle.main.url(forResource: "ttc", withExtension: nil) }
    static var installed: URL { AppConfig.binDirectory.appendingPathComponent("ttc") }

    enum State {
        case notInstalled, outdated, installed
        var text: String {
            switch self {
            case .notInstalled: return L("Not installed")
            case .outdated: return L("Installed (older than this app's copy)")
            case .installed: return L("Installed")
            }
        }
    }

    static func state() -> State {
        let fm = FileManager.default
        guard fm.fileExists(atPath: installed.path) else { return .notInstalled }
        if let b = bundled, let a = try? Data(contentsOf: b), let i = try? Data(contentsOf: installed), a != i {
            return .outdated
        }
        return .installed
    }

    static func install() throws {
        guard let source = bundled else {
            throw NSError(domain: "TouchToCode", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L("This build has no bundled ttc. Run `make collectors`.")])
        }
        let fm = FileManager.default
        try fm.createDirectory(at: AppConfig.binDirectory, withIntermediateDirectories: true)
        let tmp = AppConfig.binDirectory.appendingPathComponent(".ttc.new")
        try? fm.removeItem(at: tmp)
        try fm.copyItem(at: source, to: tmp)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.path)
        _ = try fm.replaceItemAt(installed, withItemAt: tmp)
    }
}

/// One Settings pane. The window shows them as toolbar tabs and fits itself to each one.
struct SettingsView: View {
    enum Pane: Int, CaseIterable {
        case general, desktop, devices, permissions, hooks, remote, connection, cleanup
        var title: String {
            ["General", "Desktop", "Devices", "Permissions", "Hooks", "Remote", "Connection", "Clean Up"][rawValue]
        }
        /// Standard SF Symbols, as in other Mac settings windows.
        var symbol: String {
            ["gearshape", "macwindow", "rectangle.stack", "hand.raised", "link", "server.rack", "network", "trash"][rawValue]
        }
    }

    @ObservedObject var model: SettingsModel
    @ObservedObject var remotes: RemoteManager
    let devices: DevicesManager
    let cleanup: CleanupModel
    @State private var editingRemote: String?
    @State private var newKind: RemoteMachine.Kind = .ssh
    @State private var newHost = ""
    let pane: Pane
    let copyClaude: () -> Void
    let copyCodex: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch pane {
            case .general: general
            case .desktop: desktop
            case .permissions: permissions
            case .hooks: hooks
            case .remote: remote
            case .connection: connection
            case .devices: DevicesPane(devices: devices)
            case .cleanup: CleanupPane(model: cleanup, remotes: remotes)
            }
            if !model.note.isEmpty {
                Divider()
                Text(model.note).font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 640, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.refreshStatus() }
    }

    // MARK: Tabs

    private var general: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("Display") {
                Picker("Usage numbers", selection: $model.usageDisplay) {
                    Text("Each tool's own way").tag(UsageDisplay.agent)
                    Text("Remaining").tag(UsageDisplay.remaining)
                    Text("Used").tag(UsageDisplay.used)
                }
                hint("Each tool's own: Claude shows used, Codex shows left. Yellow and red always mean running low.")
                Picker("Language", selection: $model.language) {
                    ForEach(AppLanguage.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                hint("Takes effect after restarting TouchToCode.")
                Toggle("Enhanced display (experimental)", isOn: $model.enhancedDisplay)
                hint("Also shows the running tool (“Running npm test”, “Editing Store.swift”), subagents, compacting, task progress and how long the last turn took. Only a tool's name and a short subject leave the machine: a file name, a command's first words, a host. Install the hooks again after changing this.")
            }
            section("Claude") {
                Picker("Cache countdown", selection: $model.cacheChoice) {
                    ForEach(SettingsModel.CacheChoice.allCases) { Text($0.title).tag($0) }
                }
                if model.cacheChoice == .custom {
                    Stepper("\(model.customMinutes) min", value: $model.customMinutes, in: 1...240)
                }
                Text("Verbs")
                TextEditor(text: $model.verbsText)
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 64)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                HStack {
                    Toggle("Replace Clauding, Working, Cooking", isOn: $model.verbsReplace)
                    Spacer()
                    Button("Save Verbs") { model.saveVerbs() }
                }
                if model.claudeOverridesVerbs {
                    hint("Claude Code's own spinnerVerbs is set in ~/.claude/settings.json, so it's used instead.")
                } else {
                    hint("One per line. Empty uses the bundled verbs.")
                }
            }
        }
    }

    private var desktop: some View {
        VStack(alignment: .leading, spacing: 12) {
            hint("A floating window that mirrors the Touch Bar. Open it from the menu bar icon (right-click for the menu), the shortcut, or the Touch Bar; close it from its ✕.")
            HStack {
                Text("Background")
                Slider(value: $model.desktopTint, in: 0...0.8)
                Text(verbatim: "\(Int((model.desktopTint * 100).rounded()))%").frame(width: 44, alignment: .trailing)
            }
            hint("How dark the glass is. Lighter shows more of what's behind it; the text keeps a soft shadow so it stays readable.")
            HStack {
                Text("Pop-up style")
                Picker(L("Pop-up style"), selection: $model.popupStyle) {
                    ForEach(PopupStyle.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: 180)
            }
            if model.popupStyle == .bubble || model.popupStyle == .fluent {
                HStack {
                    Text("Bubble stays for")
                    Slider(value: $model.bubbleHold, in: 0...3, step: 0.5).frame(width: 180)
                    Text(model.bubbleHold == 0 ? L("Instant") : LF("%@ s", Format.seconds(model.bubbleHold)))
                        .frame(width: 60, alignment: .leading)
                }
            }
            hint("How the window appears when an ask arrives while it's closed. Bubble: the ✻ grows into the window. Fluent: the ✻, then an “Asking…” banner, then the window. Notification and Drop down slide in from the nearest screen edge. It grows away from the screen corner you put it in. With Reduce Motion on, every style fades.")
            Divider()
            Text("Shortcuts").font(.headline)
            shortcutRow("Show/hide window", \.toggle, KeyShortcut.ctrlOptSpace)
            shortcutRow("Approve", \.approve, KeyShortcut.returnKey)
            shortcutRow("Deny", \.deny, KeyShortcut.escape)
            shortcutRow("Hide window", \.hide, KeyShortcut.escape)
            holdRow("Hold to approve", \.approveHoldSeconds, DesktopShortcuts.holdChoices, fallback: 5)
            holdRow("Hold to deny", \.denyHoldSeconds, DesktopShortcuts.denyHoldChoices, fallback: 2)
            hint("While an ask is showing, approve and deny work from any app, and other apps don't get those keys until it's answered (by default Return and Esc). Holding them means quick presses meant for another app (like Esc in vim) do nothing. An action set to Instant is a single press and only works in the focused window. Show/hide works anywhere.")
            HStack {
                Button("Reset Position") {
                    DesktopController.resetPosition()
                    model.note = L("The window will open at the top-right again.")
                }
                Spacer()
            }
        }
    }

    /// A hold-time slider over fixed choices ("Instant", "2 s"…).
    private func holdRow(_ title: LocalizedStringKey, _ path: WritableKeyPath<DesktopShortcuts, Double>,
                         _ choices: [Double], fallback: Double) -> some View {
        HStack {
            Text(title).frame(width: 120, alignment: .leading)
            Slider(value: Binding(
                get: { Double(choices.firstIndex(of: model.shortcuts[keyPath: path]) ?? choices.firstIndex(of: fallback) ?? 0) },
                set: { model.shortcuts[keyPath: path] = choices[Int($0.rounded())] }),
                   in: 0...Double(choices.count - 1), step: 1)
                .frame(width: 140)
            Text(model.shortcuts[keyPath: path] == 0 ? L("Instant") : LF("%d s", Int(model.shortcuts[keyPath: path])))
                .frame(width: 60, alignment: .leading)
        }
    }

    private func shortcutRow(_ title: LocalizedStringKey, _ path: WritableKeyPath<DesktopShortcuts, KeyShortcut?>,
                             _ fallback: KeyShortcut) -> some View {
        HStack {
            Text(title).frame(width: 150, alignment: .leading)
            ShortcutRecorder(shortcut: Binding(get: { model.shortcuts[keyPath: path] },
                                               set: { model.shortcuts[keyPath: path] = $0 }),
                             fallback: fallback)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Permission switch (experimental)", isOn: $model.permissionSwitch)
            hint("Tap the mode chip on a page to send Shift+Tab to the session's terminal: Claude Code cycles its modes, Codex toggles Default ↔ Plan. Only when the session runs on this Mac, its terminal is in front, and it's the only session of that tool.")
            hint("Off: the chip only shows the mode.")
            if model.permissionSwitch {
                HStack {
                    Text(model.accessibilityGranted ? L("Accessibility: allowed") : L("Accessibility: not allowed yet"))
                        .foregroundColor(model.accessibilityGranted ? .green : .orange)
                    Spacer()
                    Button("Open Accessibility Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
            }
        }
    }

    private var hooks: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Install for", selection: $model.hooksForProject) {
                Text("Everywhere").tag(false)
                Text("One project").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 320)
            if model.hooksForProject {
                HStack {
                    Text(model.projectFolder?.path.replacingOccurrences(
                            of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~") ?? L("No folder chosen"))
                        .foregroundColor(model.projectFolder == nil ? .secondary : .primary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose Folder…") { model.chooseProjectFolder() }
                }
                hint("Personal to you: Claude's settings.local.json and Codex's .codex/hooks.json, both kept out of git.")
            }
            Toggle("Claude Code", isOn: $model.hookClaude)
            if !model.claudeHookStatus.isEmpty { hintText(model.claudeHookStatus) }
            Toggle("Codex", isOn: $model.hookCodex)
            if !model.codexHookStatus.isEmpty { hintText(model.codexHookStatus) }
            HStack {
                Button("Install Hooks") { model.applyHooks(remove: false) }
                Button("Remove Hooks") { model.applyHooks(remove: true) }
                Spacer()
            }
            hint("Your own hooks stay. Each file is backed up once (.ttc-backup) before the first change.")
            Divider()
            HStack {
                Text("ttc collector: \(model.ttcStatus)")
                Spacer()
                Button("Install ttc") {
                    do { try TtcInstaller.install(); model.note = L("Installed ~/.touchtocode/bin/ttc.") }
                    catch { model.note = error.localizedDescription }
                    model.refreshStatus()
                }
            }
            HStack {
                Button("Copy Claude Code Setup") { copyClaude(); model.note = L("Copied. Merge it into ~/.claude/settings.json.") }
                Button("Copy Codex Setup") { copyCodex(); model.note = L("Copied. Put it in ~/.codex/hooks.json.") }
            }
            hint("For setting up by hand, e.g. in Docker or on another machine.")
        }
    }

    private var remote: some View {
        VStack(alignment: .leading, spacing: 12) {
            hint("Machines you reach over SSH, and Docker containers on this Mac. Set Up copies ttc there and installs the hooks. SSH machines report back through a tunnel the app keeps open; containers reach this Mac directly. It uses your SSH keys and ~/.ssh/config; no password is stored or asked.")
            if remotes.machines.isEmpty {
                Text("No machines yet.").foregroundColor(.secondary)
            }
            ForEach(remotes.machines.indices, id: \.self) { i in
                remoteRow(i)
                Divider()
            }
            HStack {
                Picker(L("Kind"), selection: $newKind) {
                    Text("SSH").tag(RemoteMachine.Kind.ssh)
                    Text("Docker").tag(RemoteMachine.Kind.docker)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 130)
                .onChange(of: newKind) { k in if k == .docker { remotes.refreshContainers() } }
                if newKind == .ssh {
                    TextField(L("Host or user@host"), text: $newHost).frame(width: 150)
                    Menu(L("SSH Hosts")) {
                        ForEach(RemoteManager.sshConfigHosts(), id: \.self) { h in Button(h) { newHost = h } }
                    }
                    .frame(width: 110)
                } else {
                    TextField(L("Container, or user@container"), text: $newHost).frame(width: 150)
                    Menu(L("Containers")) {
                        if remotes.containers.isEmpty { Text("No running containers") }
                        ForEach(remotes.containers, id: \.self) { c in Button(c) { newHost = c } }
                        Divider()
                        Button(L("Refresh")) { remotes.refreshContainers() }
                    }
                    .frame(width: 110)
                }
                Button("Add") {
                    let h = newHost.trimmingCharacters(in: .whitespaces)
                    let m = RemoteMachine(host: h, kind: newKind)
                    guard !h.isEmpty, !remotes.machines.contains(where: { $0.id == m.id }) else { return }
                    remotes.machines.append(m)
                    newHost = ""
                }
                .fixedSize()
            }
        }
    }

    private func remoteRow(_ i: Int) -> some View {
        let m = remotes.machines[i]
        let state = remotes.tunnels[m.id] ?? .off
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: (m.kind == .docker ? "🐳 " : "🌐 ") + m.name).font(.headline)
                Text(m.host).foregroundColor(.secondary)
                Spacer()
                Text(m.kind == .docker ? checkText(state) : tunnelText(state)).font(.caption)
                    .foregroundColor(state == .connected ? .green : .secondary)
            }
            HStack {
                Toggle("Claude Code", isOn: $remotes.machines[i].claude)
                Toggle("Codex", isOn: $remotes.machines[i].codex)
                if m.kind == .ssh {
                    Toggle(isOn: Binding(get: { remotes.machines[i].enabled }, set: { on in
                        remotes.machines[i].enabled = on
                        on ? remotes.startTunnel(remotes.machines[i]) : remotes.stopTunnel(m.id)
                    })) { Text("Connect") }
                }
                Spacer()
                Button(editingRemote == m.id ? L("Done") : L("Edit")) {
                    if editingRemote == m.id {
                        editingRemote = nil
                        // A new port needs a new tunnel.
                        if m.kind == .ssh, remotes.machines[i].enabled {
                            remotes.stopTunnel(m.id); remotes.startTunnel(remotes.machines[i])
                        }
                    } else {
                        editingRemote = m.id
                    }
                }
                if m.kind == .docker {
                    Button("Check") { remotes.check(remotes.machines[i]) }
                }
                Button("Set Up") { remotes.setUp(remotes.machines[i]) }
                Button("Remove") { remotes.remove(remotes.machines[i]) }
                Button {
                    remotes.stopTunnel(m.id)
                    remotes.machines.remove(at: i)
                } label: { Image(systemName: "trash") }
                .help(L("Forget this machine"))
            }
            .disabled(remotes.busy.contains(m.id))
            if editingRemote == m.id { remoteEditor(i) }
            if let note = remotes.notes[m.id] { hintText(note) }
        }
    }

    /// Name, and the port (SSH) or the address the container reaches this Mac at (Docker).
    private func remoteEditor(_ i: Int) -> some View {
        let m = remotes.machines[i]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Name")
                TextField(RemoteMachine.defaultName(for: m.host), text: $remotes.machines[i].name).frame(width: 140)
                if m.kind == .ssh {
                    Text("Port").padding(.leading, 8)
                    TextField("47800", text: Binding(
                        get: { String(remotes.machines[i].port) },
                        set: { if let p = Int($0), (1024...65535).contains(p) { remotes.machines[i].port = p } }))
                        .frame(width: 70)
                }
            }
            if m.kind == .docker {
                HStack {
                    Text("Reaches this Mac at")
                    TextField(m.reportURL(appPort: 47800).replacingOccurrences(of: "47800", with: "<port>"),
                              text: Binding(get: { remotes.machines[i].url ?? "" },
                                            set: { remotes.machines[i].url = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }))
                }
            }
            hint("The name is what the machine reports as, and the port and address are baked into its hooks, so press Set Up again after changing them. To only relabel a page, use Devices.")
        }
        .padding(.leading, 4)
    }

    private func checkText(_ s: RemoteManager.TunnelState) -> String {
        switch s {
        case .off: return L("Not checked")
        case .connecting: return L("Checking…")
        case .connected: return L("Reaches this Mac")
        case .failed(let why): return why
        }
    }

    private func tunnelText(_ s: RemoteManager.TunnelState) -> String {
        switch s {
        case .off: return L("Not connected")
        case .connecting: return L("Connecting…")
        case .connected: return L("Connected")
        case .failed(let why): return LF("Disconnected: %@", why)
        }
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.listening).foregroundColor(.secondary)
            HStack {
                Text("Port")
                TextField("47800", text: $model.port).frame(width: 80)
                Text("Token").padding(.leading, 12)
                SecureField("none", text: $model.token).frame(width: 160)
                Spacer()
                Button("Save") { model.saveConnection() }
            }
            hint("Docker: TTC_URL=http://host.docker.internal:<port>. Remote: ssh -R <port>:127.0.0.1:<port>. Set the same token as TTC_TOKEN there. A new port or token needs a restart.")
        }
    }

    // MARK: Helpers

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }

    /// A literal hint, looked up in Localizable.strings.
    private func hint(_ key: LocalizedStringKey) -> some View {
        Text(key).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// Text that is already localized (built in the model).
    private func hintText(_ text: String) -> some View {
        Text(verbatim: text).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The Settings window: toolbar tabs with system icons. Each tab's pane reports its own size,
/// and the window resizes to fit the selected one.
final class SettingsWindowController {
    private var window: NSWindow?
    private var model: SettingsModel?
    private var tabs: NSTabViewController?

    /// `activate: false` (development snapshots) shows the window without taking keyboard focus,
    /// so typing in other apps can't land in it.
    func show(listening: String, activate: Bool = true, remotes: RemoteManager, devices: DevicesManager,
              cleanup: CleanupModel, onApply: @escaping (AppConfig) -> Void,
              copyClaude: @escaping () -> Void, copyCodex: @escaping () -> Void) {
        if window == nil {
            let model = SettingsModel(listening: listening, onApply: onApply)
            let tabs = SettingsTabsController()
            tabs.tabStyle = .toolbar
            for pane in SettingsView.Pane.allCases {
                let host = NSHostingController(rootView: SettingsView(model: model, remotes: remotes, devices: devices,
                                                                      cleanup: cleanup, pane: pane,
                                                                      copyClaude: copyClaude, copyCodex: copyCodex))
                if #available(macOS 13.0, *) {
                    host.sizingOptions = .preferredContentSize   // follows content changes too
                } else {
                    host.preferredContentSize = host.view.fittingSize
                }
                // The tab controller copies the pane's title into the window's; without one the
                // window reads "Untitled".
                host.title = L(pane.title)
                let item = NSTabViewItem(viewController: host)
                item.label = L(pane.title)
                item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
                tabs.addTabViewItem(item)
            }
            tabs.selectedTabViewItemIndex = min(max(model.tab, 0), SettingsView.Pane.allCases.count - 1)
            let w = NSWindow(contentViewController: tabs)
            w.styleMask = [.titled, .closable]
            w.title = tabs.tabViewItems[tabs.selectedTabViewItemIndex].label
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            self.model = model
            self.tabs = tabs
        }
        model?.refreshStatus()
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        } else {
            window?.orderFrontRegardless()
        }
        if ProcessInfo.processInfo.environment["TTC_RESIZE_TEST"] != nil { resizeTest() }
    }

    /// Development: switches tabs by itself and logs the window height every 15 ms, to check that
    /// the resize is animated rather than instant.
    private func resizeTest() {
        guard let tabs, let window else { return }
        func sample(_ label: String, _ n: Int) {
            for i in 0..<n {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.015) {
                    NSLog("TouchToCode resize %@ t=%03dms h=%.0f", label, i * 15, window.frame.height)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            tabs.selectedTabViewItemIndex = 3; sample("to-connection", 24)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            tabs.selectedTabViewItemIndex = 2; sample("to-hooks", 24)
        }
    }

    /// Development: shows tab `index` (`--settings-pane N`).
    func select(paneIndex index: Int) {
        guard let tabs, tabs.tabViewItems.indices.contains(index) else { return }
        tabs.selectedTabViewItemIndex = index
    }

    /// Development: writes the window (toolbar included) to a PNG, for checking the layout.
    func snapshot(to url: URL) {
        guard let window, let frameView = window.contentView?.superview else { return }
        frameView.layoutSubtreeIfNeeded()
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// Toolbar tabs whose window glides to each tab's height (top edge fixed) instead of jumping,
/// and keeps the title on the selected tab's name, like other Mac settings windows.
final class SettingsTabsController: NSTabViewController {
    static let resizeDuration: TimeInterval = 0.22

    override func viewDidLoad() {
        super.viewDidLoad()
        transitionOptions = [.crossfade, .allowUserInteraction]
    }

    override func tabView(_ tabView: NSTabView, willSelect item: NSTabViewItem?) {
        super.tabView(tabView, willSelect: item)
        if let vc = item?.viewController { animateWindow(toFit: vc) }
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        if let label = item?.label { view.window?.title = label }
    }

    /// A pane's content changed size (e.g. the project folder row appeared): glide to it too,
    /// instead of the default instant resize.
    override func preferredContentSizeDidChange(for viewController: NSViewController) {
        guard viewController == tabViewItems[selectedTabViewItemIndex].viewController else { return }
        animateWindow(toFit: viewController)
    }

    private func animateWindow(toFit vc: NSViewController) {
        guard let window = view.window else { return }
        var size = vc.preferredContentSize
        if size.height <= 0 { size = vc.view.fittingSize }
        let target = window.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        var frame = window.frame
        guard abs(frame.height - target.height) > 0.5 || abs(frame.width - target.width) > 0.5 else { return }
        frame.origin.y += frame.height - target.height      // keep the top edge where it is
        frame.size = target
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Self.resizeDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(frame, display: true)
        }
    }
}

/// Records a key combination: click, press the keys. "Default" and "None" beside it.
struct ShortcutRecorder: View {
    @Binding var shortcut: KeyShortcut?
    let fallback: KeyShortcut
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button(recording ? L("Press keys…") : (shortcut?.display ?? L("None"))) {
                recording ? stop() : start()
            }
            .frame(minWidth: 120)
            Button(L("Default")) { stop(); shortcut = fallback }
            Button(L("None")) { stop(); shortcut = nil }
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let label = KeyShortcut.name(forKeyCode: e.keyCode)
                ?? e.charactersIgnoringModifiers?.uppercased() ?? "#\(e.keyCode)"
            shortcut = KeyShortcut(keyCode: e.keyCode, command: f.contains(.command), control: f.contains(.control),
                                   option: f.contains(.option), shift: f.contains(.shift), label: label)
            stop()
            return nil   // swallow the key
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
}
