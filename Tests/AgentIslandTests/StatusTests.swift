import Foundation
import Testing

@testable import AgentIsland

/// Each of these once left a circle showing the wrong thing.
@Suite("Keeping the status right")
struct StatusTests {
    private let start = Date(timeIntervalSinceReferenceDate: 3_000_000)
    private let id = SessionReducer.claudeID("s")

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func hook(_ name: HookEvent.Name, _ change: (inout HookEvent) -> Void = { _ in }) -> AgentEvent {
        var hook = HookEvent(kind: .claude, name: name, sessionID: "s")
        change(&hook)
        return .hook(hook)
    }

    private func transcript(_ signal: TranscriptSignal, _ seconds: TimeInterval) -> AgentEvent {
        .claudeTranscript(sessionID: "s", signal: signal, at: at(seconds))
    }

    private func registry(_ status: String, _ seconds: TimeInterval, effort: EffortTier? = nil, prompted: TimeInterval? = nil, waitingFor: String? = nil) -> AgentEvent {
        .claudeRegistry([ClaudeRegistryEntry(pid: 7, sessionID: "s", cwd: "/tmp", status: status, waitingFor: waitingFor,
                                             statusUpdatedAt: at(seconds), promptedAt: prompted.map(at), effort: effort)])
    }

    /// A reducer that has been given each event at its time.
    private func after(_ events: (TimeInterval, AgentEvent)...) -> SessionReducer {
        var reducer = SessionReducer()
        for (seconds, event) in events {
            reducer.tick(now: at(seconds))
            reducer.apply(event, now: at(seconds))
        }
        return reducer
    }

    private func status(_ reducer: SessionReducer) -> AgentStatus? { reducer.session(id: id)?.status }

    // MARK: - Interrupts

    @Test("An interrupt ends the turn, however it is reported")
    func interrupts() {
        #expect(status(after((0, hook(.userPromptSubmit)), (5, hook(.interrupt)))) == .idle)
        #expect(status(after((0, hook(.userPromptSubmit)), (5, transcript(.interrupted, 5)))) == .idle)

        // Older versions say nothing at all; their registry just goes idle and stays so.
        var reducer = after((0, hook(.userPromptSubmit)), (0.1, registry("busy", 0.1)), (5, registry("idle", 5)))
        #expect(status(reducer) == .working, "a Stop may still be on its way")
        reducer.tick(now: at(8))
        #expect(status(reducer) == .idle)
    }

    @Test("A turn that ends well is done, not interrupted")
    func stopBeatsQuiet() {
        var reducer = after((0, hook(.userPromptSubmit)), (5, registry("idle", 5)), (5.3, hook(.stop)))
        reducer.tick(now: at(10))
        #expect(status(reducer) == .complete)
    }

    @Test("Answering a call turned down in Claude goes back to work")
    func rejectedCall() {
        let reducer = after((0, hook(.userPromptSubmit)), (1, hook(.permissionRequest) { ($0.toolName, $0.toolSummary) = ("Bash", "Bash(rm)") }),
                            (4, transcript(.toolFinished(rejected: true), 4)))
        #expect(status(reducer) == .working)
    }

    @Test("A message sent right after an interrupt starts a turn of its own")
    func promptAfterInterrupt() {
        // Claude writes the interrupt down first, but the hook is quicker than the transcript.
        let events: [(TimeInterval, AgentEvent)] = [(0, hook(.userPromptSubmit)), (5, hook(.userPromptSubmit) { $0.commandName = "review" }), (5.1, transcript(.interrupted, 4.95))]
        var reducer = SessionReducer()
        for (seconds, event) in events { reducer.apply(event, now: at(seconds)) }
        #expect(status(reducer) == .working)
        #expect(reducer.session(id: id)?.command?.name == "review")
        reducer.apply(transcript(.interrupted, 6), now: at(6))
        #expect(status(reducer) == .idle, "and that turn can be interrupted too")

        let unhooked = after((0, registry("busy", 0, prompted: 0)), (5, registry("busy", 5, prompted: 5)), (5.1, transcript(.interrupted, 4.95)))
        #expect(status(unhooked) == .working)
    }

    // MARK: - Errors

    @Test("A turn that failed stays red; one failed call only flashes, and keeps its clock")
    func lastingAndPassingErrors() {
        var failed = after((0, hook(.userPromptSubmit)), (3, hook(.postToolUseFailure)), (4, hook(.stopFailure) { $0.errorText = "Overloaded" }))
        failed.tick(now: at(60))
        #expect(status(failed) == .error)
        #expect(failed.session(id: id)?.statusLine == "Overloaded")

        var flashed = after((0, hook(.userPromptSubmit)), (30, hook(.postToolUseFailure) { $0.toolSummary = "Bash(false)" }))
        #expect(status(flashed) == .error)
        flashed.tick(now: at(33))
        #expect(status(flashed) == .working)
        #expect(flashed.session(id: id)?.statusChangedAt == start, "the turn was never interrupted")
    }

    @Test("A failed call never hides a question")
    func failureBesideAQuestion() {
        let reducer = after((0, hook(.userPromptSubmit)), (1, hook(.permissionRequest) { ($0.toolName, $0.toolSummary) = ("Bash", "Bash(rm)") }),
                            (2, hook(.postToolUseFailure) { ($0.toolName, $0.toolSummary) = ("Read", "Read(a)") }))
        #expect(status(reducer) == .question)
    }

    @Test("Reading an old transcript brings back no old errors or questions")
    func oldNews() {
        let reducer = after((100, hook(.userPromptSubmit)), (101, transcript(.apiError("old"), 20)), (101, transcript(.interrupted, 30)),
                            (101, transcript(.askingQuestion("old?"), 40)))
        #expect(status(reducer) == .working)
    }

    // MARK: - Questions

    @Test("Without hooks, a question and a plan clear once answered")
    func clearsWithoutHooks() {
        for signal in [TranscriptSignal.askingQuestion("Ship it?"), .planReady] {
            var reducer = after((0, registry("busy", 0)), (2, transcript(signal, 2)))
            #expect(status(reducer)?.demandsAttention == true)
            reducer.apply(transcript(.toolFinished(rejected: false), 9), now: at(9))
            #expect(status(reducer) == .working)
        }
    }

    @Test("Without hooks, the registry says when Claude waits")
    func registryWaiting() {
        let reducer = after((0, registry("busy", 0)), (2, registry("waiting", 2, waitingFor: "permission prompt")))
        #expect(status(reducer) == .question)
        #expect(reducer.session(id: id)?.detail == "Needs your approval")
    }

    @Test("A permission notification does not replace the question or the plan it is about")
    func notificationKeepsDetail() {
        let notification = hook(.notification) { ($0.notificationType, $0.message) = ("permission_prompt", "Claude needs your permission") }
        let plan = after((0, hook(.userPromptSubmit)), (1, hook(.permissionRequest) { $0.toolName = "ExitPlanMode" }), (2, notification))
        #expect(status(plan) == .plan)
        let asked = after((0, hook(.userPromptSubmit)), (1, hook(.permissionRequest) { ($0.toolName, $0.toolSummary) = ("Bash", "Bash(rm)") }), (2, notification))
        #expect(asked.session(id: id)?.detail == "Needs approval: Bash(rm)")
    }

    @Test("Being idle, or done in the background, is not a question")
    func quietNotifications() {
        for type in ["idle_prompt", "agent_completed"] {
            #expect(status(after((0, hook(.userPromptSubmit)), (1, hook(.stop)), (60, hook(.notification) { $0.notificationType = type }))) == .complete)
        }
        for type in ["agent_needs_input", "worker_permission_prompt"] {
            #expect(status(after((0, hook(.userPromptSubmit)), (1, hook(.notification) { $0.notificationType = type }))) == .question)
        }
    }

    @Test("Calls run side by side, so only the one that asked settles its question")
    func parallelCalls() {
        var reducer = after((0, hook(.userPromptSubmit)), (1, hook(.permissionRequest) { ($0.toolName, $0.toolSummary) = ("Bash", "Bash(rm)") }),
                            (2, hook(.postToolUse) { ($0.toolName, $0.toolSummary) = ("Read", "Read(a)") }))
        #expect(status(reducer) == .question)
        reducer.apply(hook(.postToolUse) { ($0.toolName, $0.toolSummary) = ("Bash", "Bash(rm)") }, now: at(3))
        #expect(status(reducer) == .working)
    }

    @Test("A subagent's question is its own, and its folder and mode are not the session's")
    func subagents() {
        var reducer = after((0, hook(.userPromptSubmit) { $0.cwd = "/tmp/main" }),
                            (1, hook(.permissionRequest) { ($0.agentID, $0.toolName, $0.toolSummary) = ("a", "Bash", "Bash(rm)") }),
                            (2, hook(.postToolUse) { ($0.toolName, $0.toolSummary, $0.cwd) = ("Read", "Read(a)", "/tmp/main") }))
        #expect(status(reducer) == .question, "the main agent carrying on does not answer it")
        reducer.apply(hook(.postToolUse) { ($0.agentID, $0.toolName, $0.cwd, $0.permissionMode) = ("a", "Bash", "/tmp/other", "plan") }, now: at(3))
        #expect(status(reducer) == .working)
        #expect(reducer.session(id: id)?.cwd == "/tmp/main")
    }

    private func decoded(_ name: String, agent: String? = nil, _ payload: String) throws -> AgentEvent {
        let agent = agent.map { #""agent_id":"\#($0)","# } ?? ""
        return .hook(try #require(HookEvent.decode(envelope: Data(#"{"agent":"claude","env":{},"payload":{"hook_event_name":"\#(name)","session_id":"s",\#(agent)\#(payload)}}"#.utf8))))
    }

    @Test("A batch of browser actions is asked about one by one, and settled all at once")
    func batchedCalls() throws {
        let server = "mcp__claude-in-chrome__"
        let actions = [("navigate", #"{"url":"https://example.com"}"#), ("computer", #"{"action":"left_click"}"#)]
        let batch = #""tool_name":"\#(server)browser_batch","tool_input":{"actions":[\#(actions.map { #"{"name":"\#($0)","input":\#($1)}"# }.joined(separator: ","))]}"#
        var reducer = after((0, hook(.userPromptSubmit)))
        for (name, input) in actions {
            reducer.apply(try decoded("PermissionRequest", #""tool_name":"\#(server)\#(name)","tool_input":\#(input)"#), now: at(1))
        }
        reducer.apply(try decoded("PermissionRequest", #""tool_name":"Bash","tool_input":{"command":"rm a"}"#), now: at(1))
        reducer.apply(try decoded("PermissionRequest", batch), now: at(1))
        reducer.apply(try decoded("PostToolUse", batch), now: at(5))
        #expect(reducer.session(id: id)?.detail == "Needs approval: Bash(rm a)", "a call beside it still waits")
        reducer.apply(try decoded("PostToolUse", #""tool_name":"Bash","tool_input":{"command":"rm a"}"#), now: at(6))
        #expect(status(reducer) == .working)
    }

    @Test("What a subagent asked goes away with it")
    func finishedSubagent() throws {
        func handedBack(_ agent: String, _ status: String) throws -> AgentEvent {
            try decoded("PostToolUse", #""tool_name":"Agent","tool_input":{"description":"Look"},"tool_response":{"status":"\#(status)","agentId":"\#(agent)"}"#)
        }
        var reducer = after((0, hook(.userPromptSubmit)))
        reducer.apply(try decoded("PermissionRequest", agent: "a", #""tool_name":"Bash","tool_input":{"command":"rm a"}"#), now: at(1))
        reducer.apply(try handedBack("b", "completed"), now: at(2))
        #expect(status(reducer) == .question, "another one that is over says nothing about it")
        reducer.apply(try handedBack("a", "async_launched"), now: at(3))
        #expect(status(reducer) == .question, "this one is only just starting")
        reducer.apply(try handedBack("a", "completed"), now: at(4))
        #expect(status(reducer) == .working)
    }

    @Test("An MCP server's question shows, and clears with its answer")
    func elicitation() throws {
        let json = """
            {"agent":"claude","env":{},"payload":{"hook_event_name":"Elicitation","session_id":"s","mcp_server_name":"github","message":"Which repo?"}}
            """
        let event = try #require(HookEvent.decode(envelope: Data(json.utf8)))
        var reducer = after((0, hook(.userPromptSubmit)), (1, .hook(event)))
        #expect(status(reducer) == .question)
        #expect(reducer.session(id: id)?.detail == "github: Which repo?")
        reducer.apply(hook(.elicitationResult), now: at(5))
        #expect(status(reducer) == .working)
    }

    // MARK: - Background work

    @Test("Background agents keep the circle working; a background shell only gets a mention")
    func backgroundWork() throws {
        func stop(_ type: String) throws -> AgentEvent {
            let json = #"{"agent":"claude","env":{},"payload":{"hook_event_name":"Stop","session_id":"s","background_tasks":[{"type":"\#(type)","status":"running"},{"type":"shell","status":"completed"}]}}"#
            return .hook(try #require(HookEvent.decode(envelope: Data(json.utf8))))
        }
        var agents = after((0, hook(.userPromptSubmit)), (5, try stop("subagent")), (5.1, registry("idle", 5.1)))
        agents.tick(now: at(30))
        #expect(status(agents) == .working)
        #expect(agents.session(id: id)?.detail == "Waiting for 1 background agent")
        agents.apply(hook(.stop), now: at(90))
        #expect(status(agents) == .complete)

        let shell = after((0, hook(.userPromptSubmit)), (5, try stop("shell")))
        #expect(status(shell) == .complete)
        #expect(shell.session(id: id)?.statusLine == "Done \u{00B7} 1 task still running")
    }

    @Test("Background work reporting back starts a turn with no prompt")
    func turnWithoutPrompt() {
        let reducer = after((0, hook(.userPromptSubmit)), (5, hook(.stop)), (5.2, transcript(.assistantActivity, 4.9)))
        #expect(status(reducer) == .complete, "the last line of the turn can land after its end")
        #expect(status(after((0, hook(.userPromptSubmit)), (5, hook(.stop)), (60, hook(.postToolUse) { $0.toolName = "Read" }))) == .working)
    }

    // MARK: - Hiding, and effort

    @Test("A hidden session stays hidden until the next prompt")
    func hidden() {
        var reducer = after((0, hook(.userPromptSubmit)))
        reducer.dismiss(id: id, now: at(1))
        reducer.drop(id: id)
        reducer.apply(hook(.postToolUse) { $0.toolName = "Bash" }, now: at(2))
        reducer.apply(registry("busy", 2, prompted: 0), now: at(2))
        reducer.apply(hook(.stop), now: at(3))
        #expect(reducer.visibleSessions.isEmpty)
        reducer.apply(hook(.userPromptSubmit), now: at(10))
        #expect(reducer.visibleSessions.map(\.status) == [.working])
    }

    @Test("The effort of a turn beats the one Claude was launched with")
    func liveEffort() {
        let changed = after((0, hook(.userPromptSubmit) { $0.effort = .low }), (1, registry("busy", 1, effort: .high)), (2, registry("busy", 2, effort: .high)))
        #expect(changed.session(id: id)?.effort == .low)

        var ultra = after((0, registry("busy", 0, effort: .ultra)), (1, transcript(.effort(.xhigh), 1)))
        #expect(ultra.session(id: id)?.effortLabel == "ultracode", "ultracode reports its turns as xhigh")
        ultra.apply(transcript(.effort(.medium), 2), now: at(2))
        #expect(ultra.session(id: id)?.effort == .medium)
        ultra.apply(registry("idle", 3, effort: .ultra), now: at(3))
        #expect(ultra.session(id: id)?.effort == .medium, "the launch arguments are old news by now")
    }

    @Test("Turns from before this run do not say what effort it was started with")
    func resumedWithUltracode() {
        func listed(_ seconds: TimeInterval) -> AgentEvent {
            .claudeRegistry([ClaudeRegistryEntry(pid: 7, sessionID: "s", cwd: "/tmp", status: "busy", statusUpdatedAt: at(seconds), startedAt: at(100), effort: .ultra)])
        }
        let past = [transcript(.effort(.high), 20), transcript(.effort(.xhigh), 40)]
        // The list and the transcript are read side by side, so either can come first.
        for events in [[listed(105)] + past, past + [listed(105)], past.prefix(1) + [listed(105)]] {
            var reducer = after((104, hook(.sessionStart)))
            for event in events { reducer.apply(event, now: at(110)) }
            reducer.apply(transcript(.effort(.xhigh), 120), now: at(120))
            #expect(reducer.session(id: id)?.effortLabel == "ultracode")
            reducer.apply(transcript(.effort(.high), 130), now: at(130))
            #expect(reducer.session(id: id)?.effort == .high, "it was changed since")
        }
    }

    // MARK: - Time

    @Test("The next thing due is known, and once done nothing more is")
    func dueTimes() {
        var reducer = after((0, registry("busy", 0)), (1, hook(.userPromptSubmit)))
        #expect(reducer.nextDue == nil, "a registered, working session needs no timer")
        reducer.apply(hook(.stop), now: at(5))
        #expect(reducer.nextDue == at(5 + reducer.retireCompletedAfter))
        #expect(reducer.tick(now: at(5 + reducer.retireCompletedAfter)) == [id])
        #expect(reducer.nextDue == nil)
        reducer.drop(id: id)
        #expect(reducer.visibleSessions.isEmpty)
        reducer.apply(hook(.userPromptSubmit), now: at(5000))
        #expect(status(reducer) == .working, "it comes straight back")
    }

    @Test("An approved plan is not still up for review")
    func approvedPlanIsOver() {
        let plan = { (hook: inout HookEvent) in hook.toolName = "ExitPlanMode" }
        let asked = after((0, hook(.userPromptSubmit)), (1, hook(.preToolUse, plan)))
        #expect(asked.session(id: id)?.statusLine == "Plan ready for review")
        let approved = after((0, hook(.userPromptSubmit)), (1, hook(.preToolUse, plan)), (2, hook(.postToolUse, plan)))
        #expect(status(approved) == .working)
        #expect(approved.session(id: id)?.statusLine == "Working\u{2026}")
    }

    @Test("A file left by a crash does not retire the chat that was resumed")
    func resumedAfterCrash() {
        var crashed = ClaudeRegistryEntry(pid: 90, sessionID: "s", cwd: "/tmp", name: "Fix it", status: "busy")
        crashed.isAlive = false
        let resumed = ClaudeRegistryEntry(pid: 7, sessionID: "s", cwd: "/tmp", name: "Fix it", status: "busy")
        for entries in [[resumed, crashed], [crashed, resumed]] {
            let session = after((0, hook(.userPromptSubmit)), (1, .claudeRegistry(entries))).session(id: id)
            #expect(session?.isRetiring == false)
            #expect(session?.title == "Fix it")
        }
        #expect(after((0, hook(.userPromptSubmit)), (1, .claudeRegistry([crashed]))).session(id: id)?.isRetiring == true)
    }

    @Test("A session the list leaves out for a moment comes back, unless it was over or hidden")
    func missedForAMoment() {
        var missed = after((0, registry("busy", 0)), (5, .claudeRegistry([])))
        #expect(missed.session(id: id)?.isRetiring == true)
        missed.apply(registry("busy", 0), now: at(5.2))
        #expect(missed.session(id: id)?.isRetiring == false)

        let over = after((0, hook(.userPromptSubmit)), (1, registry("busy", 1)), (5, hook(.sessionEnd)), (5.1, registry("idle", 5)))
        #expect(over.session(id: id)?.isRetiring == true, "it is listed until its process has gone")

        var hidden = after((0, registry("busy", 0, prompted: 0)))
        hidden.dismiss(id: id, now: at(4))
        hidden.apply(.claudeRegistry([]), now: at(5))
        hidden.apply(registry("busy", 0, prompted: 0), now: at(5.2))
        #expect(hidden.session(id: id)?.isRetiring == true)
    }

    // MARK: - Codex

    private func codex(_ kinds: CodexEvent.Kind...) -> AgentSession? {
        var reducer = SessionReducer()
        for (index, kind) in kinds.enumerated() {
            reducer.apply(.codex(CodexEvent(threadID: "t", kind: kind, at: at(Double(index)))), now: at(Double(index)))
        }
        return reducer.session(id: "codex:t")
    }

    @Test("Codex writes on after a turn ends, which starts nothing")
    func codexAfterTheEnd() {
        #expect(codex(.taskStarted, .taskComplete, .activity)?.status == .complete)
        #expect(codex(.taskStarted, .turnAborted, .toolCall("Run(ls)"))?.status == .idle)
        #expect(codex(.taskStarted, .streamError("x"), .activity)?.status == .working, "it retried")
    }

    @Test("A question Codex asks while working stays up until answered")
    func codexOpenQuestion() {
        #expect(codex(.taskStarted, .openQuestion("Which data?"), .toolCall("Run(ls)"))?.status == .question)
        #expect(codex(.taskStarted, .openQuestion("Which data?"), .message(ActivityItem(kind: .prompt, text: "The first")))?.status == .working)
        #expect(codex(.taskStarted, .userInputRequest("Which data?"), .activity)?.status == .working)
    }
}
