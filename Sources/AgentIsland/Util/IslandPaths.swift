import Foundation

/// Standard locations, in one place.
enum IslandPaths {
    private static let home = NSHomeDirectory()

    static let claudeSessions = home + "/.claude/sessions"
    static let claudeProjects = home + "/.claude/projects"
    static let claudeSettings = home + "/.claude/settings.json"
    /// Where Claude Code keeps its list of models, and what it last heard about the plan.
    static let claudeModels = home + "/.claude/cache/model-catalog"
    static let claudeState = home + "/.claude.json"

    /// The Claude app's own settings.
    static let claudeDesktopConfig = NSSearchPathForDirectoriesInDomains(.applicationSupportDirectory, .userDomainMask, true)[0]
        + "/Claude/claude_desktop_config.json"

    static let codexDirectory: String = {
        let override = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? ""
        return override.isEmpty ? home + "/.codex" : override
    }()
    static let codexSessions = codexDirectory + "/sessions"
    static let codexHooks = codexDirectory + "/hooks/hooks.json"
    static let codexPets = codexDirectory + "/pets"

    static let supportDirectory = library(.applicationSupportDirectory)
    static let cacheDirectory = library(.cachesDirectory)
    static let socketPath = supportDirectory + "/island.sock"
    static let awakeHistory = supportDirectory + "/awake-history.json"

    static let claudeApp = "/Applications/Claude.app"
    static let codexApp = "/Applications/ChatGPT.app"
    /// Where the Codex app keeps its pets. They moved out of `app.asar` in late 2026.
    static let codexArchives = ["webview", "app"].map { codexApp + "/Contents/Resources/\($0).asar" }

    private static func library(_ directory: FileManager.SearchPathDirectory) -> String {
        NSSearchPathForDirectoriesInDomains(directory, .userDomainMask, true)[0] + "/AgentIsland"
    }

    static func ensureDirectory(_ path: String) {
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    /// The one true path of a file, so that it is not taken for two when a folder above
    /// it is a symlink.
    static func resolved(_ path: String) -> String { (path as NSString).resolvingSymlinksInPath }

    static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
