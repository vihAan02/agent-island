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
    let triggers = Triggers()
    let history = AwakeHistory()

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
        sessions = Self.restored(SavedList.read(from: UserDefaults.standard.data(forKey: Self.storageKey)), early: sessions,
                                 launch: settings.awakeAtLaunch.end(from: Date()), now: Date())
        history.open(IslandPaths.awakeHistory)
        self.onChange = onChange
        limits = PowerLimits(onChange: onChange)
        triggers.onChange = onChange
        lidWatch = LidWatch(onChange: onChange)
        hold = PowerHold { [weak self] date in
            Task { @MainActor in
                self?.wakeSet = date
                onChange()
            }
        } onLidChange: { [weak self] state in
            Task { @MainActor in self?.lid = state }
        }
        save()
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

    /// What was saved and still counts, with what has been switched on since the app was
    /// opened, and what is to start with it. A shortcut that opens it can be quicker than `start`.
    nonisolated static func restored(_ saved: [AwakeSession], early: [AwakeSession], launch: AwakeSession.End? = nil, now: Date) -> [AwakeSession] {
        var sessions = saved.filter { session in
            if case .date(let date) = session.end, date <= now { return false }
            return !early.contains { $0.id == session.id }
        } + early
        // Its chat gets time to be found again.
        for index in sessions.indices { sessions[index].goneSince = nil }
        // A timer still going from last time stays. Waiting for the agents starts afresh, with
        // time for the first of them to start.
        if let launch {
            let new = AwakeSession(end: launch, startedAt: now)
            if launch == .agents { sessions.removeAll { $0.id == new.id } }
            if !sessions.contains(where: { $0.id == new.id }) { sessions.append(new) }
        }
        return sessions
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
    func stop() {
        hold?.cancelWake()
        guard verdict.isHolding else { return }
        history.end("Agent Island quit")
        onTurn?(AwakeTurn(isAwake: false, why: "Agent Island quit"))
    }

    /// Called when the Mac starts to be kept awake, and when that ends.
    @ObservationIgnored var onTurn: ((AwakeTurn) -> Void)?
    /// Whether what is keeping it awake wants that said.
    @ObservationIgnored private var wantsNotice = false

    /// Any one of them wanting it is enough.
    func wantsNotice(_ settings: IslandSettings) -> Bool {
        sessions.filter { verdict.holding.contains($0.id) }.contains { session in
            triggers.all.first { $0.id == session.trigger }?.notifies ?? settings.awakeNotifies
        }
    }

    // MARK: - Switching

    func isOn(_ id: AwakeSession.ID) -> Bool { sessions.contains { $0.id == id } }

    /// What the one switch shows, and what the icon does: on while the Mac is held. Also while
    /// only the battery or the heat stands in the way, since switching it on would not help.
    var isSwitchedOn: Bool { verdict.isHolding || verdict.pause != nil && !sessions.isEmpty }

    /// Gives the user as long to answer as if those that wait had been switched on just now.
    func waitAgain(now: Date = Date()) {
        for index in sessions.indices where verdict.resting.contains(sessions[index].id) && sessions[index].limit == nil { sessions[index].startedAt = now }
        save()
    }

    /// The one that is not for an agent.
    var timer: AwakeSession? { sessions.first { $0.id == "timer" } }

    /// Switches a session on. A second timer replaces the first.
    func turnOn(_ end: AwakeSession.End, title: String = "", now: Date = Date()) {
        let session = AwakeSession(end: end, title: title, startedAt: now)
        sessions.removeAll { $0.id == session.id }
        sessions.append(session)
        if session.isForAgent, let all = sessions.firstIndex(where: { $0.end == .agents }) { sessions[all].skipped?.remove(session.id) }
        save()
    }

    /// Gives a timer more time.
    func extendTimer(by seconds: TimeInterval) {
        guard let index = sessions.firstIndex(where: { $0.id == "timer" }), case .date(let date) = sessions[index].end else { return }
        sessions[index].end = .date(date + seconds)
        save()
    }

    func turnOff(_ id: AwakeSession.ID) {
        triggers.holdBack(Set(sessions.filter { $0.id == id }.compactMap(\.trigger)))
        if let all = sessions.firstIndex(where: { $0.end == .agents }) {
            if sessions[all].id == id {
                sessions.removeAll { $0.isForAgent && $0.hasJoined == true }
            } else if sessions.contains(where: { $0.id == id && $0.isForAgent }) {
                // It would only be back at the next look.
                sessions[all].skipped = (sessions[all].skipped ?? []).union([id])
            }
        }
        sessions.removeAll { $0.id == id }
        // Without the last of them there is nothing left to wait for.
        if !sessions.contains(where: \.isForAgent) { sessions.removeAll { $0.end == .agents && $0.hasJoined == true } }
        save()
    }

    /// Adds or changes a trigger. One switched off ends at once.
    func save(_ trigger: AwakeTrigger) {
        triggers.save(trigger)
        if !trigger.isOn { sessions.removeAll { $0.trigger == trigger.id } }
    }

    /// Ends every trigger at once, and lets none start, until told otherwise.
    func pauseTriggers(_ isPaused: Bool) {
        triggers.pause(isPaused)
        if isPaused { sessions.removeAll { $0.trigger != nil } }
    }

    func remove(_ trigger: AwakeTrigger.ID) {
        triggers.remove(trigger)
        sessions.removeAll { $0.trigger == trigger }
    }

    func turnAllOff() {
        triggers.holdBack(Set(sessions.compactMap(\.trigger)))
        sessions = []
        save()
    }

    private func save() {
        guard hold != nil else { return }
        // A trigger comes back by itself, if it still holds.
        UserDefaults.standard.set(try? JSONEncoder().encode(sessions.filter { $0.trigger == nil }), forKey: Self.storageKey)
    }

    // MARK: - Deciding

    /// Looks at everything again. Returns when to look next.
    func update(from reducer: SessionReducer, settings: IslandSettings, now: Date) -> Date? {
        let power = limits?.reading ?? PowerReading()
        let triggerLook = triggers.look(power: power, restartAfter: settings.awakeRestartAfter > 0 ? settings.awakeRestartAfter : nil, now: now)
        guard !sessions.isEmpty || verdict != AwakePolicy.Verdict() || !triggers.holding.isEmpty else {
            if timeLeft != nil { timeLeft = nil }
            return triggerLook
        }

        var current = sessions
        let wakeSet = PowerHelper.isInstalled ? wakeSet : nil
        join(&current, from: reducer, policy: settings.awakePolicy, wakeSet: wakeSet, now: now)
        for trigger in triggers.holding where !current.contains(where: { $0.end == .trigger(id: trigger.id) }) {
            current.append(AwakeSession(end: .trigger(id: trigger.id), startedAt: now))
        }
        for index in current.indices {
            if case .trigger(let id) = current[index].end {
                let trigger = triggers.holding.first { $0.id == id }
                if let trigger { current[index].title = trigger.name }
                current[index].goneSince = trigger == nil ? current[index].goneSince ?? now : nil
                continue
            }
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
        let new = settings.awakePolicy.verdict(on: current, power: power,
                                               wasPaused: verdict.pause, wakeSet: wakeSet, now: now, progress: reducer.progress)
        let last = current
        current.removeAll { new.finished.contains($0.id) }
        if current != sessions {
            sessions = current
            save()
        }
        let before = verdict, wasHolding = before.isHolding
        var historyLook: Date?
        if new != verdict { verdict = new }
        if new.isHolding {
            wantsNotice = wantsNotice(settings)
            if !wasHolding { onTurn?(AwakeTurn(isAwake: true, why: summary, wantsNotice: wantsNotice)) }
            if settings.awakeKeepsHistory {
                historyLook = history.note(last.filter { new.holding.contains($0.id) }.reduce(into: [:]) { $0[$1.causeID] = $1.cause }, now: now)
            } else {
                history.end("The history was switched off", now: now)
            }
        } else if wasHolding {
            let why = AwakeTurn.ending(last, new, before: before)
            history.end(why, now: now)
            onTurn?(AwakeTurn(isAwake: false, why: why, wantsNotice: wantsNotice))
        }
        let isHeld = new.isHolding && !isSentToSleep, display = display(settings)
        let isDark = settings.awakeDarkensLid && lidWatch?.isDark == true
        hold?.set(isHeld ? PowerHold.Want(reason: "Agent Island: awake \(words(for: new.holding))",
                                                 withLidClosed: settings.awakeWithLidClosed && PowerHelper.isInstalled,
                                                 withDisplayOn: display.staysOn && !isDark) : nil)
        // A screen that may go off by itself needs no help with its screen saver.
        let saverAfter = display.staysOn && display.saverAfter > 0 ? display.saverAfter : nil
        hold?.setScreen(isHeld ? ScreenCare.Want(saverAfter: saverAfter, exceptions: Set(settings.awakeSaverExceptions.keys), isDark: isDark) : nil)
        hold?.setAway(isHeld ? AwayCare.Want(lockAfter: settings.awakeLockAfter > 0 ? settings.awakeLockAfter : nil,
                                                    moveEvery: settings.awakeMoveEvery > 0 ? settings.awakeMoveEvery : nil,
                                                    exceptions: Set(settings.awakeSaverExceptions.keys), drives: Set(settings.awakeDrives.keys), isDark: isDark) : nil)
        // After the hold, which has to take over from the wake before it is forgotten.
        // Once the helper is gone, so is the wake it had set.
        if PowerHelper.isInstalled { hold?.setWake(new.wakeAt) } else if self.wakeSet != nil { hold?.setWake(nil) }
        let timer = tellTimeLeft(settings.awakeShowsTime, now: now)
        return [new.nextLook, timer, triggerLook, historyLook].compactMap(\.self).min()
    }

    /// While every agent counts, switches on those that are at work.
    func join(_ sessions: inout [AwakeSession], from reducer: SessionReducer, policy: AwakePolicy, wakeSet: Date?, now: Date) {
        guard let all = sessions.firstIndex(where: { $0.end == .agents }) else { return }
        for id in reducer.order where sessions[all].skipped?.contains(id) != true && !sessions.contains(where: { $0.id == id }) {
            guard let agent = reducer.session(id: id), let progress = reducer.progress(of: id) else { continue }
            var session = AwakeSession(end: .agent(id: id), title: agent.displayTitle, startedAt: now, chat: agent.hostSessionID, hasJoined: true)
            session.note(progress, now: now) { autoContinue.isOn(forChat: $0.chat, limit: $1) }
            if policy.counts(session, progress, now: now) { sessions.append(session) }
        }
        if sessions[all].hasJoined != true, sessions.contains(where: { session in
            session.isForAgent && reducer.progress(of: session.id).map { policy.isAtWork(session, $0, wakeSet: wakeSet, now: now) } == true
        }) { sessions[all].hasJoined = true }
    }

    /// What becomes of the display, with what each trigger that holds has to say about it.
    func display(_ settings: IslandSettings) -> ScreenCare.Display {
        .together(sessions.filter { verdict.holding.contains($0.id) }.map { session in
            let trigger = triggers.all.first { $0.id == session.trigger }
            return ScreenCare.Display(staysOn: trigger?.display ?? settings.awakeWithDisplayOn, saverAfter: trigger?.saverAfter ?? settings.awakeSaverAfter)
        })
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
        var titles: [String] = [], triggers: [String] = [], timer: String?
        for session in sessions where ids.contains(session.id) {
            switch session.end {
            case .agent: titles.append(session.title.isEmpty ? "a session" : session.title)
            case .trigger: triggers.append(session.title.isEmpty ? "a trigger" : session.title)
            case .agents: titles.append("the next agent to start")
            default: timer = session.end.words
            }
        }
        return [titles.isEmpty ? nil : "for \(titles.joined(separator: ", "))", timer,
                triggers.isEmpty ? nil : "because of \(triggers.joined(separator: ", "))"].compactMap(\.self).joined(separator: " and ")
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
        case .agents: "until every agent finishes"
        case .trigger: "while its trigger holds"
        case .date(let date): "until \(date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened))"
        case .never: "until you turn it off"
        case .app(_, let name): "while \(name) is open"
        case .process(let name): "while \(name) runs"
        case .download(let path): "while \((path as NSString).lastPathComponent) arrives"
        }
    }
}
