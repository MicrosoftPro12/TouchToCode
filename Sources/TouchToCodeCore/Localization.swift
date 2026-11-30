import Foundation

/// Localized text. Keys are the English text itself, so a missing translation falls back to English.
/// Strings live in the app's `<lang>.lproj/Localizable.strings` (Bundle.main).
public func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: nil)
}

/// Localized format string, e.g. `LF("on %@", name)`.
public func LF(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: Locale.current, arguments: args)
}

/// The `language` setting: "system" (default) follows macOS; otherwise a localization ID.
public enum AppLanguage: String, CaseIterable, Sendable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    public init(setting: Any?) {
        self = (setting as? String).flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    /// Shown in each language's own words.
    public var displayName: String {
        switch self {
        case .system: return L("System")
        case .english: return "English"
        case .simplifiedChinese: return "简体中文"
        }
    }
}
