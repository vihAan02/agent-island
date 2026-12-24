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
        /// Whether Claude carries on by itself after a limit, and whether there is a lid
        /// helper to wake the Mac for it.
        var carriesOn = true, hasHelper = true
        var wakeSet: Date?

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
                sessions[index].note(reducer.progress(of: id), now: now) { _, _ in carriesOn }
            }
            func look() -> AwakePolicy.Verdict {
                policy.verdict(on: sessions, power: power, wasPaused: pause, wakeSet: wakeSet, now: now) { reducer.progress(of: $0) }
            }
            var verdict = look()
            if hasHelper, verdict.wakeAt != wakeSet {
                // The helper says yes, and the app looks again.
                wakeSet = verdict.wakeAt
                verdict = look()
            }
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
        run.registry(0, "busy")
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

    @Test("A command approved long after it was asked about holds until it ends")
    func approvedLate() {
        let run = Run()
        run.registry(0, "busy")
        run.at(0, .userPromptSubmit)
        run.at(1, .permissionRequest) { $0.toolSummary = "make" }
        run.registry(1.01, "waiting")
        #expect(run.verdict(40).resting == [Self.id], "nobody has answered for half an hour")
        run.registry(41, "busy")
        #expect(run.holds(200))
        run.at(201, .postToolUse) { $0.toolSummary = "make" }
        run.at(202, .stop)
        #expect(run.isFinished(204))
    }

    @Test("One that no list vouches for holds through three hours of silence, and no more", arguments: [false, true])
    func silent(isHidden: Bool) {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.at(5, .preToolUse) { $0.toolName = "Bash" }
        if isHidden {
            run.reducer.dismiss(id: Self.id, now: run.now)
            run.reducer.drop(id: Self.id)
        }
        #expect(run.holds(66), "its circle has given up by now")
        run.reducer.drop(id: Self.id)
        #expect(run.holds(184))
        #expect(run.verdict().nextLook == Self.start + 185 * 60 && run.verdict().silent.isEmpty)
        #expect(run.isFinished(185) && run.verdict().silent == [Self.id])
    }

    @Test("A Mac that slept for hours does not take that for silence")
    func sleptThrough() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.reducer.noteWake(at: Self.start + 600 * 60)
        #expect(run.holds(601))
        #expect(run.isFinished(780))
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

    @Test("Agents still at work after a turn that was cut short", arguments: [HookEvent.Name.interrupt, .stopFailure])
    func strays(end: HookEvent.Name) {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.at(5, end)
        #expect(run.holds(6))
        run.at(6, .postToolUse) { $0.agentID = "a" }
        run.at(14, .postToolUse) { $0.agentID = "a" }
        #expect(run.holds(23))
        #expect(run.isFinished(24))
    }

    @Test("The turn's own last tool, reported a moment late, does not count")
    func lateTool() {
        let run = Run()
        run.at(0, .userPromptSubmit)
        run.at(5, .stop)
        run.at(5.01, .postToolUse)
        #expect(run.isFinished(7))
    }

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

    // MARK: - Usage limits

    /// Claude's turn ends on a limit that resets a while later.
    private func hitLimit(at minute: Double, resetsAfter: Double, kind: String = "five_hour") -> Run {
        let run = Run(), at = Self.start + minute * 60
        run.at(0, .userPromptSubmit)
        let limit = UsageLimit(kind: kind, resetsAt: at + resetsAfter * 60, hitAt: at)
        for signal in [TranscriptSignal.apiError("You've hit your 5-hour limit"), .usageLimit(limit)] {
            run.at(minute, .claudeTranscript(sessionID: "s", signal: signal, at: at))
        }
        run.at(minute, .stopFailure) { ($0.errorCode, $0.errorText) = ("rate_limit", "Rate limit") }
        return run
    }

    @Test("The Mac sleeps through a limit, and is up three minutes before it resets")
    func sleepsThroughLimit() {
        let run = hitLimit(at: 10, resetsAfter: 200)
        let asleep = run.verdict(10)
        #expect(!asleep.isHolding && asleep.resting == [Self.id])
        #expect(asleep.wakeAt == Self.start + 207 * 60 && asleep.nextLook == asleep.wakeAt)
        #expect(!run.holds(150), "long after its circle has given up on it")
        #expect(run.verdict().wakeAt == asleep.wakeAt)
        #expect(run.holds(207) && run.verdict().wakeAt == nil)
        #expect(run.holds(219.9))
        run.at(212, .userPromptSubmit)
        #expect(run.holds(380), "Claude carried on")
        run.at(381, .stop)
        #expect(run.isFinished(383))
    }

    @Test("Two chats with limits that reset hours apart both let the Mac sleep")
    func twoLimits() {
        let run = hitLimit(at: 10, resetsAfter: 200), at = Self.start + 20 * 60
        run.sessions.append(AwakeSession(end: .agent(id: "claude:t"), startedAt: Self.start))
        run.at(19, .userPromptSubmit, session: "t")
        for signal in [TranscriptSignal.apiError("You've hit your weekly limit"), .usageLimit(UsageLimit(kind: "seven_day", resetsAt: at + 480 * 60, hitAt: at))] {
            run.at(20, .claudeTranscript(sessionID: "t", signal: signal, at: at))
        }
        #expect(run.verdict(21).resting == [Self.id, "claude:t"])
        #expect(run.verdict().wakeAt == Self.start + 207 * 60, "for the first of them")
        #expect(run.verdict(207).holding == [Self.id] && run.verdict().resting == ["claude:t"])
        #expect(run.verdict().wakeAt == Self.start + 497 * 60, "then for the second")
        run.at(208, .userPromptSubmit)
        run.at(230, .stop)
        #expect(!run.holds(240) && run.verdict().resting == ["claude:t"])
        #expect(run.verdict(497).holding == ["claude:t"])
    }

    @Test("A limit outlives the app being started again")
    func limitAfterRelaunch() {
        let run = hitLimit(at: 10, resetsAfter: 200)
        #expect(run.verdict(20).wakeAt == Self.start + 207 * 60)
        // The app starts again, and all it hears of the chat is that it is there, and idle.
        (run.reducer, run.wakeSet) = (SessionReducer(), nil)
        run.registry(30, "idle")
        #expect(run.verdict(40).resting == [Self.id] && run.verdict().wakeAt == Self.start + 207 * 60)
        #expect(run.holds(207))
        run.registry(211, "busy")
        #expect(run.holds(300))
        run.registry(301, "idle")
        #expect(run.isFinished(303), "the limit is behind it")
    }

    @Test("Without hooks, the limit shows a moment after the chat has gone idle")
    func limitWithoutHooks() {
        let run = Run(), hitAt = Self.start + 10 * 60 - 0.5
        run.registry(0, "busy")
        run.registry(10, "idle")
        for signal in [TranscriptSignal.apiError("You've hit your 5-hour limit"), .usageLimit(UsageLimit(kind: "five_hour", resetsAt: hitAt + 7200, hitAt: hitAt))] {
            run.at(10.01, .claudeTranscript(sessionID: "s", signal: signal, at: hitAt))
        }
        #expect(run.verdict(11).resting == [Self.id] && run.verdict().wakeAt == hitAt + 7200 - 180)
    }

    @Test("Without a wake to count on, it stays up instead")
    func limitWithoutHelper() {
        let run = hitLimit(at: 10, resetsAfter: 200)
        run.hasHelper = false
        for minute in [10.0, 100, 206, 215] { #expect(run.holds(minute), "minute \(minute)") }
    }

    @Test("Told to stay up through a limit, it does")
    func limitStayingUp() {
        let run = hitLimit(at: 10, resetsAfter: 200)
        run.policy.sleepsAtLimit = false
        #expect(run.holds(100) && run.verdict().wakeAt == nil)
    }

    @Test("A Claude that does not carry on lets the Mac sleep, with no wake")
    func limitWithoutAutoContinue() {
        for (kind, resetsAfter, carriesOn) in [("five_hour", 200.0, false), ("seven_day", 3 * 24 * 60, true)] {
            let run = hitLimit(at: 10, resetsAfter: resetsAfter, kind: kind)
            run.carriesOn = carriesOn
            let verdict = run.verdict(11)
            #expect(!verdict.isHolding && verdict.resting == [Self.id] && verdict.wakeAt == nil)
            run.at(60, .userPromptSubmit)
            #expect(run.holds(60), "still switched on for when the user comes back")
        }
    }

    @Test("One that never carries on is treated as waiting for the user, until its chat is closed")
    func limitNotResumed() {
        let run = hitLimit(at: 1, resetsAfter: 29)
        #expect(!run.holds(5))
        #expect(run.holds(39))
        #expect(run.holds(69), "thirty minutes more, as for a question")
        #expect(!run.holds(71) && run.verdict().resting == [Self.id])
        run.at(80, .sessionEnd)
        run.reducer.drop(id: Self.id)
        #expect(run.isFinished(80))
    }

    @Test("A reset too near to sleep for is waited out")
    func nearReset() {
        let run = hitLimit(at: 1, resetsAfter: 3.5)
        #expect(run.reducer.progress(of: Self.id)?.limit != nil)
        #expect(run.holds(1.1) && run.verdict().wakeAt == nil)
    }

    @Test("Another session keeps the Mac up through one's limit, and a flat battery asks for no wake")
    func limitBesideOthers() {
        let run = hitLimit(at: 10, resetsAfter: 200)
        run.sessions.append(AwakeSession(end: .date(Self.start + 60 * 60), startedAt: Self.start))
        #expect(run.holds(59) && run.verdict().wakeAt != nil)
        #expect(!run.holds(61))

        let flat = hitLimit(at: 10, resetsAfter: 200)
        flat.power = PowerReading(onBattery: true, batteryLevel: 9)
        #expect(flat.verdict(11).wakeAt == nil && !flat.verdict().isHolding)
    }

    @Test("While an app, a program, or a download goes on, and ten seconds longer")
    func whileSomethingRuns() {
        for end in [AwakeSession.End.app(id: "com.apple.TextEdit", name: "TextEdit"), .process(name: "ffmpeg"), .download(path: "/tmp/a.part")] {
            let policy = AwakePolicy(), now = Self.start
            var session = AwakeSession(end: end, startedAt: now)
            #expect(session.id == "timer", "so that one replaces another")
            let going = policy.verdict(on: [session], power: PowerReading(), now: now + 9000) { _ in nil }
            #expect(going.isHolding && going.finished.isEmpty)
            #expect(going.nextLook == now + 9000 + AwakeEnds.interval, "nothing says when it ends, so look again")
            session.goneSince = now + 9000
            #expect(policy.verdict(on: [session], power: PowerReading(), now: now + 9009) { _ in nil }.isHolding, "it may only be relaunching")
            #expect(policy.verdict(on: [session], power: PowerReading(), now: now + 9010) { _ in nil }.finished == ["timer"])
        }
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
        run.power.heat = .hot
        #expect(!run.holds(1))
        run.power.heat = .warm
        #expect(run.holds(1))
        for limit in Heat.allCases.dropFirst() {
            run.policy.heatLimit = limit
            for heat in Heat.allCases {
                run.power.heat = heat
                #expect(run.holds(1) == (heat < limit), "\(heat), told to stop at \(limit)")
            }
        }
        // The same four steps as macOS, in the same order.
        #expect([.nominal, .fair, .serious, .critical].map(\ProcessInfo.ThermalState.rawValue) == Heat.allCases.map(\.rawValue))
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

    // MARK: - Around it

    @Test("One saved entry that cannot be read does not lose the others")
    func savedByANewerVersion() throws {
        let good = [AwakeSession(end: .never, title: "a", startedAt: Self.start), AwakeSession(end: .agent(id: "claude:t"), title: "b", startedAt: Self.start)]
        var entries = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as? [Any])
        entries.insert(["end": ["moonrise": [:]], "startedAt": 0], at: 1)
        entries.append("nonsense")
        #expect(SavedList.read(AwakeSession.self, from: try JSONSerialization.data(withJSONObject: entries)) == good)
        #expect(SavedList.read(AwakeSession.self, from: nil).isEmpty && SavedList.read(AwakeSession.self, from: Data("x".utf8)).isEmpty)
    }

    @Test("The model tells a sleep by its clocks, and not a busy or idle spell")
    @MainActor func clocks() {
        let model = IslandModel(settings: IslandSettings())
        model.reducer.apply(.hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: "s")), now: Self.start)
        func heard() -> Date? { model.reducer.progress(of: Self.id)?.lastHeard }
        model.noteSleep(now: Self.start, uptime: 1000)
        model.noteSleep(now: Self.start + 7200, uptime: 8200)
        #expect(heard() == Self.start)
        model.noteSleep(now: Self.start + 14400, uptime: 8210)
        #expect(heard() == Self.start + 14400)
    }
}
