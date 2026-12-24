import Foundation
import os

/// Answers clients on a Unix socket, one short line at a time, and carries out what the
/// `Keeper` decides.
///
/// launchd owns the socket and starts the helper when something connects. It leaves
/// again once there is nothing to keep an eye on.
final class PowerServer: @unchecked Sendable {
    /// Goes up with every change to how the app and the helper talk. The app has its own
    /// copy of this number, in `PowerHelper`.
    static let version = 1

    private static let mostClients = 8
    private static let longestLine = 64
    private static let interval: TimeInterval = 3
    /// launchd will not start a helper twice within ten seconds, so it stays past that.
    private static let linger: TimeInterval = 15

    private final class Client {
        let fd: Int32
        let source: DispatchSourceRead
        var line: [UInt8] = []

        init(fd: Int32, source: DispatchSourceRead) { (self.fd, self.source) = (fd, source) }
    }

    private let queue = DispatchQueue(label: "power")
    private let log = Logger(subsystem: "com.agentisland.power", category: "helper")
    private let power: SystemPower
    /// The one user who may ask for anything.
    private let user: uid_t
    private var keeper: Keeper
    private var listeners: [DispatchSourceRead] = []
    private var clients: [Keeper.ClientID: Client] = [:]
    private var nextID = 0
    private var timer: DispatchSourceTimer?
    private var idleSince = Moment.now.uptime

    init(power: SystemPower, user: uid_t) {
        self.power = power
        self.user = user
        keeper = Keeper(ownsSwitch: power.marker, wakeAt: power.scheduledWake)
    }

    func start(listeningOn sockets: [Int32]) {
        queue.sync {
            for fd in sockets {
                _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
                let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
                source.setEventHandler { [weak self] in self?.accept(from: fd) }
                source.activate()
                listeners.append(source)
            }
            update()
        }
    }

    /// Puts sleep back the way it was. Called when launchd stops the helper.
    func stop() {
        queue.sync {
            if keeper.ownsSwitch, power.setSleepDisabled(false) { power.marker = false }
        }
    }

    // MARK: - Keeping watch

    /// Lets the keeper look at the Mac, does what it says, and sets the next look.
    private func update() {
        let now = Moment.now
        let effects = keeper.tick(power.state, at: now)
        // The note goes to disk before sleep is switched off, and comes off only once
        // it is seen to be back on. A crash in between is then always cleaned up.
        if power.marker != keeper.ownsSwitch { power.marker = keeper.ownsSwitch }
        for effect in effects {
            log.notice("\(String(describing: effect), privacy: .public)")
            switch effect {
            case .disableSleep: if !power.setSleepDisabled(true) { log.error("could not switch sleep off") }
            case .enableSleep: if power.setSleepDisabled(false) { keeper.restored() } else { log.error("could not switch sleep back on") }
            case .sleepNow: power.sleepNow()
            case .wakeFully: power.wakeFully()
            }
        }

        if !keeper.isIdle || !clients.isEmpty { idleSince = now.uptime }
        guard now.uptime - idleSince < Self.linger else { exit(0) }

        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        if let wakeAt = keeper.wakeAt, !keeper.isActive {
            // On the wall clock, which runs on while the Mac sleeps.
            timer.schedule(wallDeadline: .now() + max(0.1, wakeAt.timeIntervalSince(now.date)), leeway: .milliseconds(50))
        } else {
            timer.schedule(deadline: .now() + Self.interval, leeway: .milliseconds(200))
        }
        timer.setEventHandler { [weak self] in self?.update() }
        self.timer?.cancel()
        self.timer = timer
        timer.activate()
    }

    // MARK: - Clients

    private func accept(from listener: Int32) {
        while case let fd = Darwin.accept(listener, nil, nil), fd >= 0 {
            var uid = uid_t.max, gid = gid_t.max
            guard getpeereid(fd, &uid, &gid) == 0, uid == user || uid == 0, clients.count < Self.mostClients else {
                log.error("turned away a client of user \(uid)")
                close(fd)
                continue
            }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

            let id = nextID
            nextID += 1
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.read(from: id) }
            source.setCancelHandler { close(fd) }
            clients[id] = Client(fd: fd, source: source)
            source.activate()
        }
    }

    private func read(from id: Keeper.ClientID) {
        guard let client = clients[id] else { return }
        var buffer = [UInt8](repeating: 0, count: 512)
        let count = Darwin.read(client.fd, &buffer, buffer.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        guard count > 0 else { return drop(id) }

        for byte in buffer[..<count] {
            guard byte == UInt8(ascii: "\n") else {
                client.line.append(byte)
                guard client.line.count <= Self.longestLine else { return drop(id) }
                continue
            }
            let line = String(decoding: client.line, as: UTF8.self)
            client.line = []
            let reply = Array((answer(line, from: id) + "\n").utf8)
            guard write(client.fd, reply, reply.count) == reply.count else { return drop(id) }
        }
    }

    /// A client that goes takes its hold with it.
    private func drop(_ id: Keeper.ClientID) {
        clients.removeValue(forKey: id)?.source.cancel()
        keeper.release(id)
        update()
    }

    private func answer(_ line: String, from id: Keeper.ClientID) -> String {
        guard let request = Request(line: line) else { return "error unknown request" }
        let now = Moment.now
        keeper.heard(from: id, at: now)

        switch request {
        case .status:
            return status
        case .hold(let docked):
            keeper.hold(id, docked: docked, at: now)
            update()
            return power.state.sleepDisabled ? "ok" : "error could not switch sleep off"
        case .release:
            keeper.release(id)
            update()
            return "ok"
        case .wake(let date):
            if let refusal = Keeper.refusal(forWakeAt: date, now: now) { return "error \(refusal)" }
            guard power.schedule(date) else { return "error could not schedule the wake" }
            keeper.setWake(date)
            update()
            return "ok"
        case .cancel:
            guard power.schedule(nil) else { return "error could not cancel the wake" }
            keeper.setWake(nil)
            update()
            return "ok"
        }
    }

    private var status: String {
        let state = power.state
        var fields: [String: Any] = [
            "version": Self.version, "holding": keeper.isHolding, "sleepDisabled": state.sleepDisabled, "ours": keeper.ownsSwitch,
            "lidClosed": state.lidClosed, "onBattery": state.onBattery, "externalDisplay": state.hasExternalDisplay,
        ]
        if let wakeAt = keeper.wakeAt { fields["wakeAt"] = Int(wakeAt.timeIntervalSince1970) }
        let data = try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "error no status"
    }
}
