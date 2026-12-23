import Foundation

/// Turns the lines of one Codex rollout file into events.
///
/// Kept separate from the watcher so the mapping can be tested against real rollout
/// lines without touching the file system.
struct CodexRolloutParser {
    /// Thread this file belongs to, once its `session_meta` line has been read.
    private(set) var threadID: String?
    /// A subagent's work rolls up into the thread that started it.
    private(set) var isSubagent = false
    /// For a `session_meta` with no id in it.
    var fallbackThreadID: String?

    init(fallbackThreadID: String? = nil) { self.fallbackThreadID = fallbackThreadID }

    /// Events for one JSONL line. Returns nothing for lines that do not matter.
    mutating func events(for line: Data) -> [CodexEvent] {
        guard
            !isSubagent,
            let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
            let payload = object["payload"] as? [String: Any]
        else { return [] }
        let at = Timestamp.parse(object["timestamp"] as? String) ?? Date()

        if object["type"] as? String == "session_meta" {
            isSubagent = payload["parent_thread_id"] is String
            if !isSubagent { threadID = payload["id"] as? String ?? fallbackThreadID }
        }
        guard let threadID, let kind = Self.kind(of: object["type"] as? String, payload, at: at) else { return [] }
        return [CodexEvent(threadID: threadID, kind: kind, at: at)]
    }

    private static func kind(of type: String?, _ payload: [String: Any], at: Date) -> CodexEvent.Kind? {
        func text(_ key: String) -> String? { payload[key] as? String }

        switch (type, text("type")) {
        case ("session_meta", _):
            return .discovered(cwd: text("cwd") ?? "", title: nil)

        case ("turn_context", _):
            let mode = (payload["collaboration_mode"] as? [String: Any])?["mode"] as? String
            return .turnContext(
                effort: EffortTier.parse(text("effort")),
                planMode: mode?.lowercased() == "plan",
                sandbox: (payload["sandbox_policy"] as? [String: Any])?["type"] as? String ?? text("sandbox_policy")
            )

        case ("event_msg", "task_started"): return .taskStarted
        case ("event_msg", "task_complete"):
            // A turn that failed, on a usage limit for one, ends here too.
            guard let error = payload["error"] as? [String: Any] else { return .taskComplete }
            return .streamError((error["message"] as? String).map { ActivityItem.clip($0) })
        case ("event_msg", "turn_aborted"): return .turnAborted
        case ("event_msg", "stream_error"), ("event_msg", "error"): return .streamError(text("message"))
        case ("event_msg", "exec_approval_request"):
            return .approvalRequest((payload["command"] as? [String])?.joined(separator: " ") ?? text("command"))
        case ("event_msg", "apply_patch_approval_request"): return .approvalRequest("apply patch")

        case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
            let name = text("name"), input = text("arguments") ?? text("input") ?? ""
            switch name {
            case "request_user_input": return .userInputRequest(question(in: input) ?? "Waiting on your answer")
            case "request_user_input_async": return .openQuestion(question(in: input))
            case "send_message_to_user_async":
                return (json(input)["message"] as? String).map { .message(ActivityItem(kind: .reply, text: ActivityItem.clip($0), at: at)) }
            default: return describeToolCall(name: name, input: input).map { .toolCall($0) } ?? .activity
            }
        case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"): return .activity
        case ("response_item", "message"): return message(payload, at: at).map { .message($0) }
        default: return nil
        }
    }

    private static func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    private static func question(in input: String) -> String? {
        let first = (json(input)["questions"] as? [[String: Any]])?.first
        return (first?["title"] as? String ?? first?["question"] as? String).map { ActivityItem.clip($0, 120) }
    }

    /// A short line for a Codex tool call, or nil for bookkeeping calls such as
    /// waiting on a subagent.
    ///
    /// Most calls are a snippet of JavaScript: `tools.exec_command({cmd:"..."})`, a
    /// patch body naming each file, or a helper Codex defined earlier in the thread,
    /// `load("run")(`git status`)`.
    static func describeToolCall(name: String?, input: String?) -> String? {
        let input = input ?? ""

        for (marker, verb) in [("*** Update File: ", "Edit"), ("*** Add File: ", "Add"), ("*** Delete File: ", "Delete")] {
            if let range = input.range(of: marker) {
                let path = input[range.upperBound...].prefix { !"\n\\\"".contains($0) }
                return "\(verb)(\((String(path) as NSString).lastPathComponent))"
            }
        }
        if let match = input.firstMatch(of: /\bcmd["']?\s*:\s*/), let command = literal(input[match.range.upperBound...]) {
            return "Run(\(ActivityItem.clip(command, 48)))"
        }
        if let match = input.firstMatch(of: /load\(["'](\w+)["']\)\s*\)?\s*\(/), let argument = literal(input[match.range.upperBound...]) {
            let edits = ["replace", "edit", "patch", "write"].contains { match.1.lowercased().contains($0) }
            return edits ? "Edit(\((argument as NSString).lastPathComponent))" : "Run(\(ActivityItem.clip(argument, 48)))"
        }

        switch name {
        case "spawn_agent": return "Starting a subagent"
        case "apply_patch": return "Editing files"
        case "web_search", "search": return "Searching the web"
        case "js": return (json(input)["title"] as? String).map { ActivityItem.clip($0, 48) }
        case "exec":
            guard let tool = input.firstMatch(of: /tools\.(\w+)/)?.1, tool != "write_stdin" else { return nil }
            if tool.hasPrefix("web__") { return "Searching the web" }
            return tool == "view_image" ? "Looking at an image" : ToolSummary.describe(toolName: String(tool), toolInput: nil)
        default: return nil
        }
    }

    /// The JavaScript string literal at the start of `source`, unescaped.
    private static func literal(_ source: Substring) -> String? {
        guard let quote = source.first, "\"'`".contains(quote) else { return nil }
        var text = "", escaped = false
        for character in source.dropFirst().prefix(400) {
            if escaped {
                text.append(character == "n" ? " " : character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == quote {
                break
            } else {
                text.append(character)
            }
        }
        return text.isEmpty ? nil : text
    }

    /// A user or assistant message, for the timeline. Codex wraps its own context in
    /// user messages too, always as tagged blocks, which are left out.
    static func message(_ payload: [String: Any], at: Date) -> ActivityItem? {
        guard let kind: ActivityItem.Kind = ["user": .prompt, "assistant": .reply][payload["role"] as? String ?? ""] else { return nil }
        let text = (payload["content"] as? [[String: Any]] ?? [])
            .compactMap { $0["text"] as? String }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") }
            .joined(separator: " ")
        let clipped = ActivityItem.clip(text)
        return clipped.isEmpty ? nil : ActivityItem(kind: kind, text: clipped, at: at)
    }

    /// `rollout-2026-09-17T11-47-51-<uuid>.jsonl`
    static func threadID(fromFileName path: String) -> String? {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let id = name.split(separator: "-").suffix(5).joined(separator: "-")
        return id.count == 36 ? id : nil
    }
}
