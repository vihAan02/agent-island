import AppKit
import Foundation
import Testing

@testable import AgentIsland

/// One switch for every agent, and the click on the menu bar icon that goes with it.
@Suite("Until every agent finishes")
@MainActor
struct EveryAgentTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let model = IslandModel(settings: IslandSettings())

    private func at(_ minute: Double, _ session: String, _ name: HookEvent.Name, _ change: (inout HookEvent) -> Void = { _ in }) {
        var hook = HookEvent(kind: .claude, name: name, sessionID: session, cwd: "/tmp")
        change(&hook)
        model.handle([.hook(hook)], now: Self.start + minute * 60)
    }
    private func holds(_ minute: Double) -> Bool {
        model.rebuild(now: Self.start + minute * 60)
        return model.awake.verdict.isHolding
    }
    private func id(_ session: String) -> String { SessionReducer.claudeID(session) }
    private func turnOn(_ minute: Double) { model.awake.turnOn(.agents, now: Self.start + minute * 60) }

    @Test("Holds for those at work and those that start later, and is over with the last")
    func everyone() {
        at(0, "idle", .userPromptSubmit)
        at(0, "a", .userPromptSubmit)
        at(1, "idle", .stop)
        turnOn(30)
        #expect(holds(30) && model.awake.isOn(id("a")) && !model.awake.isOn(id("idle")), "one that sits idle is not waited for")
        at(40, "b", .userPromptSubmit)
        #expect(model.awake.isOn(id("b")))
        at(41, "a", .stop)
        #expect(holds(44) && !model.awake.isOn(id("a")))
        // The same chat, given more to do.
        at(45, "a", .userPromptSubmit)
        at(46, "b", .stop)
        #expect(holds(49) && model.awake.sessions.count == 2)
        at(50, "a", .stop)
        #expect(holds(51))
        #expect(!holds(52.1) && model.awake.sessions.isEmpty, "it switches itself off")
        at(60, "a", .userPromptSubmit)
        #expect(!holds(61))
    }

    @Test("With nobody at work, it gives them ten minutes to start")
    func headStart() {
        turnOn(0)
        #expect(holds(0) && holds(9.9) && model.awake.summary == "Awake for the next agent to start")
        #expect(!holds(10) && model.awake.sessions.isEmpty)
        turnOn(20)
        at(29, "a", .userPromptSubmit)
        #expect(holds(60) && model.awake.sessions.count == 2)
    }

    @Test("An agent switched off by hand stays off, and is back once switched on")
    func skipping() {
        at(0, "a", .userPromptSubmit)
        at(0, "b", .userPromptSubmit)
        turnOn(1)
        #expect(holds(1) && model.awake.sessions.count == 3)
        model.awake.turnOff(id("a"))
        #expect(holds(2) && !model.awake.isOn(id("a")) && model.awake.isOn(id("b")))
        model.awake.turnOn(.agent(id: id("a")), now: Self.start + 180)
        #expect(holds(3) && model.awake.isOn(id("a")))
        // One chosen by hand is not taken along when all of them are switched off.
        model.awake.turnOff("agents")
        #expect(holds(4) && model.awake.sessions.map(\.id) == [id("a")])
    }

    @Test("Does what the user chose when one of them needs an answer")
    func needsUser() {
        model.settings.awakeWhenNeeded = .wait
        at(0, "a", .userPromptSubmit)
        turnOn(0)
        at(1, "a", .permissionRequest) { ($0.toolName, $0.toolSummary) = ("Bash", "Bash(make)") }
        #expect(holds(30) && !holds(32) && model.awake.isOn("agents"), "it is not over, only letting the Mac sleep")
        #expect(model.awake.summary == "Letting this Mac sleep until you answer")
        at(40, "a", .postToolUse) { ($0.toolName, $0.toolSummary) = ("Bash", "Bash(make)") }
        #expect(holds(41))
    }

    @Test("Says what ended it")
    func words() {
        func ending(_ sessions: [AwakeSession]) -> String {
            var verdict = AwakePolicy.Verdict()
            verdict.finished = Set(sessions.map(\.id))
            return AwakeTurn.ending(sessions, verdict)
        }
        let all = AwakeSession(end: .agents, startedAt: Self.start), one = AwakeSession(end: .agent(id: "a"), title: "Repo audit", startedAt: Self.start)
        #expect(ending([all]) == "No agent started" && ending([all, one]) == "Repo audit finished")
    }

    @Test("What an older version saved can still be read, and this comes back as it was")
    func saved() throws {
        let old = Data(#"[{"title":"","end":{"date":{"_0":819907390}},"startedAt":819905590,"carriesOn":false}]"#.utf8)
        #expect(SavedList.read(AwakeSession.self, from: old).count == 1)
        let all = AwakeSession(end: .agents, startedAt: Self.start, hasJoined: true, skipped: ["a"])
        #expect(SavedList.read(from: try JSONEncoder().encode([all])) == [all])
    }

    @Test("The one switch starts what was chosen, and ends whatever is on")
    func oneSwitch() {
        let own = model.settings.awakeSwitch
        defer { model.settings.awakeSwitch = own }
        #expect(own == .agents)
        model.switchAwake()
        #expect(model.awake.sessions.map(\.end) == [.agents])
        model.keepAwake(.never)
        model.switchAwake()
        #expect(model.awake.sessions.isEmpty && !model.awake.verdict.isHolding)
        model.settings.awakeSwitch = .forever
        model.switchAwake()
        #expect(model.awake.sessions.map(\.end) == [.never])
    }

    @Test("Only a right-click on the icon counts, or one with Control held")
    func clicks() {
        #expect(IconClicks.isSwitch(.rightMouseDown, []) && IconClicks.isSwitch(.leftMouseDown, .control))
        #expect(!IconClicks.isSwitch(.leftMouseDown, []) && !IconClicks.isSwitch(.leftMouseDown, .command))
        #expect(!IconClicks.hasIcon(NSView()) && !IconClicks.hasIcon(nil))
        let box = NSView()
        box.addSubview(NSStatusBarButton())
        #expect(IconClicks.hasIcon(box))
    }
}
