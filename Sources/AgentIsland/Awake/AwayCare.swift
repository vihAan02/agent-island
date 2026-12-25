import AppKit
import ApplicationServices

/// What to do while the Mac is kept awake and nobody is at it: lock the screen, move the
/// mouse, and keep drives from spinning down.
@MainActor
final class AwayCare {
    struct Want: Equatable {
        /// Lock the screen after this long without a key or the mouse.
        var lockAfter: TimeInterval?
        /// Move the mouse this often meanwhile, for apps that would say you are away.
        var moveEvery: TimeInterval?
        /// Apps that keep the screen from being locked while they are in front.
        var exceptions: Set<String> = []
        /// The ids of the drives to keep from sleeping, whether or not anyone is here.
        var drives: Set<String> = []
        /// The lid is closed, with no other display to use.
        var isDark = false

        var isNothing: Bool { lockAfter == nil && moveEvery == nil && drives.isEmpty }
    }

    enum Step: Equatable {
        case lock, move
    }

    private static let interval: TimeInterval = 15
    private var want: Want?
    private var timer: Timer?
    private let drives = DriveKeeper()

    func set(_ new: Want?) {
        let new = new?.isNothing == true ? nil : new
        guard new != want else { return }
        want = new
        guard (new != nil) != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard new != nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        timer.tolerance = 3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        look()
    }

    private func look() {
        guard let want else { return }
        let now = Date()
        switch Self.step(want, idle: Idle.time, sinceMove: Idle.move.map { now.timeIntervalSince($0.at) }, inFront: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                         isLocked: ScreenLock.isLocked, isSaverOn: ScreenCare.isSaverOn) {
        case .lock: ScreenLock.lock()
        case .move: Idle.moveMouse()
        case nil: break
        }
        for drive in want.drives { drives.touch(drive) }
    }

    nonisolated static func step(_ want: Want, idle: TimeInterval, sinceMove: TimeInterval?, inFront: String?, isLocked: Bool, isSaverOn: Bool) -> Step? {
        // Nothing sees the mouse move on a locked screen.
        if isLocked { return nil }
        if let after = want.lockAfter, idle >= after, inFront.map(want.exceptions.contains) != true { return .lock }
        // It would light the screen up under a closed lid, and end the screen saver.
        if let every = want.moveEvery, idle >= every, !want.isDark, !isSaverOn, sinceMove.map({ $0 >= every }) ?? true { return .move }
        return nil
    }
}

/// How long the user has been away. macOS counts a move the app makes as the user coming
/// back, so those are taken out.
@MainActor
enum Idle {
    /// The last move the app made, and how long the user had been away by then.
    struct Move: Equatable {
        var at: Date
        var idle: TimeInterval
    }

    private(set) static var move: Move?

    /// Since the last key, click, or move of the user's, in any app.
    static var time: TimeInterval { time(sinceEvent: sinceEvent, after: move, now: Date()) }

    private static var sinceEvent: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    nonisolated static func time(sinceEvent: TimeInterval, after move: Move?, now: Date) -> TimeInterval {
        guard let move else { return sinceEvent }
        let sinceMove = now.timeIntervalSince(move.at)
        // Anything that came after the app's own move was the user.
        return sinceEvent < sinceMove - 0.5 ? sinceEvent : max(sinceEvent, move.idle + sinceMove)
    }

    static var mayMoveMouse: Bool { AXIsProcessTrusted() }

    /// Has macOS ask, and open the right page of System Settings.
    static func askToMoveMouse() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// One point over and back again.
    static func moveMouse() {
        guard mayMoveMouse, let place = CGEvent(source: nil)?.location else { return }
        let idle = time
        for x in [place.x + 1, place.x] {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: place.y), mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        move = Move(at: Date(), idle: idle)
    }
}

@MainActor
enum ScreenLock {
    static var isLocked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true }

    /// What the Lock Screen item in the Apple menu calls. macOS has no public way to do it.
    static let call: (@convention(c) () -> Int32)? = {
        guard let login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let symbol = dlsym(login, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) () -> Int32).self)
    }()

    static func lock() {
        if let call { _ = call() } else { ScreenCare.turnScreenOff() }
    }
}

/// Keeps drives from spinning down, by writing a byte to each now and then and taking it
/// away again.
@MainActor
final class DriveKeeper {
    nonisolated static let file = ".agent-island-awake"
    private static let interval: TimeInterval = 30
    private var last: [String: Date] = [:]
    /// A drive that sleeps, or a server that is gone, can take a long time to answer.
    private var busy: Set<String> = []
    private let find: @Sendable (String) -> URL?

    init(find: @escaping @Sendable (String) -> URL? = { Devices.folder(ofDrive: $0) }) { self.find = find }

    func touch(_ id: String, now: Date = Date()) {
        guard !busy.contains(id), now.timeIntervalSince(last[id] ?? .distantPast) >= Self.interval - 5 else { return }
        last[id] = now
        busy.insert(id)
        Task { [find] in
            // Finding it asks every drive there is, so that waits elsewhere too.
            await Task.detached(priority: .utility) { _ = find(id).map(Self.write) }.value
            busy.remove(id)
        }
    }

    /// Whether it reached the drive itself, and not only macOS's memory of it.
    @discardableResult
    nonisolated static func write(in folder: URL) -> Bool {
        let path = folder.appendingPathComponent(file).path
        let file = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard file >= 0 else { return false }
        defer {
            close(file)
            unlink(path)
        }
        // Not every file system knows the stronger of the two.
        return Darwin.write(file, "1", 1) == 1 && (fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0)
    }
}
