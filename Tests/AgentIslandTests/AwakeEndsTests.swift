import Foundation
import Testing

@testable import AgentIsland

/// What a timer can wait for besides the clock.
@Suite("Waiting for something to end")
struct AwakeEndsTests {
    @Test("Finds a program by its name, and notices it ending")
    func process() throws {
        // A copy under a name nothing else on this Mac has.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = "awake-\(UUID().uuidString.prefix(8))", program = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: program)
        // macOS can stop a copy of one of its own programs, unless it is signed afresh.
        let sign = try Process.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["--force", "--sign", "-", program.path])
        sign.waitUntilExit()
        #expect(!AwakeEnds.isRunning(process: name))
        let process = Process()
        process.executableURL = program
        process.arguments = ["30"]
        try process.run()
        #expect(AwakeEnds.isRunning(process: name) && AwakeEnds.isRunning(process: name.uppercased()))
        #expect(AwakeEnds.isRunning(process: " \(name) "), "however it was typed")
        #expect(!AwakeEnds.isRunning(process: String(name.dropLast())), "the whole name, not part of it")
        process.terminate()
        process.waitUntilExit()
        #expect(!AwakeEnds.isRunning(process: name))
    }

    @Test("A partial file counts until it is renamed, or has stood still for ten minutes")
    func download() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date()
        func file(_ name: String, changed ago: TimeInterval) throws -> String {
            let path = folder.appendingPathComponent(name).path
            try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: URL(fileURLWithPath: path))
            try FileManager.default.setAttributes([.modificationDate: now - ago], ofItemAtPath: path)
            return path
        }
        let partial = try file("film.mkv.crdownload", changed: 300)
        #expect(AwakeEnds.Download.isGoing(partial, now: now))
        #expect(!AwakeEnds.Download.isGoing(partial, now: now + 301))
        try FileManager.default.removeItem(atPath: partial)
        #expect(!AwakeEnds.Download.isGoing(partial, now: now), "browsers rename it once it is complete")

        // Written under its own name, as curl does.
        let plain = try file("film.mkv", changed: 30)
        #expect(AwakeEnds.Download.isGoing(plain, now: now) && !AwakeEnds.Download.isGoing(plain, now: now + 31))

        // Safari's is a folder that itself stays the same.
        let inside = try file("film.download/film.mkv", changed: 5)
        let package = (inside as NSString).deletingLastPathComponent
        try FileManager.default.setAttributes([.modificationDate: now - 5000], ofItemAtPath: package)
        #expect(AwakeEnds.Download.isGoing(package, now: now))
    }

    @Test("A time of day is today's if that is still to come, and otherwise tomorrow's")
    func clock() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Toronto"))
        func date(_ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
        }
        let picked = try date(1, 18, 30)
        #expect(try AwakeEnds.next(picked, after: date(23, 9, 0), calendar: calendar) == date(23, 18, 30))
        #expect(try AwakeEnds.next(picked, after: date(23, 18, 30), calendar: calendar) == date(24, 18, 30))
    }
}

/// Switching timers on and off, and what is told of them.
@Suite("Timers")
@MainActor
struct AwakeTimerTests {
    @Test("Shows the time left, to the minute, and says when that changes")
    func timeLeft() {
        let awake = AwakeController(), now = Date()
        for (seconds, text) in [(90 * 60.0, "1:30"), (5400 - 1, "1:30"), (3600, "1:00"), (3540, "59m"), (61, "2m"), (60, "1m")] {
            awake.turnOn(.date(now + seconds), now: now)
            _ = awake.tellTimeLeft(true, now: now)
            #expect(awake.timeLeft == text, "\(seconds) seconds")
        }
        awake.turnOn(.date(now + 150), now: now)
        #expect(awake.tellTimeLeft(true, now: now) == now + 30)
        #expect(awake.tellTimeLeft(false, now: now) == nil && awake.timeLeft == nil)
        awake.turnOn(.never, now: now)
        #expect(awake.tellTimeLeft(true, now: now) == nil && awake.timeLeft == nil, "nothing to count down")
    }

    @Test("More time, and one timer at a time")
    func extend() {
        let awake = AwakeController(), now = Date()
        awake.turnOn(.agent(id: "claude:a"), title: "A", now: now)
        awake.turnOn(.date(now + 60), now: now)
        awake.extendTimer(by: 1800)
        #expect(awake.timer?.end == .date(now + 1860))
        awake.turnOn(.process(name: "ffmpeg"), now: now)
        #expect(awake.sessions.count == 2 && awake.timer?.end == .process(name: "ffmpeg"))
        awake.extendTimer(by: 1800)
        #expect(awake.timer?.end == .process(name: "ffmpeg"), "there is no time to add to")
    }
}
