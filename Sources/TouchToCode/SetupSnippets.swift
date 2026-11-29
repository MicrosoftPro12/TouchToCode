import Foundation

/// Text for the "Copy … Setup" menu items. v0 has no installer: paste these yourself.
enum SetupSnippets {
    static func ttcPath() -> String {
        AppConfig.binDirectory.appendingPathComponent("ttc").path
    }

    static func claude(config: AppConfig) -> String {
        let ttc = ttcPath()
        func hook(_ event: String) -> String {
            #"    "\#(event)": [{"hooks": [{"type": "command", "command": "\#(ttc) hook --agent claude"}]}]"#
        }
        return """
        // Merge into ~/.claude/settings.json (keep your existing hooks; add these entries to them).
        // If you already have a statusLine, set TTC_CHAIN_STATUSLINE to its command instead.
        {
          "statusLine": {"type": "command", "command": "\(ttc) statusline"},
          "hooks": {
        \([hook("SessionStart"), hook("UserPromptSubmit"), hook("PostToolUse"),
           hook("Notification"), hook("Stop"), hook("SessionEnd")].joined(separator: ",\n"))
          }
        }
        // Environment for remote or Docker sessions: TTC_URL=\(config.url) TTC_ORIGIN=<name>
        """
    }

    static func codex(config: AppConfig) -> String {
        let ttc = ttcPath()
        func hook(_ event: String) -> String {
            #"    "\#(event)": [{"hooks": [{"type": "command", "command": "\#(ttc) hook --agent codex"}]}]"#
        }
        return """
        // ~/.codex/hooks.json (or <repo>/.codex/hooks.json). Approve the new hooks once in Codex.
        {
          "hooks": {
        \([hook("SessionStart"), hook("UserPromptSubmit"), hook("PostToolUse"),
           hook("PermissionRequest"), hook("Stop"), hook("Interrupt"), hook("SessionEnd")].joined(separator: ",\n"))
          }
        }
        // Environment for remote or Docker sessions: TTC_URL=\(config.url) TTC_ORIGIN=<name>
        """
    }
}
