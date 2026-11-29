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

    static func load() -> AppConfig {
        var c = AppConfig()
        if let data = try? Data(contentsOf: file),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let h = obj["host"] as? String, !h.isEmpty { c.host = h }
            if let p = obj["port"] as? Int, (1...65535).contains(p) { c.port = UInt16(p) }
            if let t = obj["token"] as? String, !t.isEmpty { c.token = t }
            c.usageDisplay = UsageDisplay(setting: obj["usageDisplay"])
        }
        if let env = ProcessInfo.processInfo.environment["TTC_PORT"], let p = UInt16(env) { c.port = p }
        if let env = ProcessInfo.processInfo.environment["TTC_USAGE_DISPLAY"] { c.usageDisplay = UsageDisplay(setting: env) }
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
