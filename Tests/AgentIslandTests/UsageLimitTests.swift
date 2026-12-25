import Foundation
import Testing

@testable import AgentIsland

/// Reading a usage limit, and whether Claude carries on after it.
@Suite("Usage limits")
struct UsageLimitTests {
    /// A line as Claude Code 2.1.354 wrote it, cut down to what matters.
    private static let line = #"""
    {"type":"assistant","timestamp":"2026-12-23T03:09:56.043Z","isSidechain":false,"isApiErrorMessage":true,"error":"rate_limit","apiErrorStatus":429,\
    "message":{"role":"assistant","content":[{"type":"text","text":"You've hit your 5-hour limit \u00b7 resets 1:10am (America/Toronto)"}]},\
    "quotaLimits":{"status":"rejected","resetsAt":1798006200,"rateLimitType":"five_hour"}}
    """#.replacing("\\\n", with: "")

    @Test("The transcript gives the exact time a limit resets")
    func transcript() throws {
        let hitAt = try #require(Timestamp.parse("2026-12-23T03:09:56.043Z"))
        let limit = UsageLimit(kind: "five_hour", resetsAt: Date(timeIntervalSince1970: 1_798_006_200), hitAt: hitAt)
        let signals = ClaudeTranscript.read(Data(Self.line.utf8)).signals
        #expect(signals.suffix(2) == [.apiError("You've hit your 5-hour limit \u{00B7} resets 1:10am (America/Toronto)"), .usageLimit(limit)])
        // Being told to slow down is not a limit, and neither is any other error.
        for other in [Self.line.replacing("quotaLimits", with: "other"), Self.line.replacing(#""rate_limit""#, with: #""overloaded""#)] {
            #expect(!ClaudeTranscript.read(Data(other.utf8)).signals.contains(.usageLimit(limit)))
        }
    }

    @Test("Getting back to work, or another error, ends it")
    func reducer() {
        let start = Date(timeIntervalSince1970: 1_800_000_000), id = SessionReducer.claudeID("s")
        let limit = UsageLimit(kind: "five_hour", resetsAt: start + 9000, hitAt: start + 60)
        var reducer = SessionReducer()
        func hook(_ name: HookEvent.Name, _ at: Double) { reducer.apply(.hook(HookEvent(kind: .claude, name: name, sessionID: "s")), now: start + at) }
        func line(_ signal: TranscriptSignal, _ at: Double) { reducer.apply(.claudeTranscript(sessionID: "s", signal: signal, at: start + at), now: start + at) }
        hook(.userPromptSubmit, 0)
        line(.usageLimit(limit), 5)
        #expect(reducer.progress(of: id)?.limit == nil, "a line from an earlier turn, read again")
        line(.apiError("limit"), 60); line(.usageLimit(limit), 60); hook(.stopFailure, 61)
        #expect(reducer.progress(of: id)?.limit == limit)
        line(.apiError("overloaded"), 70)
        #expect(reducer.progress(of: id)?.limit == nil)
        line(.apiError("limit"), 80); line(.usageLimit(limit), 80); hook(.userPromptSubmit, 90)
        #expect(reducer.progress(of: id)?.limit == nil)
    }

    @Test("Auto-continue goes by the chat first, then the account; a terminal has its own")
    @MainActor
    func autoContinue() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("app.json"), terminal = folder.appendingPathComponent("settings.json")
        let limit = UsageLimit(kind: "five_hour", resetsAt: Date(timeIntervalSince1970: 1_798_006_200), hitAt: Date(timeIntervalSince1970: 1_798_000_000))
        let weekly = UsageLimit(kind: "seven_day", resetsAt: limit.resetsAt, hitAt: limit.hitAt)

        let auto = AutoContinue(desktop: app.path, terminal: terminal.path)
        #expect(!auto.isOn(forChat: "local_a", limit: limit) && !auto.isOn(forChat: nil, limit: limit), "no settings, no promise")

        func write(optIn: Bool, note: String) throws {
            try Data(#"{"preferences":{"epitaxyPrefs":{"autoResumeRateLimitOptIn.acct":\#(optIn),"autoResumeRateLimit.acct":{\#(note)}}}}"#.utf8).write(to: app)
            // Settings are read again when the file's date changes.
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: .random(in: 1...9999))], ofItemAtPath: app.path)
        }
        try write(optIn: true, note: "")
        #expect(auto.isOnInApp && auto.isOn(forChat: "local_a", limit: limit))
        #expect(!auto.isOn(forChat: "local_a", limit: weekly), "nobody said so for a weekly one")
        try write(optIn: true, note: #""local_a":{"resetsAt":1798006200,"attempt":0,"optedIn":false}"#)
        #expect(!auto.isOn(forChat: "local_a", limit: limit) && auto.isOn(forChat: "local_b", limit: limit))
        try write(optIn: false, note: #""local_a":{"resetsAt":1798006200,"attempt":0,"optedIn":true}"#)
        #expect(auto.isOn(forChat: "local_a", limit: limit) && auto.isOn(forChat: "local_a", limit: weekly) && !auto.isOn(forChat: "local_b", limit: limit))
        try write(optIn: false, note: #""local_a":{"resetsAt":1700000000,"attempt":0,"optedIn":true}"#)
        #expect(!auto.isOn(forChat: "local_a", limit: limit), "that was another limit")

        try Data(#"{"autoContinueAtUsageLimit":true}"#.utf8).write(to: terminal)
        #expect(auto.isOn(forChat: nil, limit: limit) && !auto.isOn(forChat: "local_a", limit: limit))
    }
}
