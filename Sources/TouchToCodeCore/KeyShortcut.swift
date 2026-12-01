import Foundation

/// A key plus modifiers, as recorded in Settings. Stored in config.json as
/// `{"key": 36, "mods": ["ctrl", "opt"], "label": "⏎"}` (`label` is the key's printed name).
public struct KeyShortcut: Equatable, Sendable {
    public var keyCode: UInt16
    public var command = false, control = false, option = false, shift = false
    public var label: String

    public init(keyCode: UInt16, command: Bool = false, control: Bool = false, option: Bool = false,
                shift: Bool = false, label: String) {
        self.keyCode = keyCode
        self.command = command; self.control = control; self.option = option; self.shift = shift
        self.label = label
    }

    /// Has ⌘, ⌃ or ⌥.
    public var hasModifier: Bool { command || control || option }

    /// "⌃⌥⏎", in Apple's modifier order.
    public var display: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + label
    }

    public static let returnKey = KeyShortcut(keyCode: 36, label: "⏎")
    public static let escape = KeyShortcut(keyCode: 53, label: "Esc")
    public static let ctrlOptSpace = KeyShortcut(keyCode: 49, control: true, option: true, label: "Space")

    /// Printed names for keys without a visible character.
    public static func name(forKeyCode code: UInt16) -> String? {
        [36: "⏎", 76: "⌤", 53: "Esc", 49: "Space", 48: "⇥", 51: "⌫", 117: "⌦",
         123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟"][code]
    }

    public var json: [String: Any] {
        var mods: [String] = []
        if command { mods.append("cmd") }
        if control { mods.append("ctrl") }
        if option { mods.append("opt") }
        if shift { mods.append("shift") }
        return ["key": Int(keyCode), "mods": mods, "label": label]
    }

    public init?(json: Any?) {
        guard let d = json as? [String: Any], let key = (d["key"] as? NSNumber)?.intValue,
              (0...0xFFFF).contains(key) else { return nil }
        let mods = d["mods"] as? [String] ?? []
        self.init(keyCode: UInt16(key), command: mods.contains("cmd"), control: mods.contains("ctrl"),
                  option: mods.contains("opt"), shift: mods.contains("shift"),
                  label: (d["label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                      ?? KeyShortcut.name(forKeyCode: UInt16(key)) ?? "#\(key)")
    }
}

/// The desktop window's shortcuts. A nil shortcut means "None".
public struct DesktopShortcuts: Equatable, Sendable {
    public var toggle: KeyShortcut? = .ctrlOptSpace
    public var approve: KeyShortcut? = .returnKey
    public var deny: KeyShortcut? = .escape
    public var hide: KeyShortcut? = .escape
    /// How long the approve key must be held: 0 (instant), 3 or 5 seconds.
    public var approveHoldSeconds: Double = 5
    /// How long the deny key must be held: 0 (instant), 1, 2 or 3 seconds. A hold keeps quick
    /// presses meant for another app (Esc in vim) from denying.
    public var denyHoldSeconds: Double = 2

    public init() {}

    public static let holdChoices: [Double] = [0, 3, 5]
    public static let denyHoldChoices: [Double] = [0, 1, 2, 3]

    /// Reads `"shortcuts": {"toggle": …, "approve": …, "deny": …, "hide": …}` (a value of `null`
    /// means None; a missing key keeps the default), `"approveHoldSeconds"` and `"denyHoldSeconds"`.
    public init(config: [String: Any]) {
        self.init()
        if let s = config["shortcuts"] as? [String: Any] {
            func read(_ k: String, _ d: KeyShortcut?) -> KeyShortcut? {
                guard s.keys.contains(k) else { return d }
                return KeyShortcut(json: s[k])
            }
            toggle = read("toggle", toggle)
            approve = read("approve", approve)
            deny = read("deny", deny)
            hide = read("hide", hide)
        }
        if let h = (config["approveHoldSeconds"] as? NSNumber)?.doubleValue {
            approveHoldSeconds = DesktopShortcuts.holdChoices.min { abs($0 - h) < abs($1 - h) } ?? 5
        }
        if let h = (config["denyHoldSeconds"] as? NSNumber)?.doubleValue {
            denyHoldSeconds = DesktopShortcuts.denyHoldChoices.min { abs($0 - h) < abs($1 - h) } ?? 2
        }
    }

    public var json: [String: Any] {
        func j(_ s: KeyShortcut?) -> Any { s?.json ?? NSNull() }
        return ["toggle": j(toggle), "approve": j(approve), "deny": j(deny), "hide": j(hide)]
    }
}
