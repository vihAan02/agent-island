import Foundation

/// One reason to keep the Mac awake, and what ends it.
struct AwakeSession: Codable, Equatable, Identifiable, Sendable {
    enum End: Codable, Equatable, Sendable {
        /// When this Claude or Codex session finishes.
        case agent(id: String)
        /// When every one of them has, those that start meanwhile included.
        case agents
        case date(Date)
        /// When an app quits, a program ends, or a file has arrived.
        case app(id: String, name: String)
        case process(name: String)
        case download(path: String)
        /// When its trigger no longer holds.
        case trigger(id: UUID)
        /// When it is switched off by hand.
        case never
    }

    var end: End
    /// What to call it: the chat's title. Kept, since the chat can be gone.
    var title = ""
    var startedAt: Date
    /// When its chat, app, or file was first found to be gone.
    var goneSince: Date?
    /// The Claude app's id for the chat, if that is where it is.
    var chat: String?
    /// The usage limit its chat ran into, and whether Claude carries on by itself after.
    /// Kept, since the chat itself is forgotten long before the limit resets.
    var limit: UsageLimit?
    var carriesOn = false
    /// On one that is for every agent: that one has been at work. On an agent's: that it is here
    /// because of that. Both can be missing from what an older version saved.
    var hasJoined: Bool?
    /// The agents switched off by hand while every agent counts.
    var skipped: Set<String>?

    /// Each chat and each trigger can have one, and there is one more that is about neither.
    var id: String {
        switch end {
        case .agent(let id): id
        case .trigger(let id): "trigger:\(id)"
        case .agents: "agents"
        default: "timer"
        }
    }

    var isForAgent: Bool { if case .agent = end { true } else { false } }
    var trigger: UUID? { if case .trigger(let id) = end { id } else { nil } }

    /// Takes in how its chat is doing now.
    mutating func note(_ progress: SessionProgress?, now: Date, carriesOn: (AwakeSession, UsageLimit) -> Bool) {
        goneSince = progress == nil ? goneSince ?? now : nil
        if let progress, progress.isNews { limit = progress.limit }
        self.carriesOn = limit.map { carriesOn(self, $0) } ?? false
    }
}

/// How hot the Mac is, in macOS's own four steps.
enum Heat: Int, CaseIterable, Comparable, Identifiable, Sendable {
    case normal, warm, hot, critical
    var id: Self { self }
    static func < (a: Heat, b: Heat) -> Bool { a.rawValue < b.rawValue }
}

/// What macOS says about the battery and the heat.
struct PowerReading: Equatable, Sendable {
    var onBattery = false
    /// 0 to 100, or nil on a Mac with no battery.
    var batteryLevel: Int?
    var heat = Heat.normal
    var lowPowerMode = false
}

/// Decides whether the Mac should be kept awake. No clocks, no I/O: everything it goes by
/// is handed to it.
struct AwakePolicy: Equatable, Sendable {
    /// What to do while Claude waits on the user.
    enum WhenNeeded: String, CaseIterable, Identifiable, Sendable {
        case wait, stay, sleep
        var id: Self { self }
    }

    /// Why nothing is held, although something is switched on.
    enum Pause: Equatable, Sendable {
        case battery(Int), heat, lowPowerMode
    }

    struct Verdict: Equatable, Sendable {
        /// The ones keeping the Mac awake right now.
        var holding: Set<AwakeSession.ID> = []
        /// Switched on, but letting it sleep until the user has answered.
        var resting: Set<AwakeSession.ID> = []
        /// Over, and to be switched off.
        var finished: Set<AwakeSession.ID> = []
        /// Those of them that never said so, and were only silent for too long.
        var silent: Set<AwakeSession.ID> = []
        var pause: Pause?
        /// When the Mac has to be awake again, if it sleeps through a usage limit.
        var wakeAt: Date?
        /// When to ask again, if nothing happens before.
        var nextLook: Date?

        var isHolding: Bool { !holding.isEmpty && pause == nil }
    }

    var whenNeeded = WhenNeeded.wait
    var neededWait: TimeInterval = 1800
    var batteryFloor = 15
    var stopsInLowPowerMode = false
    var heatLimit = Heat.hot
    /// Let the Mac sleep while a usage limit lasts, if it can be woken for the reset.
    var sleepsAtLimit = true

    /// How long a session must have been over to count as finished.
    static let settle: TimeInterval = 120
    /// One switched on while it was idle has this long to be given something to do.
    static let headStart: TimeInterval = 600
    /// How long background agents may go without a sound.
    static let taskPatience: TimeInterval = 3600
    /// The same, when the turn did not say that it left any, but tools still run.
    static let strayPatience: TimeInterval = 600
    /// How long one at work may say nothing, if nothing else would tell that its program
    /// died. A build can take hours without a word.
    static let silencePatience: TimeInterval = 3 * 3600
    /// How long shell commands count, so a forgotten dev server cannot hold on all night.
    static let shellPatience: TimeInterval = 1800
    /// How far ahead a wake-up Claude has set is worth staying up for.
    static let wakeupWindow: TimeInterval = 3600
    /// A repeating one can go off this late.
    static let wakeupDelay: TimeInterval = 900
    /// How long before a limit resets the Mac is woken. In a terminal, Claude only carries
    /// on by itself if the Mac was not asleep when the limit reset.
    static let limitHeadStart: TimeInterval = 180
    /// Less sleep than this is not worth it.
    static let shortestNap: TimeInterval = 60
    /// How long after the reset Claude has to carry on.
    static let resumePatience: TimeInterval = 600
    /// The helper can set a wake no more than 25 hours ahead.
    static let longestSleep: TimeInterval = 24 * 3600
    /// Once stopped by the battery, it takes this much more charge to start again.
    static let batteryMargin = 5

    /// `wasPaused` is the last verdict's pause, so a battery on the edge does not flicker.
    /// `wakeSet` is the wake the lid helper has said yes to: until it has, the Mac stays up.
    func verdict(on sessions: [AwakeSession], power: PowerReading, wasPaused: Pause? = nil, wakeSet: Date? = nil, now: Date,
                 calendar: Calendar = .current, progress: (String) -> SessionProgress?) -> Verdict {
        var verdict = Verdict(), looks: [Date] = []
        verdict.pause = pause(power, wasPaused: wasPaused)
        for session in sessions {
            let end: Date
            switch session.end {
            case .agents:
                // Goes by the others, below.
                continue
            case .never:
                end = .distantFuture
            case .date(let date):
                end = date
            case .trigger:
                end = session.goneSince.map { $0 + AwakeEnds.settle } ?? .distantFuture
            case .app, .process, .download:
                if session.goneSince == nil { looks.append(now + AwakeEnds.interval) }
                end = session.goneSince.map { $0 + AwakeEnds.settle } ?? .distantFuture
            case .agent(let id):
                let progress = progress(id)
                if let limit = session.limit {
                    switch wait(for: limit, of: session, isGone: progress == nil, wakeSet: wakeSet, now: now) {
                    case .up(let until, let wakeAt):
                        verdict.holding.insert(session.id)
                        // A flat battery would only put it straight back to sleep.
                        if verdict.pause == nil { verdict.wakeAt = [verdict.wakeAt, wakeAt].compactMap(\.self).min() }
                        looks.append(until)
                    case .asleep(let until, let wakeAt):
                        verdict.resting.insert(session.id)
                        verdict.wakeAt = [verdict.wakeAt, wakeAt].compactMap(\.self).min()
                        looks.append(until)
                    case .finished:
                        verdict.finished.insert(session.id)
                    }
                    continue
                }
                guard let progress else {
                    end = max(session.goneSince ?? now, session.startedAt) + Self.settle
                    break
                }
                switch progress.stage {
                case .working:
                    end = progress.lastHeard.map { $0 + Self.silencePatience } ?? .distantFuture
                    if now >= end { verdict.silent.insert(session.id) }
                case .over:
                    end = finish(of: session, progress, now: now, calendar: calendar)
                case .needsUser:
                    // Other agents in it can still be at work while one of them asks.
                    let isBusy = progress.lastWork > progress.since
                    let limit = patience(since: max(progress.since, progress.lastWork, session.startedAt))
                        ?? (isBusy ? progress.lastWork + Self.settle : .distantPast)
                    // It is not over, so it stays switched on for when the answer comes.
                    guard now < limit else {
                        verdict.resting.insert(session.id)
                        continue
                    }
                    end = limit
                }
            }
            if now < end {
                verdict.holding.insert(session.id)
                if end != .distantFuture { looks.append(end) }
            } else {
                verdict.finished.insert(session.id)
            }
        }
        // Each agent has a session of its own, which does the holding. This one only gives the
        // first of them time to get to work, and is over with the last.
        if let all = sessions.first(where: { $0.end == .agents }) {
            let agents = sessions.filter(\.isForAgent).map(\.id), start = all.startedAt + Self.headStart
            if all.hasJoined != true, now < start {
                if verdict.holding.isDisjoint(with: agents) { verdict.holding.insert(all.id) }
                looks.append(start)
            } else if verdict.finished.isSuperset(of: agents) {
                verdict.finished.insert(all.id)
            }
        }
        verdict.nextLook = looks.min()
        return verdict
    }

    /// Whether an agent is one to wait for when all of them are: it is at work, or will be once
    /// the user has answered or its limit has reset. `session` says what is known of that limit.
    func counts(_ session: AwakeSession, _ progress: SessionProgress, now: Date) -> Bool {
        // When the app has only just found it, it seems to have stopped just now.
        if progress.stage == .over, !progress.isNews { return false }
        if progress.stage == .needsUser { return true }
        if let limit = session.limit, now < limit.resetsAt + Self.resumePatience { return true }
        return isAtWork(session, progress, now: now)
    }

    /// Whether an agent has something to stay up for right now, all by itself. One the Mac will
    /// be woken for has not.
    func isAtWork(_ session: AwakeSession, _ progress: SessionProgress, wakeSet: Date? = nil, now: Date, calendar: Calendar = .current) -> Bool {
        var session = session
        session.startedAt = .distantPast
        return verdict(on: [session], power: PowerReading(), wakeSet: wakeSet, now: now, calendar: calendar) { _ in progress }.isHolding
    }

    /// How long to stay up for the user, or nil to not wait at all.
    private func patience(since: Date) -> Date? {
        switch whenNeeded {
        case .stay: .distantFuture
        case .wait: since + neededWait
        case .sleep: nil
        }
    }

    private enum LimitWait {
        case up(until: Date, wakeAt: Date?)
        case asleep(until: Date, wakeAt: Date?)
        case finished
    }

    /// What to do about a session that a usage limit has stopped.
    private func wait(for limit: UsageLimit, of session: AwakeSession, isGone: Bool, wakeSet: Date?, now: Date) -> LimitWait {
        let giveUp = limit.resetsAt + Self.resumePatience
        // Only the user can get it going again.
        func untilUserComes(since: Date) -> LimitWait {
            if isGone, now >= giveUp { return .finished }
            let end = patience(since: since) ?? .distantPast
            // Claude's own settings can still change, so look again now and then.
            return now < end ? .up(until: min(end, now + 60), wakeAt: nil) : .asleep(until: now + 60, wakeAt: nil)
        }
        guard now < giveUp else { return untilUserComes(since: giveUp) }
        guard session.carriesOn, limit.resetsAt.timeIntervalSince(now) < Self.longestSleep else {
            return sleepsAtLimit ? .asleep(until: now + 60, wakeAt: nil) : untilUserComes(since: max(limit.hitAt, session.startedAt))
        }
        let wakeAt = limit.resetsAt - Self.limitHeadStart, bedtime = wakeAt - Self.shortestNap
        guard sleepsAtLimit, now < bedtime else { return .up(until: giveUp, wakeAt: nil) }
        // An earlier wake, for another chat, will do: this one's is set once that has come.
        let isWakeSet = wakeSet.map { now < $0 && $0 <= wakeAt } ?? false
        return isWakeSet ? .asleep(until: wakeAt, wakeAt: wakeAt) : .up(until: bedtime, wakeAt: wakeAt)
    }

    /// When a session whose turn has ended counts as finished, going by what it left behind.
    private func finish(of session: AwakeSession, _ progress: SessionProgress, now: Date, calendar: Calendar) -> Date {
        let left = progress.leftovers
        var end = progress.since + Self.settle
        if session.startedAt >= progress.since { end = session.startedAt + Self.headStart }
        // The turn's own last tool can report in a moment after the turn itself.
        if progress.lastWork > progress.since + 5 { end = max(end, progress.lastWork + Self.strayPatience) }
        if left.tasks > 0 { end = max(end, max(left.at, progress.lastWork) + Self.taskPatience) }
        if left.shells > 0 { end = max(end, left.at + Self.shellPatience) }
        for wakeup in left.wakeups {
            let delay = wakeup.repeats ? Self.wakeupDelay : Self.settle
            // From a little way back, for one that is due and on its way.
            if let next = wakeup.next(after: now - delay, within: Self.wakeupWindow + delay, calendar: calendar) { end = max(end, next + delay) }
        }
        return end
    }

    private func pause(_ power: PowerReading, wasPaused: Pause?) -> Pause? {
        if power.heat >= heatLimit { return .heat }
        if power.onBattery, let level = power.batteryLevel {
            let wasLow = if case .battery = wasPaused { true } else { false }
            if level <= batteryFloor + (wasLow ? Self.batteryMargin : 0) { return .battery(level) }
        }
        return stopsInLowPowerMode && power.lowPowerMode ? .lowPowerMode : nil
    }
}
