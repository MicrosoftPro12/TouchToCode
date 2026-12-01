import Foundation
import TouchToCodeCore

/// `~/.touchtocode/config.json` (every key optional):
/// `{"host":"127.0.0.1","port":47800,"token":null}`. `TTC_PORT` overrides the port.
struct AppConfig {
    static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".touchtocode")
    static let file = directory.appendingPathComponent("config.json")
    static let binDirectory = directory.appendingPathComponent("bin")

    var host = "127.0.0.1"
    var port: UInt16 = 47800
    var token: String?
    /// "agent" (default), "remaining" or "used".
    var usageDisplay: UsageDisplay = .agent
    /// "permissionSwitch": true — experimental: tap the mode chip to send Shift+Tab to the
    /// session's terminal (Claude cycles modes, Codex toggles Default ↔ Plan). Needs Accessibility.
    var permissionSwitch = false
    /// "claudeCacheMinutes": how long Claude's prompt cache lasts after a turn (60 with a Claude
    /// account, 5 with an API key). 0 hides the countdown.
    var claudeCacheMinutes: Double = 60
    /// "language": "system" (default), "en" or "zh-Hans". Takes effect at the next launch.
    var language: AppLanguage = .system
    /// Desktop window: "desktopOpacity" 0.4–1 (default 0.95), "desktopShortcut" off|ctrl-opt-space|ctrl-opt-t.
    var desktopOpacity: Double = 0.95
    var shortcuts = DesktopShortcuts()
    /// "enhancedDisplay": true — experimental: show the running tool, subagents, compaction, task
    /// progress and the last turn's length. Needs the hooks installed again (they add events).
    var enhancedDisplay = false

    static func load() -> AppConfig {
        var c = AppConfig()
        if let data = try? Data(contentsOf: file),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let h = obj["host"] as? String, !h.isEmpty { c.host = h }
            if let p = obj["port"] as? Int, (1...65535).contains(p) { c.port = UInt16(p) }
            if let t = obj["token"] as? String, !t.isEmpty { c.token = t }
            c.usageDisplay = UsageDisplay(setting: obj["usageDisplay"])
            c.permissionSwitch = (obj["permissionSwitch"] as? Bool) ?? false
            if let m = obj["claudeCacheMinutes"] as? Double, m >= 0 { c.claudeCacheMinutes = m }
            c.language = AppLanguage(setting: obj["language"])
            if let o = obj["desktopOpacity"] as? Double { c.desktopOpacity = min(max(o, 0.4), 1) }
            c.shortcuts = DesktopShortcuts(config: obj)
            c.enhancedDisplay = (obj["enhancedDisplay"] as? Bool) ?? false
        }
        if let env = ProcessInfo.processInfo.environment["TTC_PORT"], let p = UInt16(env) { c.port = p }
        if let env = ProcessInfo.processInfo.environment["TTC_USAGE_DISPLAY"] { c.usageDisplay = UsageDisplay(setting: env) }
        if let env = ProcessInfo.processInfo.environment["TTC_PERMISSION_SWITCH"] { c.permissionSwitch = env == "1" }
        return c
    }

    var serverConfig: HTTPServer.Config {
        var s = HTTPServer.Config()
        s.host = host
        s.port = port
        s.token = token
        return s
    }

    var url: String { "http://\(host == "0.0.0.0" ? "127.0.0.1" : host):\(port)" }
}
