import Foundation
import Testing

@testable import AgentIsland

/// What keeping the Mac awake needs to know about a session, from real hooks.
@Suite("How far along a session is")
struct SessionProgressTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let id = SessionReducer.claudeID("s")
    private func at(_ minute: Double) -> Date { Self.start + minute * 60 }

    private func hook(_ name: HookEvent.Name, _ change: (inout HookEvent) -> Void = { _ in }) -> AgentEvent {
        var hook = HookEvent(kind: .claude, name: name, sessionID: "s")
        change(&hook)
        return .hook(hook)
    }

    private func after(_ events: (minute: Double, event: AgentEvent)...) -> SessionReducer {
        var reducer = SessionReducer()
        for (minute, event) in events {
            reducer.tick(now: at(minute))
            reducer.apply(event, now: at(minute))
        }
        return reducer
    }

    // MARK: - Stages

    @Test("Reading an old plan-mode line again does not end a session that is working")
    func replayedPlanMode() {
        func line(_ minute: Double, _ signal: TranscriptSignal) -> AgentEvent { .claudeTranscript(sessionID: "s", signal: signal, at: at(minute)) }
        var reducer = after((100, hook(.userPromptSubmit)))
        // What came before this turn: a spell in plan mode, and an error in it.
        for event in [line(20, .permissionMode("plan")), line(50, .apiError("Overloaded")), line(100, .permissionMode("default"))] { reducer.apply(event, now: at(101)) }
        #expect(reducer.progress(of: id)?.stage == .working && reducer.progress(of: id)?.since == at(100))
        let session = AwakeSession(end: .agent(id: id), startedAt: at(100))
        #expect(AwakePolicy().verdict(on: [session], power: PowerReading(), wasPaused: nil, wakeSet: nil, now: at(130), progress: reducer.progress).isHolding)
    }

    @Test("Working, needing the user, and over")
    func stages() {
        #expect(after((0, hook(.userPromptSubmit))).progress(of: id)?.stage == .working)
        let asking = after((0, hook(.userPromptSubmit)), (3, hook(.permissionRequest))).progress(of: id)
        #expect(asking?.stage == .needsUser && asking?.since == at(3))
        let over = after((0, hook(.userPromptSubmit)), (5, hook(.stop))).progress(of: id)
        #expect(over?.stage == .over && over?.since == at(5))
        #expect(after((0, hook(.userPromptSubmit)), (5, hook(.sessionEnd))).progress(of: "claude:other") == nil)
    }

    @Test("Codex works on while a question is open")
    func openQuestion() {
        func codex(_ minute: Double, _ kind: CodexEvent.Kind) -> (Double, AgentEvent) { (minute, .codex(CodexEvent(threadID: "t", kind: kind, at: at(minute)))) }
        #expect(after(codex(0, .taskStarted), codex(1, .openQuestion("Which one?"))).progress(of: "codex:t")?.stage == .working)
        #expect(after(codex(0, .taskStarted), codex(1, .userInputRequest("Now?"))).progress(of: "codex:t")?.stage == .needsUser)
    }

    @Test("What a turn leaves behind stays known after its circle gives up on it")
    func leftovers() {
        var reducer = after((0, hook(.userPromptSubmit)), (4, hook(.postToolUse) { $0.toolName = "Read" }),
                            (5, hook(.stop) { ($0.backgroundAgents, $0.backgroundTasks, $0.backgroundShells) = (2, 2, 1) }))
        for minute in [10.0, 21, 40] {
            reducer.tick(now: at(minute))
            let progress = reducer.progress(of: id)
            #expect(progress?.stage == .over && progress?.lastWork == at(4))
            #expect(progress?.leftovers == Leftovers(tasks: 3, shells: 1, at: at(5)), "minute \(minute)")
        }
        #expect(reducer.session(id: id)?.status == .complete)
    }

    @Test("A hidden session's progress is kept up, and it stays hidden")
    func hidden() {
        var reducer = after((0, hook(.userPromptSubmit)))
        reducer.dismiss(id: id, now: at(1))
        reducer.drop(id: id)
        reducer.apply(hook(.permissionRequest), now: at(2))
        #expect(reducer.progress(of: id)?.stage == .needsUser)
        reducer.apply(hook(.postToolUse) { $0.toolName = "Bash" }, now: at(3))
        #expect(reducer.progress(of: id)?.stage == .working)
        reducer.apply(hook(.stop), now: at(4))
        #expect(reducer.progress(of: id)?.stage == .over && reducer.progress(of: id)?.since == at(4))
        #expect(reducer.visibleSessions.isEmpty)
        reducer.apply(hook(.userPromptSubmit), now: at(5))
        #expect(reducer.visibleSessions.map(\.status) == [.working])
    }

    // MARK: - Reading

    @Test("Stop says what is left, and a failed turn keeps its code")
    func decoding() throws {
        let stop = #"{"agent":"claude","env":{},"payload":{"hook_event_name":"Stop","session_id":"s","background_tasks":[{"id":"1","type":"subagent","status":"running"},{"id":"2","type":"shell","status":"running","command":"npm run dev"},{"id":"3","type":"monitor","status":"running"},{"id":"4","type":"shell","status":"completed"}],"session_crons":[{"id":"c","schedule":"*/5 * * * *","recurring":true,"prompt":"check"},{"id":"d","schedule":"soon","recurring":false,"prompt":"x"}]}}"#
        let hook = try #require(HookEvent.decode(envelope: Data(stop.utf8)))
        #expect((hook.backgroundAgents, hook.backgroundTasks, hook.backgroundShells) == (1, 2, 1))
        #expect(hook.wakeups.count == 1 && hook.wakeups[0].repeats)

        let failure = #"{"agent":"claude","env":{},"payload":{"hook_event_name":"StopFailure","session_id":"s","error":"rate_limit"}}"#
        #expect(HookEvent.decode(envelope: Data(failure.utf8))?.errorCode == "rate_limit")
    }

    @Test("Cron schedules are read the way cron reads them")
    func cron() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        // A Tuesday, 14:07:30.
        let now = try #require(Timestamp.parse("2026-12-22T14:07:30Z"))
        func next(_ schedule: String, hours: Double = 24 * 8) -> String? {
            Wakeup(schedule: schedule, repeats: false)?.next(after: now, within: hours * 3600, calendar: calendar)?.formatted(.iso8601)
        }
        #expect(next("*/5 * * * *") == "2026-12-22T14:10:00Z")
        #expect(next("7 * * * *") == "2026-12-22T15:07:00Z")
        #expect(next("0 9 * * 1-5") == "2026-12-23T09:00:00Z")
        #expect(next("30 8 * * 0") == "2026-12-27T08:30:00Z")
        #expect(next("30 8 * * 7") == "2026-12-27T08:30:00Z")
        #expect(next("0 0 25 12 *") == "2026-12-25T00:00:00Z")
        #expect(next("0 0 25 * 4") == "2026-12-24T00:00:00Z", "either day will do")
        #expect(next("10,40 14 * * *") == "2026-12-22T14:10:00Z")
        #expect(next("0 9 * * *", hours: 1) == nil)
        for bad in ["", "* * * *", "60 * * * *", "a * * * *", "*/0 * * * *", "5-1 * * * *", "1- * * * *", "* * * * * *"] {
            #expect(Wakeup(schedule: bad, repeats: false) == nil, "\(bad)")
        }
    }
}
