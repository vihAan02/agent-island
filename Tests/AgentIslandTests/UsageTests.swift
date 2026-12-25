import Foundation
import Testing

@testable import AgentIsland

@Suite("Usage and context")
struct UsageTests {
    private let now = Date(timeIntervalSince1970: 1_798_025_600)

    // MARK: - Claude

    @Test("The plan's figures come out of what Claude Code keeps, precise ones first")
    func claudeLimits() throws {
        let json = #"""
        {"cachedUsageUtilization":{"fetchedAtMs":1798025577999,"utilization":{
          "five_hour":{"utilization":3,"utilization_precise":2.6,"resets_at":"2026-12-23T16:30:00+00:00"},
          "seven_day":{"utilization":30,"resets_at":"2026-12-25T03:00:00.123456+00:00"},"seven_day_opus":null}}}
        """#
        let limits = try #require(ClaudeLimits.decode(Data(json.utf8)))
        #expect(abs(limits.fiveHours!.used - 0.026) < 1e-9)
        #expect(limits.fiveHours?.resetsAt == Date(timeIntervalSince1970: 1_798_043_400))
        #expect(limits.week?.used == 0.3)
        #expect(limits.week?.resetsAt != nil, "with fractions of a second too")
        #expect(abs(limits.readAt.timeIntervalSince1970 - 1_798_025_577.999) < 0.01)
        #expect(ClaudeLimits.decode(Data(#"{"numStartups":3}"#.utf8)) == nil, "an account with no plan has none")
    }

    @Test("An answer's context is everything that was sent for it; a failed one's is nothing")
    func claudeContext() {
        func read(_ usage: String, model: String = "claude-opus-5-6", more: String = "") -> [TranscriptSignal] {
            ClaudeTranscript.read(Data(#"{"type":"assistant"\#(more),"message":{"model":"\#(model)","content":[],"usage":\#(usage)}}"#.utf8)).signals
        }
        let use = #"{"input_tokens":2,"cache_creation_input_tokens":1715,"cache_read_input_tokens":185683,"output_tokens":467}"#
        #expect(read(use).contains(.context(ContextUse(tokens: 187_400, model: "claude-opus-5-6"))))
        #expect(!read(#"{"input_tokens":0,"output_tokens":0}"#, model: "<synthetic>").contains { if case .context = $0 { true } else { false } })
        #expect(read(use, more: #","isSidechain":true"#).isEmpty, "a subagent has a context of its own")
    }

    @Test("Context is counted against the window Claude compacts in, as /context does")
    func contextLimit() {
        #expect(ContextUse(tokens: 100_000, size: 1_000_000).limit == 400_000, "the usual one, on a big model")
        #expect(ContextUse(tokens: 100_000, size: 1_000_000, window: 1_000_000).limit == 1_000_000, "one the user has set")
        #expect(ContextUse(tokens: 100_000, size: 200_000).limit == 200_000, "a small model")
        #expect(ContextUse(tokens: 100_000).limit == 200_000)
        #expect(ContextUse(tokens: 600_000, size: 1_000_000).limit == 1_000_000, "past the window, it cannot have been the window")
        #expect(ContextUse(tokens: 1_200_000, size: 1_000_000).share == 1)
    }

    @Test("Sizes come from Claude Code's list of models, and windows from its settings")
    func models() throws {
        let folder = NSTemporaryDirectory() + "models-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: folder + "/" + name)) }
        try write(#"{"catalog":{"config":{"models":[{"id":"claude-opus-5-6","runtime":{"max_input_tokens":1000000}},{"id":"claude-haiku-4-5","runtime":{"max_input_tokens":200000}}]}}}"#, "x-ccd.json")
        try write("not json", "published-floor.json")
        try write(#"{"modelSettings":{"claude-sonnet-5":{"autoCompactWindow":1000000},"claude-opus-5-6":{"autoCompactWindow":"auto"}}}"#, "settings.json")

        let models = ClaudeModels.read(catalog: folder, settings: folder + "/settings.json")
        #expect(models == ClaudeModels(sizes: ["claude-opus-5-6": 1_000_000, "claude-haiku-4-5": 200_000], windows: ["claude-sonnet-5": 1_000_000]))
        #expect(models.fill(ContextUse(tokens: 1, model: "claude-opus-5-6")).limit == 400_000, "auto is not a number")
        #expect(ClaudeModels.read(catalog: "/nowhere", settings: "/nowhere") == ClaudeModels())
    }

    @Test("Every session has a context of its own, which grows, and shrinks when it compacts")
    func perSession() {
        var reducer = SessionReducer()
        func signal(_ id: String, _ use: ContextUse) { reducer.apply(.claudeTranscript(sessionID: id, signal: .context(use), at: now), now: now) }
        for id in ["a", "b"] { reducer.apply(.hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: id)), now: now) }
        #expect(reducer.session(id: "claude:a")?.context == nil)
        signal("a", ContextUse(tokens: 50_000, model: "claude-opus-5-6", size: 1_000_000))
        signal("b", ContextUse(tokens: 300_000, model: "claude-opus-5-6", size: 1_000_000))
        signal("a", ContextUse(tokens: 80_000, model: "claude-opus-5-6", size: 1_000_000))
        #expect(reducer.session(id: "claude:a")?.context?.tokens == 80_000)
        #expect(reducer.session(id: "claude:b")?.context?.tokens == 300_000)

        let line = #"{"type":"system","subtype":"compact_boundary","compactMetadata":{"trigger":"auto","preTokens":368304,"postTokens":44332}}"#
        for case .context(let use) in ClaudeTranscript.read(Data(line.utf8)).signals { signal("b", use) }
        let left = reducer.session(id: "claude:b")?.context
        #expect(left?.tokens == 44_332)
        #expect(left?.limit == 400_000 && left?.model == "claude-opus-5-6", "still the same model")
    }

    @Test("A hook knows best how much the model holds")
    func hookSize() throws {
        let envelope = #"{"agent":"claude","payload":{"hook_event_name":"Stop","session_id":"s","model":"claude-opus-5-6","context_window":{"context_window_size":200000}}}"#
        let hook = try #require(HookEvent.decode(envelope: Data(envelope.utf8)))
        #expect(hook.contextSize == 200_000)
        var reducer = SessionReducer()
        reducer.apply(.hook(hook), now: now)
        reducer.apply(.claudeTranscript(sessionID: "s", signal: .context(ContextUse(tokens: 50_000, size: 1_000_000)), at: now), now: now)
        #expect(reducer.session(id: "claude:s")?.context?.limit == 200_000)
    }

    // MARK: - Codex

    @Test("Codex writes down its context and both limits after every answer")
    func codex() {
        var parser = CodexRolloutParser()
        _ = parser.events(for: Data(#"{"type":"session_meta","payload":{"id":"t","cwd":"/x"}}"#.utf8))
        _ = parser.events(for: Data(#"{"type":"turn_context","payload":{"effort":"high","model":"gpt-6.3-astra"}}"#.utf8))
        let line = #"{"timestamp":"2026-12-23T01:19:38.699Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":12146653},"last_token_usage":{"total_tokens":105000},"model_context_window":258400},"rate_limits":{"limit_id":"codex","primary":{"used_percent":25.0,"window_minutes":300,"resets_at":1798005761},"secondary":{"used_percent":40.0,"window_minutes":10080,"resets_at":1798398681}}}}"#
        guard case .usage(let context?, let limits?)? = parser.events(for: Data(line.utf8)).first?.kind else {
            Issue.record("no usage in it")
            return
        }
        #expect(context == ContextUse(tokens: 105_000, model: "gpt-6.3-astra", size: 258_400, window: 258_400))
        #expect(limits.fiveHours == .init(used: 0.25, resetsAt: Date(timeIntervalSince1970: 1_798_005_761), length: UsageLimits.fiveHours))
        #expect(limits.week == .init(used: 0.4, resetsAt: Date(timeIntervalSince1970: 1_798_398_681), length: UsageLimits.week))

        let empty = #"{"type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"primary":null,"secondary":null}}}"#
        #expect(parser.events(for: Data(empty.utf8)).isEmpty, "nothing to say, so nothing is forgotten")
    }

    // MARK: - Reading a meter

    private func reading(_ meter: Meter, used: Double = 0.5, resetsIn: TimeInterval = 3600, context: ContextUse? = nil) -> MeterReading {
        var session = AgentSession(id: "claude:s", kind: .claude, now: now)
        session.context = context
        let length = meter == .week ? UsageLimits.week : UsageLimits.fiveHours
        let window = UsageLimits.Window(used: used, resetsAt: now.addingTimeInterval(resetsIn), length: length)
        return MeterReading(meter, session: session, limits: UsageLimits(fiveHours: window, week: window, readAt: now.addingTimeInterval(-180)), now: now)
    }

    @Test("A limit says when it resets, and whether it lasts until then")
    func limitReading() {
        // Two hours in, half gone: it lasts four, with a reset in three.
        let fast = reading(.fiveHours, used: 0.5, resetsIn: 3 * 3600)
        #expect(fast.percent == "50%")
        #expect(fast.lines.first?.trailing == "3h 0m")
        #expect(fast.lines[1] == .init(text: "At this pace, gone in 2h 0m", isWarning: true))
        #expect(fast.lines.last?.text == "Checked 3m ago")
        #expect(reading(.fiveHours, used: 0.5, resetsIn: 3600).lines[1].text == "At this pace, it lasts")
        #expect(reading(.fiveHours, used: 0.1, resetsIn: 4.9 * 3600).lines[1].isWarning == false, "too early to tell")
        #expect(reading(.fiveHours, used: 1).lines[1].text == "Used up")
        #expect(reading(.week, resetsIn: 39 * 3600).lines.first?.trailing == "1d 15h")
    }

    @Test("Figures from before a reset are not passed off as today's")
    func expired() {
        let old = reading(.fiveHours, used: 0.23, resetsIn: -60)
        #expect(old.share == nil && old.percent == "\u{2013}")
        #expect(old.lines.first?.text == "Has reset since")
        #expect(MeterReading(.week, session: AgentSession(id: "claude:s", kind: .claude), limits: nil, now: now).share == nil)
    }

    @Test("Context reads in thousands, and warns before Claude compacts")
    func contextReading() {
        let some = reading(.context, context: ContextUse(tokens: 187_400, model: "claude-opus-5-6", size: 1_000_000))
        #expect(some.percent == "47%")
        #expect(some.lines == [.init(text: "187k of 400k tokens", trailing: "213k left"), .init(text: "Compacts near 367k"), .init(text: "Opus 5.6")])
        #expect(reading(.context, context: ContextUse(tokens: 361_000, size: 1_000_000)).lines[1].isWarning)
        #expect(reading(.context).share == nil)
        #expect(ContextUse(tokens: 1, model: "claude-haiku-4-5-20251001").modelName == "Haiku 4.5")
        #expect(ContextUse(tokens: 1, model: "gpt-6.3-astra").modelName == "gpt-6.3-astra")
        #expect(MeterReading.count(1_000_000) == "1M" && MeterReading.count(999_600) == "1M" && MeterReading.count(950) == "950" && MeterReading.count(1_260_000) == "1.3M")
    }
}
