import Foundation

extension Condition.Bound {
    var label: String { self == .atLeast ? "at least" : "at most" }
}

extension Condition.Kind {
    /// What can be added, as it is when first added.
    static let menu: [(title: String, kinds: [Condition.Kind])] = [
        ("Time", [.schedule(days: Set(2...6), from: 9 * 60, to: 17 * 60), .meeting]),
        ("This Mac", [.onBattery, .battery(.atLeast, percent: 50), .lowPowerMode, .displays(.atLeast, 2), .mirroring,
                      .idle(.atMost, minutes: 10), .cpu(.atLeast, percent: 50), .sound, .capture, .focus]),
    ]

    var title: String {
        switch self {
        case .schedule: "Schedule"
        case .meeting: "Meeting"
        case .onBattery: "Power"
        case .battery: "Battery"
        case .lowPowerMode: "Low Power Mode"
        case .displays: "Displays"
        case .mirroring: "Screen mirroring"
        case .idle: "Idle time"
        case .cpu: "CPU load"
        case .sound: "Sound"
        case .capture: "Camera or microphone"
        case .focus: "Focus with the Agent Island filter"
        }
    }

    /// What the two sides of it are called.
    var choices: (yes: String, no: String) {
        switch self {
        case .schedule: ("During", "Outside")
        case .onBattery: ("On battery", "Plugged in")
        case .sound: ("Playing", "Silent")
        case .capture: ("In use", "Not in use")
        default: ("On", "Off")
        }
    }

    /// The days, starting the week where the user does.
    static var week: [Int] { (0..<7).map { (Calendar.current.firstWeekday - 1 + $0) % 7 + 1 } }

    fileprivate static func words(for days: Set<Int>) -> String {
        if days.count == 7 { return "Every day" }
        if days == Set(2...6) { return "Weekdays" }
        if days == [1, 7] { return "Weekends" }
        return week.filter(days.contains).map { Calendar.current.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ")
    }

    fileprivate static func time(_ minutes: Int) -> String {
        Calendar.current.date(bySettingHour: minutes / 60 % 24, minute: minutes % 60, second: 0, of: Date())?
            .formatted(date: .omitted, time: .shortened) ?? ""
    }
}

extension Condition {
    var words: String {
        switch kind {
        case .schedule(let days, let from, let to):
            (isNot ? "Outside " : "") + "\(Kind.words(for: days)), \(Kind.time(from)) to \(Kind.time(to))"
        case .battery(let bound, let percent): "Battery \(bound.label) \(percent)%"
        case .displays(let bound, let count): "\(bound.label.capitalizedFirst) \(count) \(count == 1 ? "display" : "displays")"
        case .idle(let bound, let minutes): "Idle \(bound.label) \(minutes) min"
        case .cpu(let bound, let percent): "CPU load \(bound.label) \(percent)%"
        case .onBattery: isNot ? kind.choices.no : kind.choices.yes
        default: "\(kind.title) \((isNot ? kind.choices.no : kind.choices.yes).lowercased())"
        }
    }
}

extension Rule {
    var words: String {
        let parts = conditions.map(\.words) + groups.map { "(\($0.words))" }
        if parts.count < 2 { return parts.first ?? "No conditions" }
        return (match == .all ? "All of: " : "Any of: ") + parts.joined(separator: "; ")
    }
}
