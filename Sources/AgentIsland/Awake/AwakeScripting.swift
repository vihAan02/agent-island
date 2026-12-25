import AppKit
import AppIntents

/// The AppleScript commands, which `Resources/AgentIsland.sdef` describes. All of them come
/// here, and do the same as the links.
@objc(AgentIslandScriptCommand)
final class AwakeScriptCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let arguments = evaluatedArguments ?? [:], text = directParameter as? String
        let minutes = arguments["Minutes"] as? Int, session = arguments["Session"] as? String, isOn = arguments["State"] as? Bool
        let name = commandDescription.commandName
        let (answer, problem) = MainActor.assumeIsolated { Self.run(name, text: text, minutes: minutes, session: session, isOn: isOn, model: AppEnvironment.shared.model) }
        if let problem {
            scriptErrorNumber = errOSAScriptError
            scriptErrorString = problem
        }
        return answer
    }

    /// What it hands back to the script, and what went wrong.
    @MainActor
    static func run(_ name: String, text: String? = nil, minutes: Int? = nil, session: String? = nil, isOn: Bool? = nil,
                    model: IslandModel, now: Date = Date()) -> (answer: (any Sendable)?, problem: String?) {
        if let minutes, !AwakeLink.minutes.contains(minutes) { return (nil, "It has to be between 1 minute and a week.") }
        func done(_ link: AwakeLink, otherwise problem: String = "") -> ((any Sendable)?, String?) { model.follow(link) ? (nil, nil) : (nil, problem) }
        switch name {
        case "keep awake":
            guard let session else { return done(.start(minutes: minutes)) }
            return done(.startUntilFinished(session: session), otherwise: "No agent session has that id.")
        case "extend awake":
            guard let minutes else { return (nil, "Say by how many minutes.") }
            return done(.extend(minutes: minutes), otherwise: "There is no timer to extend.")
        case "let sleep": return done(.end)
        case "pause triggers": return done(.triggers(isOn: false))
        case "resume triggers": return done(.triggers(isOn: true))
        case "switch signal":
            guard let text = text?.trimmingCharacters(in: .whitespaces), (1...100).contains(text.count) else { return (nil, "Give the signal a name, of up to 100 characters.") }
            return done(.signal(name: text, isOn: isOn ?? true))
        case "awake is on": return (model.awake.verdict.isHolding, nil)
        case "awake summary": return (model.awake.summary, nil)
        case "awake time left":
            // As Amphetamine has it: none is 0, and one with no end is -1.
            guard let timer = model.awake.timer else { return (0, nil) }
            guard case .date(let date) = timer.end else { return (-1, nil) }
            return (max(0, Int(date.timeIntervalSince(now).rounded())), nil)
        default: return (nil, "Agent Island does not know that command.")
        }
    }
}

// MARK: - Shortcuts, Spotlight, and Siri

struct KeepAwakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Keep This Mac Awake"
    static let description: IntentDescription? = IntentDescription("Keeps this Mac awake for a number of minutes, or with none, until you let it sleep.")

    @Parameter(title: "Minutes", inclusiveRange: (1, 10080))
    var minutes: Int?

    static var parameterSummary: some ParameterSummary { Summary("Keep this Mac awake for \(\.$minutes) minutes") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        AppEnvironment.shared.model.follow(.start(minutes: minutes))
        return .result(dialog: "\(AppEnvironment.shared.model.awake.summary)")
    }
}

struct LetSleepIntent: AppIntent {
    static let title: LocalizedStringResource = "Let This Mac Sleep"
    static let description: IntentDescription? = IntentDescription("Ends everything in Agent Island that is keeping this Mac awake.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        AppEnvironment.shared.model.follow(.end)
        return .result(dialog: "\(AppEnvironment.shared.model.awake.summary)")
    }
}

struct PauseTriggersIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Agent Island Triggers"
    static let description: IntentDescription? = IntentDescription("Stops every trigger from keeping this Mac awake, or lets them carry on.")

    @Parameter(title: "Paused", default: true)
    var isPaused: Bool

    @MainActor
    func perform() async throws -> some IntentResult {
        AppEnvironment.shared.model.follow(.triggers(isOn: !isPaused))
        return .result()
    }
}

struct SwitchSignalIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch an Agent Island Signal"
    static let description: IntentDescription? = IntentDescription("Switches a signal that a trigger can go by.")

    @Parameter(title: "Signal")
    var name: String
    @Parameter(title: "On", default: true)
    var isOn: Bool

    @MainActor
    func perform() async throws -> some IntentResult {
        AppEnvironment.shared.model.follow(.signal(name: name, isOn: isOn))
        return .result()
    }
}

struct IsAwakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Is This Mac Being Kept Awake?"
    static let description: IntentDescription? = IntentDescription("Whether Agent Island is keeping this Mac awake now.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let awake = AppEnvironment.shared.model.awake
        return .result(value: awake.verdict.isHolding, dialog: "\(awake.summary)")
    }
}

/// The ones Spotlight and Siri know without being set up.
struct AwakeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: KeepAwakeIntent(), phrases: ["Keep my Mac awake with \(.applicationName)"], shortTitle: "Keep Awake", systemImageName: "cup.and.saucer")
        AppShortcut(intent: LetSleepIntent(), phrases: ["Let my Mac sleep with \(.applicationName)"], shortTitle: "Let It Sleep", systemImageName: "moon.zzz")
        AppShortcut(intent: IsAwakeIntent(), phrases: ["Is \(.applicationName) keeping my Mac awake"], shortTitle: "Is It Kept Awake?", systemImageName: "questionmark.circle")
    }
}
