import Foundation
import Synchronization
import Testing

@testable import AgentIsland

@Suite("While nobody is here")
struct AwayCareTests {
    private func step(_ want: AwayCare.Want, idle: TimeInterval, sinceMove: TimeInterval? = nil, inFront: String? = nil, isLocked: Bool = false,
                      isSaverOn: Bool = false) -> AwayCare.Step? {
        AwayCare.step(want, idle: idle, sinceMove: sinceMove, inFront: inFront, isLocked: isLocked, isSaverOn: isSaverOn)
    }

    @Test("Locks the screen once it is time, but not over an app that is left alone")
    func locks() {
        let want = AwayCare.Want(lockAfter: 300, exceptions: ["film"])
        #expect(step(want, idle: 299) == nil && step(want, idle: 300) == .lock && step(want, idle: 300, inFront: "other") == .lock)
        #expect(step(want, idle: 9000, inFront: "film") == nil)
        #expect(step(want, idle: 9000, isLocked: true) == nil, "once is enough")
        #expect(step(AwayCare.Want(), idle: 9000) == nil)
    }

    @Test("Moves the mouse every so often, only while nobody is here, and not on a locked screen")
    func moves() {
        let want = AwayCare.Want(moveEvery: 120)
        #expect(step(want, idle: 119) == nil && step(want, idle: 120) == .move)
        #expect(step(want, idle: 200, sinceMove: 80) == nil && step(want, idle: 240, sinceMove: 120) == .move)
        #expect(step(want, idle: 5, sinceMove: 500) == nil, "back at it")
        #expect(step(want, idle: 9000, isLocked: true) == nil)
        let both = AwayCare.Want(lockAfter: 300, moveEvery: 120, exceptions: ["film"])
        #expect(step(both, idle: 240, sinceMove: 120) == .move && step(both, idle: 300, sinceMove: 60) == .lock)
        #expect(step(both, idle: 360, sinceMove: 120, inFront: "film") == .move, "a film keeps the lock away, not the mouse")
    }

    @Test("Does not move the mouse under a closed lid or over the screen saver, and still locks the screen")
    func leavesTheScreenAlone() {
        let want = AwayCare.Want(lockAfter: 600, moveEvery: 120), dark = AwayCare.Want(lockAfter: 600, moveEvery: 120, isDark: true)
        #expect(step(want, idle: 120) == .move && step(want, idle: 120, isSaverOn: true) == nil && step(dark, idle: 120) == nil)
        #expect(step(want, idle: 600, isSaverOn: true) == .lock && step(dark, idle: 600) == .lock)
    }

    @Test("The app's own moves do not count as somebody coming back")
    func idle() {
        let now = Date(), move = Idle.Move(at: now - 60, idle: 120)
        #expect(Idle.time(sinceEvent: 42, after: nil, now: now) == 42)
        #expect(Idle.time(sinceEvent: 60, after: move, now: now) == 180, "the last thing to happen was the move")
        #expect(Idle.time(sinceEvent: 59.8, after: move, now: now) == 180, "give or take")
        #expect(Idle.time(sinceEvent: 10, after: move, now: now) == 10, "a real key since")
        #expect(Idle.time(sinceEvent: 200, after: move, now: now) == 200, "a move macOS did not count")
    }

    @Test("Still locks on time while it moves the mouse")
    func lockDespiteMoves() {
        let want = AwayCare.Want(lockAfter: 300, moveEvery: 60), start = Date()
        var lastEvent = start, move: Idle.Move?, moves = 0
        for second in stride(from: 0.0, through: 900, by: 15) {
            let now = start + second, idle = Idle.time(sinceEvent: now.timeIntervalSince(lastEvent), after: move, now: now)
            switch step(want, idle: idle, sinceMove: move.map { now.timeIntervalSince($0.at) }) {
            case .lock:
                #expect(second == 300 && moves == 4)
                return
            case .move: (lastEvent, move, moves) = (now, Idle.Move(at: now, idle: idle), moves + 1)
            case nil: break
            }
        }
        Issue.record("it never locked")
    }

    @Test("Writes to a drive, and leaves nothing behind")
    func drives() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(DriveKeeper.write(in: folder))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(!DriveKeeper.write(in: folder.appendingPathComponent("gone")))
        // A link put in its place must not lead the write somewhere else.
        let other = folder.appendingPathComponent("other")
        try Data("mine".utf8).write(to: other)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(DriveKeeper.file), withDestinationURL: other)
        #expect(!DriveKeeper.write(in: folder))
        #expect(try String(contentsOf: other, encoding: .utf8) == "mine")
    }

    @Test("Looks for a drive away from the main thread, and not again before it has an answer")
    @MainActor
    func slowDrive() async throws {
        let looks = Mutex<[Bool]>([])
        let keeper = DriveKeeper { _ in
            looks.withLock { $0.append(Thread.isMainThread) }
            Thread.sleep(forTimeInterval: 0.3)
            return nil
        }
        let now = Date()
        keeper.touch("a", now: now)
        for _ in 0..<100 where looks.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(20)) }
        keeper.touch("a", now: now + 60)
        try await Task.sleep(for: .milliseconds(100))
        #expect(looks.withLock { $0 } == [false], "it is still being looked for")
        for _ in 0..<100 where looks.withLock({ $0.count }) < 2 {
            try await Task.sleep(for: .milliseconds(20))
            keeper.touch("a", now: now + 60)
        }
        #expect(looks.withLock { $0 } == [false, false])
    }

    @Test("macOS still has the call that locks the screen")
    @MainActor
    func lockCall() { #expect(ScreenLock.call != nil) }
}
