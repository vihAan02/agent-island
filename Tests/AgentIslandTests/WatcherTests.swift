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
        watcher.hookNamed(path, session: "late")
        try await Task.sleep(for: .milliseconds(200))
        try Data(#"{"type":"user","timestamp":"2026-12-22T00:00:00.000Z","message":{"content":"[Request interrupted by user]"}}\#n"#.utf8).write(to: URL(fileURLWithPath: path))
        for _ in 0..<40 where lines.count == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(lines.count > 0)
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
