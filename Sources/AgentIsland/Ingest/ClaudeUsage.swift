import Darwin
import Foundation

/// How much of a Claude plan is used.
///
/// Claude Code keeps the last figures it fetched in `~/.claude.json`, which can be hours
/// old. Its own `/usage` command fetches them again. That sends nothing to a model and
/// uses none of the plan, and the login stays with Claude Code: this never sees it.
enum ClaudeLimits {
    /// The figures Claude Code fetched last.
    static func read(_ path: String = IslandPaths.claudeState) -> UsageLimits? {
        FileManager.default.contents(atPath: path).flatMap(decode)
    }

    static func decode(_ data: Data) -> UsageLimits? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let cache = root["cachedUsageUtilization"] as? [String: Any],
              let fetchedAt = cache["fetchedAtMs"] as? Double,
              let usage = cache["utilization"] as? [String: Any] else { return nil }
        func window(_ key: String, _ length: TimeInterval) -> UsageLimits.Window? {
            guard let window = usage[key] as? [String: Any],
                  let percent = window["utilization_precise"] as? Double ?? window["utilization"] as? Double else { return nil }
            return .init(used: min(max(percent / 100, 0), 1), resetsAt: Timestamp.parse(window["resets_at"] as? String), length: length)
        }
        return UsageLimits(fiveHours: window("five_hour", UsageLimits.fiveHours), week: window("seven_day", UsageLimits.week),
                           readAt: Date(timeIntervalSince1970: fetchedAt / 1000))
    }

    /// Has Claude Code fetch the figures again, then reads them. This blocks for a couple
    /// of seconds; call it off the main thread.
    ///
    /// - Parameter pid: A Claude session, whose own program is the one to ask.
    static func refresh(pid: Int32?, timeout: TimeInterval = 20) -> UsageLimits? {
        guard let claude = executable(pid: pid) else { return read() }
        IslandPaths.ensureDirectory(IslandPaths.supportDirectory)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: claude)
        // Nothing of the user's own runs along with it.
        process.arguments = ["-p", "/usage", "--no-session-persistence", "--output-format", "json",
                             "--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#]
        // The watcher knows this run by its folder, and gives it no circle.
        process.currentDirectoryURL = URL(fileURLWithPath: IslandPaths.supportDirectory)
        // One installed with npm may need the `node` next to it.
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") }
        environment["PATH"] = "\((claude as NSString).deletingLastPathComponent):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .utility
        guard (try? process.run()) != nil else { return read() }

        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
        process.waitUntilExit()
        watchdog.cancel()
        return read()
    }

    /// The program a session runs, or else one where installers put it.
    private static func executable(pid: Int32?) -> String? {
        let running = pid.flatMap(ProcessArgs.executable).flatMap { $0.contains("claude") ? $0 : nil }
        let usual = [".local/bin/claude", ".claude/local/claude"].map { NSHomeDirectory() + "/" + $0 }
            + ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return ([running].compactMap(\.self) + usual).first(where: FileManager.default.isExecutableFile)
    }
}

/// How much each Claude model holds, and the window the user has set for it.
struct ClaudeModels: Sendable, Equatable {
    var sizes: [String: Int] = [:]
    var windows: [String: Int] = [:]
    /// The window set for every model without one of its own.
    var window: Int?

    /// Reads Claude Code's list of models, and the settings that `/autocompact` changes.
    static func read(catalog: String = IslandPaths.claudeModels, settings: String = IslandPaths.claudeSettings) -> ClaudeModels {
        func object(_ path: String) -> [String: Any] {
            FileManager.default.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        }
        var models = ClaudeModels()
        // One list for the terminal and one for the app. The newer one wins.
        let lists = ((try? FileManager.default.contentsOfDirectory(atPath: catalog)) ?? [])
            .filter { $0.hasSuffix("-cc.json") || $0.hasSuffix("-ccd.json") }
            .map { "\(catalog)/\($0)" }
            .sorted { IslandPaths.modified($0) ?? .distantPast < IslandPaths.modified($1) ?? .distantPast }
        for list in lists {
            let config = (object(list)["catalog"] as? [String: Any])?["config"] as? [String: Any]
            for model in config?["models"] as? [[String: Any]] ?? [] {
                guard let id = model["id"] as? String, let size = (model["runtime"] as? [String: Any])?["max_input_tokens"] as? Int else { continue }
                models.sizes[id] = size
            }
        }
        let settings = object(settings)
        models.window = settings["autoCompactWindow"] as? Int
        for (id, setting) in settings["modelSettings"] as? [String: [String: Any]] ?? [:] {
            models.windows[id] = setting["autoCompactWindow"] as? Int
        }
        return models
    }

    /// What a transcript says, with what is known about the model filled in.
    func fill(_ use: ContextUse) -> ContextUse {
        var use = use
        use.size = use.model.flatMap { sizes[$0] }
        use.window = use.model.flatMap { windows[$0] } ?? window
        return use
    }
}
