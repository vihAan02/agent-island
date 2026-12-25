import Foundation
import Synchronization
import Testing

@testable import AgentIsland

/// The app's link to the lid helper, against the real helper on a pretend Mac.
@Suite("Lid helper link")
struct PowerLinkTests {
    /// The helper, run with `--dry-run`: it writes down what it would have done.
    private final class Helper {
        let folder = "/tmp/island-power-\(UUID().uuidString.prefix(8))"
        private var process = Process()

        init() throws {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try start()
        }

        func start() throws {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            process = Process()
            process.executableURL = root.appendingPathComponent(".build/debug/agent-island-power")
            process.arguments = ["serve", "--dry-run", folder]
            process.standardOutput = FileHandle.nullDevice
            try process.run()
        }

        func crash() {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }

        var isHolding: Bool { FileManager.default.fileExists(atPath: folder + "/sleep-disabled") }

        func waits(_ seconds: Double, for condition: () -> Bool) async -> Bool {
            let end = Date() + seconds
            while Date() < end {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return condition()
        }

        deinit {
            process.terminate()
            try? FileManager.default.removeItem(atPath: folder)
        }
    }

    private final class States: Sendable {
        let all = Mutex<[PowerHelperLink.State]>([])
        var last: PowerHelperLink.State? { all.withLock { $0.last } }
    }

    private func link(to helper: Helper, pulse: DispatchQueue = DispatchQueue(label: "pulse")) async -> (PowerHelperLink, States) {
        let states = States()
        _ = await helper.waits(3) { FileManager.default.fileExists(atPath: helper.folder + "/sock") }
        return (PowerHelperLink(path: helper.folder + "/sock", pulse: pulse) { state in states.all.withLock { $0.append(state) } }, states)
    }

    @Test("Holds the lid, and lets go of it")
    func holds() async throws {
        let helper = try Helper()
        let (link, states) = await link(to: helper)
        link.setHolding(true)
        #expect(await helper.waits(3) { helper.isHolding && states.last == .holding })
        link.setHolding(false)
        #expect(await helper.waits(3) { !helper.isHolding && states.last == .off })
    }

    @Test("Has the Mac woken, says when that is settled, and takes it back")
    func wake() async throws {
        let helper = try Helper()
        _ = await helper.waits(3) { FileManager.default.fileExists(atPath: helper.folder + "/sock") }
        let wakes = Mutex<[Date?]>([])
        let link = PowerHelperLink(path: helper.folder + "/sock", onWakeSet: { date in wakes.withLock { $0.append(date) } }) { _ in }
        let soon = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 3600).rounded())
        link.setWake(soon)
        #expect(await helper.waits(3) { wakes.withLock { $0 } == [soon] })
        link.setWake(Date() + 3)
        #expect(await helper.waits(3) { wakes.withLock { $0 } == [soon, nil] }, "too near, so the helper says no")
        link.setWake(soon)
        #expect(await helper.waits(3) { wakes.withLock { $0 } == [soon, nil, soon] })
        link.cancelWake()
        #expect(wakes.withLock { $0 } == [soon, nil, soon, nil])
    }

    @Test("Has let go by the time the Mac is told to sleep")
    func letsGoFirst() async throws {
        let helper = try Helper()
        let (link, states) = await link(to: helper)
        link.setHolding(true)
        #expect(await helper.waits(3) { helper.isHolding && states.last == .holding })
        let held = Mutex<Bool?>(nil)
        link.setHolding(false)
        link.afterwards { [folder = helper.folder] in held.withLock { $0 = FileManager.default.fileExists(atPath: folder + "/sleep-disabled") } }
        #expect(await helper.waits(3) { held.withLock { $0 } != nil })
        #expect(held.withLock { $0 } == false)
    }

    @Test("Says so when the helper is not there")
    func missing() async throws {
        let states = States()
        let link = PowerHelperLink(path: "/tmp/no-such-helper.sock", pulse: DispatchQueue(label: "pulse")) { state in states.all.withLock { $0.append(state) } }
        link.setHolding(true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(states.last == .failed("The lid helper is not answering."))
        link.setHolding(false)
    }

    /// These wait out the real time limits. Run them with SLOW_TESTS=1.
    @Test("Gets its hold back when the helper crashes", .enabled(if: ProcessInfo.processInfo.environment["SLOW_TESTS"] != nil))
    func helperCrash() async throws {
        let helper = try Helper()
        let (link, states) = await link(to: helper)
        link.setHolding(true)
        #expect(await helper.waits(3) { states.last == .holding })
        helper.crash()
        try helper.start()
        #expect(await helper.waits(12) { states.last != .holding })
        #expect(await helper.waits(12) { helper.isHolding && states.last == .holding })
        link.setHolding(false)
        #expect(await helper.waits(3) { !helper.isHolding })
    }

    @Test("An app that hangs loses its hold", .enabled(if: ProcessInfo.processInfo.environment["SLOW_TESTS"] != nil))
    func hang() async throws {
        let helper = try Helper()
        let main = DispatchQueue(label: "stand-in for the main thread")
        let (link, states) = await link(to: helper, pulse: main)
        link.setHolding(true)
        try await Task.sleep(for: .seconds(6))
        #expect(helper.isHolding && states.last == .holding)
        main.suspend()
        #expect(await helper.waits(25) { !helper.isHolding })
        main.resume()
        #expect(await helper.waits(8) { helper.isHolding }, "and gets it back when it comes round")
        link.setHolding(false)
        #expect(await helper.waits(3) { !helper.isHolding })
    }
}
