import Foundation

/// One reason to keep the Mac awake, and what ends it.
struct AwakeSession: Codable, Equatable, Identifiable, Sendable {
    enum End: Codable, Equatable, Sendable {
        /// When this Claude or Codex session finishes.
        case agent(id: String)
        case date(Date)
        /// When it is switched off by hand.
        case never
    }

    var end: End
    /// What to call it: the chat's title. Kept, since the chat can be gone.
    var title = ""
    var startedAt: Date
    /// When its chat was first found to be gone.
    var goneSince: Date?

    /// Each chat can have one, and there is one more that is about no chat.
    var id: String {
        if case .agent(let id) = end { id } else { "timer" }
    }
}

/// What macOS says about the battery and the heat.
struct PowerReading: Equatable, Sendable {
    var onBattery = false
    /// 0 to 100, or nil on a Mac with no battery.
    var batteryLevel: Int?
    var isHot = false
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
        var pause: Pause?
        /// When to ask again, if nothing happens before.
        var nextLook: Date?

        var isHolding: Bool { !holding.isEmpty && pause == nil }
    }

    var whenNeeded = WhenNeeded.wait
    var neededWait: TimeInterval = 1800
    var batteryFloor = 15
    var stopsInLowPowerMode = false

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
    /// Once stopped by the battery, it takes this much more charge to start again.
    static let batteryMargin = 5

    /// `wasPaused` is the last verdict's pause, so a battery on the edge does not flicker.
    func verdict(on sessions: [AwakeSession], power: PowerReading, wasPaused: Pause? = nil, now: Date,
                 calendar: Calendar = .current, progress: (String) -> SessionProgress?) -> Verdict {
        var verdict = Verdict(), looks: [Date] = []
        for session in sessions {
            let end: Date
            switch session.end {
            case .never:
                end = .distantFuture
            case .date(let date):
                end = date
            case .agent(let id):
                guard let progress = progress(id) else {
                    end = max(session.goneSince ?? now, session.startedAt) + Self.settle
                    break
                }
                switch progress.stage {
                case .working:
                    end = progress.lastHeard.map { $0 + Self.silencePatience } ?? .distantFuture
                case .over:
                    end = finish(of: session, progress, now: now, calendar: calendar)
                case .needsUser:
                    // Other agents in it can still be at work while one of them asks.
                    let isBusy = progress.lastWork > progress.since
                    let limit: Date = switch whenNeeded {
                    case .stay: .distantFuture
                    case .wait: max(progress.since, progress.lastWork, session.startedAt) + neededWait
                    case .sleep: isBusy ? progress.lastWork + Self.settle : .distantPast
                    }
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
        verdict.pause = pause(power, wasPaused: wasPaused)
        verdict.nextLook = looks.min()
        return verdict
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
        if power.isHot { return .heat }
        if power.onBattery, let level = power.batteryLevel {
            let wasLow = if case .battery = wasPaused { true } else { false }
            if level <= batteryFloor + (wasLow ? Self.batteryMargin : 0) { return .battery(level) }
        }
        return stopsInLowPowerMode && power.lowPowerMode ? .lowPowerMode : nil
    }
}
