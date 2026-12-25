import Foundation

/// Keeping the Mac awake until a session finishes, or for a while.
extension IslandModel {
    /// A session that can be switched on, or already is.
    struct AwakeChoice: Identifiable, Equatable {
        var id: String
        var title: String
        var isOn: Bool
    }

    /// The sessions with a circle, and any switched on whose circle is hidden.
    var awakeChoices: [AwakeChoice] {
        let shown = sessions.map { AwakeChoice(id: $0.id, title: $0.displayTitle, isOn: awake.isOn($0.id)) }
        return shown + awake.sessions.compactMap { session in
            guard case .agent(let id) = session.end, !shown.contains(where: { $0.id == id }) else { return nil }
            return AwakeChoice(id: id, title: session.title, isOn: true)
        }
    }

    func keepAwake(_ session: AgentSession, _ on: Bool) { keepAwake(session.id, title: session.displayTitle, on) }

    func keepAwake(_ id: String, title: String, _ on: Bool) {
        if on { awake.turnOn(.agent(id: id), title: title) } else { awake.turnOff(id) }
        rebuild()
    }

    /// Until every agent has finished, those that start meanwhile included.
    func keepAwakeForAll(_ on: Bool) {
        if on { awake.turnOn(.agents) } else { awake.turnOff("agents") }
        rebuild()
    }

    /// Keeps the Mac awake for a while, whatever the agents do.
    func keepAwake(_ end: AwakeSession.End) {
        awake.turnOn(end)
        rebuild()
    }

    func extendTimer(by seconds: TimeInterval) {
        awake.extendTimer(by: seconds)
        rebuild()
    }

    func save(_ trigger: AwakeTrigger) {
        awake.save(trigger)
        rebuild()
    }

    func pauseTriggers(_ isPaused: Bool) {
        awake.pauseTriggers(isPaused)
        rebuild()
    }

    func remove(_ trigger: AwakeTrigger) {
        awake.remove(trigger.id)
        rebuild()
    }

    /// Does what a link, a script, or a shortcut says. False if there was nothing to do it to.
    @discardableResult
    func follow(_ link: AwakeLink) -> Bool {
        switch link {
        case .signal(let name, let isOn): awake.triggers.setSignal(name, isOn)
        case .start(let minutes): awake.turnOn(minutes.map { .date(Date() + Double($0) * 60) } ?? .never)
        case .startUntilFinished(let id):
            // The id as the agent itself knows it will do. One whose circle is hidden counts too.
            guard let session = ([id] + AgentKind.allCases.map { "\($0.rawValue):\(id)" }).lazy.compactMap(reducer.session).first else { return false }
            awake.turnOn(.agent(id: session.id), title: session.displayTitle)
        case .extend(let minutes):
            guard case .date = awake.timer?.end else { return false }
            awake.extendTimer(by: Double(minutes) * 60)
        case .end: awake.turnAllOff()
        case .triggers(let isOn): awake.pauseTriggers(!isOn)
        }
        rebuild()
        return true
    }

    /// A Focus with the app's filter went on or off.
    func setFocused(_ isOn: Bool) {
        awake.triggers.setFocused(isOn)
        rebuild()
    }

    /// Runs the user's script, plays the sound, and shows the notification, whichever there are.
    func tell(_ turn: AwakeTurn) {
        let script = turn.isAwake ? settings.awakeStartScript : settings.awakeEndScript
        if !script.isEmpty { ScriptRunner.start(script, environment: ["AGENT_ISLAND_AWAKE": turn.isAwake ? "on" : "off", "AGENT_ISLAND_WHY": turn.why]) }
        Notices.play(turn.isAwake ? settings.awakeStartSound : settings.awakeEndSound)
        if turn.wantsNotice { Notices.show(turn) }
    }

    /// A key that works in every app was pressed.
    func press(_ action: HotKeys.Action) {
        switch action {
        case .awake: switchAwake()
        case .triggers: follow(.triggers(isOn: awake.triggers.isPaused))
        case .window: MainWindowController.shared.show()
        }
    }

    /// The one switch for all of it. Off ends whatever is on. On leaves alone what is already
    /// waiting, for an answer or for a limit to reset.
    func switchAwake() { switchAwake(!awake.isSwitchedOn) }

    func switchAwake(_ on: Bool) {
        guard on else { return letSleep() }
        awake.waitAgain()
        keepAwake(settings.awakeSwitch.end(from: Date()) ?? .agents)
    }

    func letSleep() {
        awake.turnAllOff()
        rebuild()
    }
}
