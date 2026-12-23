import Foundation

/// One entry of `~/.claude/sessions/<pid>.json`, plus what the process arguments tell us.
struct ClaudeRegistryEntry: Sendable, Equatable, Identifiable {
    var pid: Int32
    var sessionID: String
    var cwd: String
    var name: String?
    /// `busy`, `idle`, and whatever else the CLI writes.
    var status: String
    /// `claude-desktop`, `cli`, and so on.
    var entrypoint: String?
    /// The Claude app's own id for the chat, `local_<uuid>`. Its links take this, not
    /// the Claude Code session id.
    var hostSessionID: String?
    var kind: String?
    var statusUpdatedAt: Date?
    var effort: EffortTier?
    var isUltra: Bool
    var isAlive: Bool

    var id: String { sessionID }

    init(
        pid: Int32,
        sessionID: String,
        cwd: String,
        name: String? = nil,
        status: String = "",
        entrypoint: String? = nil,
        hostSessionID: String? = nil,
        kind: String? = nil,
        statusUpdatedAt: Date? = nil,
        effort: EffortTier? = nil,
        isUltra: Bool = false,
        isAlive: Bool = true
    ) {
        self.pid = pid
        self.sessionID = sessionID
        self.cwd = cwd
        self.name = name
        self.status = status
        self.entrypoint = entrypoint
        self.hostSessionID = hostSessionID
        self.kind = kind
        self.statusUpdatedAt = statusUpdatedAt
        self.effort = effort
        self.isUltra = isUltra
        self.isAlive = isAlive
    }

    var host: AgentHost {
        switch entrypoint {
        case "claude-desktop": .claudeDesktop
        case .some(let value) where value.contains("cli"): .terminal
        default: .terminal
        }
    }

    /// Decodes one registry file. Returns nil for the `.key` files and anything malformed.
    static func decode(_ data: Data) -> ClaudeRegistryEntry? {
        guard
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let sessionID = object["sessionId"] as? String,
            let pid = object["pid"] as? Int
        else { return nil }

        let statusMillis = object["statusUpdatedAt"] as? Double
        return ClaudeRegistryEntry(
            pid: Int32(pid),
            sessionID: sessionID,
            cwd: (object["cwd"] as? String) ?? "",
            name: object["name"] as? String,
            status: (object["status"] as? String) ?? "",
            entrypoint: object["entrypoint"] as? String,
            hostSessionID: object["hostSessionId"] as? String,
            kind: object["kind"] as? String,
            statusUpdatedAt: statusMillis.map { Date(timeIntervalSince1970: $0 / 1000) }
        )
    }
}

/// Something that happened in a Codex thread, read out of its rollout file.
struct CodexEvent: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case discovered(cwd: String, title: String?)
        case turnContext(effort: EffortTier?, planMode: Bool, sandbox: String? = nil)
        /// The agent started a tool call; the text says what it is doing.
        case toolCall(String)
        case taskStarted
        case taskComplete
        case turnAborted
        /// An exec or patch approval the user has to answer.
        case approvalRequest(String?)
        /// The `request_user_input` tool.
        case userInputRequest(String?)
        case streamError(String?)
        case activity
        /// Something the user or the agent said, for the timeline.
        case message(ActivityItem)
    }

    var threadID: String
    var kind: Kind
    var at: Date

    init(threadID: String, kind: Kind, at: Date = Date()) {
        self.threadID = threadID
        self.kind = kind
        self.at = at
    }
}
