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

    /// How long the timer has left, for the menu bar.
    private(set) var timeLeft: String?

    @ObservationIgnored private var wakeSet: Date?
    @ObservationIgnored private var sleepTimeout: Task<Void, Never>?
    @ObservationIgnored private var onChange: @MainActor @Sendable () -> Void = {}
    @ObservationIgnored private var hold: PowerHold?
    @ObservationIgnored private var limits: PowerLimits?
    @ObservationIgnored private var lidWatch: LidWatch?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    private static let storageKey = "awakeSessions"

    // MARK: - Lifecycle

    /// Brings back the sessions switched on when the app last ran. `onChange` is called when
    /// the battery, the heat, the lid, or a wake from sleep calls for another look.
    func start(settings: IslandSettings, onChange: @escaping @MainActor @Sendable () -> Void) {
        sessions = SavedList.read(from: UserDefaults.standard.data(forKey: Self.storageKey))
        // Its chat gets time to be found again.
        for index in sessions.indices { sessions[index].goneSince = nil }
        sessions.removeAll { if case .date(let date) = $0.end { date <= Date() } else { false } }
        // One still going from last time stays.
        if !isOn("timer"), let end = settings.awakeAtLaunch.end(from: Date()) { turnOn(end) }
        self.onChange = onChange
        limits = PowerLimits(onChange: onChange)
        lidWatch = LidWatch(onChange: onChange)
        hold = PowerHold { [weak self] date in
            Task { @MainActor in
                self?.wakeSet = date
                onChange()
            }
        } onLidChange: { [weak self] state in
            Task { @MainActor in self?.lid = state }
        }
        // With idle sleep held off, a Mac that goes to sleep was told to.
        let endTimer: @MainActor @Sendable (Bool) -> Void = { [weak self] isWanted in
            guard let self, isWanted, isOn("timer"), verdict.isHolding else { return }
            turnOff("timer")
            onChange()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sleepTimeout?.cancel()
                endTimer(settings.awakeEndsOnSleep)
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { endTimer(settings.awakeEndsOnUserSwitch) }
        })
        // Timers stand still while the Mac sleeps.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isSentToSleep = false
                onChange()
            }
        })
    }

    // MARK: - Sleeping

    /// Puts the Mac to sleep, and leaves the sessions switched on for when it is woken. The
    /// timer ends with it or not, as with any other sleep.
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

    /// The one that is not for an agent.
    var timer: AwakeSession? { sessions.first { $0.id == "timer" } }

    /// Switches a session on. A second timer replaces the first.
    func turnOn(_ end: AwakeSession.End, title: String = "", now: Date = Date()) {
        let session = AwakeSession(end: end, title: title, startedAt: now)
        sessions.removeAll { $0.id == session.id }
        sessions.append(session)
        save()
    }

    /// Gives a timer more time.
    func extendTimer(by seconds: TimeInterval) {
        guard let index = sessions.firstIndex(where: { $0.id == "timer" }), case .date(let date) = sessions[index].end else { return }
        sessions[index].end = .date(date + seconds)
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
        guard !sessions.isEmpty || verdict != AwakePolicy.Verdict() else {
            if timeLeft != nil { timeLeft = nil }
            return nil
        }

        var current = sessions
        for index in current.indices {
            guard case .agent(let id) = current[index].end else {
                current[index].goneSince = AwakeEnds.isGoing(current[index].end, now: now) == false ? current[index].goneSince ?? now : nil
                continue
            }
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
        let isHeld = new.isHolding && !isSentToSleep, isDark = settings.awakeDarkensLid && lidWatch?.isDark == true
        hold?.set(isHeld ? PowerHold.Want(reason: "Agent Island: awake \(words(for: new.holding))",
                                                 withLidClosed: settings.awakeWithLidClosed && PowerHelper.isInstalled,
                                                 withDisplayOn: settings.awakeWithDisplayOn && !isDark) : nil)
        // A screen that may go off by itself needs no help with its screen saver.
        let saverAfter = settings.awakeWithDisplayOn && settings.awakeSaverAfter > 0 ? settings.awakeSaverAfter : nil
        hold?.setScreen(isHeld ? ScreenCare.Want(saverAfter: saverAfter, exceptions: Set(settings.awakeSaverExceptions.keys), isDark: isDark) : nil)
        // After the hold, which has to take over from the wake before it is forgotten.
        // Once the helper is gone, so is the wake it had set.
        if PowerHelper.isInstalled { hold?.setWake(new.wakeAt) } else if wakeSet != nil { hold?.setWake(nil) }
        let timer = tellTimeLeft(settings.awakeShowsTime, now: now)
        return [new.nextLook, timer].compactMap(\.self).min()
    }

    /// Works out what the menu bar shows. Returns when that next changes.
    func tellTimeLeft(_ isShown: Bool, now: Date) -> Date? {
        guard isShown, let timer = sessions.first(where: { $0.id == "timer" }), case .date(let date) = timer.end else {
            if timeLeft != nil { timeLeft = nil }
            return nil
        }
        let minutes = Int((date.timeIntervalSince(now) / 60).rounded(.up))
        let text = minutes < 60 ? "\(minutes)m" : "\(minutes / 60):" + String(format: "%02d", minutes % 60)
        if text != timeLeft { timeLeft = text }
        return date - Double(minutes - 1) * 60
    }

    // MARK: - Words

    /// `for Repo audit, Fix the tests and until 3:00 PM`
    private func words(for ids: Set<AwakeSession.ID>) -> String {
        var titles: [String] = [], timer: String?
        for session in sessions where ids.contains(session.id) {
            if case .agent = session.end { titles.append(session.title.isEmpty ? "a session" : session.title) } else { timer = session.end.words }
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

extension AwakeSession.End {
    /// `until 3:00 PM`, to follow the word awake.
    var words: String {
        switch self {
        case .agent: "until it finishes"
        case .date(let date): "until \(date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened))"
        case .never: "until you turn it off"
        case .app(_, let name): "while \(name) is open"
        case .process(let name): "while \(name) runs"
        case .download(let path): "while \((path as NSString).lastPathComponent) arrives"
        }
    }
}
