import Foundation
import Network
import Testing

@testable import AgentIsland

private typealias Net = AgentIsland.Network

@Suite("The network")
struct NetworkSensorTests {
    @Test("An address can be given whole, by its start, or as a range")
    func addresses() {
        for (pattern, matches) in [("192.168.1.20", true), (" 192.168.1.20 ", true), ("192.168.1.2", false), ("192.168.1.", true), ("192.168.", true), ("192.168.1", false),
                                   ("192.168.0.0/16", true), ("192.168.2.0/24", false), ("192.168.1.20/32", true), ("0.0.0.0/0", true),
                                   ("", false), ("/", false), ("192.168.0.0/33", false), ("192.168.0.0/", false), ("x/8", false), (".", false)] {
            #expect((Net.AddressRange(pattern)?.contains("192.168.1.20") ?? false) == matches, "\(pattern)")
        }
        for (pattern, matches) in [("2001:DB8:", true), ("2001:db8::1", true), ("2001:0db8:0::1", true), ("2001:db8::", true), ("2001:db8::/32", true), ("2001:db8::/33", true),
                                   ("2001:d", false), ("2001:d:", false), ("2001:db9::/32", false), ("10.0.0.0/8", false), ("0.0.0.0/0", false), ("::/0", true)] {
            #expect((Net.AddressRange(pattern)?.contains("2001:db8::1") ?? false) == matches, "\(pattern)")
        }
        #expect(Net.AddressRange("fe80::1")?.contains("fe80::1%en0") == true, "macOS adds the interface to one like this")
    }

    @Test("What no address could ever match cannot be told, and is not taken in the editor")
    func impossibleAddresses() {
        var now = Surroundings(date: Date())
        (now.addresses, now.nameServers) = (["192.168.1.20"], ["192.168.1.1"])
        for text in ["192.168.1", "192.168.1.300", "192.168.1.0/33", "192.168.1.0/", "192.168.1.1.", "300.", ".", ":", "::1::", "home", "", " "] {
            for kind in [Condition.Kind.address(text), .nameServer(text)] {
                #expect(!Condition(kind: kind).isComplete, "\(kind)")
                // Turned around, it would otherwise hold for ever.
                #expect(Condition(kind: kind).holds(in: now) == nil && Condition(kind: kind, isNot: true).holds(in: now) == nil, "\(kind)")
            }
        }
        for text in ["192.168.1.", "192.168.1.20", "192.168.0.0/16", "fd12:", "fd12:3456::/32"] { #expect(Condition(kind: .address(text)).isComplete, "\(text)") }
        #expect(Condition(kind: .address("192.168.1.")).holds(in: now) == true && Condition(kind: .address("10."), isNot: true).holds(in: now) == true)
    }

    @Test("A VPN is a tunnel with an address")
    func vpn() {
        #expect(!Net.hasVPN([.init(name: "en0", address: "10.0.0.2"), .init(name: "bridge100", address: "192.168.64.1")]))
        #expect(Net.hasVPN([.init(name: "en0", address: "10.0.0.2"), .init(name: "utun4", address: "100.64.0.2")]))
        #expect(Net.hasVPN([.init(name: "ppp0", address: "10.8.0.2")]))
    }

    /// One interface by default, with everything coming in.
    private func lanes(_ bytes: UInt64, _ interface: UInt16 = 1, isIn: Bool = true) -> [Net.Lane: UInt64] { [Net.Lane(interface: interface, isIn: isIn): bytes] }

    @Test("Traffic is the mean over the last minute, and starts over when it cannot be")
    func traffic() {
        var meter = NetworkSpeed.Rate()
        let now = Date()
        func add(_ bytes: UInt64, _ second: Double) -> Double? { meter.add(lanes(bytes), at: now + second) }
        #expect(add(1000, 0) == nil, "one look says nothing")
        #expect(add(6000, 10) == 500)
        #expect(add(6000, 20) == 250)
        for second in stride(from: 30.0, through: 120, by: 10) { _ = add(6000, second) }
        #expect(add(6000, 130) == 0, "the burst is forgotten")
        #expect(add(9000, 9000) == nil, "asleep, or not looking, in between")
        #expect(add(10_000, 9010) == 100)
    }

    @Test("Traffic goes on when macOS starts a count over, and when an interface comes or goes")
    func trafficOverTheEdge() {
        let now = Date(), full = UInt64(UInt32.max)
        var meter = NetworkSpeed.Rate()
        _ = meter.add(lanes(full - 999), at: now)
        #expect(meter.add(lanes(4000), at: now + 10) == 500, "over the edge of 32 bits")
        #expect(meter.add(lanes(9000), at: now + 20) == 500)
        // Another interface that has been counting for days says nothing about now.
        #expect(meter.add(lanes(9000).merging(lanes(3_000_000, 2)) { $1 }, at: now + 30)?.rounded() == 333)
        #expect(meter.add(lanes(9000).merging(lanes(3_010_000, 2)) { $1 }, at: now + 40) == 500)
        // It goes, and the first one is still there.
        #expect(meter.add(lanes(14_000), at: now + 50) == 500)
        // In and out are counted apart, and only one of them starts over.
        var both = NetworkSpeed.Rate()
        _ = both.add(lanes(full).merging(lanes(full - 100_000, isIn: false)) { $1 }, at: now)
        #expect(both.add(lanes(999).merging(lanes(full - 99_000, isIn: false)) { $1 }, at: now + 10) == 200)
    }

    @Test("Reads this Mac's own counters and addresses")
    func readings() throws {
        let before = try #require(Net.traffic()), after = try #require(Net.traffic())
        #expect(before.allSatisfy { $0.value <= UInt64(UInt32.max) }, "should macOS ever give all of it, there is no edge to go over")
        #expect(Set(before.keys) == Set(after.keys) && before.keys.allSatisfy { before[Net.Lane(interface: $0.interface, isIn: !$0.isIn)] != nil })
        #expect(Net.interfaces().allSatisfy { !$0.address.isEmpty && !$0.address.hasPrefix("127.") && !$0.address.hasPrefix("fe80:") })
    }

    @Test("Sees a connection from both of its ends, and not once it is closed")
    @MainActor
    func connections() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "test")
        nonisolated(unsafe) var accepted: [NWConnection] = []
        listener.newConnectionHandler = { connection in
            accepted.append(connection)
            connection.start(queue: queue)
        }
        listener.start(queue: queue)
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        let port = try #require(listener.port), number = Int(port.rawValue)
        #expect(!Net.connections().contains { $0.localPort == number || $0.remotePort == number }, "listening is not a connection")
        let client = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        client.start(queue: queue)
        func ends() -> (toIt: Bool, onIt: Bool) {
            let all = Net.connections()
            return (all.contains { $0.remotePort == number }, all.contains { $0.localPort == number })
        }
        for _ in 0..<100 where ends() != (true, true) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ends() == (true, true))
        client.cancel()
        queue.sync { accepted.forEach { $0.cancel() } }
        listener.cancel()
        for _ in 0..<100 where ends() != (false, false) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ends() == (false, false))
    }

    @Test("Looks at the connections no more often than every five seconds, whatever is new")
    @MainActor
    func reader() async throws {
        var news = 0
        let reader = ConnectionReader { news += 1 }, now = Date()
        #expect(reader.connections(now: now) == nil)
        for _ in 0..<250 where reader.connections(now: now) == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(reader.connections(now: now + 4.9) != nil && news <= 1)
        try await Task.sleep(for: .milliseconds(300))
        #expect(news <= 1, "asking again in answer to news does not start another look")
    }
}
