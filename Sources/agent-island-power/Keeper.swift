import Foundation

/// A point in time, on two clocks. Uptime stands still while the Mac sleeps, so a
/// client is not taken for dead just because the Mac was.
struct Moment {
    var date: Date
    var uptime: TimeInterval

    static var now: Moment {
        Moment(date: Date(), uptime: TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9)
    }
}

/// The parts of the Mac that decide whether it may sleep.
struct PowerState: Equatable {
    var lidClosed = false
    var onBattery = false
    var hasExternalDisplay = false
    /// macOS's own switch for never sleeping, lid closed or not: `pmset disablesleep`.
    var sleepDisabled = false

    /// Whether macOS itself would sleep with the lid closed. Plugged in with an external
    /// display, it runs as a desktop.
    var sleepsWithLidClosed: Bool { onBattery || !hasExternalDisplay }
}

/// Everything a client may ask for. There is nothing else.
enum Request: Equatable {
    /// Keep the Mac awake, lid closed or not. A client says so again every few seconds,
    /// since one that goes quiet loses its hold. `docked` is its word that a display is
    /// connected, for the kinds that cannot be seen from here: DisplayLink, and Intel Macs.
    case hold(docked: Bool)
    case release
    case wake(at: Date)
    /// Forget the scheduled wake, and the hold that comes with it.
    case cancel
    case status

    init?(line: String) {
        let words = line.split(separator: " ")
        switch (words.first, words.count) {
        case ("hold", 1): self = .hold(docked: false)
        case ("hold", 2) where words[1] == "docked": self = .hold(docked: true)
        case ("release", 1): self = .release
        case ("cancel", 1): self = .cancel
        case ("status", 1): self = .status
        case ("wake", 2):
            // Seconds since 1970, in plain digits.
            guard words[1].count <= 11, words[1].allSatisfy({ "0"..."9" ~= $0 }), let seconds = Int(words[1]) else { return nil }
            self = .wake(at: Date(timeIntervalSince1970: TimeInterval(seconds)))
        default: return nil
        }
    }
}

/// Decides when the Mac's sleep is switched off, back on, or started.
///
/// A value type that touches nothing: it is told what is so, and says what to do.
struct Keeper {
    typealias ClientID = Int

    enum Effect: Equatable {
        case disableSleep, enableSleep
        case sleepNow
        /// Turn a wake for maintenance into a real one.
        case wakeFully
    }

    /// How long a holding client may go without a word.
    static let silenceLimit: TimeInterval = 15
    /// How long a lid-closed Mac stays up once the last hold ends. macOS does not look
    /// at a lid that was already closed, so without this it would run on in a bag.
    static let lidGrace: TimeInterval = 20
    static let lidSleepTries = 3
    /// How long a scheduled wake keeps the Mac up, for a client to take over.
    static let wakeHold: TimeInterval = 300
    static let wakeRange: ClosedRange<TimeInterval> = 10...(25 * 3600)

    /// Holding clients, and when each last said something.
    private var holders: [ClientID: TimeInterval] = [:]
    /// Sleep is off because of this helper, rather than something else on the Mac.
    private(set) var ownsSwitch: Bool
    /// Sleep has been switched back on since it was last switched off, going by the command
    /// having worked. macOS's own word is not enough: just after a restart, and just after
    /// a change, it can still say that sleep is on when it is about to be off.
    private var isRestored: Bool
    /// The last holding client's word on whether a display is connected.
    private var isDocked = false
    private(set) var wakeAt: Date?
    private var wakeHoldUntil: TimeInterval?
    private var lidSleep: (at: TimeInterval, tries: Int)?
    private var wasHolding: Bool
    /// The gap between the two clocks, which grows by however long the Mac sleeps.
    private var clockGap: TimeInterval?

    /// `ownsSwitch` is what the last run left on disk. If it is set, that run ended
    /// without cleaning up, and the first tick does it.
    init(ownsSwitch: Bool = false, wakeAt: Date? = nil) {
        self.ownsSwitch = ownsSwitch
        self.wakeAt = wakeAt
        isRestored = !ownsSwitch
        wasHolding = ownsSwitch
    }

    var isHolding: Bool { !holders.isEmpty || wakeHoldUntil != nil }
    /// Something here has to be watched every few seconds.
    var isActive: Bool { isHolding || ownsSwitch || lidSleep != nil }
    var isIdle: Bool { !isActive && wakeAt == nil }

    // MARK: - Clients

    mutating func hold(_ client: ClientID, docked: Bool = false, at now: Moment) {
        holders[client] = now.uptime
        isDocked = docked
        wakeHoldUntil = nil
    }

    mutating func heard(from client: ClientID, at now: Moment) {
        if holders[client] != nil { holders[client] = now.uptime }
    }

    mutating func release(_ client: ClientID) { holders[client] = nil }

    /// Switching sleep back on has worked.
    mutating func restored() { isRestored = true }

    /// Why a wake may not be scheduled for then, or nil if it may.
    static func refusal(forWakeAt date: Date, now: Moment) -> String? {
        wakeRange.contains(date.timeIntervalSince(now.date)) ? nil : "a wake must be 10 seconds to 25 hours away"
    }

    mutating func setWake(_ date: Date?) {
        wakeAt = date
        if date == nil { wakeHoldUntil = nil }
    }

    // MARK: - Time

    /// Looks at the Mac again and says what to do about it.
    mutating func tick(_ state: PowerState, at now: Moment) -> [Effect] {
        var effects: [Effect] = [], state = state
        if isDocked { state.hasExternalDisplay = true }
        let gap = now.date.timeIntervalSince1970 - now.uptime
        let hasSlept = clockGap.map { gap - $0 > 5 } ?? false
        clockGap = gap

        holders = holders.filter { now.uptime - $0.value <= Self.silenceLimit }
        if let until = wakeHoldUntil, now.uptime >= until { wakeHoldUntil = nil }
        if let wakeAt, now.date >= wakeAt {
            self.wakeAt = nil
            // Long past, the Mac was off or woke some other way. The moment has gone.
            if now.date.timeIntervalSince(wakeAt) < Self.wakeHold {
                if holders.isEmpty { wakeHoldUntil = now.uptime + Self.wakeHold }
                effects.append(.wakeFully)
            }
        }

        if isHolding {
            lidSleep = nil
            // Already off, and not by us: leave it alone, now and when the hold ends.
            // Should that end first, the next tick takes over.
            if !state.sleepDisabled {
                (ownsSwitch, isRestored) = (true, false)
                effects.append(.disableSleep)
            }
        } else {
            if wasHolding, ownsSwitch, state.lidClosed { lidSleep = (now.uptime + Self.lidGrace, 0) }
            if ownsSwitch {
                if state.sleepDisabled || !isRestored { effects.append(.enableSleep) } else { ownsSwitch = false }
            }
            if let due = lidSleep {
                if !state.lidClosed || hasSlept || (!ownsSwitch && state.sleepDisabled) {
                    lidSleep = nil
                } else if now.uptime >= due.at, !state.sleepDisabled {
                    if state.sleepsWithLidClosed { effects.append(.sleepNow) }
                    let isLast = due.tries + 1 >= Self.lidSleepTries || !state.sleepsWithLidClosed
                    lidSleep = isLast ? nil : (now.uptime + 60, due.tries + 1)
                }
            }
        }
        wasHolding = isHolding
        return effects
    }
}
