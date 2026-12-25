import CoreGraphics
import Foundation

/// The app's end of the power helper: asks it to keep the Mac awake with the lid closed,
/// and to wake it at a set time.
///
/// The helper drops a hold it has not heard about for fifteen seconds. Each reminder goes
/// by way of the main thread, so an app that hangs lets the Mac sleep too.
final class PowerHelperLink: @unchecked Sendable {
    enum State: Equatable, Sendable {
        case off, holding
        case failed(String)
    }

    static let socketPath = testSocket ?? "/var/run/com.agentisland.power.sock"
    /// A helper running with `--dry-run`, for trying the app out against it.
    static let testSocket: String? = {
        #if DEBUG
        ProcessInfo.processInfo.environment["AGENT_ISLAND_POWER_SOCKET"]
        #else
        nil
        #endif
    }()
    private static let reminder: TimeInterval = 5

    private let path: String
    private let onChange: @Sendable (State) -> Void
    private let onWakeSet: @Sendable (Date?) -> Void
    /// Each reminder starts here. The main queue, except in tests.
    private let pulse: DispatchQueue
    private let queue = DispatchQueue(label: "island.power", qos: .utility)
    private var fd: Int32 = -1
    private var isWanted = false
    private var timer: DispatchSourceTimer?
    private var state = State.off
    private var wantedWake: Date?
    /// The wake the helper has said yes to.
    private var wakeSet: Date?

    init(path: String = socketPath, pulse: DispatchQueue = .main, onWakeSet: @escaping @Sendable (Date?) -> Void = { _ in },
         onChange: @escaping @Sendable (State) -> Void) {
        self.path = path
        self.pulse = pulse
        self.onWakeSet = onWakeSet
        self.onChange = onChange
    }

    deinit {
        timer?.cancel()
        if fd >= 0 { close(fd) }
    }

    func setHolding(_ on: Bool) {
        queue.async { [self] in
            guard on != isWanted else { return }
            isWanted = on
            timer?.cancel()
            timer = nil
            guard on else {
                _ = ask("release")
                disconnect()
                return set(.off)
            }
            remind()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.reminder, repeating: Self.reminder, leeway: .milliseconds(500))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                pulse.async { self.queue.async { self.remind() } }
            }
            timer.activate()
            self.timer = timer
        }
    }

    /// Has the Mac wake up at a time, or no longer.
    func setWake(_ date: Date?) {
        queue.async { [self] in
            guard date != wantedWake else { return }
            wantedWake = date
            askForWake()
            if !isWanted { disconnect() }
        }
    }

    /// Takes back a wake nobody will be there for. Waits, since the app is about to quit.
    func cancelWake() {
        queue.sync {
            guard wakeSet != nil else { return }
            wantedWake = nil
            askForWake()
        }
    }

    private func askForWake() {
        if fd < 0 { connect() }
        let reply = ask(wantedWake.map { "wake \(Int($0.timeIntervalSince1970))" } ?? "cancel")
        if reply == nil { disconnect() }
        let new = reply == "ok" ? wantedWake : nil
        guard new != wakeSet else { return }
        wakeSet = new
        onWakeSet(new)
    }

    /// Calls back once the helper has answered everything asked of it so far.
    func afterwards(_ action: @escaping @Sendable () -> Void) { queue.async(execute: action) }

    /// Asks for the hold, again or for the first time, connecting if need be.
    private func remind() {
        guard isWanted else { return }
        if let wantedWake, wantedWake != wakeSet { askForWake() }
        if fd < 0 { connect() }
        guard fd >= 0 else { return set(.failed("The lid helper is not answering.")) }
        switch ask(Self.isDocked ? "hold docked" : "hold") {
        case "ok": set(.holding)
        case let reply?: set(.failed("The lid helper could not do it: \(reply)"))
        case nil:
            // It has gone. The next reminder starts it again.
            disconnect()
            set(.failed("The lid helper stopped."))
        }
    }

    /// Whether a display other than the Mac's own is connected. The helper cannot see every
    /// kind. macOS makes one up, of no known make, for a Mac with no display at all.
    private static var isDocked: Bool {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 && CGDisplayVendorNumber($0) != 0x756E_6B6E }
    }

    private func set(_ new: State) {
        guard new != state else { return }
        state = new
        onChange(new)
    }

    // MARK: - Socket

    private func connect() {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutableBytes(of: &address.sun_path) { strlcpy($0.baseAddress!, path, $0.count) }
        let isConnected = withUnsafeBytes(of: &address) {
            Darwin.connect(fd, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) == 0
        }
        guard isConnected else { return disconnect() }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // launchd can take ten seconds to start it again after a crash.
        var patience = timeval(tv_sec: 12, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
    }

    private func disconnect() {
        if fd >= 0 { close(fd) }
        fd = -1
    }

    /// One line out, one line back. Nil once the helper has gone.
    private func ask(_ request: String) -> String? {
        guard fd >= 0 else { return nil }
        let line = Array((request + "\n").utf8)
        guard write(fd, line, line.count) == line.count else { return nil }
        var reply: [UInt8] = [], byte: UInt8 = 0
        while reply.count < 1024, read(fd, &byte, 1) == 1 {
            if byte == UInt8(ascii: "\n") { return String(decoding: reply, as: UTF8.self) }
            reply.append(byte)
        }
        return nil
    }
}
