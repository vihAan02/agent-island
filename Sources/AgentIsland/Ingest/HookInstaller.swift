import Foundation

/// Adds and removes the Agent Island hook entries in the agents' own settings files.
///
/// Every entry runs the same small binary. Almost all of them are `async: true` and
/// print nothing, so they never block a turn or change a decision. Two kinds wait
/// instead, so the island can answer: see `Mode`.
enum HookInstaller {
    private static let marker = "agent-island-hook"

    /// How an entry runs.
    enum Mode {
        /// Tells the app and exits at once. Never waits, never prints.
        case notify
        /// Waits for an answer from the island. Claude shows its own dialog at the same
        /// time, and whichever is answered first wins.
        case answer
        /// Runs in the background once a turn ends, so a message typed in the island
        /// can wake the session.
        case wake
    }

    struct Entry {
        var event: String
        var matcher: String?
        var mode: Mode

        init(_ event: String, _ matcher: String? = nil, _ mode: Mode = .notify) {
            (self.event, self.matcher, self.mode) = (event, matcher, mode)
        }
    }

    /// The Claude tools whose question the island can answer.
    private static let answerable = "AskUserQuestion|ExitPlanMode"
    /// A waiting hook lasts a day at most, then Claude Code ends it.
    private static let replyTimeout = 86_400

    /// The events worth a status change, with the tool matcher where one helps. Codex
    /// uses the same schema, minus the events it does not emit.
    ///
    /// Only events that every version in use knows: an older Claude Code opens with a
    /// warning about one it does not. So it gets no `Interrupt`, and an interrupt is
    /// read from the transcript and the session registry instead.
    static func entries(for agent: AgentKind) -> [Entry] {
        let shared = ["SessionStart", "UserPromptSubmit", "PostToolUse", "PermissionRequest", "SessionEnd"].map { Entry($0) }
        guard agent == .claude else { return shared + ["PreToolUse", "Stop", "Interrupt"].map { Entry($0) } }
        let more = ["UserPromptExpansion", "PostToolUseFailure", "PermissionDenied", "Notification", "StopFailure",
                    "PreCompact", "PostCompact", "Elicitation", "ElicitationResult"].map { Entry($0) }
        return shared + more + [
            Entry("PreToolUse", answerable), Entry("PermissionRequest", answerable, .answer), Entry("Stop", nil, .wake),
        ]
    }

    /// The hook command for one entry, as it is written into the settings file.
    private static func command(for entry: Entry, binaryPath: String, agent: AgentKind) -> [String: Any] {
        var hook: [String: Any] = ["type": "command", "command": binaryPath, "args": [agent.rawValue, "--reply"], "timeout": replyTimeout]
        switch entry.mode {
        case .notify:
            hook["args"] = [agent.rawValue]
            hook["async"] = true
            hook["timeout"] = 5
        case .answer:
            break
        case .wake:
            hook["asyncRewake"] = true
            hook["rewakeMessage"] = "The user sent this from Agent Island, the menu bar app watching this session. It is their next message to you:"
            hook["rewakeSummary"] = "Message from Agent Island"
        }
        return hook
    }

    struct InstallError: Error, CustomStringConvertible {
        var description: String
    }

    // MARK: - Status

    /// Every Agent Island command the settings file runs. More than one, or one that is
    /// not this app's helper, means the app moved since the hooks were added.
    static func installedCommands(settingsPath: String) -> Set<String> {
        let groups = readHooks(settingsPath).values.flatMap { $0 as? [[String: Any]] ?? [] }
        return Set(groups.flatMap(hooks).filter(isOurs).compactMap { $0["command"] as? String })
    }

    /// Entries this version wants that the settings file does not have in this form
    /// yet, as after an update that added some or changed how one runs.
    static func missingEntries(settingsPath: String, agent: AgentKind) -> [String] {
        let installed = readHooks(settingsPath)
        return entries(for: agent).filter { entry in
            !(installed[entry.event] as? [[String: Any]] ?? []).contains { group in
                group["matcher"] as? String == entry.matcher && hooks(in: group).contains { isOurs($0) && mode(of: $0) == entry.mode }
            }
        }.map { entry in entry.matcher.map { "\(entry.event) (\($0))" } ?? entry.event }
    }

    private static func hooks(in group: [String: Any]) -> [[String: Any]] { group["hooks"] as? [[String: Any]] ?? [] }

    private static func isOurs(_ hook: [String: Any]) -> Bool { (hook["command"] as? String)?.contains(marker) == true }

    private static func mode(of hook: [String: Any]) -> Mode {
        if hook["asyncRewake"] as? Bool == true { return .wake }
        return (hook["args"] as? [String])?.contains("--reply") == true ? .answer : .notify
    }

    private static func readHooks(_ settingsPath: String) -> [String: Any] {
        let root = FileManager.default.contents(atPath: settingsPath).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        return (root as? [String: Any])?["hooks"] as? [String: Any] ?? [:]
    }

    // MARK: - Install and uninstall

    static func install(settingsPath: String, binaryPath: String, agent: AgentKind) throws {
        try rewrite(settingsPath) { installed in
            for entry in entries(for: agent) {
                var group: [String: Any] = ["hooks": [command(for: entry, binaryPath: binaryPath, agent: agent)]]
                group["matcher"] = entry.matcher
                installed[entry.event] = (installed[entry.event] as? [[String: Any]] ?? []) + [group]
            }
        }
    }

    static func uninstall(settingsPath: String) throws {
        if FileManager.default.fileExists(atPath: settingsPath) { try rewrite(settingsPath) { _ in } }
    }

    /// Takes our entries out, and any group that leaves with no hooks. Everything else
    /// in there is the user's.
    private static func withoutOurs(_ installed: [String: Any]) -> [String: Any] {
        installed.compactMapValues { value in
            guard let groups = value as? [[String: Any]] else { return value }
            let kept = groups.compactMap { group -> [String: Any]? in
                let all = hooks(in: group), rest = all.filter { !isOurs($0) }
                guard rest.count < all.count else { return group }
                return rest.isEmpty ? nil : group.merging(["hooks": rest]) { $1 }
            }
            return kept.isEmpty ? nil : kept
        }
    }

    /// Changes the hooks in a settings file from a clean slate, keeping a backup of the
    /// file as it was.
    private static func rewrite(_ settingsPath: String, _ change: (inout [String: Any]) -> Void) throws {
        var root: [String: Any] = [:]
        let file = URL(fileURLWithPath: settingsPath)

        if FileManager.default.fileExists(atPath: settingsPath) {
            guard let data = FileManager.default.contents(atPath: settingsPath) else { throw InstallError(description: "Could not read \(settingsPath)") }
            if !data.isEmpty {
                guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    throw InstallError(description: "\(settingsPath) is not a JSON object")
                }
                root = object
                try? data.write(to: URL(fileURLWithPath: settingsPath + ".agent-island.bak"))
            }
        } else {
            IslandPaths.ensureDirectory(file.deletingLastPathComponent().path)
        }

        var hooks = withoutOurs(root["hooks"] as? [String: Any] ?? [:])
        change(&hooks)
        root["hooks"] = hooks.isEmpty ? nil : hooks
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        do {
            try data.write(to: file, options: .atomic)
        } catch {
            throw InstallError(description: "Could not write \(settingsPath): \(error.localizedDescription)")
        }
    }
}
