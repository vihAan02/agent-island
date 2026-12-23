import Foundation

/// Which agent a session belongs to.
enum AgentKind: String, Codable, Sendable, CaseIterable {
    case claude
    case codex
}

/// Where the session is being driven from. Decides what a click on the circle opens.
enum AgentHost: String, Codable, Sendable {
    case claudeDesktop
    case codexDesktop
    case terminal
    case unknown
}

/// The ring states from the plan.
enum AgentStatus: String, Codable, Sendable, CaseIterable {
    /// Discovered but has not run a turn yet. No circle is shown.
    case waiting
    case working
    /// Needs the user: AskUserQuestion, a permission prompt, an approval, request_user_input.
    case question
    /// Plan mode, or a plan is ready for review.
    case plan
    case error
    case complete
    /// Finished a while ago, or aborted. The circle dims before it retracts.
    case idle

    /// Statuses that are worth the user's attention, so the circle never auto-retracts.
    var demandsAttention: Bool {
        self == .question || self == .error || self == .plan
    }

    /// Statuses that mean a circle belongs on screen.
    var isOnStage: Bool {
        self != .waiting
    }
}

/// Effort tiers, unified across both agents.
///
/// Claude reports low/medium/high/xhigh/max, plus a separate ultracode flag that
/// means "xhigh + dynamic workflows". Codex reports minimal/low/medium/high/xhigh/ultra.
/// Both top tiers land on `.ultra`, which is the one that gets the aurora.
enum EffortTier: String, Codable, Sendable, CaseIterable, Comparable {
    case low
    case medium
    case high
    case xhigh
    case max
    case ultra

    static func < (a: EffortTier, b: EffortTier) -> Bool {
        a.rank < b.rank
    }

    private var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        case .xhigh: 3
        case .max: 4
        case .ultra: 5
        }
    }

    /// Parses the level string either agent reports.
    static func parse(_ raw: String?) -> EffortTier? {
        guard let raw = raw?.lowercased(), !raw.isEmpty else { return nil }
        switch raw {
        case "minimal", "none", "low": return .low
        case "medium", "default": return .medium
        case "high": return .high
        case "xhigh", "extra_high", "extrahigh": return .xhigh
        case "max", "maximum": return .max
        case "ultra", "ultracode": return .ultra
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        case .xhigh: "xhigh"
        case .max: "max"
        case .ultra: "ultra"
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
    var endsTurn: Bool

    init(name: String, startedAt: Date, endsTurn: Bool = false) {
        self.name = name
        self.startedAt = startedAt
        self.endsTurn = endsTurn
    }

    /// The command a prompt runs, or nil when it runs none. `/review 12` runs
    /// `review`; a prompt that only starts with a path, like `/Users/me`, runs nothing.
    static func name(fromPrompt prompt: String?) -> String? {
        guard let prompt, prompt.first == "/" else { return nil }
        let name = prompt.dropFirst().prefix { !$0.isWhitespace }
        guard
            name.first?.isLetter == true,
            name.allSatisfy({ $0.isLetter || $0.isNumber || "-_:.".contains($0) })
        else { return nil }
        return String(name)
    }
}

/// One live agent conversation.
struct AgentSession: Identifiable, Sendable, Equatable {
    var id: String
    var kind: AgentKind
    var host: AgentHost
    var title: String
    var cwd: String
    var repo: String
    var branch: String?
    var pid: Int32?
    /// The Claude app's id for this chat, which its links take. Nil outside the app.
    var hostSessionID: String?
    var status: AgentStatus
    var effort: EffortTier
    /// True for Claude ultracode and Codex ultra effort. Drives the aurora.
    var isUltra: Bool
    /// The session is running in plan mode right now.
    var planMode: Bool
    /// How much the agent may do on its own: Claude's permission mode (`default`,
    /// `acceptEdits`, `auto`, `bypassPermissions`, ...) or Codex's sandbox
    /// (`read-only`, `workspace-write`, `danger-full-access`). Nil until reported.
    var permissionMode: String?
    /// The slash command running right now, if any.
    var command: SlashCommand?
    var detail: String?
    var transcriptPath: String?
    var startedAt: Date
    var statusChangedAt: Date
    var lastActivity: Date
    /// Set when the session is gone and the circle should slide back into the notch.
    var isRetiring: Bool
    /// When a one-off failure should stop tinting the ring red.
    var flashRevertAt: Date?

    init(
        id: String,
        kind: AgentKind,
        host: AgentHost = .unknown,
        title: String = "",
        cwd: String = "",
        branch: String? = nil,
        pid: Int32? = nil,
        status: AgentStatus = .waiting,
        effort: EffortTier = .medium,
        isUltra: Bool = false,
        planMode: Bool = false,
        detail: String? = nil,
        transcriptPath: String? = nil,
        now: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.host = host
        self.title = title
        self.cwd = cwd
        self.repo = AgentSession.repoName(for: cwd)
        self.branch = branch
        self.pid = pid
        self.status = status
        self.effort = effort
        self.isUltra = isUltra
        self.planMode = planMode
        self.detail = detail
        self.transcriptPath = transcriptPath
        self.startedAt = now
        self.statusChangedAt = now
        self.lastActivity = now
        self.isRetiring = false
        self.flashRevertAt = nil
        self.permissionMode = nil
        self.command = nil
    }

    /// The Claude app's link to this chat. It takes the app's own `local_` id, from
    /// the session registry; given the Claude Code session id it logs
    /// "invalid ?session" and stays where it was.
    var claudeAppLink: URL? {
        guard let host = hostSessionID, host.hasPrefix("local_") else { return nil }
        var components = URLComponents()
        components.scheme = "claude"
        components.host = "code"
        components.path = "/continue"
        components.queryItems = [
            URLQueryItem(name: "session", value: host),
            URLQueryItem(name: "source", value: "agent_island"),
        ]
        return components.url
    }

    /// The circle turns into a spinner while a slash command runs. A question or an
    /// error still comes first: those need the user.
    var isRunningCommand: Bool {
        command != nil && (status == .working || status == .plan)
    }

    /// A short name for the mode the agent is in, the way each agent's own UI puts it.
    var modeLabel: String? {
        if planMode { return "Plan" }
        guard let mode = permissionMode, !mode.isEmpty else { return nil }
        switch mode {
        case "default": return "Default"
        case "acceptEdits": return "Accept edits"
        case "auto": return "Auto"
        case "plan": return "Plan"
        case "bypassPermissions": return "Bypass"
        case "dontAsk": return "Don't ask"
        case "read-only": return "Read only"
        case "workspace-write": return "Auto"
        case "danger-full-access": return "Full access"
        default: return mode.prefix(1).uppercased() + mode.dropFirst()
        }
    }

    mutating func setCwd(_ path: String) {
        guard !path.isEmpty, path != cwd else { return }
        cwd = path
        repo = AgentSession.repoName(for: path)
    }

    /// The repository folder name, or the working directory's own name when it is not a repo.
    static func repoName(for cwd: String) -> String {
        guard !cwd.isEmpty else { return "" }
        let root = GitInfo.repositoryRoot(for: cwd) ?? cwd
        return (root as NSString).lastPathComponent
    }

    /// Title to show when the agent never named the chat.
    var displayTitle: String {
        if !title.isEmpty { return title }
        if !repo.isEmpty { return repo }
        return kind == .claude ? "Claude Code" : "Codex"
    }

    /// The effort tier the ring should animate, folding the ultracode flag in.
    var effectiveEffort: EffortTier {
        isUltra ? .ultra : effort
    }

    var effortLabel: String {
        if isUltra { return kind == .claude ? "ultracode" : "ultra" }
        return effort.label
    }
}
