import Foundation

/// Everything the watchers and the hook socket feed into the reducer.
enum AgentEvent: Sendable {
    case hook(HookEvent)
    /// The full contents of `~/.claude/sessions`, after each change.
    case claudeRegistry([ClaudeRegistryEntry])
    /// `at` is when the line was written, which for a first read can be long ago.
    case claudeTranscript(sessionID: String, signal: TranscriptSignal, at: Date? = nil)
    case codex(CodexEvent)

    /// Which agent the event is about.
    var kind: AgentKind {
        switch self {
        case .hook(let hook): hook.kind
        case .claudeRegistry, .claudeTranscript: .claude
        case .codex: .codex
        }
    }
}

// MARK: - Hooks

/// One decoded hook payload, from Claude Code or from Codex. Both use the same schema.
struct HookEvent: Sendable, Equatable {
    enum Name: String, Sendable {
        case sessionStart = "SessionStart"
        case userPromptSubmit = "UserPromptSubmit"
        /// A typed slash command expanding into a prompt, just before UserPromptSubmit.
        case userPromptExpansion = "UserPromptExpansion"
        case preToolUse = "PreToolUse"
        case postToolUse = "PostToolUse"
        case postToolUseFailure = "PostToolUseFailure"
        case permissionRequest = "PermissionRequest"
        case permissionDenied = "PermissionDenied"
        /// An MCP server asking the user something, and the answer going back.
        case elicitation = "Elicitation"
        case elicitationResult = "ElicitationResult"
        case notification = "Notification"
        case stop = "Stop"
        case stopFailure = "StopFailure"
        case interrupt = "Interrupt"
        case sessionEnd = "SessionEnd"
        /// Around compaction, from `/compact` or when the context fills up.
        case preCompact = "PreCompact"
        case postCompact = "PostCompact"
    }

    var kind: AgentKind
    var name: Name
    var sessionID: String
    var cwd = ""
    var transcriptPath: String?
    var permissionMode: String?
    var effort: EffortTier?
    var toolName: String?
    /// A short, human readable summary of the tool call, e.g. `Bash(npm test)`.
    var toolSummary: String?
    var message: String?
    var notificationType: String?
    var errorText: String?
    /// The same as Claude's own code for it, such as `rate_limit`. Only on a failed turn.
    var errorCode: String?
    var isInterrupt = false
    /// The slash command a prompt runs, if it runs one.
    var commandName: String?
    /// What started a compaction: `manual` for `/compact`, `auto` for a full context.
    var trigger: String?
    /// The question or plan an AskUserQuestion or ExitPlanMode call waits on.
    var ask: PendingAsk?
    /// That call's input as sent, to hand back with the answer filled in.
    var toolInput: Data?
    /// The hook is holding its connection open for an answer from the island.
    var wantsReply = false
    /// Present only when the hook fires inside a subagent.
    var agentID: String?
    /// What else this one call does. Claude asks about each action in a batch of them on
    /// its own, and then reports only the batch.
    var batched: [String] = []
    /// The subagent this call has handed back the work of, which is over by then.
    var finishedAgent: String?
    /// Work still running when a turn ends: agents that will bring Claude back to
    /// work when they finish, and everything else, such as a dev server.
    var backgroundAgents = 0
    var backgroundTasks = 0
    /// How many of those tasks are plain shell commands, and what else is still to come.
    /// Set only when a turn ends.
    var backgroundShells = 0
    var wakeups: [Wakeup] = []
    var env: [String: String] = [:]
    /// All that the model can hold, in tokens.
    var contextSize: Int?

    /// The id of the session it belongs to, as the reducer keys it.
    var id: String { "\(kind.rawValue):\(sessionID)" }

    /// Decodes the envelope written by `agent-island-hook`:
    /// `{"agent":"claude","env":{...},"payload":{...hook input...}}`
    static func decode(envelope data: Data) -> HookEvent? {
        guard
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let payload = root["payload"] as? [String: Any],
            let name = text(payload["hook_event_name"]).flatMap(Name.init),
            let sessionID = text(payload["session_id"])
        else { return nil }

        var hook = HookEvent(kind: AgentKind(rawValue: text(root["agent"]) ?? "") ?? .claude, name: name, sessionID: sessionID)
        hook.env = root["env"] as? [String: String] ?? [:]
        hook.wantsReply = root["reply"] as? Bool ?? false
        hook.cwd = text(payload["cwd"]) ?? ""
        hook.transcriptPath = text(payload["transcript_path"])
        hook.permissionMode = text(payload["permission_mode"])
        hook.agentID = text(payload["agent_id"])
        hook.message = text(payload["message"])
        hook.notificationType = text(payload["notification_type"])
        hook.isInterrupt = payload["is_interrupt"] as? Bool ?? false
        hook.trigger = text(payload["trigger"])
        hook.contextSize = (payload["context_window"] as? [String: Any])?["context_window_size"] as? Int

        hook.effort = EffortTier.parse((payload["effort"] as? [String: Any])?["level"] as? String)
        // Only Claude sets this. A Codex run started from a Claude Code shell inherits
        // it, and it says nothing about Codex's own effort.
        if hook.effort == nil, hook.kind == .claude { hook.effort = EffortTier.parse(hook.env["CLAUDE_EFFORT"]) }

        // UserPromptExpansion names the command outright; UserPromptSubmit only has
        // the prompt as typed, which starts with the command.
        hook.commandName = text(payload["command_name"]) ?? SlashCommand.name(fromPrompt: text(payload["prompt"]))

        let input = payload["tool_input"]
        hook.toolName = text(payload["tool_name"])
        hook.toolSummary = ToolSummary.describe(toolName: hook.toolName, toolInput: input)
        hook.batched = ToolSummary.describeBatch(toolName: hook.toolName, toolInput: input)
        // One sent to the background comes back at once, and is only just starting.
        if name == .postToolUse, let result = payload["tool_response"] as? [String: Any], text(result["status"]) == "completed" {
            hook.finishedAgent = text(result["agentId"])
        }
        hook.ask = PendingAsk.parse(toolName: hook.toolName, toolInput: input)
        // Only the two tools that wait on the user keep their input around.
        if hook.ask != nil, let input { hook.toolInput = try? JSONSerialization.data(withJSONObject: input) }
        if let server = text(payload["mcp_server_name"]) {
            hook.message = [server, hook.message].compactMap(\.self).joined(separator: ": ")
        }

        // A failed turn names its error as a code, like `rate_limit`.
        let error = text(payload["error"]), details = text(payload["error_details"])
        if name == .stopFailure { hook.errorCode = error }
        hook.errorText = name == .stopFailure
            ? details ?? error.map { $0.prefix(1).uppercased() + $0.dropFirst().replacing("_", with: " ") }
            : error ?? details

        for task in payload["background_tasks"] as? [[String: Any]] ?? []
        where !["completed", "failed", "killed", "stopped", "cancelled"].contains(text(task["status"])) {
            if ["subagent", "workflow"].contains(text(task["type"])) {
                hook.backgroundAgents += 1
            } else {
                hook.backgroundTasks += 1
                if text(task["type"]) == "shell" { hook.backgroundShells += 1 }
            }
        }
        hook.wakeups = (payload["session_crons"] as? [[String: Any]] ?? []).compactMap { cron in
            text(cron["schedule"]).flatMap { Wakeup(schedule: $0, repeats: cron["recurring"] as? Bool ?? false) }
        }
        return hook
    }

    private static func text(_ value: Any?) -> String? {
        (value as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Turns a tool call into a short line for the card.
enum ToolSummary {
    static func describe(toolName: String?, toolInput: Any?) -> String? {
        guard let toolName, !toolName.isEmpty else { return nil }
        let input = toolInput as? [String: Any] ?? [:]

        switch toolName {
        case "Task", "Agent":
            if let description = input["description"] as? String { return ActivityItem.clip(description, 48) }
        case "AskUserQuestion":
            if let first = (input["questions"] as? [[String: Any]])?.first,
               let question = first["question"] as? String ?? first["header"] as? String {
                return ActivityItem.clip(question, 60)
            }
        case "ExitPlanMode":
            return "Plan ready for review"
        default:
            break
        }

        // `mcp__some_server__some_tool` reads better as `some server: some tool`.
        let parts = toolName.components(separatedBy: "__")
        let name = parts.count >= 3 && parts[0] == "mcp"
            ? "\(parts[1]): \(parts[2...].joined(separator: " "))".replacing("_", with: " ")
            : toolName

        for key in ["file_path", "notebook_path"] {
            if let path = input[key] as? String { return "\(name)(\((path as NSString).lastPathComponent))" }
        }
        for key in ["command", "cmd", "pattern", "query", "url", "skill", "input", "prompt", "path"] {
            if let value = input[key] as? String { return "\(name)(\(ActivityItem.clip(value, 48)))" }
        }
        return name
    }

    /// The same for each action in a batch, such as Claude in Chrome's `browser_batch`. They
    /// go by their short names there, and are tools of the same server.
    static func describeBatch(toolName: String?, toolInput: Any?) -> [String] {
        guard let toolName, let server = toolName.range(of: "__", options: .backwards),
              let actions = (toolInput as? [String: Any])?["actions"] as? [[String: Any]] else { return [] }
        return actions.compactMap { action in
            guard let name = action["name"] as? String else { return nil }
            return describe(toolName: name.hasPrefix("mcp__") ? name : toolName[..<server.upperBound] + name, toolInput: action["input"])
        }
    }
}

// MARK: - Claude's own files

/// One entry of `~/.claude/sessions/<pid>.json`, plus what the process arguments tell us.
struct ClaudeRegistryEntry: Sendable, Equatable {
    var pid: Int32
    var sessionID: String
    var cwd: String
    var name: String?
    /// `busy`, `idle`, or `waiting` on the user.
    var status = ""
    /// What a waiting session waits for, such as `permission prompt`.
    var waitingFor: String?
    /// `claude-desktop`, `cli`, and so on.
    var entrypoint: String?
    /// The Claude app's own id for the chat, `local_<uuid>`. Its links take this, not
    /// the Claude Code session id.
    var hostSessionID: String?
    var statusUpdatedAt: Date?
    /// When its process started.
    var startedAt: Date?
    /// When the user last sent it a message.
    var promptedAt: Date?
    /// The effort it was launched with.
    var effort: EffortTier?
    var isAlive = true

    var host: AgentHost { entrypoint == "claude-desktop" ? .claudeDesktop : .terminal }

    /// Decodes one registry file. Returns nil for the `.key` files and anything malformed.
    static func decode(_ data: Data) -> ClaudeRegistryEntry? {
        guard
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let sessionID = object["sessionId"] as? String,
            let pid = object["pid"] as? Int
        else { return nil }
        func date(_ key: String) -> Date? {
            (object[key] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        }
        return ClaudeRegistryEntry(
            pid: Int32(pid),
            sessionID: sessionID,
            cwd: object["cwd"] as? String ?? "",
            name: object["name"] as? String,
            status: object["status"] as? String ?? "",
            waitingFor: object["waitingFor"] as? String,
            entrypoint: object["entrypoint"] as? String,
            hostSessionID: object["hostSessionId"] as? String,
            statusUpdatedAt: date("statusUpdatedAt"),
            startedAt: date("startedAt"),
            promptedAt: date("promptedAt")
        )
    }
}

/// A signal read out of a Claude transcript. Used for the effort of each turn, for
/// what hooks never mention, and for everything when hooks are not installed.
enum TranscriptSignal: Sendable, Equatable {
    case effort(EffortTier)
    /// Claude's permission mode, which every user line in the transcript carries.
    case permissionMode(String)
    case askingQuestion(String?)
    case planReady
    /// A tool call came back, so a question or plan it was waiting on is settled.
    case toolFinished(rejected: Bool)
    case interrupted
    case apiError(String?)
    /// The error just before it was a usage limit.
    case usageLimit(UsageLimit)
    case assistantActivity
    /// A slash command such as `/compact` is over: it finished, failed, or was
    /// cancelled. Claude writes these lines once the command ends.
    case commandFinished(String)
    /// How much of the context the last answer took, or what compacting left of it.
    case context(ContextUse)
    /// A line for the session's timeline. Kept by the app, not the reducer.
    case activity(ActivityItem)
}

// MARK: - Codex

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
        /// Questions put to the user while the agent carries on working.
        case openQuestion(String?)
        case streamError(String?)
        case activity
        /// Something the user or the agent said, for the timeline.
        case message(ActivityItem)
        /// How much of the context is taken, and of the plan. Either can be missing.
        case usage(ContextUse?, UsageLimits?)
    }

    var threadID: String
    var kind: Kind
    var at = Date()
}
