import Foundation

/// Keeps the Mac awake by itself, for as long as its rule holds.
struct AwakeTrigger: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name = ""
    var isOn = true
    var rule = Rule()
}

/// All or any of some conditions, and of the groups inside it.
struct Rule: Codable, Equatable, Identifiable, Sendable {
    enum Match: String, Codable, CaseIterable, Identifiable, Sendable {
        case all, any
        var id: Self { self }
    }

    var id = UUID()
    var match = Match.all
    var conditions: [Condition] = []
    var groups: [Rule] = []

    /// Nil while that cannot be told, which keeps nothing awake. An empty rule never holds.
    func holds(in surroundings: Surroundings) -> Bool? {
        let parts = conditions.map { $0.holds(in: surroundings) } + groups.map { $0.holds(in: surroundings) }
        guard !parts.isEmpty else { return nil }
        // One part can settle it, whatever the unknown ones turn out to be.
        let settles = match == .any
        return parts.contains(settles) ? settles : parts.contains(nil) ? nil : !settles
    }

    /// Every condition in it, however deep.
    var all: [Condition] { conditions + groups.flatMap(\.all) }
}

/// Something about the Mac that is so, or is not.
struct Condition: Codable, Equatable, Identifiable, Sendable {
    enum Bound: String, Codable, CaseIterable, Identifiable, Sendable {
        case atLeast, atMost
        var id: Self { self }
        func holds(_ value: Double, _ limit: Double) -> Bool { self == .atLeast ? value >= limit : value <= limit }
    }

    enum Kind: Codable, Equatable, Sendable {
        /// On these days (1 is Sunday), between two times in minutes after midnight. One
        /// that ends before it starts runs into the next day.
        case schedule(days: Set<Int>, from: Int, to: Int)
        case meeting
        case onBattery
        case battery(Bound, percent: Int)
        case lowPowerMode
        case displays(Bound, Int)
        case mirroring
        case idle(Bound, minutes: Int)
        case cpu(Bound, percent: Int)
        case sound
        case capture
        case focus
        /// An app is open, or in front of the others.
        case app(id: String, name: String)
        case appInFront(id: String, name: String)
        case program(name: String)
        /// Something in the folder changed in the last few minutes.
        case folder(path: String, minutes: Int)
        /// A named flag is on, and was said to be in the last few minutes. 0 for no limit.
        case signal(name: String, minutes: Int)
        /// The user's own script, run every so many seconds, last printed `on`.
        case script(path: String, seconds: Int)
        /// Plugged in, connected, the one sound comes out of, or mounted.
        case usb(Device)
        case bluetooth(Device)
        case audioOutput(Device)
        case drive(Device)
    }

    var id = UUID()
    var kind: Kind
    /// Turns it around: not in a meeting.
    var isNot = false

    func holds(in now: Surroundings) -> Bool? {
        let holds: Bool? = switch kind {
        case .schedule(let days, let from, let to): Schedule(days: days, from: from, to: to).contains(now.date, now.calendar)
        case .meeting: now.isInMeeting
        case .onBattery: now.power.onBattery
        case .battery(let bound, let percent): now.power.batteryLevel.map { bound.holds(Double($0), Double(percent)) }
        case .lowPowerMode: now.power.lowPowerMode
        case .displays(let bound, let count): now.displays.map { bound.holds(Double($0), Double(count)) }
        case .mirroring: now.isMirroring
        case .idle(let bound, let minutes): now.idle.map { bound.holds($0, Double(minutes) * 60) }
        case .cpu(let bound, let percent): now.cpu.map { bound.holds($0, Double(percent)) }
        case .sound: now.isPlayingSound
        case .capture: now.isCapturing
        case .focus: now.isFocused
        case .app(let id, _): id.isEmpty ? nil : now.apps?.contains(id)
        case .appInFront(let id, _): id.isEmpty ? nil : now.apps == nil ? nil : now.appInFront == id
        case .program(let name): now.programs[name]
        case .folder(let path, let minutes): now.folders[path].map { now.date.timeIntervalSince($0) < Double(minutes) * 60 }
        case .signal(let name, let minutes): name.isEmpty ? nil : now.signals?.isOn(name, within: Double(minutes) * 60, at: now.date)
        case .script(let path, _): now.scripts[path]
        case .usb(let device): device.id.isEmpty ? nil : now.usb?.contains(device.id)
        case .bluetooth(let device): device.id.isEmpty ? nil : now.bluetooth?.contains(device.id)
        case .audioOutput(let device): device.id.isEmpty ? nil : now.audioOutput.map { $0 == device.id }
        case .drive(let device): device.id.isEmpty ? nil : now.drives?.contains(device.id)
        }
        return holds.map { $0 != isNot }
    }

    /// What has to be read, again and again, to tell. Nil for what announces itself.
    var sensor: Sensor? {
        switch kind {
        case .schedule, .onBattery, .battery, .lowPowerMode: nil
        case .meeting: .calendar
        case .displays, .mirroring: .displays
        case .idle: .idle
        case .cpu: .cpu
        case .sound, .capture: .capture
        case .focus: .focus
        case .app, .appInFront: .apps
        case .program(let name): name.isEmpty ? nil : .program(name)
        case .folder(let path, _): path.isEmpty ? nil : .folder(path)
        case .signal: .signals
        case .usb: .usb
        case .bluetooth: .bluetooth
        case .audioOutput: .audioOutput
        case .drive: .drives
        case .script(let path, let seconds): path.isEmpty ? nil : .script(path, seconds: seconds)
        }
    }

    /// When it may change by the clock alone.
    func nextChange(after now: Date, _ calendar: Calendar) -> Date? {
        guard case .schedule(_, let from, let to) = kind else { return nil }
        return [from, to].compactMap {
            calendar.nextDate(after: now, matching: DateComponents(hour: $0 / 60 % 24, minute: $0 % 60), matchingPolicy: .nextTime)
        }.min()
    }
}

struct Schedule {
    var days: Set<Int>, from: Int, to: Int

    func contains(_ date: Date, _ calendar: Calendar) -> Bool {
        let now = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let day = now.weekday, let hour = now.hour, let minute = now.minute else { return false }
        let time = hour * 60 + minute
        if from < to { return days.contains(day) && time >= from && time < to }
        // Past midnight it is still part of the day before. From one time to the same is a whole day.
        return time >= from ? days.contains(day) : time < to && days.contains((day + 5) % 7 + 1)
    }
}

/// What the conditions go by. Nil stands for what was not read, or could not be.
struct Surroundings: Equatable, Sendable {
    var date: Date
    var calendar = Calendar.current
    var power = PowerReading()
    var isInMeeting: Bool?
    var displays: Int?
    var isMirroring: Bool?
    /// Seconds since the last key or move of the mouse.
    var idle: TimeInterval?
    /// 0 to 100, over all cores and about the last minute.
    var cpu: Double?
    var isPlayingSound: Bool?
    /// The camera or a microphone is in use.
    var isCapturing: Bool?
    var isFocused: Bool?
    /// The bundle ids of the open apps.
    var apps: Set<String>?
    var appInFront: String?
    var programs: [String: Bool] = [:]
    /// When something in each last changed.
    var folders: [String: Date] = [:]
    var signals: Signals?
    var scripts: [String: Bool] = [:]
    /// The ids of what is connected.
    var usb: Set<String>?
    var bluetooth: Set<String>?
    var audioOutput: String?
    var drives: Set<String>?
}

enum Sensor: Hashable, Sendable {
    case calendar, displays, idle, cpu, capture, focus, apps, signals, usb, bluetooth, audioOutput, drives
    case program(String), folder(String), script(String, seconds: Int)

    /// The ones that are about the Mac as a whole.
    static let general: Set<Sensor> = [.calendar, .displays, .idle, .cpu, .capture, .focus, .apps, .signals, .usb, .bluetooth, .audioOutput, .drives]
}
