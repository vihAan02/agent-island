import CoreLocation
import CoreWLAN
import Darwin
import Foundation
import SystemConfiguration

/// The network as it is now. None of it is sent anywhere, or kept.
enum Network {
    struct Interface: Equatable, Sendable {
        var name: String
        var address: String
    }

    /// The addresses of the interfaces that are up, without the loopback and the ones that
    /// only reach the next machine over, which every Mac has.
    static func interfaces() -> [Interface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        return sequence(first: list) { $0?.pointee.ifa_next }.compactMap { entry -> Interface? in
            guard let entry = entry?.pointee, let address = entry.ifa_addr, entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)) else { return nil }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            let text = String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            return text.hasPrefix("fe80:") ? nil : Interface(name: String(cString: entry.ifa_name), address: text)
        }
    }

    /// A tunnel that has an address. macOS keeps some of its own, which do not.
    static func hasVPN(_ interfaces: [Interface]) -> Bool {
        interfaces.contains { interface in ["utun", "ppp", "ipsec", "tun", "tap"].contains { interface.name.hasPrefix($0) } }
    }

    /// The addresses somebody means by `192.168.1.20`, by the start of one such as
    /// `192.168.1.` or `fd12:`, or by a range such as `10.0.0.0/8`.
    struct AddressRange: Equatable, Sendable {
        private var bytes: [UInt8]
        /// How much of it counts.
        private var bits: Int

        /// Nil for anything else, which no address would ever match.
        init?(_ text: String) {
            let text = text.trimmingCharacters(in: .whitespaces), halves = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if halves.count == 2 {
                guard let bytes = Network.bytes(of: halves[0]), !halves[1].isEmpty, halves[1].allSatisfy(\.isNumber), let bits = Int(halves[1]),
                      bits <= bytes.count * 8 else { return nil }
                (self.bytes, self.bits) = (bytes, bits)
            } else if text.hasSuffix(".") {
                let parts = text.dropLast().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
                guard (1...3).contains(parts.count), let bytes = Network.bytes(of: (parts + Array(repeating: "0", count: 4 - parts.count)).joined(separator: ".")) else { return nil }
                (self.bytes, bits) = (bytes, parts.count * 8)
            } else if text.hasSuffix(":") {
                // `fd12::` is the start too, up to and with its zeros.
                let parts = text.dropLast().split(separator: ":", omittingEmptySubsequences: false).map { $0.isEmpty ? "0" : String($0) }
                guard !text.hasPrefix(":"), !text.dropLast(2).contains("::"), (1...7).contains(parts.count), let bytes = Network.bytes(of: (parts + Array(repeating: "0", count: 8 - parts.count)).joined(separator: ":")) else { return nil }
                (self.bytes, bits) = (bytes, parts.count * 16)
            } else {
                guard let bytes = Network.bytes(of: text) else { return nil }
                (self.bytes, bits) = (bytes, bytes.count * 8)
            }
        }

        func contains(_ address: String) -> Bool {
            guard let own = Network.bytes(of: address), own.count == bytes.count else { return false }
            return zip(own, bytes).enumerated().allSatisfy { index, pair in
                let left = min(8, max(0, bits - index * 8))
                return (pair.0 ^ pair.1) >> (8 - left) == 0
            }
        }
    }

    /// The 4 or 16 bytes of a whole address. One that is only good on one interface says so
    /// after a `%`.
    private static func bytes(of address: String) -> [UInt8]? {
        let text = address.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        var short = in_addr(), long = in6_addr()
        if inet_pton(AF_INET, text, &short) == 1 { return withUnsafeBytes(of: short, Array.init) }
        return inet_pton(AF_INET6, text, &long) == 1 ? withUnsafeBytes(of: long, Array.init) : nil
    }

    static func nameServers() -> [String] {
        guard let store = SCDynamicStoreCreate(nil, "AgentIsland" as CFString, nil, nil),
              let dns = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any] else { return [] }
        return dns["ServerAddresses"] as? [String] ?? []
    }

    /// macOS only tells the name of a network to apps that may know where the Mac is.
    @MainActor static var mayReadWiFi: Bool { CLLocationManager().authorizationStatus == .authorizedAlways }

    /// Empty when there is none, and nil when it may not be told.
    @MainActor static func wifi() -> String? { mayReadWiFi ? CWWiFiClient.shared().interface()?.ssid() ?? "" : nil }

    // MARK: - Traffic

    /// One of the two ways through an interface.
    struct Lane: Hashable, Sendable {
        var interface: UInt16
        var isIn: Bool
    }

    /// The bytes that went each way through every real interface. macOS hands an app these
    /// counts as 32 bits, so each starts over after 4 GB.
    static func traffic() -> [Lane: UInt64]? {
        var query = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], size = 0
        guard sysctl(&query, 6, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        // It can grow in between.
        size += size / 4
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&query, 6, &buffer, &size, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw in
            var lanes: [Lane: UInt64] = [:], offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= size {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= size {
                    let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    // What goes through a tunnel also goes through the interface under it.
                    if Int32(info.ifm_data.ifi_type) == IFT_ETHER {
                        lanes[Lane(interface: info.ifm_index, isIn: true)] = info.ifm_data.ifi_ibytes
                        lanes[Lane(interface: info.ifm_index, isIn: false)] = info.ifm_data.ifi_obytes
                    }
                }
                offset += Int(header.ifm_msglen)
            }
            return lanes
        }
    }

    // MARK: - Connections

    struct Connection: Equatable, Hashable, Sendable {
        var localPort: Int
        var remotePort: Int
    }

    /// The open TCP connections of the user's own programs. macOS shows an app no others,
    /// and hands it an empty list where `netstat` would print them all.
    static func connections() -> Set<Connection> {
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        var found: Set<Connection> = [], files: [proc_fdinfo] = []
        for pid in pids.prefix(Int(max(0, count))) where pid > 0 {
            let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard size > 0 else { continue }
            files = Array(repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
            let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, size)
            for file in files.prefix(Int(max(0, filled)) / MemoryLayout<proc_fdinfo>.stride) where file.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var info = socket_fdinfo()
                let wanted = Int32(MemoryLayout<socket_fdinfo>.size)
                guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDSOCKETINFO, &info, wanted) == wanted, info.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
                let tcp = info.psi.soi_proto.pri_tcp
                guard tcp.tcpsi_state == Int32(TSI_S_ESTABLISHED) else { continue }
                func port(_ value: Int32) -> Int { Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: value))) }
                found.insert(Connection(localPort: port(tcp.tcpsi_ini.insi_lport), remotePort: port(tcp.tcpsi_ini.insi_fport)))
            }
        }
        return found
    }

    /// Whether anyone is logged in from another machine, over SSH. macOS keeps a list of
    /// logins, which says where each came from. Screen Sharing is not on it.
    @MainActor static func hasRemoteLogin() -> Bool {
        setutxent()
        defer { endutxent() }
        while let entry = getutxent()?.pointee {
            if entry.ut_type == Int16(USER_PROCESS), entry.ut_host.0 != 0 { return true }
        }
        return false
    }
}

/// How fast data goes in and out, in kilobytes a second.
struct NetworkSpeed {
    private var rate = Rate()

    mutating func read(at now: Date) -> Double? { Network.traffic().flatMap { rate.add($0, at: now) }.map { $0 / 1000 } }

    /// The mean over about the last minute.
    struct Rate {
        private var samples: [(at: Date, total: UInt64)] = []
        private var total: UInt64 = 0
        private var last: [Network.Lane: UInt64] = [:]

        mutating func add(_ lanes: [Network.Lane: UInt64], at now: Date) -> Double? {
            // It says nothing after a long gap.
            if let last = samples.last, now.timeIntervalSince(last.at) > ProcessorLoad.window { samples = [] }
            // An interface counts from when it was first seen, for as long as it is there.
            for (lane, bytes) in lanes {
                guard let before = last[lane] else { continue }
                total += bytes >= before ? bytes - before : before <= UInt32.max ? bytes + (1 << 32) - before : 0
            }
            last = lanes
            samples.append((now, total))
            while samples.count > 2, now.timeIntervalSince(samples[1].at) >= ProcessorLoad.window { samples.removeFirst() }
            guard let first = samples.first, now > first.at else { return nil }
            return Double(total - first.total) / now.timeIntervalSince(first.at)
        }
    }
}

/// Keeps the last list of connections, and has it read again, off the main thread, when it
/// is asked for. Not more often than every few seconds: they change all the time, and each
/// change makes the triggers ask again.
@MainActor
final class ConnectionReader {
    private var last: Set<Network.Connection>?
    private var lastRead = Date.distantPast
    private let onNews: @MainActor @Sendable () -> Void

    init(onNews: @escaping @MainActor @Sendable () -> Void) { self.onNews = onNews }

    /// The connections as of the last look. Nil before the first.
    func connections(now: Date) -> Set<Network.Connection>? {
        if abs(now.timeIntervalSince(lastRead)) >= 5 {
            lastRead = now
            Task { [weak self] in
                let new = await Task.detached(priority: .utility) { Network.connections() }.value
                guard let self, new != last else { return }
                last = new
                onNews()
            }
        }
        return last
    }
}

/// Puts up macOS's own question about the location, which the name of a network comes under.
@MainActor
enum LocationPermission {
    static func ask() async -> Bool {
        guard Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") != nil else { return false }
        let manager = CLLocationManager()
        manager.requestWhenInUseAuthorization()
        for _ in 0..<600 where manager.authorizationStatus == .notDetermined { try? await Task.sleep(for: .milliseconds(200)) }
        return Network.mayReadWiFi
    }
}
