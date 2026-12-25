import Foundation

/// A Claude usage limit that stopped a session, as its transcript tells it.
struct UsageLimit: Codable, Equatable, Sendable {
    /// As Claude names it: `five_hour`, `seven_day`, ...
    var kind: String
    var resetsAt: Date
    var hitAt: Date

    /// Reads the line Claude writes when a limit stops a turn.
    init?(transcriptLine line: [String: Any], at: Date?) {
        guard line["error"] as? String == "rate_limit", let at,
              let limits = line["quotaLimits"] as? [String: Any],
              let resetsAt = (limits["resetsAt"] as? NSNumber)?.doubleValue else { return nil }
        self.init(kind: limits["rateLimitType"] as? String ?? "", resetsAt: Date(timeIntervalSince1970: resetsAt), hitAt: at)
    }

    init(kind: String, resetsAt: Date, hitAt: Date) {
        (self.kind, self.resetsAt, self.hitAt) = (kind, resetsAt, hitAt)
    }
}

/// Whether Claude carries on by itself once a usage limit resets. This only ever reads
/// Claude's own settings, and anything it cannot make sense of counts as no.
@MainActor
final class AutoContinue {
    private let desktop: SettingsFile, terminal: SettingsFile

    init(desktop: String = IslandPaths.claudeDesktopConfig, terminal: String = IslandPaths.claudeSettings) {
        (self.desktop, self.terminal) = (SettingsFile(path: desktop), SettingsFile(path: terminal))
    }

    /// The Claude app has the choice per account, and notes each chat that it will carry on.
    var isOnInApp: Bool { appSettings("autoResumeRateLimitOptIn.").contains { $0 as? Bool == true } }
    var isOnInTerminal: Bool { terminal.contents["autoContinueAtUsageLimit"] as? Bool == true }

    /// `chat` is the Claude app's id for the session, or nil for one in a terminal.
    func isOn(forChat chat: String?, limit: UsageLimit) -> Bool {
        guard let chat else { return isOnInTerminal && limit.kind == "five_hour" }
        let notes = appSettings("autoResumeRateLimit.").compactMap { ($0 as? [String: Any])?[chat] as? [String: Any] }
        for note in notes {
            guard let resetsAt = (note["resetsAt"] as? NSNumber)?.doubleValue,
                  abs(resetsAt - limit.resetsAt.timeIntervalSince1970) < 120 else { continue }
            return note["optedIn"] as? Bool == true
        }
        return isOnInApp && limit.kind == "five_hour"
    }

    private func appSettings(_ prefix: String) -> [Any] {
        let preferences = (desktop.contents["preferences"] as? [String: Any])?["epitaxyPrefs"] as? [String: Any] ?? [:]
        return preferences.filter { $0.key.hasPrefix(prefix) }.map(\.value)
    }

    /// A JSON file, read again only once it has changed.
    private final class SettingsFile {
        private let path: String
        private var readAt: Date?
        private var cached: [String: Any] = [:]

        init(path: String) { self.path = path }

        var contents: [String: Any] {
            let modified = IslandPaths.modified(path)
            if modified == nil || modified != readAt {
                readAt = modified
                cached = FileManager.default.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            }
            return cached
        }
    }
}
