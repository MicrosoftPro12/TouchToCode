import XCTest
@testable import TouchToCodeCore

final class ParserTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil))
        return try Data(contentsOf: url)
    }

    private func envelope(kind: String, agent: String, session: String = "",
                          harness: String = "{}", payload: Data) -> Data {
        var d = Data(#"{"v":1,"kind":"\#(kind)","agent":"\#(agent)","origin":"mac","ts":1,"session":"\#(session)","harness":\#(harness),"payload":"#.utf8)
        d.append(payload)
        d.append(Data("}".utf8))
        return d
    }

    func testClaudeStatusLine() throws {
        let env = try Envelope.decode(envelope(kind: "report", agent: "claude", payload: fixture("claude-statusline.json")))
        let u = Parser.update(from: env)
        XCTAssertEqual(u.sessionID, "sess-claude-1")
        XCTAssertEqual(u.cwd, "/Users/me/my-proj")
        XCTAssertEqual(u.model, "Opus 5.5")
        XCTAssertEqual(u.contextPercent, 58)
        XCTAssertEqual(u.contextWindow, 200_000)
        XCTAssertEqual(u.fiveHour, LimitWindow(usedPercent: 22, resetsAt: Date(timeIntervalSince1970: 1_796_000_000)))
        XCTAssertEqual(u.weekly?.usedPercent, 41)
    }

    func testCodexTokenCountMatchesCodexOwnPercent() throws {
        let line = try fixture("codex-token-count.jsonl").split(separator: UInt8(ascii: "\n")).first.map { Data($0) }
        let env = try Envelope.decode(envelope(kind: "report", agent: "codex", session: "x1", payload: XCTUnwrap(line)))
        let u = Parser.update(from: env)
        XCTAssertEqual(u.sessionID, "x1")
        XCTAssertEqual(u.contextWindow, 258_400)
        // 60,290 tokens of 258,400 with Codex's 12,000 baseline → Codex shows "80% left".
        XCTAssertEqual(u.contextPercent, 20)
        XCTAssertEqual(u.fiveHour?.usedPercent, 30)
        XCTAssertEqual(u.weekly?.usedPercent, 75)
        XCTAssertNotNil(u.weekly?.resetsAt)
    }

    func testCodexBaselineEdges() {
        XCTAssertEqual(Parser.codexContextUsedPercent(tokens: 5_000, window: 258_400), 0)
        XCTAssertEqual(Parser.codexContextUsedPercent(tokens: 258_400, window: 258_400), 100)
        XCTAssertEqual(Parser.codexContextUsedPercent(tokens: 1, window: 10_000), 100)
    }

    func testHookEvents() throws {
        func activity(_ agent: String, _ event: String) throws -> Update {
            let payload = Data(#"{"hook_event_name":"\#(event)","session_id":"s","cwd":"/x"}"#.utf8)
            return Parser.update(from: try Envelope.decode(envelope(kind: "status", agent: agent, payload: payload)))
        }
        XCTAssertEqual(try activity("claude", "UserPromptSubmit").activity, .working)
        XCTAssertNil(try activity("claude", "Notification").activity)   // untyped: no change (see NotificationAndEndTests)
        XCTAssertEqual(try activity("claude", "Stop").activity, .idle)
        XCTAssertEqual(try activity("codex", "PermissionRequest").activity, .needsInput)
        XCTAssertEqual(try activity("codex", "Interrupt").activity, .idle)
        XCTAssertTrue(try activity("codex", "SessionEnd").endsSession)
        XCTAssertNil(try activity("codex", "PreCompact").activity)
    }

    func testEnvelopeErrors() {
        XCTAssertThrowsError(try Envelope.decode(Data("nope".utf8)))
        XCTAssertThrowsError(try Envelope.decode(Data(#"{"v":2,"kind":"report","agent":"claude"}"#.utf8))) {
            XCTAssertEqual($0 as? Envelope.DecodeError, .unsupportedVersion(2))
        }
        XCTAssertThrowsError(try Envelope.decode(Data(#"{"v":1,"kind":"report","agent":"gemini"}"#.utf8))) {
            XCTAssertEqual($0 as? Envelope.DecodeError, .unknownAgent("gemini"))
        }
    }

    func testHarnessDetection() {
        XCTAssertEqual(HarnessDetector.detect(agent: .claude, fields: ["entrypoint": "cli", "term": "iTerm.app"]).label, "iTerm")
        XCTAssertEqual(HarnessDetector.detect(agent: .claude, fields: ["entrypoint": "claude-desktop"]).id, "claude.desktop")
        XCTAssertEqual(HarnessDetector.detect(agent: .claude, fields: ["entrypoint": "sdk-ts"]).id, "claude.sdk")
        XCTAssertEqual(HarnessDetector.detect(agent: .claude, fields: ["entrypoint": "weird"]).label, "weird")
        XCTAssertEqual(HarnessDetector.detect(agent: .codex, fields: ["originator": "Codex Desktop", "source": "vscode"]).id, "codex.desktop")
        XCTAssertEqual(HarnessDetector.detect(agent: .codex, fields: ["originator": "codex_vscode"]).id, "codex.ide")
        XCTAssertEqual(HarnessDetector.detect(agent: .codex, fields: ["source": "exec"]).id, "codex.exec")
        let docker = HarnessDetector.detect(agent: .codex, fields: ["container": true, "ssh": "false"])
        XCTAssertTrue(docker.inContainer)
        XCTAssertFalse(docker.overSSH)
    }
}

final class StoreTests: XCTestCase {
    private let key = SourceKey(agent: .claude, origin: "mac")
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func update(_ session: String?, ctx: Double? = nil, five: Double? = nil,
                        activity: Activity? = nil, ends: Bool = false) -> Update {
        var u = Update()
        u.sessionID = session
        u.contextPercent = ctx
        u.fiveHour = five.map { LimitWindow(usedPercent: $0, resetsAt: nil) }
        u.activity = activity
        u.endsSession = ends
        return u
    }

    func testNewestLimitsWinAndSessionsTrack() {
        let s = Store()
        s.apply(update("a", ctx: 10, five: 20), key: key, now: t0)
        s.apply(update("b", ctx: 50, five: 35), key: key, now: t0 + 5)
        let src = s.sources[key]!
        XCTAssertEqual(src.fiveHour?.usedPercent, 35)
        XCTAssertEqual(src.sessions.count, 2)
        XCTAssertEqual(src.currentSession?.id, "b")      // most recent
        s.cycleSession(for: key)
        XCTAssertEqual(s.sources[key]!.currentSession?.id, "a")
    }

    func testActivityAndSessionEnd() {
        let s = Store()
        s.apply(update("a", activity: .working), key: key, now: t0)
        XCTAssertEqual(s.sources[key]!.sessions["a"]?.activity, .working)
        s.apply(update("a", activity: .idle), key: key, now: t0 + 1)
        XCTAssertEqual(s.sources[key]!.sessions["a"]?.activitySince, t0 + 1)
        s.apply(update("a", ends: true), key: key, now: t0 + 2)
        XCTAssertNil(s.sources[key]!.sessions["a"])
        XCTAssertEqual(s.order, [key])                    // the page stays
    }

    func testPrune() {
        let s = Store()
        s.apply(update("a", ctx: 1), key: key, now: t0)
        s.prune(now: t0 + 31 * 60)
        XCTAssertTrue(s.sources[key]!.sessions.isEmpty)
        s.prune(now: t0 + 25 * 3600)
        XCTAssertNil(s.sources[key])
        XCTAssertTrue(s.order.isEmpty)
    }

    func testResetWindowShowsZero() {
        let w = LimitWindow(usedPercent: 80, resetsAt: t0)
        XCTAssertEqual(w.effectivePercent(now: t0 - 1), 80)
        XCTAssertEqual(w.effectivePercent(now: t0), 0)
        XCTAssertTrue(w.hasReset(now: t0 + 1))
    }

    func testPageModel() {
        let s = Store()
        var u = update("a", ctx: 72, activity: .working)
        u.cwd = "/Users/me/my-proj"
        u.weekly = LimitWindow(usedPercent: 92, resetsAt: t0 + 3 * 86400 + 60)
        s.apply(u, key: key, now: t0)
        let page = PageModel.page(s.sources[key]!, now: t0, localNames: ["mac"])
        XCTAssertEqual(page.badge, .local)
        XCTAssertEqual(page.title, "Claude · local")
        XCTAssertEqual(page.sessionName, "my-proj")
        XCTAssertEqual(page.contextLevel, .warning)
        XCTAssertEqual(page.weekly?.level, .critical)
        XCTAssertEqual(page.weekly?.countdown, "3d")
        let o = PageModel.overview(s.orderedSources, now: t0, localNames: ["other"])
        XCTAssertEqual(o.first?.badge, .remote)
        XCTAssertEqual(o.first?.shortLabel, "C·mac")
        XCTAssertEqual(o.first?.level, .critical)
    }
}

final class FormatAndShimmerTests: XCTestCase {
    func testCountdown() {
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(Format.countdown(until: now + 30, now: now), "1m")
        XCTAssertEqual(Format.countdown(until: now + 45 * 60, now: now), "45m")
        XCTAssertEqual(Format.countdown(until: now + 72 * 60, now: now), "1h12m")
        XCTAssertEqual(Format.countdown(until: now + 2 * 3600, now: now), "2h")
        XCTAssertEqual(Format.countdown(until: now + 50 * 3600, now: now), "2d")
        XCTAssertNil(Format.countdown(until: now - 1, now: now))
        XCTAssertEqual(Format.bar(58), "▰▰▰▱▱")
        XCTAssertEqual(Format.percent(nil), "–")
    }

    func testShimmerBand() {
        // "Working" = 7 chars, period = 27. At phase 0 the band is entirely before the text.
        XCTAssertEqual(Shimmer.intensities(count: 7, elapsed: 0).max(), 0)
        // Band centre on character 3 (index 3 + padding 10 = 13 → phase 13/27 of 2 s).
        let t = 13.0 / 27.0 * 2.0 + 0.0001
        let levels = Shimmer.intensities(count: 7, elapsed: t)
        XCTAssertEqual(levels[3], 1, accuracy: 1e-9)
        XCTAssertEqual(levels[2], levels[4], accuracy: 1e-9)   // symmetric
        XCTAssertLessThan(levels[0], levels[2])
        // Period is 2 s.
        XCTAssertEqual(Shimmer.intensities(count: 7, elapsed: t + 2), levels)
        // Peak colour is 90% of the way from gray to white.
        XCTAssertEqual(Shimmer.color(intensity: 1).r, 255 * 0.9 + 128 * 0.1, accuracy: 1e-9)
        XCTAssertEqual(Shimmer.color(intensity: 0).r, 128)
    }
}

final class HTTPParseTests: XCTestCase {
    func testParse() {
        let raw = Data("POST /v1/report?x=1 HTTP/1.1\r\nHost: a\r\nContent-Length: 2\r\nX-TTC-Token: t\r\n\r\n{}".utf8)
        guard case .request(let r) = HTTPServer.parse(raw, maxBody: 100) else { return XCTFail() }
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.path, "/v1/report")
        XCTAssertEqual(r.headers["x-ttc-token"], "t")
        XCTAssertEqual(r.body, Data("{}".utf8))
        guard case .incomplete = HTTPServer.parse(Data("POST / HTTP/1.1\r\nContent-Length: 5\r\n\r\n{}".utf8), maxBody: 100)
        else { return XCTFail() }
        guard case .tooLarge = HTTPServer.parse(Data("POST / HTTP/1.1\r\nContent-Length: 500\r\n\r\n".utf8), maxBody: 100)
        else { return XCTFail() }
    }
}

final class ClaudeIndicatorTests: XCTestCase {
    func testStarburstFrames() {
        XCTAssertEqual(ClaudeIndicator.frames.count, 12)
        XCTAssertEqual(ClaudeIndicator.glyph(elapsed: 0), "·")
        XCTAssertEqual(ClaudeIndicator.glyph(elapsed: 0.12 * 4 + 0.001), "✻")
        XCTAssertEqual(ClaudeIndicator.glyph(elapsed: 0.12 * 6 + 0.001), "✽")   // repeated endpoint
        XCTAssertEqual(ClaudeIndicator.glyph(elapsed: 0.12 * 12 + 0.001), "·")  // loops
    }

    func testSweepRunsRightToLeftWithThreeCharBand() {
        let n = 9   // "Clauding…"
        // Step 0 starts off-screen to the right.
        XCTAssertFalse(ClaudeIndicator.highlighted(count: n, elapsed: 0).contains(true))
        // Step 11: index = 9 + 10 - 11 = 8 → last character and its left neighbour.
        let s11 = ClaudeIndicator.highlighted(count: n, elapsed: 11 * 0.2 + 0.01)
        XCTAssertEqual(s11.indices.filter { s11[$0] }, [7, 8])
        // Step 15: index 4 → characters 3, 4, 5.
        let s15 = ClaudeIndicator.highlighted(count: n, elapsed: 15 * 0.2 + 0.01)
        XCTAssertEqual(s15.indices.filter { s15[$0] }, [3, 4, 5])
        // Full cycle = (9 + 20) × 200 ms = 5.8 s.
        XCTAssertEqual(ClaudeIndicator.highlighted(count: n, elapsed: 15 * 0.2 + 0.01 + 5.8), s15)
    }

    func testVerbs() {
        let bundled = ClaudeIndicator.bundledVerbs
        XCTAssertEqual(ClaudeIndicator.verbs(claudeSettings: nil), ["Clauding", "Working", "Cooking"])
        let claudeAppend: [String: Any] = ["spinnerVerbs": ["mode": "append", "verbs": ["Zooming"]]]
        let appReplace: [String: Any] = ["spinnerVerbs": ["mode": "replace", "verbs": ["Brewing"]]]
        XCTAssertEqual(ClaudeIndicator.verbs(claudeSettings: claudeAppend), bundled + ["Zooming"])
        // Claude's setting wins over the app's.
        XCTAssertEqual(ClaudeIndicator.verbs(claudeSettings: claudeAppend, appConfig: appReplace), bundled + ["Zooming"])
        // The app's setting applies only when Claude's isn't set (or is empty).
        XCTAssertEqual(ClaudeIndicator.verbs(claudeSettings: [:], appConfig: appReplace), ["Brewing"])
        XCTAssertEqual(ClaudeIndicator.verbs(claudeSettings: ["spinnerVerbs": ["mode": "replace", "verbs": []]],
                                             appConfig: appReplace), ["Brewing"])
        XCTAssertEqual(ClaudeIndicator.verbs(claudeSettings: nil, appConfig: [:]), bundled)
        // Idle labels.
        XCTAssertEqual(ClaudeIndicator.pastTense("Cooking"), "Cooked")
        XCTAssertEqual(ClaudeIndicator.pastTense("Clauding"), "Clauded")
        XCTAssertEqual(ClaudeIndicator.pastTense("Working"), "Worked")
        XCTAssertEqual(ClaudeIndicator.pastTense("Brew"), "Brew")
        let since = Date(timeIntervalSince1970: 1_000)
        let a = ClaudeIndicator.verb(for: "s1", since: since, from: ClaudeIndicator.bundledVerbs)
        XCTAssertEqual(a, ClaudeIndicator.verb(for: "s1", since: since, from: ClaudeIndicator.bundledVerbs))  // stable
        XCTAssertTrue(ClaudeIndicator.bundledVerbs.contains(a))
        let picks = Set((0..<40).map { ClaudeIndicator.verb(for: "s\($0)", since: since, from: ClaudeIndicator.bundledVerbs) })
        XCTAssertEqual(picks.count, 3)   // all three verbs get used
    }

    func testWorkingStretchSurvivesAskingButNotIdle() {
        let s = Store(), key = SourceKey(agent: .claude, origin: "mac"), t0 = Date(timeIntervalSince1970: 5_000)
        func set(_ a: Activity, _ t: Date) { var u = Update(); u.sessionID = "a"; u.activity = a; s.apply(u, key: key, now: t) }
        set(.idle, t0)
        XCTAssertNil(s.sources[key]!.sessions["a"]?.workingSince)
        set(.working, t0 + 1)
        set(.needsInput, t0 + 2)
        set(.working, t0 + 3)
        XCTAssertEqual(s.sources[key]!.sessions["a"]?.workingSince, t0 + 1)   // same stretch, same verb
        set(.idle, t0 + 4)
        XCTAssertEqual(s.sources[key]!.sessions["a"]?.workingSince, t0 + 1)   // idle keeps it for "Cooked"
        set(.working, t0 + 5)
        XCTAssertEqual(s.sources[key]!.sessions["a"]?.workingSince, t0 + 5)   // new stretch
    }
}

final class UsageConventionTests: XCTestCase {
    func testEachToolUsesItsOwnConvention() {
        XCTAssertEqual(UsageConvention.of(.claude), .used)
        XCTAssertEqual(UsageConvention.of(.codex), .left)
        XCTAssertEqual(UsageConvention.used.shown(58), 58)
        XCTAssertEqual(UsageConvention.left.shown(20), 80)     // Codex: "80% left"
        XCTAssertEqual(UsageConvention.left.shown(104), 0)
        XCTAssertNil(UsageConvention.left.shown(nil))
    }
}

final class UsageDisplayTests: XCTestCase {
    func testSettingValues() {
        XCTAssertEqual(UsageDisplay(setting: nil), .agent)
        XCTAssertEqual(UsageDisplay(setting: "Remaining"), .remaining)
        XCTAssertEqual(UsageDisplay(setting: "used"), .used)
        XCTAssertEqual(UsageDisplay(setting: "nonsense"), .agent)
        XCTAssertEqual(UsageDisplay(setting: 3), .agent)
    }

    func testConventions() {
        XCTAssertEqual(UsageDisplay.agent.convention(for: .claude), .used)
        XCTAssertEqual(UsageDisplay.agent.convention(for: .codex), .left)
        XCTAssertEqual(UsageDisplay.remaining.convention(for: .claude), .left)
        XCTAssertEqual(UsageDisplay.used.convention(for: .codex), .used)
        XCTAssertEqual(UsageDisplay.agent.controlStripConvention, .used)
        XCTAssertEqual(UsageDisplay.remaining.controlStripConvention, .left)
    }

    func testRedMeansNearlyOutEitherWay() {
        // 92% used is red; shown as remaining it's 8% left, and the level (color) is still red.
        let used = 92.0
        XCTAssertEqual(UsageConvention.left.shown(used), 8)
        XCTAssertEqual(Level.of(used), .critical)
        // 20% used: 80% left, normal color.
        XCTAssertEqual(Level.of(20), .normal)
    }
}

final class LevelRuleTests: XCTestCase {
    func testClaudeRule() {
        XCTAssertEqual(LevelRule.claude.level(used: 74), .normal)
        XCTAssertEqual(LevelRule.claude.level(used: 75), .warning)
        XCTAssertEqual(LevelRule.claude.level(used: 90), .critical)
    }

    func testCodexRuleRedBelowFifteen() {
        XCTAssertEqual(LevelRule.codex.level(used: 80), .normal)     // 20% left
        XCTAssertEqual(LevelRule.codex.level(used: 84), .normal)     // 16% left
        XCTAssertEqual(LevelRule.codex.level(used: 85), .warning)    // 15% left: yellow
        XCTAssertEqual(LevelRule.codex.level(used: 85.3), .warning)  // shows as 15%
        XCTAssertEqual(LevelRule.codex.level(used: 86), .critical)   // 14% left: red
    }

    func testRemainingRule() {
        XCTAssertEqual(LevelRule.remaining.level(used: 79), .normal)   // 21% left
        XCTAssertEqual(LevelRule.remaining.level(used: 80), .warning)  // 20% left
        XCTAssertEqual(LevelRule.remaining.level(used: 90), .critical) // 10% left
        XCTAssertEqual(LevelRule.remaining.level(used: nil), .normal)
    }

    func testSettingPicksRule() {
        XCTAssertEqual(UsageDisplay.agent.levelRule(for: .claude), .claude)
        XCTAssertEqual(UsageDisplay.agent.levelRule(for: .codex), .codex)
        XCTAssertEqual(UsageDisplay.remaining.levelRule(for: .claude), .remaining)
        XCTAssertEqual(UsageDisplay.used.levelRule(for: .codex), .claude)
    }
}

final class AskTests: XCTestCase {
    private func env(_ agent: String, _ payload: String, timeout: Int? = nil) throws -> Envelope {
        let t = timeout.map { #""timeout":\#($0),"# } ?? ""
        return try Envelope.decode(Data(#"{"v":1,\#(t)"kind":"ask","agent":"\#(agent)","origin":"mac","session":"s1","harness":{},"payload":\#(payload)}"#.utf8))
    }

    func testClaudeBash() throws {
        let r = AskParser.request(from: try env("claude",
            #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"git push --force\n  origin main","description":"Push"}}"#,
            timeout: 15))
        XCTAssertEqual(r.kind, .tool)
        XCTAssertEqual(r.summary, "git push --force origin main")   // whitespace flattened
        XCTAssertEqual(r.timeout, 15)
        XCTAssertEqual(r.sessionID, "s1")
    }

    func testClaudePlan() throws {
        let r = AskParser.request(from: try env("claude",
            #"{"tool_name":"ExitPlanMode","tool_input":{"plan":"\n# Add OAuth login\n\n1. Do a thing"}}"#))
        XCTAssertEqual(r.kind, .plan)
        XCTAssertEqual(r.summary, "Add OAuth login")
        XCTAssertEqual(r.timeout, AskParser.defaultTimeout)
    }

    func testCodexArgvAndFiles() throws {
        let r = AskParser.request(from: try env("codex", #"{"tool_name":"shell","tool_input":{"command":["rm","-rf","build"]}}"#))
        XCTAssertEqual(r.summary, "rm -rf build")
        XCTAssertEqual(AskParser.summary(tool: "Edit", input: ["file_path": "/a/b/App.swift"]), "Edit App.swift")
        XCTAssertEqual(AskParser.summary(tool: "WebFetch", input: ["url": "https://x.dev"]), "WebFetch https://x.dev")
        XCTAssertEqual(AskParser.summary(tool: "Mystery", input: nil), "Mystery")
        let long = String(repeating: "a", count: 500)
        XCTAssertEqual(AskParser.summary(tool: "Bash", input: ["command": long]).count, AskParser.maxSummary)
    }

    func testTimeoutIsClamped() throws {
        XCTAssertEqual(AskParser.request(from: try env("claude", #"{"tool_name":"Bash"}"#, timeout: 1)).timeout, 3)
        XCTAssertEqual(AskParser.request(from: try env("claude", #"{"tool_name":"Bash"}"#, timeout: 999)).timeout, 120)
    }

    func testResponses() {
        XCTAssertEqual(AskDecision.allow.responseJSON(kind: .tool), #"{"decision":"allow"}"#)
        XCTAssertTrue(AskDecision.deny.responseJSON(kind: .plan).contains("Keep planning"))
        XCTAssertEqual(AskDecision.terminal.responseJSON(kind: .tool), #"{"decision":"ask"}"#)
    }

    func testAskMarksSessionNeedsInput() throws {
        let u = Parser.update(from: try env("codex", #"{"hook_event_name":"PermissionRequest","session_id":"s1","tool_name":"shell"}"#))
        XCTAssertEqual(u.activity, .needsInput)
    }
}

final class PulseTests: XCTestCase {
    func testGrayWhiteGrayOverTwoSeconds() {
        XCTAssertEqual(Shimmer.pulse(elapsed: 0), 0, accuracy: 1e-9)      // gray
        XCTAssertEqual(Shimmer.pulse(elapsed: 1), 1, accuracy: 1e-9)      // white at the midpoint
        XCTAssertEqual(Shimmer.pulse(elapsed: 2), 0, accuracy: 1e-9)      // back to gray
        XCTAssertEqual(Shimmer.color(intensity: Shimmer.pulse(elapsed: 0)).r, 128)
    }
}

final class PermissionSwitchTests: XCTestCase {
    func testLabels() {
        XCTAssertEqual(PermissionModeLabel.label("acceptEdits")?.text, "edits")
        XCTAssertEqual(PermissionModeLabel.label("plan")?.risky, false)
        XCTAssertEqual(PermissionModeLabel.label("bypassPermissions"), .init(text: "bypass", risky: true))
        XCTAssertNil(PermissionModeLabel.label(""))
        XCTAssertNil(PermissionModeLabel.label(nil))
    }

    func testHookModeAndTerminalReachTheSession() throws {
        let env = try Envelope.decode(Data(#"{"v":1,"kind":"status","agent":"claude","origin":"mac","harness":{"entrypoint":"cli","term":"iTerm.app"},"payload":{"hook_event_name":"UserPromptSubmit","session_id":"s","permission_mode":"plan"}}"#.utf8))
        let store = Store()
        store.apply(env)
        let s = store.sources[SourceKey(agent: .claude, origin: "mac")]!.sessions["s"]!
        XCTAssertEqual(s.permissionMode, "plan")
        XCTAssertEqual(s.harness?.terminalBundleID, "com.googlecode.iterm2")
        // host_app (the launching app's bundle id) wins over TERM_PROGRAM.
        let h = HarnessDetector.detect(agent: .claude, fields: ["host_app": "com.mitchellh.ghostty", "term": "iTerm.app"])
        XCTAssertEqual(h.terminalBundleID, "com.mitchellh.ghostty")
    }

    private func source(sessions: Int, container: Bool = false, terminal: String? = "com.apple.Terminal") -> SourceState {
        var src = SourceState(key: SourceKey(agent: .codex, origin: "mac"), now: Date())
        for i in 0..<sessions {
            var s = SessionState(id: "s\(i)", now: Date())
            s.harness = Harness(id: "codex.cli", label: "Terminal", inContainer: container, terminalBundleID: terminal)
            src.sessions[s.id] = s
        }
        return src
    }

    func testSwitchOnlyWhenUnambiguous() {
        let one = source(sessions: 1)
        XCTAssertNil(PermissionSwitch.check(enabled: true, source: one, isLocal: true, frontmostBundleID: "com.apple.Terminal"))
        XCTAssertEqual(PermissionSwitch.check(enabled: false, source: one, isLocal: true, frontmostBundleID: "com.apple.Terminal"), .disabled)
        XCTAssertEqual(PermissionSwitch.check(enabled: true, source: one, isLocal: false, frontmostBundleID: "com.apple.Terminal"), .notLocal)
        XCTAssertEqual(PermissionSwitch.check(enabled: true, source: source(sessions: 1, container: true), isLocal: true,
                                              frontmostBundleID: "com.apple.Terminal"), .notLocal)
        XCTAssertEqual(PermissionSwitch.check(enabled: true, source: source(sessions: 2), isLocal: true,
                                              frontmostBundleID: "com.apple.Terminal"), .severalSessions)
        XCTAssertEqual(PermissionSwitch.check(enabled: true, source: one, isLocal: true, frontmostBundleID: "com.apple.Safari"),
                       .terminalNotFrontmost)
        XCTAssertEqual(PermissionSwitch.check(enabled: true, source: source(sessions: 1, terminal: nil), isLocal: true,
                                              frontmostBundleID: "com.apple.Terminal"), .noTerminal)
    }
}

final class NotificationAndEndTests: XCTestCase {
    private func status(_ payload: String) throws -> Update {
        Parser.update(from: try Envelope.decode(Data(#"{"v":1,"kind":"status","agent":"claude","origin":"mac","payload":\#(payload)}"#.utf8)))
    }

    func testOnlyPromptNotificationsMeanAsking() throws {
        XCTAssertEqual(try status(#"{"hook_event_name":"Notification","session_id":"s","notification_type":"permission_prompt"}"#).activity, .needsInput)
        XCTAssertEqual(try status(#"{"hook_event_name":"Notification","session_id":"s","notification_type":"elicitation_dialog"}"#).activity, .needsInput)
        XCTAssertNil(try status(#"{"hook_event_name":"Notification","session_id":"s","notification_type":"idle_prompt"}"#).activity)
        XCTAssertNil(try status(#"{"hook_event_name":"Notification","session_id":"s","notification_type":""}"#).activity)
    }

    func testEndedSessionKeepsItsVerbForThePage() {
        let store = Store(), key = SourceKey(agent: .claude, origin: "mac"), t0 = Date(timeIntervalSince1970: 9_000)
        func send(_ a: Activity?, ends: Bool = false, _ t: Date) {
            var u = Update(); u.sessionID = "s"; u.activity = a; u.endsSession = ends
            store.apply(u, key: key, now: t)
        }
        send(.working, t0)
        send(.idle, t0 + 1)
        send(nil, ends: true, t0 + 2)
        let page = PageModel.page(store.sources[key]!, now: t0 + 3, localNames: ["mac"])
        XCTAssertEqual(page.sessionCount, 0)
        XCTAssertEqual(page.activity, .idle)
        XCTAssertEqual(page.sessionID, "s")
        XCTAssertEqual(page.workingSince, t0)     // → same verb as while working, in past tense
    }
}

final class CacheCountdownTests: XCTestCase {
    func testStartsWhenWorkEndsAndResetsOnWork() {
        let store = Store(), key = SourceKey(agent: .claude, origin: "mac"), t0 = Date(timeIntervalSince1970: 20_000)
        func send(_ a: Activity, _ t: Date) { var u = Update(); u.sessionID = "s"; u.activity = a; store.apply(u, key: key, now: t) }
        func ended() -> Date? { store.sources[key]!.sessions["s"]!.workEndedAt }
        send(.idle, t0)
        XCTAssertNil(ended())                 // never worked: nothing to count
        send(.working, t0 + 10)
        XCTAssertNil(ended())
        send(.idle, t0 + 70)                  // turn ended
        XCTAssertEqual(ended(), t0 + 70)
        send(.working, t0 + 100)              // working again: reset
        XCTAssertNil(ended())
        send(.needsInput, t0 + 130)           // waiting on you also lets the cache age
        XCTAssertEqual(ended(), t0 + 130)
        send(.idle, t0 + 140)                 // still the same pause
        XCTAssertEqual(ended(), t0 + 130)
    }

    func testStates() {
        let end = Date(timeIntervalSince1970: 0)
        XCTAssertNil(CacheCountdown.state(workEndedAt: nil, ttl: 3600, now: end))
        XCTAssertEqual(CacheCountdown.state(workEndedAt: end, ttl: 3600, now: end + 120), .warm(remaining: 3480))
        XCTAssertEqual(CacheCountdown.state(workEndedAt: end, ttl: 3600, now: end + 3600), .cold)
        XCTAssertNil(CacheCountdown.state(workEndedAt: end, ttl: 0, now: end))   // disabled
    }
}

final class ConfigFileTests: XCTestCase {
    private func obj(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }

    func testMergeKeepsUnknownKeysAndRemovesNil() {
        let existing = Data(#"{"port":47801,"custom":"keep me","token":"t"}"#.utf8)
        let out = obj(ConfigFile.merged(existing: existing, updates: ["usageDisplay": "remaining", "token": nil]))
        XCTAssertEqual(out["custom"] as? String, "keep me")
        XCTAssertEqual(out["port"] as? Int, 47801)
        XCTAssertEqual(out["usageDisplay"] as? String, "remaining")
        XCTAssertNil(out["token"])
    }

    func testInvalidOrMissingFileStartsFresh() {
        XCTAssertEqual(obj(ConfigFile.merged(existing: Data("not json".utf8), updates: ["a": 1]))["a"] as? Int, 1)
        XCTAssertEqual(obj(ConfigFile.merged(existing: nil, updates: ["a": true]))["a"] as? Bool, true)
    }

    func testSaveRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ttc-\(UUID().uuidString)/config.json")
        try ConfigFile.save(["claudeCacheMinutes": 5], to: url)
        try ConfigFile.save(["permissionSwitch": true], to: url)
        let out = obj(try Data(contentsOf: url))
        XCTAssertEqual(out["claudeCacheMinutes"] as? Int, 5)
        XCTAssertEqual(out["permissionSwitch"] as? Bool, true)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    func testParseVerbs() {
        XCTAssertEqual(ConfigFile.parseVerbs("Brewing, Baking\n  Zooming \n,,"), ["Brewing", "Baking", "Zooming"])
    }
}

final class HookInstallerTests: XCTestCase {
    let ttc = "/Users/me/.touchtocode/bin/ttc"

    func testInstallMergesAndIsIdempotent() {
        let mine: [String: Any] = ["hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]]], "model": "opus"]
        let once = HookInstaller.install(into: mine, tool: .claude, ttcPath: ttc)
        let twice = HookInstaller.install(into: once, tool: .claude, ttcPath: ttc)
        let stop = (twice["hooks"] as! [String: Any])["Stop"] as! [Any]
        XCTAssertEqual(stop.count, 2)                                  // yours + ours, not duplicated
        XCTAssertFalse(HookInstaller.isOurs(stop[0]))
        XCTAssertEqual(twice["model"] as? String, "opus")              // other settings kept
        let ask = (twice["hooks"] as! [String: Any])["PermissionRequest"] as! [Any]
        let hook = ((ask[0] as! [String: Any])["hooks"] as! [Any])[0] as! [String: Any]
        XCTAssertEqual(hook["command"] as? String, "\(ttc) ask --agent claude")
        XCTAssertEqual(hook["timeout"] as? Int, 30)
        XCTAssertTrue(HookInstaller.isInstalled(twice))
    }

    func testStatusLineChainsAndRestores() {
        let mine: [String: Any] = ["statusLine": ["type": "command", "command": "~/my-status.sh"]]
        let installed = HookInstaller.install(into: mine, tool: .claude, ttcPath: ttc)
        XCTAssertEqual((installed["statusLine"] as? [String: Any])?["command"] as? String, "\(ttc) statusline")
        XCTAssertEqual((installed["env"] as? [String: Any])?[HookInstaller.chainKey] as? String, "~/my-status.sh")
        // Installing again must not chain to ourselves.
        let again = HookInstaller.install(into: installed, tool: .claude, ttcPath: ttc)
        XCTAssertEqual((again["env"] as? [String: Any])?[HookInstaller.chainKey] as? String, "~/my-status.sh")

        let removed = HookInstaller.uninstall(from: again, tool: .claude)
        XCTAssertEqual((removed["statusLine"] as? [String: Any])?["command"] as? String, "~/my-status.sh")
        XCTAssertNil(removed["env"])
        XCTAssertNil(removed["hooks"])
        XCTAssertFalse(HookInstaller.isInstalled(removed))
    }

    func testCodexUninstallKeepsOtherHooks() {
        let mine: [String: Any] = ["hooks": ["Stop": [["hooks": [["type": "command", "command": "notify-send hi"]]]]]]
        let installed = HookInstaller.install(into: mine, tool: .codex, ttcPath: ttc)
        XCTAssertNotNil((installed["hooks"] as! [String: Any])["Interrupt"])
        XCTAssertNil(installed["statusLine"])                          // Codex has no status line
        let removed = HookInstaller.uninstall(from: installed, tool: .codex)
        let hooks = removed["hooks"] as! [String: Any]
        XCTAssertEqual(Array(hooks.keys), ["Stop"])
        XCTAssertEqual((hooks["Stop"] as! [Any]).count, 1)
    }
}

final class HookFilesTests: XCTestCase {
    private var root: URL!
    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ttc-hooks-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testProjectInstallWritesLocalFilesAndExcludesFromGit() throws {
        let project = root.appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git/info"), withIntermediateDirectories: true)
        let home = root.appendingPathComponent("home")
        try HookFiles.apply(.claude, scope: .project(project), home: home, ttcPath: "/h/.touchtocode/bin/ttc")
        try HookFiles.apply(.codex, scope: .project(project), home: home, ttcPath: "/h/.touchtocode/bin/ttc")
        XCTAssertTrue(HookFiles.isInstalled(.claude, scope: .project(project), home: home))
        XCTAssertTrue(HookFiles.isInstalled(.codex, scope: .project(project), home: home))
        XCTAssertFalse(HookFiles.isInstalled(.claude, scope: .everywhere, home: home))   // global untouched
        let exclude = try String(contentsOf: project.appendingPathComponent(".git/info/exclude"), encoding: .utf8)
        XCTAssertTrue(exclude.contains("/.claude/settings.local.json"))
        XCTAssertTrue(exclude.contains("/.codex/hooks.json"))
        // Installing again doesn't repeat the exclude lines.
        try HookFiles.apply(.codex, scope: .project(project), home: home, ttcPath: "/h/.touchtocode/bin/ttc")
        let again = try String(contentsOf: project.appendingPathComponent(".git/info/exclude"), encoding: .utf8)
        XCTAssertEqual(again.components(separatedBy: "/.codex/hooks.json").count, 2)

        try HookFiles.apply(.claude, scope: .project(project), home: home, ttcPath: "", remove: true)
        XCTAssertFalse(HookFiles.isInstalled(.claude, scope: .project(project), home: home))
    }

    func testBackupAndInvalidJSON() throws {
        let home = root.appendingPathComponent("home")
        let settings = home.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"model":"opus"}"#.utf8).write(to: settings)
        try HookFiles.apply(.claude, scope: .everywhere, home: home, ttcPath: "/x/.touchtocode/bin/ttc")
        let backup = try Data(contentsOf: settings.appendingPathExtension("ttc-backup"))
        XCTAssertEqual(String(decoding: backup, as: UTF8.self), #"{"model":"opus"}"#)

        try Data("{ not json".utf8).write(to: settings)
        XCTAssertThrowsError(try HookFiles.apply(.claude, scope: .everywhere, home: home, ttcPath: "/x/.touchtocode/bin/ttc"))
        XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), "{ not json")   // left unchanged
    }
}

/// Every localized string in the sources must have a Chinese translation.
final class LocalizationTests: XCTestCase {
    private var root: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    private func keys(in text: String, pattern: String) -> Set<String> {
        let re = try! NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        return Set(re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) })
    }

    func testChineseCoversEveryKey() throws {
        let fm = FileManager.default
        var used = Set<String>()
        for dir in ["Sources/TouchToCode", "Sources/TouchToCodeCore"] {
            for name in try fm.contentsOfDirectory(atPath: root.appendingPathComponent(dir).path) where name.hasSuffix(".swift") {
                let text = try String(contentsOf: root.appendingPathComponent("\(dir)/\(name)"), encoding: .utf8)
                // L("…") and LF("…", …)
                used.formUnion(keys(in: text, pattern: #"\bLF?\("((?:[^"\\]|\\.)*)""#))
                // SwiftUI labels written as literals (localized automatically).
                if name == "SettingsWindow.swift" || name == "DevicesAndCleanup.swift" {
                    used.formUnion(keys(in: text, pattern: #"\b(?:Text|Toggle|Button|Picker|hint|section)\("((?:[^"\\]|\\.)*)""#))
                }
            }
        }
        // Interpolated SwiftUI keys appear in the strings file as format keys.
        used.remove("\\(model.customMinutes) min"); used.insert("%lld min")
        used.remove("ttc collector: \\(model.ttcStatus)"); used.insert("ttc collector: %@")
        // Names that are the same in every language.
        used.subtract(["Claude", "Claude Code", "Codex", "47800"])

        let strings = root.appendingPathComponent("packaging/Localization/zh-Hans.lproj/Localizable.strings")
        let table = try XCTUnwrap(NSDictionary(contentsOf: strings) as? [String: String])
        let missing = used.subtracting(table.keys).sorted()
        XCTAssertTrue(missing.isEmpty, "Missing zh-Hans translations: \(missing)")
        XCTAssertGreaterThan(used.count, 80)
    }
}

final class KeyShortcutTests: XCTestCase {
    func testRoundTripAndDisplay() {
        let s = KeyShortcut(keyCode: 36, control: true, option: true, label: "⏎")
        XCTAssertEqual(s.display, "⌃⌥⏎")
        XCTAssertTrue(s.hasModifier)
        XCTAssertEqual(KeyShortcut(json: s.json), s)
        XCTAssertFalse(KeyShortcut.returnKey.hasModifier)
        XCTAssertEqual(KeyShortcut(json: ["key": 53])?.label, "Esc")
        XCTAssertNil(KeyShortcut(json: ["mods": ["ctrl"]]))
    }

    func testDefaultsAndConfig() {
        let d = DesktopShortcuts()
        XCTAssertEqual(d.approve, .returnKey)
        XCTAssertEqual(d.deny, .escape)
        XCTAssertEqual(d.hide, .escape)
        XCTAssertEqual(d.approveHoldSeconds, 5)
        let c = DesktopShortcuts(config: ["shortcuts": ["deny": NSNull(), "approve": ["key": 36, "mods": ["cmd"]]],
                                          "approveHoldSeconds": 2.6])
        XCTAssertNil(c.deny)                                  // null → None
        XCTAssertEqual(c.hide, .escape)                        // missing → default
        XCTAssertEqual(c.approve?.command, true)
        XCTAssertEqual(c.approveHoldSeconds, 3)                // snapped to 0/3/5
        XCTAssertEqual(c.denyHoldSeconds, 2)                   // default
        XCTAssertEqual(DesktopShortcuts(config: ["denyHoldSeconds": 0.4]).denyHoldSeconds, 0)
    }
}

final class RemoteTests: XCTestCase {
    func testSSHConfigHosts() {
        let text = """
        Host devbox build-01
          HostName 10.0.0.5
        # Host commented
        Host *.internal !bad
        Host=gpu-a
        host devbox
        """
        XCTAssertEqual(SSHConfig.hosts(in: text), ["devbox", "build-01", "gpu-a"])
    }

    func testMachineDefaultsAndJSON() {
        let m = RemoteMachine(host: "me@build-01.example.com")
        XCTAssertEqual(m.name, "build-01")
        XCTAssertEqual(RemoteMachine(json: m.json), m)
        XCTAssertEqual(RemoteMachine.list(from: ["remotes": [["host": "devbox", "port": 47801], ["nope": 1]]]).map(\.port), [47801])
        XCTAssertTrue(m.ttcCommand(appPort: 47800).contains(HookInstaller.marker))
        XCTAssertTrue(m.ttcCommand(appPort: 1).hasPrefix("TTC_ORIGIN='build-01' TTC_URL='http://127.0.0.1:47800' "))
        XCTAssertEqual(m.kind, .ssh)
        XCTAssertEqual(m.runArguments("true").suffix(2), ["me@build-01.example.com", "true"])
    }

    func testDockerMachine() {
        var d = RemoteMachine(host: "node@web", kind: .docker)
        XCTAssertEqual(d.name, "web")
        XCTAssertEqual(d.container, "web")
        XCTAssertEqual(d.dockerUser, "node")
        XCTAssertEqual(d.id, "docker:node@web")
        XCTAssertEqual(d.runArguments("echo hi"), ["exec", "-i", "-u", "node", "web", "sh", "-c", "echo hi"])
        XCTAssertEqual(RemoteMachine(host: "web", kind: .docker).runArguments("x"), ["exec", "-i", "web", "sh", "-c", "x"])
        XCTAssertEqual(d.reportURL(appPort: 47900), "http://host.docker.internal:47900")
        XCTAssertTrue(d.ttcCommand(appPort: 47900).contains("TTC_URL='http://host.docker.internal:47900' "))
        d.url = "http://192.168.65.254:47800"
        XCTAssertEqual(RemoteMachine(json: d.json), d)
        XCTAssertEqual(RemoteMachine(json: ["host": "a"])?.kind, .ssh)     // older configs
    }

    func testRemoteInstallUsesInlineSettings() {
        let m = RemoteMachine(host: "devbox")
        let s = HookInstaller.install(into: [:], tool: .claude, ttcPath: m.ttcCommand(appPort: 47800))
        let stop = ((s["hooks"] as! [String: Any])["Stop"] as! [Any])[0]
        XCTAssertTrue(HookInstaller.isOurs(stop))
        XCTAssertEqual((s["statusLine"] as? [String: Any])?["command"] as? String, m.ttcCommand(appPort: 47800) + " statusline")
    }

    func testShellSnippets() {
        XCTAssertEqual(Shell.quote("it's"), #"'it'\''s'"#)
        XCTAssertEqual(Shell.writeFile("~/.touchtocode/bin/ttc", mode: "755"),
                       "mkdir -p ~/.touchtocode/bin && cat > ~/.touchtocode/bin/ttc.ttc-new && chmod 755 ~/.touchtocode/bin/ttc.ttc-new && mv ~/.touchtocode/bin/ttc.ttc-new ~/.touchtocode/bin/ttc")
    }
}

final class EnhancedDisplayTests: XCTestCase {
    private let key = SourceKey(agent: .codex, origin: "mac")
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func hook(_ fields: [String: Any]) -> Update {
        var p: [String: Any] = ["session_id": "s"]
        p.merge(fields) { $1 }
        return Parser.hookEvent(p, agent: .codex)
    }

    private func session(_ s: Store) -> SessionState { s.sources[key]!.sessions["s"]! }

    func testToolSubagentsCompactAndTasks() {
        let s = Store()
        s.apply(hook(["hook_event_name": "UserPromptSubmit"]), key: key, now: t0)
        s.apply(hook(["hook_event_name": "PreToolUse", "tool": "Bash", "subject": "npm test"]), key: key, now: t0 + 1)
        XCTAssertEqual(session(s).tool, ToolUse(name: "Bash", subject: "npm test"))
        // A subagent's tool call keeps the subagent alive but doesn't replace the main tool.
        s.apply(hook(["hook_event_name": "SubagentStart", "agent_id": "a1", "agent_type": "explorer"]), key: key, now: t0 + 2)
        s.apply(hook(["hook_event_name": "PreToolUse", "tool": "Read", "agent_id": "a2"]), key: key, now: t0 + 3)
        XCTAssertEqual(session(s).tool?.name, "Bash")
        XCTAssertEqual(session(s).subagents.count, 2)
        s.apply(hook(["hook_event_name": "SubagentStop", "agent_id": "a1"]), key: key, now: t0 + 4)
        XCTAssertEqual(Set(session(s).subagents.keys), ["a2"])
        s.apply(hook(["hook_event_name": "PostToolUse", "tool": "Bash"]), key: key, now: t0 + 5)
        XCTAssertNil(session(s).tool)
        s.apply(hook(["hook_event_name": "PreToolUse", "tool": "update_plan", "tasks_done": 2, "tasks_total": 5]), key: key, now: t0 + 6)
        XCTAssertEqual(session(s).tasks, TaskProgress(done: 2, total: 5))
        s.apply(hook(["hook_event_name": "PreCompact"]), key: key, now: t0 + 7)
        XCTAssertTrue(session(s).compacting)
        s.apply(hook(["hook_event_name": "PostCompact"]), key: key, now: t0 + 8)
        XCTAssertFalse(session(s).compacting)
        // A subagent silent for too long counts as gone.
        s.apply(hook(["hook_event_name": "Stop"]), key: key, now: t0 + 9 + 11 * 60)
        XCTAssertTrue(session(s).subagents.isEmpty)
        XCTAssertNil(session(s).tool)
        XCTAssertEqual(session(s).tasks, TaskProgress(done: 2, total: 5))   // the list stays
    }

    func testLines() {
        XCTAssertEqual(StatusDetail(tool: ToolUse(name: "Bash", subject: "npm test"), subagents: 2,
                                    tasks: TaskProgress(done: 3, total: 7)).line(activity: .working),
                       "Running npm test · +2 agents · 3/7 tasks")
        XCTAssertEqual(StatusDetail(tool: ToolUse(name: "apply_patch", subject: "lib.rs")).line(activity: .working), "Editing lib.rs")
        XCTAssertEqual(StatusDetail(tool: ToolUse(name: "Bash", subject: nil), turnDuration: 130).line(activity: .idle), "for 2m 10s")
        XCTAssertEqual(StatusDetail(compacting: true, subagents: 1).line(activity: .idle), "Compacting… · +1 agent")
        XCTAssertEqual(StatusDetail(tasks: TaskProgress(done: 4, total: 4)).line(activity: .working), nil)
        XCTAssertEqual(ToolUse(name: "mcp__github__search_issues", subject: nil).label, "Using github: search_issues")
        let long = StatusDetail(tool: ToolUse(name: "Edit", subject: "TouchBarController.swift"), subagents: 2)
        XCTAssertEqual(long.line(activity: .working, maxLength: 22), "Editing · +2 agents")
        XCTAssertEqual(long.primary(activity: .working), "Editing TouchBarController.swift")
        XCTAssertEqual(Format.duration(45), "45s")
        XCTAssertEqual(Format.duration(3780), "1h 3m")
        XCTAssertEqual(Format.duration(120), "2m")
    }

    func testPageTurnDuration() {
        let s = Store()
        s.apply(hook(["hook_event_name": "UserPromptSubmit"]), key: key, now: t0)
        s.apply(hook(["hook_event_name": "Stop"]), key: key, now: t0 + 75)
        XCTAssertEqual(PageModel.page(s.sources[key]!, now: t0 + 80).detail.turnDuration, 75)
    }

    func testInstallerEnhanced() {
        let plain = HookInstaller.install(into: [:], tool: .codex, ttcPath: "~/.touchtocode/bin/ttc")
        XCTAssertNil((plain["hooks"] as! [String: Any])["PreToolUse"])
        XCTAssertFalse(HookInstaller.isEnhanced(plain))
        let rich = HookInstaller.install(into: plain, tool: .codex, ttcPath: "~/.touchtocode/bin/ttc", enhanced: true)
        let hooks = rich["hooks"] as! [String: Any]
        XCTAssertEqual((hooks["PostCompact"] as? [Any])?.count, 1)
        XCTAssertEqual((hooks["Stop"] as? [Any])?.count, 1)                 // replaced, not added twice
        XCTAssertTrue(HookInstaller.isEnhanced(rich))
        XCTAssertNil((HookInstaller.install(into: [:], tool: .claude, ttcPath: "x/.touchtocode/bin/ttc", enhanced: true)["hooks"] as! [String: Any])["PostCompact"])
        XCTAssertFalse(HookInstaller.isEnhanced(HookInstaller.install(into: rich, tool: .codex, ttcPath: "~/.touchtocode/bin/ttc")))
    }
}

final class DeviceListTests: XCTestCase {
    private let a = SourceKey(agent: .claude, origin: "mac")
    private let b = SourceKey(agent: .codex, origin: "devbox")
    private let c = SourceKey(agent: .codex, origin: "sandbox")

    func testJSONOrderAndEdits() {
        var d = DeviceList()
        XCTAssertTrue(d.saw(a, at: Date(timeIntervalSince1970: 100)))
        XCTAssertFalse(d.saw(a, at: Date()))
        d.saw(b, at: Date(timeIntervalSince1970: 200))
        d.update(b) { $0.name = "GPU box"; $0.hidden = true }
        d.move(b, by: -1)
        XCTAssertEqual(d.devices.map(\.key), [b, a])
        let back = DeviceList(config: ["devices": d.json])
        XCTAssertEqual(back, d)
        XCTAssertEqual(back.name(for: b), "GPU box")
        XCTAssertEqual(d.sorted([c, a, b]), [b, a, c])          // unknown ones go last
        d.forget(b)
        XCTAssertNil(d.device(b))
    }

    func testStoreUsesNamesOrderAndHidden() {
        let s = Store()
        var u = Update(); u.sessionID = "1"
        s.apply(u, key: a); s.apply(u, key: b); s.apply(u, key: c)
        XCTAssertEqual(s.devices.devices.map(\.key), [a, b, c])  // remembered as seen
        var d = s.devices
        d.update(b) { $0.name = "GPU box" }
        d.update(c) { $0.hidden = true }
        d.move(a, by: 1)
        s.devices = d
        XCTAssertEqual(s.pageOrder, [b, a])
        XCTAssertEqual(PageModel.page(s.sources[b]!).title, "Codex · GPU box")
        XCTAssertNotNil(s.devicesForSaving.device(b)?.lastSeen)
    }
}

final class AutoScrollTests: XCTestCase {
    func testCycle() {
        let d = 200.0                                 // 5 s glide at 40 pt/s
        XCTAssertEqual(AutoScroll.offset(at: 0.5, distance: d), 0)       // waiting
        XCTAssertEqual(AutoScroll.offset(at: 1.2 + 2.5, distance: d), 100, accuracy: 0.001)
        XCTAssertEqual(AutoScroll.offset(at: 1.2 + 5.5, distance: d), 200)   // holding at the end
        XCTAssertEqual(AutoScroll.offset(at: 1.2 + 5 + 1.5 + 0.25, distance: d), 100, accuracy: 0.001)
        XCTAssertEqual(AutoScroll.offset(at: 1.2 + 5 + 1.5 + 0.5 + 0.5, distance: d), 0)  // back at start
        XCTAssertEqual(AutoScroll.offset(at: 1.2 + 8.2 + 2.5, distance: d), 100, accuracy: 0.001)  // repeats
        XCTAssertEqual(AutoScroll.offset(at: 10, distance: 0), 0)
    }
}
