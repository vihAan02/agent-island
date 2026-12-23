import Foundation
import Testing

@testable import AgentIsland

/// When the Mac may sleep again, going by real hooks through the real reducer.
@Suite("Keeping the Mac awake")
struct AwakePolicyTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static let id = SessionReducer.claudeID("s")

    /// A session switched on, and the time since, in minutes.
    private final class Run {
        var reducer = SessionReducer()
        var sessions = [AwakeSession(end: .agent(id: id), startedAt: start)]
        var policy = AwakePolicy()
        var power = PowerReading()
        var minute = 0.0
        var pause: AwakePolicy.Pause?

        var now: Date { Self.moment(minute) }
        private static func moment(_ minute: Double) -> Date { start + minute * 60 }

        func at(_ minute: Double, _ name: HookEvent.Name, session: String = "s", _ change: (inout HookEvent) -> Void = { _ in }) {
            var hook = HookEvent(kind: .claude, name: name, sessionID: session)
            change(&hook)
            at(minute, .hook(hook))
        }

        func at(_ minute: Double, _ event: AgentEvent) {
            self.minute = minute
            reducer.tick(now: now)
            reducer.apply(event, now: now)
        }

        func registry(_ minute: Double, _ status: String?) {
            let entry = status.map { ClaudeRegistryEntry(pid: 7, sessionID: "s", cwd: "/tmp", status: $0, statusUpdatedAt: start + minute * 60) }
            at(minute, .claudeRegistry(entry.map { [$0] } ?? []))
        }

        func verdict(_ minute: Double? = nil) -> AwakePolicy.Verdict {
            // The app looks again whenever something comes due, so nothing is skipped here.
            if let minute {
                let end = Self.moment(minute)
                while let due = reducer.nextDue, due < end { reducer.tick(now: max(due, now)) }
                self.minute = minute
            }
            reducer.tick(now: now)
            for index in sessions.indices {
                guard case .agent(let id) = sessions[index].end else { continue }
                sessions[index].goneSince = reducer.progress(of: id) == nil ? sessions[index].goneSince ?? now : nil
            }
            let verdict = policy.verdict(on: sessions, power: power, wasPaused: pause, now: now) { reducer.progress(of: $0) }
            pause = verdict.pause
            return verdict
        }

        func holds(_ minute: Double) -> Bool { verdict(minute).isHolding }
        func isFinished(_ minute: Double) -> Bool { verdict(minute).finished == [id] }
    }

    // MARK: - Finishing

    @Test("A session holds while it works, and for two minutes after")
    func finishes() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        #expect(run.holds(300), "however long the turn takes")
        #expect(run.verdict().nextLook == nil, "nothing to look at until something happens")
        run.at(301, .stop)
        #expect(run.holds(302.9))
        #expect(run.verdict().nextLook == Self.start + 303 * 60)
        #expect(run.isFinished(303))
    }

    @Test("A new prompt within the two minutes carries on")
    func carriesOn() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.at(10, .stop)
        run.at(11, .userPromptSubmit)
        #expect(run.holds(60))
    }

    @Test("Esc ends it, with or without a hook to say so")
    func interrupted() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.registry(0.1, "busy")
        run.registry(10, "idle")
        #expect(run.holds(11))
        #expect(run.isFinished(12.1))
    }

    @Test("A session that ends or crashes finishes")
    func gone() {
        let run = Run()
        run.registry(0, "busy")
        #expect(run.holds(10))
        run.registry(20, nil)
        run.reducer.drop(id: Self.id)
        #expect(run.holds(20))
        #expect(run.isFinished(22))
    }

    @Test("One that failed finishes too")
    func failed() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.at(5, .stopFailure) { $0.errorCode = "server_error" }
        #expect(run.isFinished(7))
    }

    @Test("One failed command does not")
    func failedCommand() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.at(5, .postToolUseFailure)
        #expect(run.holds(5))
        #expect(run.holds(60))
    }

    @Test("Switched on while idle, it has ten minutes to be given something to do")
    func headStart() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.at(1, .stop)
        run.sessions[0].startedAt = Self.start + 60 * 60
        #expect(run.holds(69))
        #expect(run.isFinished(70))
        run.at(69, .userPromptSubmit)
        #expect(run.holds(90))
    }

    // MARK: - Left running

    @Test("Background agents hold it well past the fifteen minutes the circle waits")
    func backgroundAgents() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.at(1, .stop) { $0.backgroundAgents = 2 }
        #expect(run.holds(20))
        #expect(run.reducer.session(id: Self.id)?.status == .complete)
        // One of them is still at it.
        run.at(50, .postToolUse) { $0.agentID = "a" }
        #expect(run.holds(100))
        run.at(101, .userPromptSubmit)
        run.at(102, .stop)
        #expect(run.isFinished(104))
    }

    @Test("Agents nobody has heard from for an hour stop counting")
    func silentAgents() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.at(1, .stop) { $0.backgroundAgents = 1 }
        #expect(run.holds(60))
        #expect(run.isFinished(61))
    }

    @Test("A dev server left running counts for half an hour, a monitor for longer")
    func shells() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.at(1, .stop) { ($0.backgroundTasks, $0.backgroundShells) = (1, 1) }
        #expect(run.holds(30))
        #expect(run.isFinished(31))

        let monitor = Run()
        monitor.at(0, .userPromptSubmit)
        monitor.at(1, .stop) { ($0.backgroundTasks, $0.backgroundShells) = (2, 1) }
        #expect(monitor.holds(60))
    }

    @Test("A wake-up within the hour counts, one further off does not")
    func wakeups() {
        let clock = Calendar.current.dateComponents([.hour, .minute], from: Self.start + 41 * 60)
        for (hours, holds) in [(0, true), (3, false)] {
            let run = Run()
            run.at(0, .userPromptSubmit)
            run.at(1, .stop) { $0.wakeups = [Wakeup(schedule: "\(clock.minute!) \((clock.hour! + hours) % 24) * * *", repeats: false)!] }
            #expect(run.holds(40) == holds)
            #expect(run.isFinished(45))
        }
        let loop = Run()
        loop.at(0, .userPromptSubmit)
        loop.at(1, .stop) { $0.wakeups = [Wakeup(schedule: "*/20 * * * *", repeats: true)!] }
        #expect(loop.holds(600), "a loop has not finished")
    }

    // MARK: - Hidden

    @Test("Hiding the circle neither ends it nor holds it for ever")
    func hidden() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.reducer.dismiss(id: Self.id, now: run.now)
        run.reducer.drop(id: Self.id)
        #expect(run.reducer.visibleSessions.isEmpty)
        run.at(10, .postToolUse)
        #expect(run.holds(20))
        run.at(30, .permissionRequest)
        #expect(run.holds(50) && !run.holds(61))
        run.at(62, .postToolUse)
        #expect(run.holds(62))
        run.at(70, .stop)
        #expect(run.isFinished(72))
        #expect(run.reducer.visibleSessions.isEmpty, "all of it out of sight")
        run.at(80, .userPromptSubmit)
        #expect(run.reducer.visibleSessions.count == 1)
    }

    // MARK: - Needing the user

    @Test("A question waits half an hour, for as long as it takes, or not at all", arguments: [
        (AwakePolicy.WhenNeeded.wait, true, false), (.stay, true, true), (.sleep, false, false),
    ])
    func question(choice: AwakePolicy.WhenNeeded, atFirst: Bool, later: Bool) {
        let run = Run()
        run.policy.whenNeeded = choice
        run.at(0, .userPromptSubmit)
        run.at(10, .permissionRequest)
        #expect(run.holds(10.1) == atFirst)
        #expect(run.holds(39.9) == atFirst)
        #expect(run.holds(40) == later)
        #expect(run.verdict().finished.isEmpty, "still on, for when it is answered")
        #expect(run.verdict().resting.isEmpty == later)
        run.at(500, .postToolUse)
        #expect(run.holds(500))
    }

    @Test("A plan to approve is a question; planning is work")
    func plan() {
        let run = Run()
        run.policy.whenNeeded = .sleep
        run.at(0, .userPromptSubmit) { $0.permissionMode = "plan" }
        #expect(run.holds(10))
        run.at(11, .preToolUse) { $0.toolName = "ExitPlanMode" }
        #expect(!run.holds(11))
    }

    @Test("A question from one agent does not stop the others")
    func questionBesideWork() {
        let run = Run()
        run.policy.whenNeeded = .sleep
        run.at(0, .userPromptSubmit)
        run.at(10, .permissionRequest) { ($0.agentID, $0.toolSummary) = ("a", "Bash(rm)") }
        run.at(10.1, .notification) { $0.notificationType = "permission_prompt" }
        #expect(!run.holds(10.2))
        run.at(11, .postToolUse) { ($0.agentID, $0.toolSummary) = ("b", "Read(x)") }
        #expect(run.holds(12.9))
        #expect(!run.holds(13))
    }

    @Test("Codex works on while a question is open")
    func codexOpenQuestion() {
        let run = Run()
        run.policy.whenNeeded = .sleep
        run.sessions = [AwakeSession(end: .agent(id: "codex:t"), startedAt: Self.start)]
        for (minute, kind) in [(0.0, CodexEvent.Kind.taskStarted), (1, .openQuestion("Which one?"))] {
            run.at(minute, .codex(CodexEvent(threadID: "t", kind: kind, at: Self.start + minute * 60)))
        }
        #expect(run.holds(30))
        run.at(31, .codex(CodexEvent(threadID: "t", kind: .userInputRequest("Now?"), at: Self.start + 31 * 60)))
        #expect(!run.holds(31))
    }

    // MARK: - Several, and timers

    @Test("The last of several lets go")
    func several() {
        let run = Run()
        run.sessions.append(AwakeSession(end: .agent(id: "claude:t"), startedAt: Self.start))
        run.at(0, .userPromptSubmit)
        run.at(0, .userPromptSubmit, session: "t")
        run.at(5, .stop)
        #expect(run.holds(8))
        #expect(run.verdict().finished == [Self.id])
        run.at(9, .stop, session: "t")
        #expect(!run.holds(11))
    }

    @Test("A session that was not switched on holds nothing")
    func unselected() {
        let run = Run()
        run.sessions = []
        run.at(0, .userPromptSubmit)
        #expect(!run.holds(1))
    }

    @Test("A timer ends on time, and one with no end does not")
    func timers() {
        let run = Run()
        run.sessions = [AwakeSession(end: .date(Self.start + 3600), startedAt: Self.start)]
        #expect(run.holds(59))
        #expect(run.verdict().nextLook == Self.start + 3600)
        #expect(run.verdict(60).finished == ["timer"])
        run.sessions = [AwakeSession(end: .never, startedAt: Self.start)]
        #expect(run.holds(100_000))
    }

    // MARK: - Battery and heat

    @Test("A low battery lets go, and it takes some charge to start again")
    func battery() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.power = PowerReading(onBattery: true, batteryLevel: 16)
        #expect(run.holds(1))
        run.power.batteryLevel = 15
        #expect(run.verdict().pause == .battery(15))
        #expect(!run.holds(1) && run.verdict().finished.isEmpty)
        run.power.batteryLevel = 18
        #expect(!run.holds(1))
        run.power.batteryLevel = 21
        #expect(run.holds(1))
        run.power = PowerReading(onBattery: false, batteryLevel: 3)
        #expect(run.holds(1), "plugged in, the level does not matter")
    }

    @Test("Heat always lets go; Low Power Mode only when asked to")
    func heat() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.power.isHot = true
        #expect(!run.holds(1))
        run.power = PowerReading(lowPowerMode: true)
        #expect(run.holds(1))
        run.policy.stopsInLowPowerMode = true
        #expect(!run.holds(1))
    }

    // MARK: - The whole model

    @Test("Switching one on holds, finishing switches it off, and nothing is kept until the app starts")
    @MainActor
    func model() {
        let model = IslandModel(settings: IslandSettings()), id = Self.id
        func send(_ minute: Double, _ name: HookEvent.Name) {
            model.handle([.hook(HookEvent(kind: .claude, name: name, sessionID: "s", cwd: "/tmp"))], now: Self.start + minute * 60)
        }
        send(0, .userPromptSubmit)
        #expect(model.awakeChoices.map(\.isOn) == [false])
        model.awake.turnOn(.agent(id: id), now: Self.start)
        model.rebuild(now: Self.start + 60)
        #expect(model.awake.verdict.isHolding && model.awakeChoices.map(\.isOn) == [true])
        send(5, .stop)
        model.rebuild(now: Self.start + 6 * 60)
        #expect(model.awake.isOn(id))
        model.rebuild(now: Self.start + 7 * 60)
        #expect(!model.awake.isOn(id) && !model.awake.verdict.isHolding)
        #expect(UserDefaults.standard.data(forKey: "awakeSessions") == nil)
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
