import AppKit

/// Whether the thing a session is waiting for is still going on: an app, a process, or a
/// file being downloaded.
enum AwakeEnds {
    /// How long a session outlives its app or file, in case the app is only relaunching.
    static let settle: TimeInterval = 10
    /// How often to look. Nothing announces a process or a download ending.
    static let interval: TimeInterval = 5

    /// Nil for the ends that are not about something running.
    @MainActor
    static func isGoing(_ end: AwakeSession.End, now: Date = Date()) -> Bool? {
        switch end {
        case .agent, .agents, .date, .never, .trigger: nil
        case .app(let id, _): !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
        case .process(let name): isRunning(process: name)
        case .download(let path): Download.isGoing(path, now: now)
        }
    }

    /// The next time the clock shows the hour and minute of `time`.
    static func next(_ time: Date, after now: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: calendar.dateComponents([.hour, .minute], from: time), matchingPolicy: .nextTime)
    }

    /// Matches a process by the name of its program, as Activity Monitor shows it.
    static func isRunning(process typed: String) -> Bool {
        let name = typed.trimmingCharacters(in: .whitespaces)
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return pids.prefix(Int(max(0, count))).contains { pid in
            guard pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
            let path = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            return (path as NSString).lastPathComponent.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    enum Download {
        /// What browsers and download managers call a file until it is complete.
        private static let partial: Set<String> = ["download", "crdownload", "part", "partial", "opdownload", "aria2"]
        /// A partial file nothing has been added to for this long was given up on.
        static let stalled: TimeInterval = 600
        /// Any other file has arrived once it has not changed for this long.
        static let quiet: TimeInterval = 60

        static func isGoing(_ path: String, now: Date) -> Bool {
            // Finished downloads are renamed, which takes the partial file away.
            guard let changed = lastChange(path) else { return false }
            let isPartial = partial.contains((path as NSString).pathExtension.lowercased())
            return now.timeIntervalSince(changed) < (isPartial ? stalled : quiet)
        }

        /// Safari's `.download` is a folder, with the file growing inside it.
        private static func lastChange(_ path: String) -> Date? {
            guard let own = IslandPaths.modified(path) else { return nil }
            let inside = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            return inside.compactMap { IslandPaths.modified(path + "/" + $0) }.reduce(own, max)
        }
    }
}
