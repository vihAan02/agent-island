import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

/// What the helper can see and change. Tests, and `--dry-run`, use a stand-in.
protocol SystemPower: AnyObject {
    var state: PowerState { get }
    /// A note on disk that sleep is off because of this helper, for the run after a crash.
    var marker: Bool { get set }
    var scheduledWake: Date? { get }
    func setSleepDisabled(_ disabled: Bool) -> Bool
    func sleepNow()
    func wakeFully()
    /// Replaces the scheduled wake. Nil only removes it.
    func schedule(_ date: Date?) -> Bool
}

/// The real thing. Everything here that changes something needs root.
final class MacPower: SystemPower {
    /// Marks scheduled wakes as ours, so no one else's is ever touched.
    private static let owner = "com.agentisland.power"
    private static let markerPath = "/var/db/com.agentisland.power.holding"

    private let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))

    var state: PowerState {
        PowerState(
            lidClosed: flag("AppleClamshellState"),
            onBattery: Self.onBattery,
            hasExternalDisplay: Self.hasExternalDisplay,
            sleepDisabled: flag("SleepDisabled")
        )
    }

    private func flag(_ key: String) -> Bool {
        IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
    }

    private static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPMBatteryPowerKey
    }

    /// Each display port has a frame buffer, there whether or not anything is plugged
    /// in. One with a display on it also says what that display can do.
    private static var hasExternalDisplay: Bool {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        while case let port = IOIteratorNext(iterator), port != 0 {
            defer { IOObjectRelease(port) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(port, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            if property("external") as? Bool == true, property("DisplayAttributes") != nil { return true }
        }
        return false
    }

    var marker: Bool {
        get { access(Self.markerPath, F_OK) == 0 }
        set {
            if newValue { close(open(Self.markerPath, O_CREAT | O_WRONLY | O_NOFOLLOW, 0o644)) } else { unlink(Self.markerPath) }
        }
    }

    /// True once macOS shows the change, which takes it a moment.
    func setSleepDisabled(_ disabled: Bool) -> Bool {
        guard Self.pmset("-a", "disablesleep", disabled ? "1" : "0") else { return false }
        for _ in 0..<20 where flag("SleepDisabled") != disabled { usleep(50_000) }
        return flag("SleepDisabled") == disabled
    }

    func sleepNow() { _ = Self.pmset("sleepnow") }

    func wakeFully() {
        var id = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("Agent Island: scheduled wake" as CFString, kIOPMUserActiveLocal, &id)
    }

    private static func pmset(_ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    // MARK: Scheduled wake

    private static var ownWakes: [Date] {
        let events = IOPMCopyScheduledPowerEvents()?.takeRetainedValue() as? [[String: Any]] ?? []
        return events.filter { $0[kIOPMPowerEventAppNameKey] as? String == owner }.compactMap { $0[kIOPMPowerEventTimeKey] as? Date }
    }

    var scheduledWake: Date? { Self.ownWakes.min() }

    func schedule(_ date: Date?) -> Bool {
        for old in Self.ownWakes { IOPMCancelScheduledPowerEvent(old as CFDate, Self.owner as CFString, kIOPMAutoWake as CFString) }
        guard let date else { return Self.ownWakes.isEmpty }
        return IOPMSchedulePowerEvent(date as CFDate, Self.owner as CFString, kIOPMAutoWake as CFString) == kIOReturnSuccess
    }
}

#if DEBUG
/// Changes nothing: prints what it would have done. The pretend Mac is a folder of empty
/// files, so a script can close the lid, and the sleep switch outlives the helper as the
/// real one does.
final class DryPower: SystemPower {
    private let folder: String
    private(set) var scheduledWake: Date?

    init(folder: String) { self.folder = folder }

    private func has(_ name: String) -> Bool { access(folder + "/" + name, F_OK) == 0 }
    private func set(_ name: String, _ on: Bool) {
        if on { close(open(folder + "/" + name, O_CREAT | O_WRONLY, 0o644)) } else { unlink(folder + "/" + name) }
    }

    var state: PowerState {
        PowerState(lidClosed: has("lid-closed"), onBattery: has("on-battery"), hasExternalDisplay: has("external-display"), sleepDisabled: has("sleep-disabled"))
    }
    var marker: Bool {
        get { has("marker") }
        set { set("marker", newValue) }
    }

    func setSleepDisabled(_ disabled: Bool) -> Bool { say("disablesleep \(disabled ? 1 : 0)"); set("sleep-disabled", disabled); return true }
    func sleepNow() { say("sleepnow") }
    func wakeFully() { say("wakefully") }
    func schedule(_ date: Date?) -> Bool { say(date == nil ? "unschedule" : "schedule"); scheduledWake = date; return true }

    private func say(_ text: String) { print(text); fflush(stdout) }
}
#endif
