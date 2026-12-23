import Foundation

/// Keeps the Mac awake, for as long as it is told to.
@MainActor
final class PowerHold {
    struct Want: Equatable {
        /// What it is for, as `pmset -g assertions` shows it.
        var reason: String
        var withLidClosed: Bool
        var withDisplayOn: Bool
    }

    private let link: PowerHelperLink
    private var want: Want?
    /// Keeps the Mac from idling to sleep, and macOS from putting this app to sleep, which
    /// would stop the reminders to the helper.
    private var activity: NSObjectProtocol?

    private let screen = ScreenCare()

    /// How to look after the screen meanwhile, or nil when nothing is held.
    func setScreen(_ want: ScreenCare.Want?) { screen.set(want) }

    private let away = AwayCare()

    /// What to do while nobody is here, or nil when nothing is held.
    func setAway(_ want: AwayCare.Want?) { away.set(want) }

    init(onWakeSet: @escaping @Sendable (Date?) -> Void, onLidChange: @escaping @Sendable (PowerHelperLink.State) -> Void) {
        link = PowerHelperLink(onWakeSet: onWakeSet, onChange: onLidChange)
    }

    /// Has the lid helper wake the Mac at a time, or no longer.
    func setWake(_ date: Date?) { link.setWake(date) }
    func cancelWake() { link.cancelWake() }

    func set(_ new: Want?) {
        guard new != want else { return }
        want = new
        let old = activity
        activity = new.map { want in
            var options: ProcessInfo.ActivityOptions = .userInitiated
            if want.withDisplayOn { options.insert(.idleDisplaySleepDisabled) }
            return ProcessInfo.processInfo.beginActivity(options: options, reason: want.reason)
        }
        if let old { ProcessInfo.processInfo.endActivity(old) }
        link.setHolding(new?.withLidClosed == true)
    }
}
