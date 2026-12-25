import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// Reads the battery, the heat, and Low Power Mode, and says when one of them changes.
@MainActor
final class PowerLimits {
    private(set) var reading = PowerLimits.read()
    private let onChange: @MainActor @Sendable () -> Void
    private var batteryEvents: CFRunLoopSource?
    private var observers: [NSObjectProtocol] = []

    init(onChange: @escaping @MainActor @Sendable () -> Void) {
        self.onChange = onChange
        let context = Unmanaged.passUnretained(self).toOpaque()
        batteryEvents = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let limits = Unmanaged<PowerLimits>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { limits.look() }
        }, context)?.takeRetainedValue()
        if let batteryEvents { CFRunLoopAddSource(CFRunLoopGetMain(), batteryEvents, .commonModes) }
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            })
        }
    }

    isolated deinit {
        if let batteryEvents { CFRunLoopRemoveSource(CFRunLoopGetMain(), batteryEvents, .commonModes) }
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func look() {
        let new = Self.read()
        guard new != reading else { return }
        reading = new
        onChange()
    }

    private static func read() -> PowerReading {
        let process = ProcessInfo.processInfo
        var reading = PowerReading(heat: Heat(rawValue: process.thermalState.rawValue) ?? .normal, lowPowerMode: process.isLowPowerModeEnabled)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return reading }
        reading.onBattery = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPMBatteryPowerKey
        for source in IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? [] {
            guard let battery = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  battery[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let charge = battery[kIOPSCurrentCapacityKey] as? Int, let full = battery[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
            reading.batteryLevel = charge * 100 / full
        }
        return reading
    }
}

/// Other programs that are keeping the Mac awake.
enum SleepBlockers {
    struct Blocker: Identifiable, Equatable {
        var id: Int32
        var name: String
        var reasons: [String]
    }

    /// The assertions that stop a Mac sleeping, as `pmset -g assertions` lists them.
    private static let kinds: Set<String> = ["PreventUserIdleSystemSleep", "PreventUserIdleDisplaySleep", "PreventSystemSleep", "NoIdleSleepAssertion", "NoDisplaySleepAssertion"]

    #if DEBUG
    /// Stands in for the real list in pictures.
    @MainActor static var sample: [Blocker]?
    #endif

    @MainActor
    static func current() -> [Blocker] {
        #if DEBUG
        if let sample { return sample }
        #endif
        var found: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&found) == kIOReturnSuccess,
              let processes = found?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return processes.compactMap { pid, assertions in
            let blocking = assertions.filter { kinds.contains($0[kIOPMAssertionTypeKey] as? String ?? "") && $0[kIOPMAssertionLevelKey] as? Int != 0 }
            guard let first = blocking.first, pid.int32Value != getpid() else { return nil }
            let name = first["Process Name"] as? String ?? "Process \(pid)"
            // powerd's own only says that the display is on.
            guard name != "powerd" else { return nil }
            return Blocker(id: pid.int32Value, name: name, reasons: Set(blocking.compactMap { $0[kIOPMAssertionNameKey] as? String }).sorted())
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
