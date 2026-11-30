import AppKit

import TouchToCodeCore

// The "language" setting wins over the macOS language; it must be set before any text loads.
// (`-AppleLanguages "(zh-Hans)"` on the command line still overrides both, for testing.)
switch AppConfig.load().language {
case .system: UserDefaults.standard.removeObject(forKey: "AppleLanguages")
case let lang: UserDefaults.standard.set([lang.rawValue], forKey: "AppleLanguages")
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // no Dock icon
app.run()
