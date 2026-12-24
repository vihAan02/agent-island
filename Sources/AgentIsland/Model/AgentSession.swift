import Foundation

/// Which agent a session belongs to.
enum AgentKind: String, Sendable, CaseIterable {
    case claude, codex

    var name: String { self == .claude ? "Claude" : "Codex" }
}

/// Where the session is being driven from. Decides what a click on the circle opens.
enum AgentHost: Sendable {
    case claudeDesktop, codexDesktop, terminal, unknown
}

enum AgentStatus: String, Sendable, CaseIterable {
    /// Discovered but has not run a turn yet. No circle is shown.
    case waiting
    case working
    /// Needs the user: AskUserQuestion, a permission prompt, an approval, request_user_input.
    case question
    /// Plan mode, or a plan is ready for review.
    case plan
    case error
    case complete
    /// Interrupted. The circle dims.
    case idle

    /// Statuses that are worth the user's attention, so the circle never tucks away.
    var demandsAttention: Bool { self == .question || self == .error || self == .plan }
}

/// Effort tiers, unified across both agents.
///
/// Claude reports low/medium/high/xhigh/max, plus a separate ultracode flag that
/// means "xhigh + dynamic workflows". Codex reports minimal/low/medium/high/xhigh/ultra.
/// Both top tiers land on `.ultra`, which is the one that gets the aurora.
enum EffortTier: String, Sendable, CaseIterable {
    case low, medium, high, xhigh, max, ultra

    /// Parses the level string either agent reports.
    static func parse(_ raw: String?) -> EffortTier? {
        switch raw?.lowercased() {
        case "minimal", "none": .low
        case "default": .medium
        case "extra_high", "extrahigh": .xhigh
        case "maximum": .max
        case "ultracode": .ultra
        case let raw: raw.flatMap(EffortTier.init)
        }
    }
}

/// A slash command the user typed that is still running, such as `/compact`.
struct SlashCommand: Sendable, Equatable {
    static let compact = "compact"

    /// The command without its slash: `compact`, `review`, `plugin:command`.
    var name: String
    var startedAt: Date
    /// Typed at an idle prompt and run on its own, like a manual `/compact`, so the
    /// session is done when it ends. Auto-compaction, and commands that expand into
    /// a prompt, run inside a turn that carries on afterwards.
    var endsTurn = false

    /// The command a prompt runs, or nil when it runs none. `/review 12` runs
    /// `review`; a prompt that only starts with a path, like `/Users/me`, runs nothing.
    static func name(fromPrompt prompt: String?) -> String? {
        guard let prompt, prompt.first == "/" else { return nil }
        let name = prompt.dropFirst().prefix { !$0.isWhitespace }
        guard name.first?.isLetter == true, name.allSatisfy({ $0.isLetter || $0.isNumber || "-_:.".contains($0) })
        else { return nil }
        return String(name)
    }
}

/// One live agent conversation.
struct AgentSession: Identifiable, Sendable, Equatable {
    let id: String
    let kind: AgentKind
    var host = AgentHost.unknown
    var title = ""
    private(set) var cwd = ""
    private(set) var repo = ""
    private(set) var branch: String?
    var pid: Int32?
    /// The Claude app's id for this chat, which its links take. Nil outside the app.
    var hostSessionID: String?
    var status = AgentStatus.waiting
    private(set) var effort = EffortTier.medium
    /// The session is running in plan mode right now.
    var planMode = false
    /// How much the agent may do on its own: Claude's permission mode (`default`,
    /// `acceptEdits`, `auto`, `bypassPermissions`, ...) or Codex's sandbox
    /// (`read-only`, `workspace-write`, `danger-full-access`). Nil until reported.
    var permissionMode: String?
    /// The slash command running right now, if any.
    var command: SlashCommand?
    /// What it is doing, asking, or complaining about.
    var detail: String?
    var transcriptPath: String?
    /// How much of its context is taken. Nil until it has answered once.
    var context: ContextUse?
    var statusChangedAt: Date
    var lastActivity: Date
    /// Set when the session is gone and the circle should slide back into the notch.
    var isRetiring = false

    init(id: String, kind: AgentKind, now: Date = Date()) {
        self.id = id
        self.kind = kind
        statusChangedAt = now
        lastActivity = now
    }

    /// The agent's own id for the session, without the `claude:` or `codex:` in front.
    var nativeID: String { String(id.dropFirst(kind.rawValue.count + 1)) }

    // MARK: - Changing

    mutating func setCwd(_ path: String) {
        guard !path.isEmpty, path != cwd else { return }
        cwd = path
        // The repository's folder name, or the folder's own outside one.
        repo = ((GitInfo.repositoryRoot(for: path) ?? path) as NSString).lastPathComponent
        refreshBranch()
    }

    /// Agents switch branches as they work, so this is read again as turns go by.
    mutating func refreshBranch() { branch = GitInfo.branch(for: cwd) }

    /// Takes a newly reported effort level. Ultracode runs at xhigh and is reported
    /// as that turn by turn, so xhigh does not end it; any other level does.
    mutating func setEffort(_ tier: EffortTier) {
        guard !(kind == .claude && effort == .ultra && tier == .xhigh) else { return }
        effort = tier
    }

    // MARK: - Reading

    /// True for Claude ultracode and Codex ultra effort. Drives the aurora.
    var isUltra: Bool { effort == .ultra }

    /// The Claude app's link to this chat. It takes the app's own `local_` id, from
    /// the session registry; given the Claude Code session id it logs
    /// "invalid ?session" and stays where it was.
    var claudeAppLink: URL? {
        guard let host = hostSessionID, host.hasPrefix("local_") else { return nil }
        var components = URLComponents(string: "claude://code/continue")!
        components.queryItems = [URLQueryItem(name: "session", value: host), URLQueryItem(name: "source", value: "agent_island")]
        return components.url
    }

    /// The circle turns into a spinner while a slash command runs. A question or an
    /// error still comes first: those need the user.
    var isRunningCommand: Bool { command != nil && (status == .working || status == .plan) }

    // MARK: - Words

    /// Title to show when the agent never named the chat.
    var displayTitle: String {
        !title.isEmpty ? title : !repo.isEmpty ? repo : kind == .claude ? "Claude Code" : "Codex"
    }

    var effortLabel: String { isUltra && kind == .claude ? "ultracode" : effort.rawValue }

    /// A short name for the mode the agent is in, the way each agent's own UI puts it.
    var modeLabel: String? {
        if planMode { return "Plan" }
        return switch permissionMode {
        case nil, "": nil
        case "default", "manual": kind == .claude ? "Manual" : "Default"
        case "acceptEdits": "Accept edits"
        case "auto", "workspace-write": "Auto"
        case "bypassPermissions": "Bypass"
        case "dontAsk": "Don't ask"
        case "read-only": "Read only"
        case "danger-full-access": "Full access"
        case let mode?: mode.prefix(1).uppercased() + mode.dropFirst()
        }
    }

    /// One line on what the agent is doing right now.
    var statusLine: String {
        let detail = detail.flatMap { $0.isEmpty ? nil : $0 }
        if isRunningCommand, let command {
            let label = command.name == SlashCommand.compact ? "Compacting conversation" : "/\(command.name)"
            if let detail { return "\(label) \u{00B7} \(detail)" }
            return command.name == SlashCommand.compact ? "\(label)\u{2026}" : "Running \(label)\u{2026}"
        }
        return detail ?? {
            switch status {
            case .working: "Working\u{2026}"
            case .question: "Waiting for you"
            case .plan: "Planning"
            case .error: "Something failed"
            case .complete: "Done"
            case .idle: "Interrupted"
            case .waiting: "Ready"
            }
        }()
    }

    /// How long it has been in its current status, in the largest whole unit.
    func elapsedText(now: Date) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(statusChangedAt)))
        return seconds < 60 ? "\(seconds)s" : seconds < 3600 ? "\(seconds / 60)m" : "\(seconds / 3600)h"
    }

    /// Where the chat is running, or nil when that is not known.
    var hostLabel: String? {
        switch host {
        case .claudeDesktop: "Claude app"
        case .codexDesktop: "Codex"
        case .terminal: "Terminal"
        case .unknown: nil
        }
    }
}
