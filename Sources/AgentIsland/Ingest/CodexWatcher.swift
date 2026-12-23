import Foundation
import SQLite3

/// Follows Codex rollout files, which are the live transcript of every thread.
///
/// Codex's own thread database says which threads are in use, however old, and what
/// they are called. Only root threads get a circle: a subagent's rollout names its
/// parent, and is skipped the same way Claude subagents roll up into theirs.
final class CodexWatcher: @unchecked Sendable {
    /// A rollout touched this recently is worth following, and is replayed on startup
    /// so a turn already in flight shows up straight away.
    private static let recent: TimeInterval = 30 * 60

    private let queue = DispatchQueue(label: "island.codex", qos: .utility)
    private let emit: @Sendable ([AgentEvent]) -> Void
    private var folder: DirectoryWatcher?
    private var timer: DispatchSourceTimer?
    private var follower: FileFollower!
    /// Every rollout seen so far, by path. Nil for ones to leave alone.
    private var parsers: [String: CodexRolloutParser?] = [:]
    private var titles: [String: String] = [:]
    /// Codex writes to its database whenever a thread does anything.
    private var database: DispatchSourceFileSystemObject?
    private var isScanQueued = false

    init(emit: @escaping @Sendable ([AgentEvent]) -> Void) {
        self.emit = emit
        follower = FileFollower(queue: queue) { [weak self] path, lines in
            guard let self, var parser = parsers[path] ?? nil else { return }
            let events = lines.flatMap { parser.events(for: $0) }
            parsers[path] = parser
            emit(events.map(AgentEvent.codex))
        }
        queue.async { [weak self] in
            guard let self else { return }
            folder = DirectoryWatcher(IslandPaths.codexSessions, queue: queue) { [weak self] in self?.scanSoon() }
            timer = queue.occasionally { [weak self] in self?.scan() }
            scan()
        }
    }

    deinit {
        timer?.cancel()
        database?.cancel()
    }

    private func scanSoon() {
        guard !isScanQueued else { return }
        isScanQueued = true
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.scan() }
    }

    private func scan() {
        isScanQueued = false
        let state = CodexThreads.newestDatabase(in: IslandPaths.codexDirectory)
        if database == nil, let state {
            database = FileFollower.watch(state + "-wal", queue: queue) { [weak self] gone in
                if gone { self?.database = nil }
                self?.scanSoon()
            }
        }

        let since = Date().addingTimeInterval(-Self.recent)
        let threads = state.map { CodexThreads.active(in: $0, since: since) } ?? [:]
        for path in Set(threads.keys).union(recentFiles(since: since)) {
            if parsers[path] == nil {
                // The first line says whose thread this is. A long rollout is only read
                // from near its end, so that line is read on its own.
                var parser = CodexRolloutParser(fallbackThreadID: CodexRolloutParser.threadID(fromFileName: path))
                guard let first = FileTailer.firstLine(of: path) else { continue }
                let events = parser.events(for: first)
                parsers[path] = .some(parser.isSubagent || parser.threadID == nil ? nil : parser)
                emit(events.map(AgentEvent.codex))
            }
            guard let parser = parsers[path] ?? nil, let id = parser.threadID else { continue }
            if let thread = threads[path], let title = thread.title, titles[path] != title {
                titles[path] = title
                emit([.codex(CodexEvent(threadID: id, kind: .discovered(cwd: thread.cwd, title: title), at: thread.updatedAt))])
            }
            follower.follow(path)
        }
        for path in parsers.keys where follower.isFollowing(path) && (IslandPaths.modified(path) ?? .distantPast) < since {
            follower.unfollow(path)
        }
    }

    /// New rollouts land in today's `YYYY/MM/DD` folder. This finds them even when the
    /// database cannot be read.
    private func recentFiles(since: Date) -> [String] {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy/MM/dd"
        return Set([Date(), since].map(day.string)).flatMap { day in
            let directory = IslandPaths.resolved("\(IslandPaths.codexSessions)/\(day)")
            return ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
                .filter { $0.hasPrefix("rollout-") && $0.hasSuffix(".jsonl") }
                .map { "\(directory)/\($0)" }
                .filter { IslandPaths.modified($0) ?? .distantPast > since }
        }
    }
}

/// Read-only lookups in Codex's local thread database.
enum CodexThreads {
    struct Thread {
        var title: String?
        var cwd: String
        var updatedAt: Date
    }

    /// `state_5.sqlite`, `state_6.sqlite`, and so on: the most recently written one.
    static func newestDatabase(in directory: String) -> String? {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
            .filter { $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }
            .map { "\(directory)/\($0)" }
            .max { IslandPaths.modified($0) ?? .distantPast < IslandPaths.modified($1) ?? .distantPast }
    }

    /// Threads used since a given moment, by the path of their rollout.
    static func active(in database: String, since: Date) -> [String: Thread] {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(database, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [:] }
        sqlite3_busy_timeout(handle, 200)

        let sql = """
            SELECT rollout_path, COALESCE(NULLIF(name, ''), NULLIF(title, ''), first_user_message), cwd, updated_at
            FROM threads WHERE updated_at > ?
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        sqlite3_bind_int64(statement, 1, Int64(since.timeIntervalSince1970))

        func text(_ column: Int32) -> String { sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "" }
        var threads: [String: Thread] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let title = ActivityItem.clip(text(1), 60)
            threads[IslandPaths.resolved(text(0))] = Thread(title: title.isEmpty ? nil : title, cwd: text(2),
                                      updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3)))
        }
        return threads
    }
}
