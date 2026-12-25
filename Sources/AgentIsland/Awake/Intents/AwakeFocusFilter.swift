import AppIntents

/// Shows up in System Settings, under each Focus. macOS runs it when a Focus that has it
/// goes on, and again, with the switch as it is by default, when that Focus goes off.
struct AwakeFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Set Agent Island Triggers"
    static let description: IntentDescription? = "Lets a trigger in Agent Island keep this Mac awake while this Focus is on."

    @Parameter(title: "Focus counts as on for triggers", default: false)
    var isOn: Bool

    var displayRepresentation: DisplayRepresentation {
        isOn ? "Triggers see this Focus" : "Triggers do not see this Focus"
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppEnvironment.shared.model.setFocused(isOn)
        return .result()
    }
}
