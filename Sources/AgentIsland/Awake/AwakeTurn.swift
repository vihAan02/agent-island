import AppKit
import UserNotifications

/// The Mac starting to be kept awake, or no longer being.
struct AwakeTurn: Equatable, Sendable {
    var isAwake: Bool
    /// `Awake for Repo audit`, or `Repo audit finished`.
    var why: String
    var wantsNotice = false

    /// Why the Mac may sleep again. `last` is what was switched on until now, with the ones
    /// that are `finished` still in it. Ended by hand, nothing is. One that was letting it
    /// sleep `before` already did not end anything.
    static func ending(_ last: [AwakeSession], _ verdict: AwakePolicy.Verdict, before: AwakePolicy.Verdict = .init()) -> String {
        switch verdict.pause {
        case .battery(let level): return "The battery is at \(level)%"
        case .heat: return "This Mac is too hot"
        case .lowPowerMode: return "Low Power Mode is on"
        case nil: break
        }
        let resting = last.filter { verdict.resting.contains($0.id) && !before.resting.contains($0.id) }
        if let stopped = resting.first(where: { $0.limit != nil }), let limit = stopped.limit {
            func time(_ date: Date) -> String {
                date.formatted(date: Calendar.current.isDate(date, inSameDayAs: limit.hitAt) ? .omitted : .abbreviated, time: .shortened)
            }
            if let wakeAt = verdict.wakeAt { return "Usage limit reached. This Mac wakes at \(time(wakeAt)), and Claude carries on" }
            let reason = stopped.carriesOn ? "That is too far off for this Mac to wake for" : "Claude does not carry on by itself then, so this Mac will not wake for it"
            return "Usage limit reached until \(time(limit.resetsAt)). \(reason)"
        }
        if let waiting = resting.first { return "\(waiting.title.isEmpty ? "An agent" : waiting.title) needs you" }
        let over = last.filter { verdict.finished.contains($0.id) }
        // The agents that finished say more than that all of them have.
        let finished = over.filter { $0.end != .agents || over.count == 1 }.map { session in
            let title = session.title
            return switch session.end {
            case .agent where verdict.silent.contains(session.id): "\(title.isEmpty ? "A session" : title) has not been heard from for hours"
            case .agent: "\(title.isEmpty ? "A session" : title) finished"
            case .agents: session.hasJoined == true ? "Every agent finished" : "No agent started"
            case .trigger: "\(title.isEmpty ? "A trigger" : title) no longer holds"
            case .date: "The time is up"
            case .app(_, let name): "\(name) quit"
            case .process(let name): "\(name) ended"
            case .download(let path): "\((path as NSString).lastPathComponent) arrived"
            case .never: "Ended by hand"
            }
        }
        return finished.isEmpty ? "Ended by hand" : finished.joined(separator: ", ")
    }
}

/// Notifications from macOS, and sounds.
@MainActor
enum Notices {
    /// macOS has none for a program that is not in a bundle, and ends one that asks.
    private static var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : .current() }

    static func ask() async -> Bool { (try? await center?.requestAuthorization(options: [.alert])) == true }

    static func isAllowed() async -> Bool { await center?.notificationSettings().authorizationStatus == .authorized }

    /// Once somebody said no, macOS does not ask again.
    static func isRefused() async -> Bool { await center?.notificationSettings().authorizationStatus == .denied }

    static func show(_ turn: AwakeTurn) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = turn.isAwake ? "Keeping this Mac awake" : "This Mac may sleep"
        content.body = turn.why
        // The newest takes the place of the one before.
        center.add(UNNotificationRequest(identifier: "awake", content: content, trigger: nil))
    }

    /// The names of the sounds macOS comes with.
    static let sounds: [String] = ((try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? [])
        .filter { $0.hasSuffix(".aiff") }.map { ($0 as NSString).deletingPathExtension }.sorted()

    static func play(_ sound: String) {
        guard !sound.isEmpty else { return }
        NSSound(named: sound)?.play()
    }
}
