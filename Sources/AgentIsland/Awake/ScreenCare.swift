import AppKit
import IOKit

/// Looks after the screen while the Mac is kept awake: starts the screen saver on a screen
/// that is kept on, and turns the built-in one off under a closed lid.
@MainActor
final class ScreenCare {
    /// What something that keeps the Mac awake wants of the display. The saver waits zero
    /// seconds when it is never to start.
    struct Display: Equatable {
        var staysOn: Bool
        var saverAfter: TimeInterval

        /// One of them wanting the display on is enough. The screen saver then waits for
        /// whichever would have it wait longest.
        static func together(_ all: [Display]) -> Display {
            let on = all.filter(\.staysOn).map(\.saverAfter)
            return Display(staysOn: !on.isEmpty, saverAfter: on.contains(0) ? 0 : on.max() ?? 0)
        }
    }

    struct Want: Equatable {
        /// Start the screen saver after this long without a key or the mouse.
        var saverAfter: TimeInterval?
        /// Apps it leaves alone while they are in front: a film, a talk.
        var exceptions: Set<String> = []
        /// The lid is closed, with no other display to use.
        var isDark = false
    }

    nonisolated static let engine = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
    nonisolated static let saver = "com.apple.ScreenSaver.Engine"
    private static let interval: TimeInterval = 15
    private var want: Want?
    private var timer: Timer?

    func set(_ new: Want?) {
        guard new != want else { return }
        let wasDark = want?.isDark == true
        want = new
        // With sleep off, closing the lid leaves the screen lit.
        if new?.isDark == true, !wasDark { Self.turnScreenOff() }

        guard (new?.saverAfter != nil) != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard new?.saverAfter != nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        timer.tolerance = 3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func look() {
        guard let want, Self.wantsSaver(want, idle: Self.idleTime, inFront: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                                        isRunning: !NSRunningApplication.runningApplications(withBundleIdentifier: Self.saver).isEmpty) else { return }
        NSWorkspace.shared.openApplication(at: Self.engine, configuration: .init())
    }

    nonisolated static func wantsSaver(_ want: Want, idle: TimeInterval, inFront: String?, isRunning: Bool) -> Bool {
        guard let after = want.saverAfter, idle >= after, !want.isDark, !isRunning else { return false }
        return inFront.map(want.exceptions.contains) != true
    }

    /// Since the last key, click, or move, in any app.
    static var idleTime: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private static func turnScreenOff() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        try? process.run()
    }
}

/// Whether the lid is closed, and says when that changes.
@MainActor
final class LidWatch {
    /// Closing the lid only takes the built-in display away a moment later.
    private static let settle: TimeInterval = 2
    private let onChange: @MainActor @Sendable () -> Void
    private let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    private var port: IONotificationPortRef?
    private var interest: io_object_t = 0
    private(set) var isClosed = false

    init(onChange: @escaping @MainActor @Sendable () -> Void) {
        self.onChange = onChange
        isClosed = read()
        port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, .main)
        IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, _, _ in
            guard let context else { return }
            let watch = Unmanaged<LidWatch>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { watch.look() }
        }, Unmanaged.passUnretained(self).toOpaque(), &interest)
    }

    isolated deinit {
        IOObjectRelease(interest)
        IOObjectRelease(root)
        if let port { IONotificationPortDestroy(port) }
    }

    private func look() {
        let new = read()
        guard new != isClosed else { return }
        isClosed = new
        onChange()
        Task { [onChange] in
            try? await Task.sleep(for: .seconds(Self.settle))
            onChange()
        }
    }

    private func read() -> Bool {
        IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0)?.takeRetainedValue() as? Bool ?? false
    }

    /// The lid is closed and there is no other display, so nobody can be looking.
    var isDark: Bool { isClosed && !Self.hasOtherDisplay }

    static var hasOtherDisplay: Bool {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetOnlineDisplayList(16, &displays, &count)
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }
}
