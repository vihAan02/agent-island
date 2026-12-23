import Darwin
import Foundation

/// A hook that is waiting to hear back: a question or a plan Claude wants answered, or
/// a finished turn that can take the user's next message.
///
/// The connection stays open until the app answers, cancels, or lets it go. Closing it
/// without an answer lets the hook exit quietly, changing nothing.
final class HookReplyChannel: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32

    init(fd: Int32) { self.fd = fd }
    deinit { cancel() }

    var isOpen: Bool { lock.withLock { fd >= 0 } }

    /// Tells the hook the app will answer, so it keeps waiting.
    func hold() -> Bool { write(Data([HookReply.holdByte])) }

    /// Answers the hook and closes the connection. False if it had already gone.
    @discardableResult
    func send(_ reply: HookReply) -> Bool {
        defer { cancel() }
        return write(reply.wire)
    }

    /// Lets the hook go without an answer.
    func cancel() {
        lock.withLock {
            if fd >= 0 { close(fd) }
            fd = -1
        }
    }

    private func write(_ data: Data) -> Bool {
        lock.withLock {
            guard fd >= 0 else { return false }
            var rest = data[...]
            while !rest.isEmpty {
                let written = rest.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                guard written > 0 else { return false }
                rest = rest.dropFirst(written)
            }
            return true
        }
    }
}

/// Listens on a Unix socket for payloads forwarded by `agent-island-hook`.
///
/// One connection carries one hook payload. Most are closed at once, so the agent never
/// waits on this app. A payload that asks for a reply keeps its connection, handed over
/// as a `HookReplyChannel`.
final class HookSocketServer: @unchecked Sendable {
    struct StartError: Error, CustomStringConvertible {
        var description: String
        init(_ step: String) { description = "\(step) failed: \(String(cString: strerror(errno)))" }
    }

    /// A hook carries a tool's whole output, which can be an image or a long file. The
    /// helper stops at the same size, since half a payload could not be read anyway.
    private static let largestPayload = 64 << 20

    private let path: String
    private let onEvent: @Sendable (HookEvent, HookReplyChannel?) -> Void
    private let onLink: @Sendable (AwakeLink) -> Void
    private let queue = DispatchQueue(label: "island.hook", attributes: .concurrent)
    private var source: DispatchSourceRead?

    init(path: String = IslandPaths.socketPath, onLink: @escaping @Sendable (AwakeLink) -> Void = { _ in },
         onEvent: @escaping @Sendable (HookEvent, HookReplyChannel?) -> Void) {
        self.path = path
        self.onLink = onLink
        self.onEvent = onEvent
    }

    deinit { stop() }

    func start() throws {
        IslandPaths.ensureDirectory((path as NSString).deletingLastPathComponent)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError("socket()") }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let fits = withUnsafeMutableBytes(of: &address.sun_path) { strlcpy($0.baseAddress!, path, $0.count) < $0.count }
        if !fits { errno = ENAMETOOLONG }
        let isBound = fits && withUnsafeBytes(of: &address) {
            bind(fd, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) == 0
        }
        guard isBound, chmod(path, 0o600) == 0, listen(fd, 64) == 0 else {
            defer { close(fd) }
            throw StartError("listening at \(path)")
        }

        // Taking connections until there are none left must not wait for another one.
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .userInitiated))
        source.setEventHandler { [weak self] in
            while case let client = accept(fd, nil, nil), client >= 0 {
                guard let self else { return _ = close(client) }
                queue.async { self.read(from: client) }
            }
        }
        source.setCancelHandler { close(fd) }
        source.activate()
        self.source = source
    }

    func stop() {
        guard let source else { return }
        source.cancel()
        self.source = nil
        unlink(path)
    }

    private func read(from fd: Int32) {
        // A connection takes after its listener, and here waiting is the point.
        _ = fcntl(fd, F_SETFL, 0)
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        // A hook that gave up must not take the app down with SIGPIPE when it answers.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        // The helper half-closes once it has written, so this ends at its payload.
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count < Self.largestPayload, case let count = Darwin.read(fd, &buffer, buffer.count), count > 0 {
            data.append(contentsOf: buffer[..<count])
        }
        guard let event = HookEvent.decode(envelope: data) else {
            close(fd)
            if let link = AwakeLink(envelope: data) { onLink(link) }
            return
        }
        let channel = HookReplyChannel(fd: fd)
        if event.wantsReply, channel.hold() { return onEvent(event, channel) }
        channel.cancel()
        onEvent(event, nil)
    }
}
