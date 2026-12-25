import Foundation
import Testing

@testable import AgentIsland

@MainActor
@Suite("Links, AppleScript, and scripts at the start and end", .serialized)
struct AutomationTests {
    private func model() -> IslandModel {
        let model = IslandModel(settings: IslandSettings())
        for old in model.awake.triggers.all { model.awake.remove(old.id) }
        return model
    }

    @Test("What a shortcut switched on while the app was still opening is kept, along with what was saved")
    func early() {
        let now = Date()
        func session(_ end: AwakeSession.End, goneSince: Date? = nil) -> AwakeSession {
            var session = AwakeSession(end: end, title: "", startedAt: now)
            session.goneSince = goneSince
            return session
        }
        let chat = session(.agent(id: "a"), goneSince: now - 900), timer = session(.date(now + 60)), over = session(.date(now)), new = session(.date(now + 3600))
        #expect(AwakeController.restored([chat, timer], early: [], now: now) == [session(.agent(id: "a")), timer])
        #expect(AwakeController.restored([chat, timer], early: [new], now: now) == [session(.agent(id: "a")), new], "there is one timer, and the later one is it")
        #expect(AwakeController.restored([over], early: [], now: now).isEmpty && AwakeController.restored([over], early: [new], now: now) == [new])
    }

    @Test("A link starts a timer, gives it longer, and ends it")
    func timer() {
        let model = model()
        #expect(!model.follow(.extend(minutes: 5)), "nothing to extend")
        #expect(model.follow(.start(minutes: 60)))
        guard case .date(let date) = model.awake.timer?.end else { Issue.record("no timer"); return }
        #expect(abs(date.timeIntervalSinceNow - 3600) < 5 && model.awake.verdict.isHolding)
        #expect(model.follow(.extend(minutes: 30)))
        guard case .date(let later) = model.awake.timer?.end else { Issue.record("no timer"); return }
        #expect(later == date + 1800)
        #expect(model.follow(.end) && model.awake.timer == nil && !model.awake.verdict.isHolding)
        #expect(model.follow(.start(minutes: nil)) && model.awake.timer?.end == .never)
        #expect(!model.follow(.extend(minutes: 5)), "it has no end to put off")
    }

    @Test("A link can wait for a session it can see, and for no other")
    func session() {
        let model = model(), now = Date()
        #expect(!model.follow(.startUntilFinished(session: "c")) && model.awake.sessions.isEmpty)
        model.handle([.hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: "c", cwd: "/tmp"))], now: now)
        #expect(model.follow(.startUntilFinished(session: "c")), "as Claude Code itself names it")
        #expect(model.awake.isOn("claude:c") && model.awake.verdict.isHolding)
        model.follow(.end)
        #expect(model.follow(.startUntilFinished(session: "claude:c")) && model.awake.isOn("claude:c"))
    }

    @Test("Ending by link holds a trigger back, and pausing them ends it for all")
    func triggers() {
        let model = model(), trigger = AwakeTrigger(name: "Desk", rule: Rule(conditions: [Condition(kind: .signal(name: "desk", minutes: 0))]))
        model.save(trigger)
        defer { model.remove(trigger) }
        model.follow(.signal(name: "desk", isOn: true))
        #expect(model.awake.verdict.isHolding)
        model.follow(.end)
        #expect(!model.awake.verdict.isHolding && model.awake.triggers.heldBack[trigger.id] != nil)
        model.follow(.triggers(isOn: false))
        #expect(model.awake.triggers.isPaused)
        model.follow(.triggers(isOn: true))
        #expect(!model.awake.triggers.isPaused && model.awake.verdict.isHolding, "afresh")
    }

    @Test("AppleScript does the same, answers questions, and says what is wrong")
    func appleScript() {
        let model = model(), now = Date()
        func run(_ name: String, text: String? = nil, minutes: Int? = nil, session: String? = nil) -> (answer: (any Sendable)?, problem: String?) {
            AwakeScriptCommand.run(name, text: text, minutes: minutes, session: session, model: model, now: now)
        }
        #expect(run("awake is on").answer as? Bool == false && run("awake time left").answer as? Int == 0)
        #expect(run("keep awake", minutes: 10).problem == nil)
        #expect(run("awake is on").answer as? Bool == true && abs((run("awake time left").answer as? Int ?? 0) - 600) <= 5)
        #expect(run("extend awake", minutes: 5).problem == nil && abs((run("awake time left").answer as? Int ?? 0) - 900) <= 5)
        #expect((run("awake summary").answer as? String)?.hasPrefix("Awake until ") == true)
        #expect(run("let sleep").problem == nil && run("awake is on").answer as? Bool == false)
        #expect(run("keep awake").problem == nil && run("awake time left").answer as? Int == -1)
        #expect(run("keep awake", minutes: 0).problem != nil && run("keep awake", minutes: 99999).problem != nil)
        #expect(run("keep awake", session: "gone").problem != nil && run("extend awake", minutes: 5).problem != nil && run("extend awake").problem != nil)
        #expect(run("switch signal").problem != nil && run("switch signal", text: " ").problem != nil && run("switch signal", text: "a").problem == nil)
        #expect(run("make coffee").problem != nil)
    }

    @Test("Every command in the scripting dictionary is one the app knows, and the other way around")
    func dictionary() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/AgentIsland.sdef").standardized
        let commands = try XMLDocument(contentsOf: file).nodes(forXPath: "//command/@name").compactMap(\.stringValue)
        #expect(commands.count == 9)
        let model = model()
        for command in commands {
            #expect(AwakeScriptCommand.run(command, text: "x", minutes: 1, model: model).problem != "Agent Island does not know that command.", "\(command)")
        }
        model.follow(.triggers(isOn: true))
    }

    @Test("Runs a shell script or an AppleScript, and tells it why")
    func scripts() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ name: String, _ text: String) throws -> String {
            let file = folder.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            return file.path
        }
        ScriptRunner.start(try write("a.sh", "echo \"$AGENT_ISLAND_AWAKE $AGENT_ISLAND_WHY\" > '\(folder.path)/shell'"), environment: ["AGENT_ISLAND_AWAKE": "on", "AGENT_ISLAND_WHY": "Awake for Tests"])
        ScriptRunner.start(try write("b.applescript", "do shell script \"echo $AGENT_ISLAND_AWAKE > '\(folder.path)/apple'\""), environment: ["AGENT_ISLAND_AWAKE": "off"])
        func said(_ name: String) -> String? { try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) }
        for _ in 0..<400 where said("shell")?.isEmpty != false || said("apple")?.isEmpty != false { try await Task.sleep(for: .milliseconds(25)) }
        #expect(said("shell") == "on Awake for Tests" && said("apple") == "off")
    }
}
