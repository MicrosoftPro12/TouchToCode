import Foundation

/// Short labels for the permission mode chip.
public enum PermissionModeLabel {
    public struct Label: Equatable, Sendable {
        public let text: String
        /// Modes that skip prompts are shown in red.
        public let risky: Bool
    }

    public static func label(_ raw: String?) -> Label? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw {
        case "default": return Label(text: "default", risky: false)
        case "acceptEdits": return Label(text: "edits", risky: false)
        case "plan": return Label(text: "plan", risky: false)
        case "auto": return Label(text: "auto", risky: false)
        case "dontAsk": return Label(text: "don't ask", risky: true)
        case "bypassPermissions": return Label(text: "bypass", risky: true)
        default: return Label(text: raw, risky: false)
        }
    }
}

/// Terminal apps by `TERM_PROGRAM`, for matching a session to the frontmost app.
public enum TerminalApps {
    public static func bundleID(termProgram: String?) -> String? {
        switch termProgram {
        case "Apple_Terminal": return "com.apple.Terminal"
        case "iTerm.app": return "com.googlecode.iterm2"
        case "ghostty": return "com.mitchellh.ghostty"
        case "WezTerm": return "com.github.wez.wezterm"
        case "WarpTerminal": return "dev.warp.Warp-Stable"
        case "vscode": return "com.microsoft.VSCode"
        default: return nil
        }
    }
}

/// When the experimental permission switch may send Shift+Tab for a source.
public enum PermissionSwitch {
    public enum Blocked: Equatable, Sendable {
        case disabled, notLocal, noTerminal, terminalNotFrontmost, severalSessions
    }

    /// Shift+Tab goes to whatever app is in front, so the key is only sent when that is
    /// unambiguously this session's terminal on this Mac.
    public static func check(enabled: Bool, source: SourceState, isLocal: Bool,
                             frontmostBundleID: String?) -> Blocked? {
        guard enabled else { return .disabled }
        guard isLocal, let h = source.currentSession?.harness, !h.inContainer, !h.overSSH else { return .notLocal }
        guard source.sessions.count == 1 else { return .severalSessions }
        guard let terminal = h.terminalBundleID else { return .noTerminal }
        guard terminal == frontmostBundleID else { return .terminalNotFrontmost }
        return nil
    }
}
