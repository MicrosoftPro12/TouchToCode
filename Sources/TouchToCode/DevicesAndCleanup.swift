import AppKit
import SwiftUI
import TouchToCodeCore

// MARK: - Devices

/// Settings ▸ Devices: the remembered devices (config.json "devices"), shared with the store.
final class DevicesManager: ObservableObject {
    @Published private(set) var devices: [Device] = []
    private let store: Store

    init(store: Store) {
        self.store = store
        refresh()
    }

    func refresh() { devices = store.devicesForSaving.devices }

    func isLive(_ key: SourceKey) -> Bool { store.sources[key] != nil }

    func rename(_ key: SourceKey, _ name: String) {
        change { $0.update(key) { $0.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name } }
    }

    func setHidden(_ key: SourceKey, _ hidden: Bool) { change { $0.update(key) { $0.hidden = hidden } } }
    func move(_ key: SourceKey, by offset: Int) { change { $0.move(key, by: offset) } }

    /// Removes it from the list and from the pages until it reports again.
    func forget(_ key: SourceKey) {
        store.forget(key)
        change { $0.forget(key) }
    }

    func save() {
        guard !CleanupModel.quittingAfterCleanup else { return }
        try? ConfigFile.save(["devices": store.devicesForSaving.json], to: AppConfig.file)
    }

    private func change(_ edit: (inout DeviceList) -> Void) {
        var d = store.devices
        edit(&d)
        store.devices = d
        save()
        refresh()
    }
}

struct DevicesPane: View {
    @ObservedObject var devices: DevicesManager

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Every place the app has seen reports from, in page order. A name is only a label in this app: the machine still reports as itself, so nothing needs setting up again. Hidden devices get no page, but their asks still come through.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            if devices.devices.isEmpty {
                Text("No devices yet.").foregroundColor(.secondary)
            }
            ForEach(Array(devices.devices.enumerated()), id: \.element.id) { i, d in
                row(d, first: i == 0, last: i == devices.devices.count - 1)
                Divider()
            }
        }
        .onAppear { devices.refresh() }
    }

    private func row(_ d: Device, first: Bool, last: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: "\(d.key.agent.displayName) · \(d.key.origin)").font(.headline).lineLimit(1)
                Spacer()
                Text(verbatim: status(d)).font(.caption).foregroundColor(devices.isLive(d.key) ? .green : .secondary)
            }
            HStack {
                TextField(L("Display name"), text: Binding(get: { d.name ?? "" },
                                                           set: { devices.rename(d.key, $0) }))
                    .frame(width: 170)
                Toggle(isOn: Binding(get: { !d.hidden }, set: { devices.setHidden(d.key, !$0) })) { Text("Show") }
                Spacer()
                Button { devices.move(d.key, by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(first).help(L("Move up"))
                Button { devices.move(d.key, by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(last).help(L("Move down"))
                Button { devices.forget(d.key) } label: { Image(systemName: "trash") }
                    .help(L("Forget until it reports again"))
            }
        }
    }

    private func status(_ d: Device) -> String {
        if devices.isLive(d.key) { return L("Reporting") }
        guard let seen = d.lastSeen else { return "–" }
        return LF("Last seen %@", Format.age(Date().timeIntervalSince(seen)))
    }
}

// MARK: - Clean up

/// Settings ▸ Clean Up: finds what TouchToCode put on this Mac (and remote machines) and removes
/// it. Files go to the Trash; hooks are taken out of settings files, keeping everything else.
final class CleanupModel: ObservableObject {
    struct Found {
        var claudeHooks = false, codexHooks = false
        var projects: [(url: URL, installed: Bool)] = []
        var ttc = false
        var backups: [URL] = []
        var dataFiles: [URL] = []
    }

    @Published private(set) var found = Found()
    @Published var note = ""
    @Published private(set) var working = false
    let remotes: RemoteManager
    private let home = FileManager.default.homeDirectoryForCurrentUser
    /// Set right before quitting after a clean-up, so nothing writes config.json again.
    static var quittingAfterCleanup = false

    init(remotes: RemoteManager) {
        self.remotes = remotes
    }

    // MARK: Project list (config.json "hookProjects")

    static func projects() -> [URL] {
        let raw = (try? Data(contentsOf: AppConfig.file))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        return (raw["hookProjects"] as? [String] ?? []).map { URL(fileURLWithPath: $0) }
    }

    /// The Hooks tab records each project it installs into, so Clean Up can find them later.
    static func recordProject(_ url: URL, installed: Bool) {
        var list = projects().map(\.path).filter { $0 != url.path }
        if installed { list.append(url.path) }
        try? ConfigFile.save(["hookProjects": list.isEmpty ? nil : list], to: AppConfig.file)
    }

    func addProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = L("Choose")
        panel.message = L("Choose a project folder where TouchToCode's hooks were installed.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Self.recordProject(url, installed: true)
        refresh()
    }

    // MARK: What's there

    func refresh() {
        var f = Found()
        f.claudeHooks = HookFiles.isInstalled(.claude, scope: .everywhere, home: home)
        f.codexHooks = HookFiles.isInstalled(.codex, scope: .everywhere, home: home)
        f.projects = Self.projects().map { url in
            (url, [HookInstaller.Tool.claude, .codex].contains { HookFiles.isInstalled($0, scope: .project(url), home: home) })
        }
        f.ttc = FileManager.default.fileExists(atPath: TtcInstaller.installed.path)
        let scopes: [HookFiles.Scope] = [.everywhere] + Self.projects().map { .project($0) }
        f.backups = scopes.flatMap { scope in
            [HookInstaller.Tool.claude, .codex].map {
                HookFiles.file(for: $0, scope: scope, home: home).appendingPathExtension("ttc-backup")
            }
        }.filter { FileManager.default.fileExists(atPath: $0.path) }
        f.dataFiles = ((try? FileManager.default.contentsOfDirectory(at: AppConfig.directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent != "bin" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        found = f
    }

    private func tilde(_ url: URL) -> String { url.path.replacingOccurrences(of: home.path, with: "~") }

    // MARK: Actions (each confirms first)

    func removeHooksEverywhere() {
        let files = [HookInstaller.Tool.claude, .codex].map { tilde(HookFiles.file(for: $0, scope: .everywhere, home: home)) }
        guard confirm(L("Remove the hooks everywhere?"),
                      LF("TouchToCode's hooks and status line come out of %@. Everything else in those files stays.",
                         files.joined(separator: L(" and "))), L("Remove")) else { return }
        note = run { try removeHooks(.everywhere) }
    }

    func removeProjectHooks() {
        let list = found.projects.map { tilde($0.url) }
        guard !list.isEmpty, confirm(L("Remove the hooks from these projects?"), list.joined(separator: "\n"), L("Remove"))
        else { return }
        note = run {
            for p in found.projects { try removeHooks(.project(p.url)) }
            try? ConfigFile.save(["hookProjects": nil], to: AppConfig.file)
        }
    }

    func removeRemotes() {
        let names = remotes.machines.map { "\($0.name) (\($0.host))" }
        guard !names.isEmpty, confirm(L("Remove from every remote machine?"),
                                      L("Takes TouchToCode's hooks and ttc off each machine, then forgets it. Machines that can't be reached stay in the list.")
                                      + "\n\n" + names.joined(separator: "\n"), L("Remove")) else { return }
        working = true
        remotes.removeAllAndForget { [weak self] failed in
            self?.working = false
            self?.note = failed.isEmpty ? L("Removed from every remote machine.")
                : LF("Couldn't remove from: %@", failed.joined(separator: "; "))
        }
    }

    func trashTtc() {
        guard confirm(L("Move ttc to the Trash?"), tilde(TtcInstaller.installed), L("Move to Trash")) else { return }
        note = run { try trash(TtcInstaller.installed) }
    }

    func trashBackups() {
        guard !found.backups.isEmpty, confirm(L("Move the backups to the Trash?"),
                                              L("One-time copies of your settings files from before TouchToCode changed them. Removing the hooks doesn't need them.")
                                              + "\n\n" + found.backups.map(tilde).joined(separator: "\n"),
                                              L("Move to Trash")) else { return }
        note = run { for b in found.backups { try trash(b) } }
    }

    func removeAppDataAndQuit() {
        let list = found.dataFiles.map(tilde) + [L("App preferences (window position, language)")]
        guard confirm(L("Remove the app's data and quit?"),
                      L("Settings, remembered devices and remote machines are forgotten; TouchToCode quits.")
                      + "\n\n" + list.joined(separator: "\n"), L("Remove and Quit")) else { return }
        for f in found.dataFiles { try? trash(f) }
        quit()
    }

    func removeEverythingAndQuit() {
        guard confirm(L("Remove everything and quit?"),
                      L("Hooks everywhere and in recorded projects, every remote machine, ttc, the backups and the app's data. Files go to the Trash. Afterwards you only need to delete the app."),
                      L("Remove Everything")) else { return }
        working = true
        remotes.removeAllAndForget { [weak self] failed in
            guard let self else { return }
            var problems = failed
            for scope in [HookFiles.Scope.everywhere] + Self.projects().map({ .project($0) }) {
                do { try self.removeHooks(scope) } catch { problems.append(error.localizedDescription) }
            }
            self.refresh()
            for b in self.found.backups { try? self.trash(b) }
            if FileManager.default.fileExists(atPath: AppConfig.directory.path) { try? self.trash(AppConfig.directory) }
            if !problems.isEmpty {
                let a = NSAlert()
                a.messageText = L("Some things couldn't be removed")
                a.informativeText = problems.joined(separator: "\n")
                a.runModal()
            }
            self.quit()
        }
    }

    // MARK: Helpers

    private func removeHooks(_ scope: HookFiles.Scope) throws {
        for tool in [HookInstaller.Tool.claude, .codex] where HookFiles.isInstalled(tool, scope: scope, home: home) {
            try HookFiles.apply(tool, scope: scope, home: home, ttcPath: TtcInstaller.installed.path, remove: true)
        }
    }

    private func trash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// Runs, refreshes, and returns the note to show.
    private func run(_ work: () throws -> Void) -> String {
        defer { refresh() }
        do { try work(); return L("Done.") } catch { return error.localizedDescription }
    }

    private func confirm(_ title: String, _ detail: String, _ button: String) -> Bool {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = detail
        a.addButton(withTitle: button)
        a.addButton(withTitle: L("Cancel"))
        return a.runModal() == .alertFirstButtonReturn
    }

    private func quit() {
        Self.quittingAfterCleanup = true
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        NSApp.terminate(nil)
    }
}

struct CleanupPane: View {
    @ObservedObject var model: CleanupModel
    @ObservedObject var remotes: RemoteManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Remove what TouchToCode added. Hooks come out of your settings files and everything else in them stays; files go to the Trash. Each step asks first.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            item(L("Hooks everywhere"),
                 found: [model.found.claudeHooks ? "Claude Code" : nil, model.found.codexHooks ? "Codex" : nil].compactMap { $0 },
                 button: L("Remove"), enabled: model.found.claudeHooks || model.found.codexHooks, model.removeHooksEverywhere)
            item(L("Hooks in projects"),
                 found: model.found.projects.map { $0.url.lastPathComponent + ($0.installed ? "" : " " + L("(not installed)")) },
                 button: L("Remove"), enabled: !model.found.projects.isEmpty, model.removeProjectHooks,
                 extra: AnyView(Button(L("Add Folder…")) { model.addProjectFolder() }))
            item(L("Remote machines"), found: remotes.machines.map(\.name),
                 button: L("Remove"), enabled: !remotes.machines.isEmpty && !model.working, model.removeRemotes)
            item(L("Collector (ttc)"), found: model.found.ttc ? ["~/.touchtocode/bin/ttc"] : [],
                 button: L("Move to Trash"), enabled: model.found.ttc, model.trashTtc)
            item(L("Backups"), found: model.found.backups.map(\.lastPathComponent),
                 button: L("Move to Trash"), enabled: !model.found.backups.isEmpty, model.trashBackups)
            item(L("App data"), found: model.found.dataFiles.map(\.lastPathComponent),
                 button: L("Remove and Quit"), enabled: true, model.removeAppDataAndQuit)
            Divider()
            HStack {
                Text("Removes all of the above, then quits. Afterwards you only need to delete the app.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(L("Remove Everything…")) { model.removeEverythingAndQuit() }.disabled(model.working)
            }
            if !model.note.isEmpty {
                Text(verbatim: model.note).font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { model.refresh() }
    }

    private func item(_ title: String, found: [String], button: String, enabled: Bool,
                      _ action: @escaping () -> Void, extra: AnyView? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                Text(verbatim: found.isEmpty ? L("Nothing found") : found.joined(separator: ", "))
                    .font(.caption).foregroundColor(.secondary).lineLimit(2)
            }
            Spacer()
            if let extra { extra }
            Button(button, action: action).disabled(!enabled)
        }
    }
}
