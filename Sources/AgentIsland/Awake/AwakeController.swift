import AppKit
import Observation

/// Owns what is keeping the Mac awake: the sessions switched on, and the hold itself.
///
/// Until `start`, it only keeps the books. That is all a demo or a test needs, and it
/// means neither can keep the Mac awake.
@MainActor
@Observable
final class AwakeController {
    private(set) var sessions: [AwakeSession] = []
    private(set) var verdict = AwakePolicy.Verdict()
    /// How holding the lid is going, once asked for.
    private(set) var lid = PowerHelperLink.State.off
    @ObservationIgnored let autoContinue = AutoContinue()
    /// The user has sent the Mac to sleep from here, and it has not been woken since.
    private(set) var isSentToSleep = false

    @ObservationIgnored private var wakeSet: Date?
    @ObservationIgnored private var sleepTimeout: Task<Void, Never>?
    @ObservationIgnored private var onChange: @MainActor @Sendable () -> Void = {}
    @ObservationIgnored private var hold: PowerHold?
    @ObservationIgnored private var limits: PowerLimits?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    private static let storageKey = "awakeSessions"

    // MARK: - Lifecycle

    /// Brings back the sessions switched on when the app last ran. `onChange` is called when
    /// the battery, the heat, or a wake from sleep calls for another look.
    func start(onChange: @escaping @MainActor @Sendable () -> Void) {
        sessions = SavedList.read(from: UserDefaults.standard.data(forKey: Self.storageKey))
        // Its chat gets time to be found again.
        for index in sessions.indices { sessions[index].goneSince = nil }
        self.onChange = onChange
        limits = PowerLimits(onChange: onChange)
        hold = PowerHold { [weak self] date in
            Task { @MainActor in
                self?.wakeSet = date
                onChange()
            }
        } onLidChange: { [weak self] state in
            Task { @MainActor in self?.lid = state }
        }
        // Timers stand still while the Mac sleeps.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isSentToSleep = false
                onChange()
            }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepTimeout?.cancel() }
        })
    }

    // MARK: - Sleeping

    /// Puts the Mac to sleep, and leaves everything switched on for when it is woken.
    ///
    /// While the lid helper holds, this is the only way to: macOS's switch for never
    /// sleeping turns down Sleep in the Apple menu too.
    func sleepNow() {
        guard let hold, !isSentToSleep else { return }
        isSentToSleep = true
        hold.set(nil)
        hold.whenLetGo { PowerHold.sleepNow() }
        // If something else keeps it up after all, this goes on as before.
        sleepTimeout?.cancel()
        sleepTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self else { return }
            isSentToSleep = false
            onChange()
        }
    }

    /// The app is about to quit, and could not take over from a scheduled wake.
    func stop() { hold?.cancelWake() }

    // MARK: - Switching

    func isOn(_ id: AwakeSession.ID) -> Bool { sessions.contains { $0.id == id } }

    /// Switches a session on. A second timer replaces the first.
    func turnOn(_ end: AwakeSession.End, title: String = "", now: Date = Date()) {
        let session = AwakeSession(end: end, title: title, startedAt: now)
        sessions.removeAll { $0.id == session.id }
        sessions.append(session)
        save()
    }

    func turnOff(_ id: AwakeSession.ID) {
        sessions.removeAll { $0.id == id }
        save()
    }

    func turnAllOff() {
        sessions = []
        save()
    }

    private func save() {
        guard hold != nil else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(sessions), forKey: Self.storageKey)
    }

    // MARK: - Deciding

    /// Looks at everything again. Returns when to look next.
    func update(from reducer: SessionReducer, settings: IslandSettings, now: Date) -> Date? {
        guard !sessions.isEmpty || verdict != AwakePolicy.Verdict() else { return nil }

        var current = sessions
        for index in current.indices {
            guard case .agent(let id) = current[index].end else { continue }
            if let session = reducer.session(id: id) {
                current[index].title = session.displayTitle
                if session.hostSessionID != nil { current[index].chat = session.hostSessionID }
            }
            current[index].note(reducer.progress(of: id), now: now) { autoContinue.isOn(forChat: $0.chat, limit: $1) }
        }
        let new = settings.awakePolicy.verdict(on: current, power: limits?.reading ?? PowerReading(),
                                               wasPaused: verdict.pause, wakeSet: PowerHelper.isInstalled ? wakeSet : nil, now: now, progress: reducer.progress)
        current.removeAll { new.finished.contains($0.id) }
        if current != sessions {
            sessions = current
            save()
        }
        if new != verdict { verdict = new }
        hold?.set(new.isHolding && !isSentToSleep ? PowerHold.Want(reason: "Agent Island: awake \(words(for: new.holding))",
                                                 withLidClosed: settings.awakeWithLidClosed && PowerHelper.isInstalled,
                                                 withDisplayOn: settings.awakeWithDisplayOn) : nil)
        // After the hold, which has to take over from the wake before it is forgotten.
        // Once the helper is gone, so is the wake it had set.
        if PowerHelper.isInstalled { hold?.setWake(new.wakeAt) } else if wakeSet != nil { hold?.setWake(nil) }
        return new.nextLook
    }

    // MARK: - Words

    /// `for Repo audit, Fix the tests and until 3:00 PM`
    private func words(for ids: Set<AwakeSession.ID>) -> String {
        var titles: [String] = [], timer: String?
        for session in sessions where ids.contains(session.id) {
            switch session.end {
            case .agent: titles.append(session.title.isEmpty ? "a session" : session.title)
            case .date(let date): timer = "until \(date.formatted(date: .omitted, time: .shortened))"
            case .never: timer = "until you turn it off"
            }
        }
        return [titles.isEmpty ? nil : "for \(titles.joined(separator: ", "))", timer].compactMap(\.self).joined(separator: " and ")
    }

    /// One line on whether the Mac is being kept awake, and what for.
    var summary: String {
        guard !sessions.isEmpty else { return "Not keeping this Mac awake" }
        switch verdict.pause {
        case .battery(let level): return "Letting this Mac sleep: battery at \(level)%"
        case .heat: return "Letting this Mac sleep: it is too hot"
        case .lowPowerMode: return "Letting this Mac sleep: Low Power Mode"
        case nil: break
        }
        if !verdict.holding.isEmpty { return "Awake \(words(for: verdict.holding))" }
        guard sessions.contains(where: { verdict.resting.contains($0.id) && $0.limit != nil }) else { return "Letting this Mac sleep until you answer" }
        guard let wakeAt = verdict.wakeAt else { return "Letting this Mac sleep: usage limit reached" }
        return "Letting this Mac sleep until \(wakeAt.formatted(date: .omitted, time: .shortened)), when the usage limit resets"
    }
}
