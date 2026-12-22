import SwiftUI

/// Colors shared by every part of the island.
enum IslandStyle {
    /// Clawd's body color, straight from the CLI theme: rgb(215,119,87).
    static let claude = Color(red: 215 / 255, green: 119 / 255, blue: 87 / 255)
    /// The Codex pet's periwinkle blue.
    static let codex = Color(red: 108 / 255, green: 126 / 255, blue: 235 / 255)

    static let question = Color(red: 244 / 255, green: 183 / 255, blue: 64 / 255)
    static let error = Color(red: 230 / 255, green: 86 / 255, blue: 74 / 255)
    static let complete = Color(red: 88 / 255, green: 199 / 255, blue: 127 / 255)
    static let plan = Color(red: 157 / 255, green: 130 / 255, blue: 236 / 255)
    /// Ultracode and Codex ultra: a saturated purple, well clear of the soft lavender
    /// of a plan, and always moving, where the plan ring holds still.
    static let ultra = Color(red: 0.66, green: 0.30, blue: 0.98)
    static let ultraHues = [
        ultra,
        Color(red: 0.86, green: 0.36, blue: 0.96),
        Color(red: 0.46, green: 0.28, blue: 1.00),
        Color(red: 0.94, green: 0.62, blue: 1.00),
        ultra,
    ]

    static func brand(_ kind: AgentKind) -> Color { kind == .claude ? claude : codex }

    /// The ring color for a status. Working keeps the agent's own color, or purple at
    /// ultra effort; a running slash command is white, like the system spinner.
    static func ring(for session: AgentSession) -> Color {
        if session.isRunningCommand { return .white }
        return switch session.status {
        case .working: session.isUltra ? ultra : brand(session.kind)
        case .question: question
        case .plan: plan
        case .error: error
        case .complete: complete
        case .idle, .waiting: brand(session.kind).opacity(0.5)
        }
    }
}
