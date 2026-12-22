import Foundation

/// Calls back on a queue whenever a file under a folder is created, removed, or
/// closed after writing.
final class DirectoryWatcher {
    private let onChange: () -> Void
    private var stream: FSEventStreamRef?

    init(_ path: String, queue: DispatchQueue, onChange: @escaping () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        stream = FSEventStreamCreate(
            nil,
            { _, info, _, _, _, _ in Unmanaged<DirectoryWatcher>.fromOpaque(info!).takeUnretainedValue().onChange() },
            &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.08,
            UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        )
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

/// Hands over whole lines as they are added to the files it follows.
///
/// FSEvents stays quiet while a writer keeps its file open, which both agents do, so
/// each file gets a kernel event source of its own. Everything runs on `queue`.
final class FileFollower: @unchecked Sendable {
    private let queue: DispatchQueue
    private let onLines: (String, [Data]) -> Void
    private var tailer = FileTailer()
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var pending: Set<String> = []

    init(queue: DispatchQueue, onLines: @escaping (String, [Data]) -> Void) {
        self.queue = queue
        self.onLines = onLines
    }

    deinit { sources.values.forEach { $0.cancel() } }

    func isFollowing(_ path: String) -> Bool { sources[path] != nil }

    /// Starts following a file, picking up where it left off if it was followed before.
    func follow(_ path: String, fromStart: Bool = true) {
        guard sources[path] == nil else { return }
        sources[path] = Self.watch(path, queue: queue) { [weak self] gone in
            if gone { self?.unfollow(path) } else { self?.readSoon(path) }
        }
        if sources[path] != nil { read(path, fromStart: fromStart) }
    }

    func unfollow(_ path: String) {
        sources.removeValue(forKey: path)?.cancel()
    }

    /// Appends come in bursts, so they are read a tenth of a second at a time.
    private func readSoon(_ path: String) {
        guard pending.insert(path).inserted else { return }
        queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.pending.remove(path)
            self?.read(path)
        }
    }

    private func read(_ path: String, fromStart: Bool = true) {
        let lines = tailer.newLines(at: path, readFromStart: fromStart)
        if !lines.isEmpty { onLines(path, lines) }
    }

    /// Calls back on every write to one file, and with true once it is moved or deleted.
    static func watch(_ path: String, queue: DispatchQueue, onEvent: @escaping (_ gone: Bool) -> Void) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue)
        source.setEventHandler { [weak source] in onEvent(source?.data.isDisjoint(with: [.delete, .rename]) == false) }
        source.setCancelHandler { close(fd) }
        source.activate()
        return source
    }
}

extension DispatchQueue {
    /// A safety net under the file events: runs `work` twice a minute, whenever suits
    /// the system.
    func occasionally(_ work: @escaping () -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: self)
        timer.schedule(deadline: .now() + 30, repeating: 30, leeway: .seconds(10))
        timer.setEventHandler(handler: work)
        timer.activate()
        return timer
    }
}
