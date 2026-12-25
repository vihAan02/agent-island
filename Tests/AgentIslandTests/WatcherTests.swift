import Foundation
import Testing

@testable import AgentIsland

@Suite("Following files")
struct WatcherTests {
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [AgentEvent] = []
        func add(_ events: [AgentEvent]) { lock.withLock { all += events } }
        var count: Int { lock.withLock { all.count } }
        /// How many sessions each list had.
        var lists: [Int] { lock.withLock { all.compactMap { if case .claudeRegistry(let entries) = $0 { entries.count } else { nil } } } }
    }

    @Test("A transcript named before it exists is followed once it does")
    func lateTranscript() async throws {
        let folder = NSTemporaryDirectory() + "late-\(UUID().uuidString)", path = folder + "/late.jsonl"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let lines = Lines()
        // Not the real list: long chats at work on this Mac would be read first.
        let watcher = ClaudeWatcher(list: folder) { events in
            lines.add(events.filter { if case .claudeTranscript("late", _, _) = $0 { true } else { false } })
        }
        watcher.heard(HookEvent(kind: .claude, name: .sessionStart, sessionID: "late", transcriptPath: path))
        try await Task.sleep(for: .milliseconds(200))
        try Data(#"{"type":"user","timestamp":"2026-12-22T00:00:00.000Z","message":{"content":"[Request interrupted by user]"}}\#n"#.utf8).write(to: URL(fileURLWithPath: path))
        for _ in 0..<40 where lines.count == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(lines.count > 0)
        withExtendedLifetime(watcher) {}
    }

    @Test("A transcript is let go of once its session is over, also one that never had a circle")
    func letsGo() async throws {
        let folder = NSTemporaryDirectory() + "over-\(UUID().uuidString)", path = folder + "/over.jsonl"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let line = Data(#"{"type":"user","timestamp":"2026-12-22T00:00:00.000Z","message":{"content":"[Request interrupted by user]"}}\#n"#.utf8)
        try line.write(to: URL(fileURLWithPath: path))
        func hook(_ name: HookEvent.Name) -> HookEvent { HookEvent(kind: .claude, name: name, sessionID: "over", transcriptPath: path) }
        func open() -> Int { (0..<getdtablesize()).count { file in
            var place = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            return fcntl(file, F_GETPATH, &place) == 0 && String(decoding: place.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self).hasSuffix("/over.jsonl")
        } }
        let watcher = ClaudeWatcher(list: folder) { _ in }
        watcher.heard(hook(.sessionStart))
        for _ in 0..<40 where open() == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(open() == 1)
        watcher.heard(hook(.sessionEnd))
        for _ in 0..<40 where open() > 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(open() == 0)
        // The hook that says it is over can also be the first one to name it.
        watcher.heard(hook(.sessionEnd))
        try await Task.sleep(for: .milliseconds(300))
        #expect(open() == 0)
        withExtendedLifetime(watcher) {}
    }

    @Test("A list that cannot be read for a moment does not mean that everyone has left")
    func unreadableList() async throws {
        let folder = NSTemporaryDirectory() + "list-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer {
            chmod(folder, 0o700)
            try? FileManager.default.removeItem(atPath: folder)
        }
        func write(_ session: String) throws {
            try Data(#"{"pid":\#(getpid()),"sessionId":"\#(session)","cwd":"/tmp","status":"idle"}"#.utf8).write(to: URL(fileURLWithPath: folder + "/\(session).json"))
        }
        try write("one")
        let news = Lines()
        let watcher = ClaudeWatcher(list: folder) { news.add($0) }
        for _ in 0..<40 where news.lists.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(news.lists == [1])
        chmod(folder, 0)
        try await Task.sleep(for: .milliseconds(500))
        #expect(news.lists == [1])
        chmod(folder, 0o700)
        try write("two")
        for _ in 0..<40 where news.lists.count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(news.lists == [1, 2], "and it is read again after that")
        withExtendedLifetime(watcher) {}
    }

    @Test("One file is one file, whichever way it is reached")
    func resolvesSymlinks() throws {
        let folder = NSTemporaryDirectory() + "links-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try FileManager.default.createDirectory(atPath: folder + "/real", withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: folder + "/real/a"))
        try FileManager.default.createSymbolicLink(atPath: folder + "/link", withDestinationPath: folder + "/real")
        #expect(IslandPaths.resolved(folder + "/link/a") == IslandPaths.resolved(folder + "/real/a"))
    }
}
