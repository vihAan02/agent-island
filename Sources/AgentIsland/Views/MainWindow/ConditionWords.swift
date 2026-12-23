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
        ("Apps and Scripts", [.app(id: "", name: ""), .appInFront(id: "", name: ""), .program(name: ""), .folder(path: "", minutes: 5),
                              .signal(name: "", minutes: 5), .script(path: "", seconds: 30)]),
        ("Devices", [.usb(Device(id: "", name: "")), .bluetooth(Device(id: "", name: "")), .audioOutput(Device(id: "", name: "")), .drive(Device(id: "", name: ""))]),
        ("Network", [.wifi(name: ""), .address(""), .vpn, .nameServer(""), .traffic(.atLeast, kilobytes: 500), .port(443, isLocal: false), .remoteLogin]),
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
        case .app: "App"
        case .appInFront: "App in front"
        case .program: "Program"
        case .folder: "Folder"
        case .signal: "Signal"
        case .script: "Script"
        case .usb: "USB device"
        case .bluetooth: "Bluetooth device"
        case .audioOutput: "Sound output"
        case .drive: "Drive"
        case .wifi: "Wi-Fi network"
        case .address: "IP address"
        case .vpn: "VPN"
        case .nameServer: "DNS server"
        case .traffic: "Network traffic"
        case .port: "Connection"
        case .remoteLogin: "Remote login (SSH)"
        }
    }

    /// What the two sides of it are called.
    var choices: (yes: String, no: String) {
        switch self {
        case .schedule: ("During", "Outside")
        case .onBattery: ("On battery", "Plugged in")
        case .sound: ("Playing", "Silent")
        case .capture: ("In use", "Not in use")
        case .app: ("Open", "Closed")
        case .appInFront: ("In front", "Not in front")
        case .program: ("Running", "Not running")
        case .folder: ("Changing", "Quiet")
        case .usb, .bluetooth, .drive: ("Connected", "Not connected")
        case .audioOutput: ("In use", "Not in use")
        case .wifi: ("Connected to", "Not connected to")
        case .address, .nameServer: ("Is", "Is not")
        case .port: ("Open", "Not open")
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
        case .onBattery: choice
        case .app(_, let name), .appInFront(_, let name), .program(let name), .signal(let name, _):
            "\(name.isEmpty ? kind.title : name) \(choice.lowercased())"
        case .wifi(let name): "\(choice) \(name.isEmpty ? "a Wi-Fi network" : name)"
        case .address(let text), .nameServer(let text): "\(kind.title) \(choice.lowercased()) \(text)"
        case .traffic(let bound, let kilobytes): "Network traffic \(bound.label) \(kilobytes) KB/s"
        case .port(let port, let isLocal): "Connection \(isLocal ? "on" : "to") port \(port) \(choice.lowercased())"
        case .usb(let device), .bluetooth(let device), .audioOutput(let device), .drive(let device):
            "\(device.name.isEmpty ? kind.title : device.name) \(choice.lowercased())"
        case .folder(let path, _), .script(let path, _):
            "\(path.isEmpty ? kind.title : (path as NSString).lastPathComponent) \(choice.lowercased())"
        default: "\(kind.title) \(choice.lowercased())"
        }
    }

    private var choice: String { isNot ? kind.choices.no : kind.choices.yes }

    /// Whether everything it needs has been filled in.
    var isComplete: Bool {
        switch kind {
        case .app(let id, _), .appInFront(let id, _): !id.isEmpty
        case .program(let name), .signal(let name, _): !name.trimmingCharacters(in: .whitespaces).isEmpty
        case .wifi(let name): !name.isEmpty
        case .address(let text), .nameServer(let text): !text.trimmingCharacters(in: .whitespaces).isEmpty
        case .folder(let path, _), .script(let path, _): !path.isEmpty
        case .usb(let device), .bluetooth(let device), .audioOutput(let device), .drive(let device): !device.id.isEmpty
        default: true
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
