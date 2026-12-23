import AppKit
import CoreServices
import Foundation

/// When something last changed in some folders, or in any folder inside them.
@MainActor
final class FolderWatch {
    private var streams: [String: FSEventStreamRef] = [:]
    private var changed: [String: Date] = [:]

    isolated deinit { streams.keys.forEach(stop) }

    /// Watches exactly these, from now on.
    func watch(_ paths: Set<String>) {
        for path in streams.keys where !paths.contains(path) { stop(path) }
        for path in paths where streams[path] == nil { start(path) }
    }

    func lastChange(in path: String) -> Date? { changed[path] }

    private func start(_ path: String) {
        // Until the first event, the folder's own date has to do.
        changed[path] = IslandPaths.modified(path)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { stream, info, _, _, _, _ in
            guard let info else { return }
            let watch = Unmanaged<FolderWatch>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated {
                guard let path = watch.streams.first(where: { $0.value == stream })?.key else { return }
                watch.changed[path] = Date()
            }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2, 0) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        streams[path] = stream
    }

    private func stop(_ path: String) {
        guard let stream = streams.removeValue(forKey: path) else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        changed[path] = nil
    }
}

/// Runs the user's own scripts now and then, and keeps what each last said.
@MainActor
final class ScriptRunner {
    /// One that takes longer is stopped, and has said nothing.
    nonisolated static let timeout: TimeInterval = 20

    private struct Run {
        var startedAt: Date
        var isRunning = true
        var answer: Bool?
    }

    private var runs: [String: Run] = [:]
    private let onAnswer: @MainActor @Sendable () -> Void

    init(onAnswer: @escaping @MainActor @Sendable () -> Void) { self.onAnswer = onAnswer }

    /// What the script last said. Runs it again first if that is due, which does not wait.
    func answer(of path: String, every interval: TimeInterval, now: Date) -> Bool? {
        if let run = runs[path], run.isRunning || (0..<interval).contains(now.timeIntervalSince(run.startedAt)) { return run.answer }
        runs[path] = Run(startedAt: now, answer: runs[path]?.answer)
        Task { [weak self] in
            let answer = await Self.run(path)
            guard let self else { return }
            let isNews = runs[path]?.answer != answer
            runs[path]?.isRunning = false
            runs[path]?.answer = answer
            if isNews { onAnswer() }
        }
        return runs[path]?.answer
    }

    /// Forgets the ones nothing asks about any more.
    func keep(_ paths: Set<String>) { runs = runs.filter { paths.contains($0.key) } }

    /// `on` or `off`, the first thing it prints. Nil for anything else, or if it fails.
    nonisolated static func run(_ path: String, timeout: TimeInterval = timeout) async -> Bool? {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("agent-island-script-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        // A file, not a pipe: something the script leaves running could hold a pipe open.
        guard FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: output) else { return nil }
        let process = process(for: path)
        (process.standardOutput, process.standardError, process.standardInput) = (handle, FileHandle.nullDevice, FileHandle.nullDevice)
        let status: Int32? = await withCheckedContinuation { done in
            process.terminationHandler = { done.resume(returning: $0.terminationReason == .exit ? $0.terminationStatus : nil) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                return done.resume(returning: nil)
            }
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if process.isRunning { kill(pid, SIGKILL) } }
        }
        try? handle.close()
        guard status == 0, let reader = try? FileHandle(forReadingFrom: output), let start = try? reader.read(upToCount: 256) else { return nil }
        return answer(in: String(decoding: start, as: UTF8.self))
    }

    /// Runs a script and leaves it to it.
    static func start(_ path: String, environment: [String: String]) {
        let process = process(for: path)
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        (process.standardOutput, process.standardError, process.standardInput) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        try? process.run()
    }

    private nonisolated static func process(for path: String) -> Process {
        let process = Process(), runner: String?
        switch (path as NSString).pathExtension.lowercased() {
        case "scpt", "scptd", "applescript": runner = "/usr/bin/osascript"
        default: runner = FileManager.default.isExecutableFile(atPath: path) ? nil : "/bin/bash"
        }
        process.executableURL = URL(fileURLWithPath: runner ?? path)
        process.arguments = runner == nil ? [] : [path]
        return process
    }

    nonisolated static func answer(in output: String) -> Bool? {
        switch output.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "on": true
        case "off": false
        default: nil
        }
    }
}

/// Named flags that scripts and other tools switch on and off.
struct Signals: Equatable, Sendable {
    /// Plenty for anyone, and a cap on a script gone wrong.
    private static let most = 100
    /// The ones that are on, and since when. Saying so again counts as new.
    private(set) var on: [String: Date] = [:]

    mutating func set(_ name: String, _ isOn: Bool, at now: Date) {
        guard isOn else { return on[Self.key(name)] = nil }
        guard on.count < Self.most || on[Self.key(name)] != nil else { return }
        on[Self.key(name)] = now
    }

    /// Whether it is on, and was last said to be within `limit`. Zero is no limit.
    func isOn(_ name: String, within limit: TimeInterval, at now: Date) -> Bool {
        guard let since = on[Self.key(name)] else { return false }
        return limit == 0 || now.timeIntervalSince(since) < limit
    }

    private static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespaces).lowercased() }
}
