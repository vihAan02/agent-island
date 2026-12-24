import Foundation
import Testing

@testable import AgentIsland

/// What a rule makes of what is read. The readers themselves are checked by hand against
/// macOS's own tools: see `--sensors`.
@Suite("Trigger rules")
struct TriggerRuleTests {
    private static let calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto")!
        return calendar
    }()

    /// December 2026: the 21st is a Monday.
    private static func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private static func surroundings(_ date: Date = date(21, 12), _ change: (inout Surroundings) -> Void = { _ in }) -> Surroundings {
        var surroundings = Surroundings(date: date, calendar: calendar)
        change(&surroundings)
        return surroundings
    }

    private static func holds(_ kind: Condition.Kind, isNot: Bool = false, _ change: (inout Surroundings) -> Void = { _ in }) -> Bool? {
        Condition(kind: kind, isNot: isNot).holds(in: surroundings(date(21, 12), change))
    }

    private static func signal(_ name: String, _ at: Date) -> Signals {
        var signals = Signals()
        signals.set(name, true, at: at)
        return signals
    }

    @Test("A schedule, within a day and past midnight")
    func schedule() {
        func isOn(_ days: Set<Int>, _ from: Int, _ to: Int, _ date: Date) -> Bool {
            Condition(kind: .schedule(days: days, from: from * 60, to: to * 60)).holds(in: Self.surroundings(date)) == true
        }
        let monday: Set<Int> = [2], sunday: Set<Int> = [1]
        #expect(!isOn(monday, 9, 17, Self.date(21, 8, 59)) && isOn(monday, 9, 17, Self.date(21, 9)))
        #expect(isOn(monday, 9, 17, Self.date(21, 16, 59)) && !isOn(monday, 9, 17, Self.date(21, 17)))
        #expect(!isOn(monday, 9, 17, Self.date(22, 12)), "that is a Tuesday")
        // 10 PM to 6 AM belongs to the day it starts on.
        #expect(isOn(monday, 22, 6, Self.date(21, 23)) && isOn(monday, 22, 6, Self.date(22, 5, 59)))
        #expect(!isOn(monday, 22, 6, Self.date(21, 5)) && !isOn(monday, 22, 6, Self.date(22, 6)))
        #expect(isOn(sunday, 22, 6, Self.date(21, 5)), "Sunday night, over the end of the week")
        #expect(isOn([7], 22, 6, Self.date(20, 5)) && !isOn([7], 22, 6, Self.date(21, 5)), "Saturday night")
        #expect(isOn(monday, 0, 0, Self.date(21, 0)) && isOn(monday, 0, 0, Self.date(21, 23, 59)) && !isOn(monday, 0, 0, Self.date(22, 0)))

        let condition = Condition(kind: .schedule(days: monday, from: 540, to: 1020))
        #expect(condition.nextChange(after: Self.date(21, 8), Self.calendar) == Self.date(21, 9))
        #expect(condition.nextChange(after: Self.date(21, 9), Self.calendar) == Self.date(21, 17))
        #expect(condition.nextChange(after: Self.date(21, 17), Self.calendar) == Self.date(22, 9))
    }

    @Test("Every condition goes by its own reading, both ways round")
    func conditions() {
        let cases: [(Condition.Kind, (inout Surroundings) -> Void, (inout Surroundings) -> Void)] = [
            (.meeting, { $0.isInMeeting = true }, { $0.isInMeeting = false }),
            (.onBattery, { $0.power.onBattery = true }, { $0.power.onBattery = false }),
            (.battery(.atLeast, percent: 50), { $0.power.batteryLevel = 50 }, { $0.power.batteryLevel = 49 }),
            (.battery(.atMost, percent: 50), { $0.power.batteryLevel = 50 }, { $0.power.batteryLevel = 51 }),
            (.lowPowerMode, { $0.power.lowPowerMode = true }, { $0.power.lowPowerMode = false }),
            (.displays(.atLeast, 2), { $0.displays = 2 }, { $0.displays = 1 }),
            (.displays(.atMost, 1), { $0.displays = 1 }, { $0.displays = 2 }),
            (.mirroring, { $0.isMirroring = true }, { $0.isMirroring = false }),
            (.idle(.atLeast, minutes: 5), { $0.idle = 300 }, { $0.idle = 299 }),
            (.idle(.atMost, minutes: 5), { $0.idle = 300 }, { $0.idle = 301 }),
            (.cpu(.atLeast, percent: 60), { $0.cpu = 60 }, { $0.cpu = 59.9 }),
            (.sound, { $0.isPlayingSound = true }, { $0.isPlayingSound = false }),
            (.capture, { $0.isCapturing = true }, { $0.isCapturing = false }),
            (.focus, { $0.isFocused = true }, { $0.isFocused = false }),
            (.app(id: "a", name: "A"), { $0.apps = ["a", "b"] }, { $0.apps = ["b"] }),
            (.appInFront(id: "a", name: "A"), { ($0.apps, $0.appInFront) = (["a", "b"], "a") }, { ($0.apps, $0.appInFront) = (["a", "b"], "b") }),
            (.program(name: "ffmpeg"), { $0.programs["ffmpeg"] = true }, { $0.programs["ffmpeg"] = false }),
            (.folder(path: "/a", minutes: 5), { $0.folders["/a"] = $0.date - 299 }, { $0.folders["/a"] = $0.date - 300 }),
            (.signal(name: "Build", minutes: 5), { $0.signals = Self.signal("build", $0.date - 299) }, { $0.signals = Self.signal("build", $0.date - 300) }),
            (.signal(name: "build", minutes: 0), { $0.signals = Self.signal("Build", $0.date - 1e6) }, { $0.signals = Signals() }),
            (.script(path: "/s", seconds: 30), { $0.scripts["/s"] = true }, { $0.scripts["/s"] = false }),
            (.usb(Device(id: "a", name: "A")), { $0.usb = ["a", "b"] }, { $0.usb = ["b"] }),
            (.bluetooth(Device(id: "a", name: "A")), { $0.bluetooth = ["a"] }, { $0.bluetooth = [] }),
            (.audioOutput(Device(id: "a", name: "A")), { $0.audioOutput = "a" }, { $0.audioOutput = "b" }),
            (.drive(Device(id: "a", name: "A")), { $0.drives = ["a", "b"] }, { $0.drives = [] }),
            (.wifi(name: "Home"), { $0.wifi = "Home" }, { $0.wifi = "" }),
            (.address("10.0.0.0/8"), { $0.addresses = ["192.168.1.2", "10.1.2.3"] }, { $0.addresses = ["192.168.1.2"] }),
            (.vpn, { $0.hasVPN = true }, { $0.hasVPN = false }),
            (.nameServer("1.1.1.1"), { $0.nameServers = ["9.9.9.9", "1.1.1.1"] }, { $0.nameServers = [] }),
            (.traffic(.atLeast, kilobytes: 500), { $0.traffic = 500 }, { $0.traffic = 499 }),
            (.port(22, isLocal: false), { $0.connections = [.init(localPort: 5, remotePort: 22)] }, { $0.connections = [.init(localPort: 22, remotePort: 5)] }),
            (.port(22, isLocal: true), { $0.connections = [.init(localPort: 22, remotePort: 5)] }, { $0.connections = [.init(localPort: 5, remotePort: 22)] }),
            (.remoteLogin, { $0.hasRemoteLogin = true }, { $0.hasRemoteLogin = false }),
        ]
        for (kind, yes, no) in cases {
            #expect(Self.holds(kind, yes) == true && Self.holds(kind, no) == false, "\(kind)")
            #expect(Self.holds(kind, isNot: true, yes) == false && Self.holds(kind, isNot: true, no) == true, "not \(kind)")
        }
    }

    @Test("What cannot be told keeps nothing awake, not even turned around")
    func unknown() {
        for kind in [Condition.Kind.meeting, .battery(.atMost, percent: 100), .displays(.atMost, 8), .mirroring, .idle(.atMost, minutes: 240),
                     .cpu(.atMost, percent: 100), .sound, .capture, .focus,
                     .app(id: "a", name: "A"), .appInFront(id: "a", name: "A"), .program(name: "p"), .folder(path: "/a", minutes: 5),
                     .signal(name: "build", minutes: 5), .script(path: "/s", seconds: 30), .usb(Device(id: "a", name: "A")),
                     .bluetooth(Device(id: "a", name: "A")), .audioOutput(Device(id: "a", name: "A")), .drive(Device(id: "a", name: "A")),
                     .wifi(name: "Home"), .address("10.0.0.1"), .vpn, .nameServer("1.1.1.1"), .traffic(.atMost, kilobytes: 9), .port(22, isLocal: true), .remoteLogin] {
            #expect(Self.holds(kind) == nil && Self.holds(kind, isNot: true) == nil, "\(kind)")
        }
    }

    @Test("All or any of its conditions, and of the groups in it")
    func rule() {
        let yes = Condition(kind: .sound), no = Condition(kind: .sound, isNot: true), unknown = Condition(kind: .meeting)
        let now = Self.surroundings { $0.isPlayingSound = true }
        func rule(_ match: Rule.Match, _ conditions: [Condition], _ groups: [Rule] = []) -> Bool? {
            Rule(match: match, conditions: conditions, groups: groups).holds(in: now)
        }
        #expect(rule(.all, [yes, yes]) == true && rule(.all, [yes, no]) == false)
        #expect(rule(.any, [no, yes]) == true && rule(.any, [no, no]) == false)
        #expect(rule(.all, [yes, unknown]) == nil && rule(.any, [no, unknown]) == nil)
        #expect(rule(.all, [no, unknown]) == false && rule(.any, [yes, unknown]) == true, "settled without it")
        #expect(rule(.all, []) == nil && rule(.any, []) == nil, "nothing asked for is not a yes")
        #expect(rule(.all, [yes], [Rule(match: .any, conditions: [no, yes])]) == true)
        #expect(rule(.all, [yes], [Rule(match: .any, conditions: [no, no])]) == false)
        #expect(rule(.all, [yes], [Rule()]) == nil)
    }

    @Test("The load is the mean over about a minute, and starts over after a gap")
    func load() {
        var load = ProcessorLoad()
        let start = Self.date(21, 12)
        #expect(load.add(busy: 0, total: 0, at: start) == nil, "one look says nothing")
        for tick in 1...6 { _ = load.add(busy: 0, total: UInt64(tick) * 1000, at: start + Double(tick) * 10) }
        // Then flat out: the mean climbs over the next minute.
        var readings: [Double] = []
        for tick in 1...7 { readings.append(load.add(busy: UInt64(tick) * 1000, total: 6000 + UInt64(tick) * 1000, at: start + 60 + Double(tick) * 10) ?? -1) }
        #expect(readings == readings.sorted() && readings[0] < 20 && readings[2] == 50 && readings[6] == 100)
        #expect(load.add(busy: 7000, total: 14000, at: start + 1000) == nil, "the Mac slept in between")
    }

    @Test("Conditions and their words survive being saved")
    func saved() throws {
        for (_, kinds) in Condition.Kind.menu {
            for kind in kinds {
                let trigger = AwakeTrigger(name: "A", rule: Rule(match: .any, conditions: [Condition(kind: kind, isNot: true)], groups: [Rule(conditions: [Condition(kind: kind)])]))
                #expect(try JSONDecoder().decode(AwakeTrigger.self, from: JSONEncoder().encode(trigger)) == trigger)
                #expect(!Condition(kind: kind).words.isEmpty && !kind.title.isEmpty)
            }
        }
    }
}

@Suite("Triggers")
@MainActor
struct TriggerStoreTests {
    private func store() -> (Triggers, UserDefaults) {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        return (Triggers(defaults: defaults), defaults)
    }

    private func onPower(_ name: String = "Plugged in") -> AwakeTrigger {
        AwakeTrigger(name: name, rule: Rule(conditions: [Condition(kind: .onBattery, isNot: true)]))
    }

    private static let plugged = PowerReading(onBattery: false), onBattery = PowerReading(onBattery: true)

    @Test("Holds while its rule does, and looks no more often than it has to")
    func looking() {
        let (triggers, defaults) = store(), now = Date()
        #expect(triggers.look(power: Self.plugged, now: now) == nil)
        var trigger = onPower()
        triggers.save(trigger)
        #expect(triggers.look(power: Self.plugged, now: now) == nil, "macOS says when the power changes")
        #expect(triggers.holding == [trigger])
        _ = triggers.look(power: Self.onBattery, now: now)
        #expect(triggers.holding.isEmpty)

        trigger.rule.conditions.append(Condition(kind: .displays(.atLeast, 0)))
        triggers.save(trigger)
        #expect(triggers.look(power: Self.plugged, now: now) == now + Triggers.interval, "nothing says when a display comes or goes")
        #expect(triggers.holding == [trigger])
        trigger.isOn = false
        triggers.save(trigger)
        #expect(triggers.look(power: Self.plugged, now: now) == nil && triggers.holding.isEmpty)
        #expect(Triggers(defaults: defaults).all == [trigger], "kept for next time")
        triggers.remove(trigger.id)
        #expect(Triggers(defaults: defaults).all.isEmpty)
    }

    @Test("One ended by hand stays ended until its rule has let go once")
    func heldBack() {
        let (triggers, _) = store(), trigger = onPower(), other = onPower("Other"), now = Date()
        triggers.save(trigger)
        triggers.save(other)
        _ = triggers.look(power: Self.plugged, now: now)
        triggers.holdBack([trigger.id])
        _ = triggers.look(power: Self.plugged, now: now + 60)
        #expect(triggers.holding == [other])
        _ = triggers.look(power: Self.onBattery, now: now + 120)
        _ = triggers.look(power: Self.plugged, now: now + 180)
        #expect(triggers.holding == [trigger, other])
        triggers.holdBack([trigger.id])
        triggers.save(trigger)
        #expect(triggers.holding == [trigger, other], "saving it starts it afresh")
    }

    @Test("One ended by hand can start again after a while, though its rule never let go")
    func restarts() {
        let (triggers, _) = store(), trigger = onPower(), now = Date()
        triggers.save(trigger)
        _ = triggers.look(power: Self.plugged, restartAfter: 300, now: now)
        triggers.holdBack([trigger.id], at: now)
        #expect(triggers.look(power: Self.plugged, restartAfter: 300, now: now + 1) == now + 300 && triggers.holding.isEmpty)
        _ = triggers.look(power: Self.plugged, restartAfter: 300, now: now + 299)
        #expect(triggers.holding.isEmpty)
        #expect(triggers.look(power: Self.plugged, restartAfter: 300, now: now + 300) == nil && triggers.holding == [trigger])
    }

    @Test("Paused, none holds, and nothing is read. That is remembered")
    func paused() {
        let (triggers, defaults) = store(), trigger = onPower(), now = Date()
        triggers.save(trigger)
        _ = triggers.look(power: Self.plugged, now: now)
        triggers.holdBack([trigger.id])
        triggers.pause(true)
        #expect(triggers.look(power: Self.plugged, now: now) == nil && triggers.holding.isEmpty && triggers.met.isEmpty)
        #expect(Triggers(defaults: defaults).isPaused)
        triggers.pause(false)
        _ = triggers.look(power: Self.plugged, now: now)
        #expect(triggers.holding == [trigger], "afresh")
        #expect(!Triggers(defaults: defaults).isPaused)
    }

    @Test("Groups with nothing in them are left out, however deep")
    func pruned() {
        let full = Rule(conditions: [Condition(kind: .meeting)]), empty = Rule()
        #expect(Rule(groups: [empty, full, Rule(groups: [empty])]).pruned.groups == [full])
        let nested = Rule(conditions: [Condition(kind: .focus)], groups: [Rule(match: .any, conditions: full.conditions, groups: [empty])]).pruned
        #expect(nested.groups.count == 1 && nested.groups[0].groups.isEmpty && nested.all.count == 2)
    }

    @Test("One saved before a trigger could choose about the display can still be read")
    func oldOnes() throws {
        let id = UUID(), saved = Data(#"{"id":"\#(id)","name":"Old","isOn":true,"rule":{"id":"\#(id)","match":"any","conditions":[],"groups":[]}}"#.utf8)
        #expect(try JSONDecoder().decode(AwakeTrigger.self, from: saved) == AwakeTrigger(id: id, name: "Old", rule: Rule(id: id, match: .any)))
    }

    @Test("The display stays on if anything wants it to, and the saver waits for the most patient")
    func displays() {
        typealias Display = ScreenCare.Display
        let off = Display(staysOn: false, saverAfter: 60), never = Display(staysOn: true, saverAfter: 0)
        let soon = Display(staysOn: true, saverAfter: 60), late = Display(staysOn: true, saverAfter: 600)
        #expect(Display.together([]) == Display(staysOn: false, saverAfter: 0) && !Display.together([off]).staysOn)
        #expect(Display.together([off, soon]) == soon && Display.together([soon, late]) == late && Display.together([soon, never, late]) == never)

        let awake = AwakeController(), settings = IslandSettings(), reducer = SessionReducer(), now = Date()
        for old in awake.triggers.all { awake.remove(old.id) }
        var trigger = onPower()
        (trigger.display, trigger.saverAfter) = (!settings.awakeWithDisplayOn, 120)
        awake.save(trigger)
        defer { awake.remove(trigger.id) }
        _ = awake.update(from: reducer, settings: settings, now: now)
        #expect(awake.display(settings).staysOn == !settings.awakeWithDisplayOn, "its own choice")
        trigger.display = nil
        awake.save(trigger)
        #expect(awake.display(settings).staysOn == settings.awakeWithDisplayOn, "the page's")
        awake.pauseTriggers(true)
        defer { awake.pauseTriggers(false) }
        _ = awake.update(from: reducer, settings: settings, now: now + 1)
        #expect(!awake.verdict.isHolding && awake.sessions.isEmpty, "paused, so at once")
    }

    @Test("One ended by hand stays ended when for a moment nothing can be told")
    func heldBackThroughUnknown() {
        let (triggers, _) = store(), now = Date()
        let trigger = AwakeTrigger(name: "Busy", rule: Rule(conditions: [Condition(kind: .cpu(.atLeast, percent: 50))]))
        triggers.save(trigger)
        func look(_ cpu: Double?) {
            var surroundings = Surroundings(date: now, power: Self.plugged)
            surroundings.cpu = cpu
            triggers.judge(surroundings)
        }
        look(80)
        triggers.holdBack([trigger.id])
        look(nil)
        look(80)
        #expect(triggers.holding.isEmpty)
        look(10)
        look(80)
        #expect(triggers.holding == [trigger], "its rule has let go once")
    }

    @Test("One saved trigger that cannot be read does not lose the others")
    func savedByANewerVersion() throws {
        let (triggers, defaults) = store(), trigger = onPower()
        triggers.save(trigger)
        let key = "awakeTriggers", saved = try #require(defaults.data(forKey: key))
        var entries = try #require(try JSONSerialization.jsonObject(with: saved) as? [Any])
        entries.insert(["id": UUID().uuidString, "name": "New", "isOn": true, "rule": ["conditions": [["kind": ["tide": [:]]]]]], at: 0)
        defaults.set(try JSONSerialization.data(withJSONObject: entries), forKey: key)
        #expect(Triggers(defaults: defaults).all == [trigger])
    }

    @Test("Keeps the Mac awake through the engine: names itself, and ends ten seconds after")
    func engine() {
        let awake = AwakeController(), settings = IslandSettings(), reducer = SessionReducer(), now = Date()
        for old in awake.triggers.all { awake.remove(old.id) }
        // With nothing started, the power reads as plugged in.
        var trigger = onPower("At my desk")
        awake.save(trigger)
        defer { awake.remove(trigger.id) }
        _ = awake.update(from: reducer, settings: settings, now: now)
        #expect(awake.verdict.isHolding && awake.summary == "Awake because of At my desk")

        trigger.rule.conditions[0].isNot = false
        awake.save(trigger)
        #expect(awake.update(from: reducer, settings: settings, now: now + 5) == now + 15)
        #expect(awake.verdict.isHolding, "in case it is only flickering")
        _ = awake.update(from: reducer, settings: settings, now: now + 15)
        #expect(!awake.verdict.isHolding && awake.sessions.isEmpty)

        trigger.rule.conditions[0].isNot = true
        awake.save(trigger)
        _ = awake.update(from: reducer, settings: settings, now: now + 20)
        awake.turnAllOff()
        _ = awake.update(from: reducer, settings: settings, now: now + 21)
        #expect(!awake.verdict.isHolding, "let sleep by hand, and still plugged in")
        awake.save(trigger)
        _ = awake.update(from: reducer, settings: settings, now: now + 22)
        #expect(awake.verdict.isHolding)
        trigger.isOn = false
        awake.save(trigger)
        _ = awake.update(from: reducer, settings: settings, now: now + 23)
        #expect(!awake.verdict.isHolding, "switched off, so at once")
    }
}
