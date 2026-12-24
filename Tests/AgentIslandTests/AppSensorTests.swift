import Foundation
import Synchronization
import Testing

@testable import AgentIsland

@Suite("Signals, scripts, and folders")
struct AppSensorTests {
    private static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func waits(_ seconds: Double = 5, until isSo: @MainActor () -> Bool) async -> Bool {
        let end = Date() + seconds
        while Date() < end {
            if await isSo() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await isSo()
    }

    @Test("A link says one thing, or nothing")
    func links() throws {
        func link(_ text: String) throws -> AwakeLink? { AwakeLink(try #require(URL(string: text))) }
        #expect(try link("agentisland://signal?name=build&state=on") == .signal(name: "build", isOn: true))
        #expect(try link("agentisland://signal?name=my%20build&state=OFF") == .signal(name: "my build", isOn: false))
        #expect(try link("AgentIsland://Signal?Name=build") == .signal(name: "build", isOn: true), "on, unless it says otherwise")
        for bad in ["agentisland://signal", "agentisland://signal?name=", "agentisland://signal?name=%20", "agentisland://signal?name=a&state=maybe",
                    "agentisland://signal?name=" + String(repeating: "a", count: 101), "agentisland://quit", "other://signal?name=build"] {
            #expect(try link(bad) == nil, "\(bad)")
        }
        #expect(try link("agentisland://start") == .start(minutes: nil) && link("agentisland://start?minutes=60") == .start(minutes: 60))
        #expect(try link("agentisland://start?session=abc") == .startUntilFinished(session: "abc") && link("agentisland://extend?minutes=30") == .extend(minutes: 30))
        #expect(try link("agentisland://end") == .end && link("agentisland://triggers?state=off") == .triggers(isOn: false))
        for bad in ["start?minutes=", "start?minutes=0", "start?minutes=-5", "start?minutes=soon", "start?minutes=10081", "extend", "extend?minutes=x", "triggers", "triggers?state=x"] {
            #expect(try link("agentisland://" + bad) == nil, "\(bad)")
        }
        let sent = Data(#"{"agent":"link","reply":false,"env":{},"payload":{"url":"agentisland://signal?name=build&state=off"}}"#.utf8)
        #expect(AwakeLink(envelope: sent) == .signal(name: "build", isOn: false))
        #expect(HookEvent.decode(envelope: sent) == nil, "and it is no hook")
        #expect(AwakeLink(envelope: Data(#"{"agent":"claude","payload":{"url":"agentisland://signal?name=build"}}"#.utf8)) == nil)
    }

    @Test("A signal stays on until told otherwise, or until it is too old")
    func signals() {
        var signals = Signals()
        let now = Date()
        #expect(!signals.isOn("build", within: 0, at: now))
        signals.set(" Build ", true, at: now)
        #expect(signals.isOn("build", within: 0, at: now + 1e6) && signals.isOn("build", within: 60, at: now + 59) && !signals.isOn("build", within: 60, at: now + 60))
        signals.set("build", true, at: now + 50)
        #expect(signals.isOn("build", within: 60, at: now + 100), "said again")
        signals.set("BUILD", false, at: now + 101)
        #expect(!signals.isOn("build", within: 0, at: now + 101))
        for number in 0..<500 { signals.set("s\(number)", true, at: now + Double(number)) }
        #expect(signals.on.count == 100 && signals.isOn("s499", within: 0, at: now + 500) && !signals.isOn("s399", within: 0, at: now + 500))
        signals.set("s400", true, at: now + 500)
        signals.set("new", true, at: now + 501)
        #expect(signals.on.count == 100 && signals.isOn("s400", within: 0, at: now + 501) && !signals.isOn("s401", within: 0, at: now + 501), "the oldest makes room")
    }

    @Test("Goes by the first line a script prints, and by nothing from one that fails or hangs")
    func scripts() async throws {
        #expect(ScriptRunner.answer(in: "on\n") == true && ScriptRunner.answer(in: " OFF \nmore") == false)
        #expect(ScriptRunner.answer(in: "") == nil && ScriptRunner.answer(in: "one") == nil)
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        func script(_ name: String, _ text: String, executable: Bool = true) throws -> String {
            let path = folder.appendingPathComponent(name).path
            try Data(text.utf8).write(to: URL(fileURLWithPath: path))
            if executable { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
            return path
        }
        #expect(await ScriptRunner.run(try script("on", "#!/bin/sh\necho on\n")) == true)
        #expect(await ScriptRunner.run(try script("plain", "echo off", executable: false)) == false, "run by bash")
        #expect(await ScriptRunner.run(try script("fails", "#!/bin/sh\necho on\nexit 3\n")) == nil)
        #expect(await ScriptRunner.run(folder.path + "/missing") == nil)
        let start = Date()
        #expect(await ScriptRunner.run(try script("hangs", "#!/bin/sh\necho on\nexec sleep 30\n"), timeout: 0.5) == nil)
        #expect(await ScriptRunner.run(try script("leaves", "#!/bin/sh\necho on\nsleep 20 &\n")) == true)
        // What the script waits for goes with it.
        let seconds = "30.\(UInt32.random(in: 100_000...999_999))"
        func isWaiting() -> Bool {
            let search = Process()
            (search.executableURL, search.arguments, search.standardOutput) = (URL(fileURLWithPath: "/usr/bin/pgrep"), ["-f", "sleep \(seconds)"], FileHandle.nullDevice)
            guard (try? search.run()) != nil else { return true }
            search.waitUntilExit()
            return search.terminationStatus == 0
        }
        async let answer = ScriptRunner.run(try script("waits", "#!/bin/sh\necho on\nsleep \(seconds)\necho more\n"), timeout: 1)
        #expect(await Self.waits(0.9) { isWaiting() })
        #expect(try await answer == nil)
        #expect(await Self.waits(2) { !isWaiting() })
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test("Runs a script no more often than asked, and says when the answer is new")
    @MainActor
    func scriptRunner() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("s").path, now = Date()
        try Data("echo x >> \(folder.path)/runs; echo on".utf8).write(to: URL(fileURLWithPath: path))
        func runs() -> Int { ((try? String(contentsOfFile: folder.path + "/runs", encoding: .utf8)) ?? "").count / 2 }
        var news = 0
        let runner = ScriptRunner { news += 1 }
        #expect(runner.answer(of: path, every: 30, now: now) == nil, "not back yet")
        #expect(await Self.waits { news == 1 })
        for second in 0..<30 { #expect(runner.answer(of: path, every: 30, now: now + Double(second)) == true) }
        #expect(runs() == 1)
        #expect(runner.answer(of: path, every: 30, now: now + 30) == true, "the last answer, meanwhile")
        #expect(await Self.waits { runs() == 2 })
        #expect(news == 1, "the same answer is not news")
    }

    @Test("Notices a change anywhere in a folder")
    @MainActor
    func folders() async throws {
        let folder = try Self.folder().resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let inner = folder.appendingPathComponent("a/b")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let old = Date(timeIntervalSinceNow: -9000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.path)
        let watch = FolderWatch()
        watch.watch([folder.path])
        #expect(abs(try #require(watch.lastChange(in: folder.path)).timeIntervalSince(old)) < 1, "before anything happens, its own date")
        try await Task.sleep(for: .milliseconds(300))
        try Data("x".utf8).write(to: inner.appendingPathComponent("file"))
        #expect(await Self.waits(8) { watch.lastChange(in: folder.path)!.timeIntervalSinceNow > -10 })
        watch.watch([])
        #expect(watch.lastChange(in: folder.path) == nil)
    }

    /// A render or a recording: macOS says nothing while its file is open.
    @Test("Notices a file that is written to and never closed", arguments: [true, false])
    @MainActor
    func openFile(isOpenBefore: Bool) async throws {
        let folder = try Self.folder().resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let inner = folder.appendingPathComponent("a"), file = inner.appendingPathComponent("render.mov")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        func open() throws -> FileHandle {
            FileManager.default.createFile(atPath: file.path, contents: nil)
            return try FileHandle(forWritingTo: file)
        }
        var handle = isOpenBefore ? try open() : nil
        let watch = FolderWatch()
        watch.watch([folder.path])
        // Past whatever macOS says about the file being made.
        try await Task.sleep(for: .milliseconds(300))
        if handle == nil { handle = try open() }
        try await Task.sleep(for: .seconds(3))
        for _ in 0..<2 {
            let before = Date()
            try await Task.sleep(for: .milliseconds(200))
            #expect(try #require(watch.lastChange(in: folder.path)) < before)
            try handle?.write(contentsOf: Data("frame".utf8))
            #expect(try #require(watch.lastChange(in: folder.path)) > before)
        }
        // A date in the future counts for nothing.
        try FileManager.default.setAttributes([.modificationDate: Date() + 9000], ofItemAtPath: file.path)
        #expect(try #require(watch.lastChange(in: folder.path)) <= Date())
        try handle?.close()
    }
}
