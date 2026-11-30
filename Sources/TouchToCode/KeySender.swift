import AppKit
import ApplicationServices

/// Sends Shift+Tab to the frontmost app, for the experimental permission switch.
/// macOS requires the Accessibility permission for this.
enum KeySender {
    /// Whether the app may send keys. With `prompt`, macOS shows its permission request
    /// (once; after that the user enables it in System Settings ▸ Privacy & Security ▸ Accessibility).
    static func isTrusted(prompt: Bool) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func shiftTab() {
        let tab: CGKeyCode = 48
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: tab, keyDown: down)
            e?.flags = .maskShift
            e?.post(tap: .cghidEventTap)
        }
    }
}
