import Foundation

/// Reads the lines of a Claude transcript.
enum ClaudeTranscript {
    /// What one line says about the session, and when it was written.
    static func read(_ line: Data) -> (signals: [TranscriptSignal], at: Date?) {
        // Records of each API request run to megabytes and are not worth decoding.
        guard !line.starts(with: Self.requestRecord),
              let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = object["type"] as? String, ["user", "assistant", "system"].contains(type),
              // A subagent's lines say nothing about the session itself.
              object["isSidechain"] as? Bool != true else { return ([], nil) }

        let at = Timestamp.parse(object["timestamp"] as? String)
        let content = (object["message"] as? [String: Any])?["content"]
        let blocks = content as? [[String: Any]] ?? (content as? String).map { [["type": "text", "text": $0]] } ?? []

        var signals: [TranscriptSignal] = []
        func log(_ kind: ActivityItem.Kind, _ text: String?) {
            if let text, !text.isEmpty { signals.append(.activity(ActivityItem(kind: kind, text: text, at: at))) }
        }
        if let effort = EffortTier.parse(object["effort"] as? String) { signals.append(.effort(effort)) }
        if let mode = object["permissionMode"] as? String, !mode.isEmpty { signals.append(.permissionMode(mode)) }

        switch type {
        case "system":
            // A command's lines land once it is over: a compaction boundary when
            // compacting worked, a local_command line when it failed or was cancelled.
            switch object["subtype"] as? String {
            case "compact_boundary":
                log(.note, "Conversation compacted")
                if let left = (object["compactMetadata"] as? [String: Any])?["postTokens"] as? Int {
                    signals.append(.context(ContextUse(tokens: left)))
                }
                signals.append(.commandFinished(SlashCommand.compact))
            case "local_command":
                if let name = (object["commandRun"] as? [String: Any])?["command"] as? String {
                    signals.append(.commandFinished(name))
                }
            default:
                break
            }

        case "assistant":
            if object["isApiErrorMessage"] as? Bool == true {
                let text = blocks.lazy.compactMap { $0["text"] as? String }.first
                log(.error, text.map { ActivityItem.clip($0, 160) })
                signals.append(.apiError(text.map { ActivityItem.clip($0, 120) }))
                if let limit = UsageLimit(transcriptLine: object, at: at) { signals.append(.usageLimit(limit)) }
                break
            }
            signals.append(.assistantActivity)
            if let use = context(object["message"] as? [String: Any]) { signals.append(.context(use)) }
            for block in blocks {
                switch block["type"] as? String {
                case "text":
                    log(.reply, ActivityItem.clip(block["text"] as? String ?? ""))
                case "tool_use":
                    let name = block["name"] as? String
                    let summary = ToolSummary.describe(toolName: name, toolInput: block["input"])
                    switch name {
                    case "AskUserQuestion":
                        log(.tool, summary.map { "Asked: \($0)" })
                        signals.append(.askingQuestion(summary))
                    case "ExitPlanMode":
                        log(.tool, "Wrote a plan for review")
                        signals.append(.planReady)
                    default:
                        log(.tool, summary)
                    }
                default:
                    break
                }
            }

        default:
            for block in blocks {
                switch block["type"] as? String {
                case "tool_result":
                    let failed = block["is_error"] as? Bool == true
                    let text = block["content"] as? String
                        ?? (block["content"] as? [[String: Any]])?.first?["text"] as? String ?? "Failed"
                    if failed { log(.error, ActivityItem.clip(text, 160)) }
                    signals.append(.toolFinished(rejected: failed && text.hasPrefix("The user doesn't want to")))
                case "text":
                    let text = block["text"] as? String ?? ""
                    if text.hasPrefix("[Request interrupted by user") {
                        log(.note, "Interrupted")
                        signals.append(.interrupted)
                    } else if object["isMeta"] as? Bool != true {
                        log(.prompt, prompt(text))
                    }
                default:
                    break
                }
            }
        }
        return (signals, at)
    }

    /// Everything that was sent to the model for this answer, which is what `/context` counts.
    private static func context(_ message: [String: Any]?) -> ContextUse? {
        guard let usage = message?["usage"] as? [String: Any] else { return nil }
        let tokens = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
        return tokens > 0 ? ContextUse(tokens: tokens, model: message?["model"] as? String) : nil
    }

    private static let requestRecord = Data(#"{"type":"api-"#.utf8)

    /// A user line as the user typed it. Slash commands show as `/name args`; the
    /// wrappers Claude adds around command output and reminders are not shown.
    private static func prompt(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("<") else { return ActivityItem.clip(text) }
        guard text.hasPrefix("<command-name>") else { return nil }
        return ["command-name", "command-args"].compactMap { tag in
            guard let open = text.range(of: "<\(tag)>"),
                  let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex) else { return nil }
            let value = ActivityItem.clip(String(text[open.upperBound..<close.lowerBound]))
            return value.isEmpty ? nil : value
        }.joined(separator: " ")
    }
}

/// The ISO 8601 timestamps both agents write.
enum Timestamp {
    static func parse(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601))
    }
}
