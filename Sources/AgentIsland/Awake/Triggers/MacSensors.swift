import CoreAudio
import CoreGraphics
import CoreMediaIO
import EventKit
import Foundation

/// How busy the processors are.
struct ProcessorLoad {
    /// Long enough that one short burst does not count as work.
    static let window: TimeInterval = 60
    private var samples: [(at: Date, busy: UInt64, total: UInt64)] = []

    /// The mean since about a minute ago, or nil on the first look.
    mutating func read(at now: Date) -> Double? {
        guard let ticks = Self.ticks() else { return nil }
        return add(busy: ticks.busy, total: ticks.total, at: now)
    }

    mutating func add(busy: UInt64, total: UInt64, at now: Date) -> Double? {
        // After a long gap, such as a sleep, the last sample says nothing about now.
        if let last = samples.last, now.timeIntervalSince(last.at) > Self.window { samples = [] }
        samples.append((now, busy, total))
        while samples.count > 2, now.timeIntervalSince(samples[1].at) >= Self.window { samples.removeFirst() }
        guard let first = samples.first, total > first.total, busy >= first.busy else { return nil }
        return Double(busy - first.busy) / Double(total - first.total) * 100
    }

    private static func ticks() -> (busy: UInt64, total: UInt64)? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let (user, system, idle, nice) = load.cpu_ticks
        let busy = UInt64(user) + UInt64(system) + UInt64(nice)
        return (busy, busy + UInt64(idle))
    }
}

/// The displays that are connected, whether or not they are asleep.
enum Displays {
    static func read() -> (count: Int, isMirroring: Bool)? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return (Int(count), ids.prefix(Int(count)).contains { CGDisplayIsInMirrorSet($0) != 0 })
    }
}

/// Who is playing, recording, or filming. None of this takes a permission: it says that
/// something is in use, and never what it hears or sees.
enum Capture {
    static func isPlayingSound() -> Bool? { anyProcess(kAudioProcessPropertyIsRunningOutput, on: kAudioObjectPropertyScopeOutput) }

    static func isCapturing() -> Bool? {
        guard let listens = anyProcess(kAudioProcessPropertyIsRunningInput, on: kAudioObjectPropertyScopeInput) else { return nil }
        return listens || isFilming()
    }

    /// Whether any program is running sound in that direction, through a real device. One
    /// that records what the Mac itself plays counts as running too, but has no microphone.
    private static func anyProcess(_ isRunning: AudioObjectPropertySelector, on side: AudioObjectPropertyScope) -> Bool? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let processes: [AudioObjectID] = read(kAudioHardwarePropertyProcessObjectList, of: system) else { return nil }
        return processes.contains { process in
            guard let running: [UInt32] = read(isRunning, of: process), running.first == 1,
                  let devices: [AudioObjectID] = read(kAudioProcessPropertyDevices, of: process, side) else { return false }
            return devices.contains { device in
                let kind: [UInt32]? = read(kAudioDevicePropertyTransportType, of: device)
                return kind?.first != kAudioDeviceTransportTypeVirtual
            }
        }
    }

    private static func read<Value: BinaryInteger>(_ property: AudioObjectPropertySelector, of object: AudioObjectID,
                                                   _ side: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [Value]? {
        var address = AudioObjectPropertyAddress(mSelector: property, mScope: side, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        guard size > 0 else { return [] }
        var values = [Value](repeating: 0, count: Int(size) / MemoryLayout<Value>.stride)
        let result = values.withUnsafeMutableBytes { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!) }
        guard result == noErr else { return nil }
        return Array(values.prefix(Int(size) / MemoryLayout<Value>.stride))
    }

    private static func isFilming() -> Bool {
        var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var cameras = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.stride)
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &cameras) == noErr else { return false }
        address.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
        return cameras.contains { camera in
            var isRunning: UInt32 = 0
            return CMIOObjectGetPropertyData(camera, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &isRunning) == noErr && isRunning != 0
        }
    }
}

/// Whether a meeting is on, by the user's own calendars.
@MainActor
final class Meetings {
    static var isAllowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    private lazy var store = EKEventStore()
    private var cached: (spans: [DateInterval], readAt: Date)?
    private var observer: NSObjectProtocol?

    /// Nil unless the user has let the app see the calendars. Never asks by itself.
    func isInMeeting(at now: Date) -> Bool? {
        guard Self.isAllowed else { return nil }
        if cached == nil || now.timeIntervalSince(cached!.readAt) > 300 || now < cached!.readAt {
            if observer == nil {
                observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.cached = nil }
                }
            }
            let window = store.predicateForEvents(withStart: now, end: now + 600, calendars: nil)
            cached = (store.events(matching: window).filter(Self.counts).map { DateInterval(start: $0.startDate, end: max($0.startDate, $0.endDate)) }, now)
        }
        return cached!.spans.contains { $0.start <= now && now < $0.end }
    }

    /// Not a birthday, a holiday, or something the user turned down or marked as free.
    private static func counts(_ event: EKEvent) -> Bool {
        let declined = event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } == true
        return !event.isAllDay && event.status != .canceled && event.availability != .free && !declined
    }

    static func ask() async -> Bool {
        // Without the text that says why, macOS ends the app instead of asking.
        guard Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") != nil else { return false }
        return (try? await EKEventStore().requestFullAccessToEvents()) == true
    }
}
