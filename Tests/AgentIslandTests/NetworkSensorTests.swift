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
            #expect(Net.matches("192.168.1.20", pattern) == matches, "\(pattern)")
        }
        #expect(Net.matches("2001:db8::1", "2001:DB8:") && Net.matches("2001:db8::1", "2001:db8::1") && !Net.matches("2001:db8::1", "10.0.0.0/8"))
    }

    @Test("A VPN is a tunnel with an address")
    func vpn() {
        #expect(!Net.hasVPN([.init(name: "en0", address: "10.0.0.2"), .init(name: "bridge100", address: "192.168.64.1")]))
        #expect(Net.hasVPN([.init(name: "en0", address: "10.0.0.2"), .init(name: "utun4", address: "100.64.0.2")]))
        #expect(Net.hasVPN([.init(name: "ppp0", address: "10.8.0.2")]))
    }

    @Test("Traffic is the mean over the last minute, and starts over when it cannot be")
    func traffic() {
        var rate = NetworkSpeed.Rate()
        let now = Date()
        #expect(rate.add(1000, at: now) == nil, "one look says nothing")
        #expect(rate.add(6000, at: now + 10) == 500)
        #expect(rate.add(6000, at: now + 20) == 250)
        for second in stride(from: 30.0, through: 120, by: 10) { _ = rate.add(6000, at: now + second) }
        #expect(rate.add(6000, at: now + 130) == 0, "the burst is forgotten")
        #expect(rate.add(50, at: now + 140) == nil, "an interface went away")
        #expect(rate.add(1050, at: now + 150) == 100)
        #expect(rate.add(9000, at: now + 9000) == nil, "asleep, or not looking, in between")
    }

    @Test("Reads this Mac's own counters and addresses")
    func readings() throws {
        let before = try #require(Net.bytes())
        #expect(try #require(Net.bytes()) >= before)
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
