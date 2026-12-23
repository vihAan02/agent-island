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

    /// Does what an `agentisland://` link says.
    func follow(_ link: AwakeLink) {
        switch link {
        case .signal(let name, let isOn): awake.triggers.setSignal(name, isOn)
        }
        rebuild()
    }

    /// A Focus with the app's filter went on or off.
    func setFocused(_ isOn: Bool) {
        awake.triggers.setFocused(isOn)
        rebuild()
    }

    func letSleep() {
        awake.turnAllOff()
        rebuild()
    }
}
