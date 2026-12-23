import Foundation

/// The other end of the socket, for `scripts/power-helper.sh` and for trying things out.
struct PowerClient {
    static let socketPath = "/var/run/com.agentisland.power.sock"

    private let fd: Int32

    /// Nil when the helper is not installed.
    init?(path: String = socketPath) {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutableBytes(of: &address.sun_path) { strlcpy($0.baseAddress!, path, $0.count) }
        let isConnected = withUnsafeBytes(of: &address) {
            connect(fd, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) == 0
        }
        guard isConnected else { close(fd); return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Sends one request and waits for its line back. Nil once the helper has gone.
    func ask(_ request: String) -> String? {
        let line = Array((request + "\n").utf8)
        guard write(fd, line, line.count) == line.count else { return nil }
        var reply: [UInt8] = [], byte: UInt8 = 0
        while read(fd, &byte, 1) == 1 {
            if byte == UInt8(ascii: "\n") { return String(decoding: reply, as: UTF8.self) }
            reply.append(byte)
        }
        return nil
    }

    /// Runs one command from the command line. Returns the exit code.
    static func run(_ arguments: [String], path: String = socketPath) -> Int32 {
        if arguments.first == "version" {
            print(PowerServer.version)
            return 0
        }
        guard let client = PowerClient(path: path) else {
            print("The power helper is not installed. Install it with scripts/power-helper.sh install")
            return 1
        }
        func say(_ reply: String?) -> Int32 {
            print("\(Date().formatted(date: .omitted, time: .standard))  \(reply ?? "the helper has gone")")
            fflush(stdout)
            return reply.map { $0.hasPrefix("error") ? 1 : 0 } ?? 1
        }
        let number = arguments.dropFirst().first.flatMap(Int.init)

        switch (arguments.first, number) {
        case ("status", _), ("cancel", _):
            return say(client.ask(arguments[0]))
        case ("wake", let seconds?):
            return say(client.ask("wake \(Int(Date().timeIntervalSince1970) + seconds)"))
        case ("hold", _):
            // Holds until the time is up, or Control-C, which closes the connection.
            let end = number.map { Date().addingTimeInterval(TimeInterval($0)) } ?? .distantFuture
            guard say(client.ask("hold")) == 0 else { return 1 }
            while Date() < end {
                Thread.sleep(forTimeInterval: min(5, max(0.1, end.timeIntervalSinceNow)))
                guard say(client.ask("status")) == 0 else { return 1 }
            }
            return say(client.ask("release"))
        default:
            print("usage: version | status | hold [seconds] | wake <seconds from now> | cancel")
            return 2
        }
    }
}
