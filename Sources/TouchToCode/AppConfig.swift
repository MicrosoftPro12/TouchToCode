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
    /// Desktop window: "desktopTint" 0–0.8 (default 0.3), how dark its glass is. The window itself is
    /// always opaque: a translucent window loses the glass blur. (Older configs had "desktopOpacity"
    /// 0.4–1; a value other than the old 0.95 default carries over.)
    var desktopTint: Double = 0.3
    /// "bubbleHoldSeconds": how long the ✻ bubble stays before growing into an ask (0–3, default 1).
    var bubbleHoldSeconds: Double = 1
    /// "desktopPopup": how the closed desktop window appears for an ask.
    var popupStyle: PopupStyle = .bubble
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
            if let t = (obj["desktopTint"] as? NSNumber)?.doubleValue {
                c.desktopTint = min(max(t, 0), 0.8)
            } else if let o = (obj["desktopOpacity"] as? NSNumber)?.doubleValue, abs(o - 0.95) > 0.001 {
                c.desktopTint = min(max((o - 0.4) / 0.6 * 0.6, 0), 0.8)     // more see-through → lighter tint
            }
            if let b = (obj["bubbleHoldSeconds"] as? NSNumber)?.doubleValue { c.bubbleHoldSeconds = min(max(b, 0), 3) }
            if let p = (obj["desktopPopup"] as? String).flatMap(PopupStyle.init(rawValue:)) { c.popupStyle = p }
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

/// How the closed desktop window appears for a permission ask (and goes away after it).
enum PopupStyle: String, CaseIterable, Identifiable {
    /// ✻ bubble, then the window grows out of it.
    case bubble
    /// ✻ bubble, then an "Asking… on my-proj" banner, then the window.
    case fluent
    /// Slides in from the nearest side edge, like a macOS notification banner.
    case notification
    /// Slides in from the top (or bottom) edge.
    case dropDown
    case fade
    case instant

    var id: String { rawValue }
    var title: String {
        switch self {
        case .bubble: return L("Bubble")
        case .fluent: return L("Fluent")
        case .notification: return L("Notification")
        case .dropDown: return L("Drop down")
        case .fade: return L("Fade")
        case .instant: return L("Instant")
        }
    }
}
