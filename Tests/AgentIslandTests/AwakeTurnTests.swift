import AppKit
import Carbon.HIToolbox
import Foundation
import Testing

@testable import AgentIsland

@MainActor
@Suite("Saying so, and keys that work everywhere", .serialized)
struct AwakeTurnTests {
    private static let now = Date()

    private func ending(_ session: AwakeSession, _ change: (inout AwakePolicy.Verdict) -> Void) -> String {
        var verdict = AwakePolicy.Verdict()
        change(&verdict)
        return AwakeTurn.ending([session], verdict)
    }

    @Test("Every way of ending has words of its own")
    func endings() {
        func over(_ end: AwakeSession.End, _ title: String = "") -> String {
            let session = AwakeSession(end: end, title: title, startedAt: Self.now)
            return ending(session) { $0.finished = [session.id] }
        }
        #expect(over(.agent(id: "a"), "Repo audit") == "Repo audit finished" && over(.agent(id: "a")) == "A session finished")
        #expect(over(.trigger(id: UUID()), "Desk") == "Desk no longer holds" && over(.date(Self.now)) == "The time is up")
        #expect(over(.app(id: "a", name: "Final Cut Pro")) == "Final Cut Pro quit" && over(.process(name: "ffmpeg")) == "ffmpeg ended")
        #expect(over(.download(path: "/a/film.mov")) == "film.mov arrived")
        #expect(AwakeTurn.ending([], AwakePolicy.Verdict()) == "Ended by hand")
        let agent = AwakeSession(end: .agent(id: "a"), title: "Repo audit", startedAt: Self.now)
        #expect(ending(agent) { $0.pause = .battery(14) } == "The battery is at 14%")
        #expect(ending(agent) { $0.pause = .heat } == "This Mac is too hot" && ending(agent) { $0.pause = .lowPowerMode } == "Low Power Mode is on")
        #expect(ending(agent) { $0.resting = ["a"] } == "Repo audit needs you")
        #expect(ending(agent) { ($0.finished, $0.silent) = (["a"], ["a"]) } == "Repo audit has not been heard from for hours")
    }

    @Test("After a usage limit, it says whether the Mac will wake for the reset, and if not, why")
    func limits() {
        var session = AwakeSession(end: .agent(id: "a"), title: "Repo audit", startedAt: Self.now)
        session.limit = UsageLimit(kind: "five_hour", resetsAt: Self.now + 7200, hitAt: Self.now)
        session.carriesOn = true
        let wakes = ending(session) { ($0.resting, $0.wakeAt) = (["a"], Self.now + 7020) }
        #expect(wakes.hasPrefix("Usage limit reached. This Mac wakes at ") && wakes.hasSuffix(", and Claude carries on"))
        #expect(ending(session) { $0.resting = ["a"] }.hasSuffix("That is too far off for this Mac to wake for"))
        session.carriesOn = false
        #expect(ending(session) { $0.resting = ["a"] }.hasSuffix("Claude does not carry on by itself then, so this Mac will not wake for it"))
    }

    @Test("Says so once at the start and once at the end, and by the trigger's own choice")
    func turns() {
        let awake = AwakeController(), settings = IslandSettings(), reducer = SessionReducer(), now = Self.now
        for old in awake.triggers.all { awake.remove(old.id) }
        var turns: [AwakeTurn] = []
        awake.onTurn = { turns.append($0) }
        func look(_ seconds: Double) { _ = awake.update(from: reducer, settings: settings, now: now + seconds) }
        awake.turnOn(.date(now + 100), now: now)
        look(0)
        look(50)
        look(100)
        look(150)
        #expect(turns.map(\.isAwake) == [true, false] && turns.last?.why == "The time is up")
        #expect(turns.allSatisfy { $0.wantsNotice == settings.awakeNotifies })

        turns = []
        awake.turnOn(.never, now: now)
        look(200)
        awake.turnAllOff()
        look(201)
        #expect(turns.map(\.isAwake) == [true, false] && turns.last?.why == "Ended by hand")

        turns = []
        var trigger = AwakeTrigger(name: "Desk", rule: Rule(conditions: [Condition(kind: .signal(name: "desk", minutes: 0))]))
        trigger.notifies = !settings.awakeNotifies
        awake.save(trigger)
        defer { awake.remove(trigger.id) }
        awake.triggers.setSignal("desk", true)
        look(300)
        awake.triggers.setSignal("desk", false)
        look(301)
        look(312)
        #expect(turns.map(\.why) == ["Awake because of Desk", "Desk no longer holds"])
        #expect(turns.map(\.wantsNotice) == [!settings.awakeNotifies, !settings.awakeNotifies])
    }

    @Test("Takes a key only with a modifier, or a function key, and shows it as macOS would")
    func hotKeys() {
        #expect(HotKey(code: 40, flags: [], characters: "k") == nil && HotKey(code: 40, flags: .shift, characters: "K") == nil)
        #expect(HotKey(code: 40, flags: [.command, .control], characters: "k")?.words == "\u{2303}\u{2318}K")
        #expect(HotKey(code: 40, flags: [.command, .capsLock], characters: "k") == HotKey(code: 40, modifiers: UInt32(cmdKey), key: "K"))
        #expect(HotKey(code: UInt16(kVK_F19), flags: [], characters: nil)?.words == "F19")
        #expect(HotKey(code: UInt16(kVK_Space), flags: .option, characters: " ")?.words == "\u{2325}Space")
        #expect(HotKey(code: 200, flags: .command, characters: "") == nil)
    }

    @Test("macOS takes the keys, and pressing one does its own thing and no other")
    func pressing() throws {
        _ = NSApplication.shared
        var pressed: [HotKeys.Action] = []
        let keys = HotKeys { pressed.append($0) }, all = UInt32(cmdKey | controlKey | optionKey | shiftKey)
        let refused = keys.set(["awake": HotKey(code: UInt32(kVK_F17), modifiers: all, key: "F17"), "triggers": HotKey(code: UInt32(kVK_F18), modifiers: all, key: "F18")])
        defer { keys.set([:]) }
        #expect(refused.isEmpty)
        // The event macOS sends for one, without a real key.
        func send(_ index: UInt32, signature: OSType = 0x4167_4973) throws {
            var event: EventRef?, id = EventHotKeyID(signature: signature, id: index)
            CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, EventAttributes(kEventAttributeNone), &event)
            SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            SendEventToEventTarget(event, GetApplicationEventTarget())
        }
        try send(1)
        try send(0)
        try send(9)
        try send(0, signature: 1)
        #expect(pressed == [.triggers, .awake])
    }

    @Test("The keys start and end it, and pause the triggers")
    func actions() {
        let model = IslandModel(settings: IslandSettings())
        for old in model.awake.triggers.all { model.awake.remove(old.id) }
        model.press(.awake)
        #expect(model.awake.verdict.isHolding && model.awake.timer?.end == .never)
        model.press(.awake)
        #expect(!model.awake.verdict.isHolding && model.awake.sessions.isEmpty)
        model.press(.triggers)
        #expect(model.awake.triggers.isPaused)
        model.press(.triggers)
        #expect(!model.awake.triggers.isPaused)
    }

    @Test("Sees another program that keeps this Mac awake, and why, for as long as it does")
    func blockers() async throws {
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        other.arguments = ["-i", "-t", "20"]
        try other.run()
        defer { other.terminate() }
        var found: SleepBlockers.Blocker?
        for _ in 0..<100 where found == nil {
            try await Task.sleep(for: .milliseconds(50))
            found = SleepBlockers.current().first { $0.id == other.processIdentifier }
        }
        #expect(found?.name == "caffeinate" && found?.reasons.isEmpty == false)
        other.terminate()
        other.waitUntilExit()
        #expect(!SleepBlockers.current().contains { $0.id == other.processIdentifier })
    }

    @Test("Has the sounds macOS comes with")
    func sounds() { #expect(Notices.sounds.contains("Glass") && Notices.sounds.contains("Submarine")) }
}
