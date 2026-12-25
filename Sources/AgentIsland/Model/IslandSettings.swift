import Foundation
import Observation

/// User preferences, stored in the standard defaults for the app.
@MainActor
@Observable
final class IslandSettings {
    enum Visibility: String, CaseIterable, Identifiable {
        /// The circle stays out for as long as the agent is working. The default.
        case stayWhileWorking
        /// The circle pops out on a change, then tucks back into the notch.
        case popThenTuck

        var id: Self { self }
        var label: String { self == .stayWhileWorking ? "Stay out while working" : "Pop, then tuck back" }
    }

    /// Called after any change, so the island can follow without a relaunch.
    @ObservationIgnored var onChange: () -> Void = {}
    private let defaults: UserDefaults

    var watchClaude: Bool { didSet { save(watchClaude, "watchClaude") } }
    var watchCodex: Bool { didSet { save(watchCodex, "watchCodex") } }
    var visibility: Visibility { didSet { save(visibility.rawValue, "visibility") } }
    /// How long a circle waits before tucking back, in "pop, then tuck" mode.
    var tuckAfter: TimeInterval { didSet { save(tuckAfter, "tuckAfter") } }
    var codexPetID: String { didSet { save(codexPetID, "codexPetID") } }
    /// Which edge of which display the island sits at.
    var dock: IslandDock { didSet { if let data = try? JSONEncoder().encode(dock) { save(data, "dock") } } }
    /// Which side of the notch new circles appear on. Left is above an island at a side. Any circle can be dragged across.
    var newCircleSide: IslandSide { didSet { save(newCircleSide.rawValue, "newCircleSide") } }
    /// A message typed on a card is pasted into its chat in the Claude app, then sent
    /// with Return. Off, it is only pasted, to send from there.
    var pasteSends: Bool { didSet { save(pasteSends, "pasteSends") } }
    /// How the meters under the notch look. A card that is already open keeps what it has.
    var meterStyle: MeterStyle { didSet { save(meterStyle.rawValue, "meterStyle") } }

    // Keeping the Mac awake.
    var awakeWhenNeeded: AwakePolicy.WhenNeeded { didSet { save(awakeWhenNeeded.rawValue, "awakeWhenNeeded") } }
    var awakeWait: TimeInterval { didSet { save(awakeWait, "awakeWait") } }
    var awakeWithLidClosed: Bool { didSet { save(awakeWithLidClosed, "awakeWithLidClosed") } }
    var awakeWithDisplayOn: Bool { didSet { save(awakeWithDisplayOn, "awakeWithDisplayOn") } }
    /// The charge, in percent, at which the Mac may sleep whatever else is going on.
    var awakeBatteryFloor: Int { didSet { save(awakeBatteryFloor, "awakeBatteryFloor") } }
    var awakeStopsInLowPower: Bool { didSet { save(awakeStopsInLowPower, "awakeStopsInLowPower") } }
    var awakeHeatLimit: Heat { didSet { save(awakeHeatLimit.rawValue, "awakeHeatLimit") } }
    /// Start the screen saver after this long, on a display that is kept on. 0 for never.
    var awakeSaverAfter: TimeInterval { didSet { save(awakeSaverAfter, "awakeSaverAfter") } }
    /// The apps it leaves alone, by bundle id, with their names.
    var awakeSaverExceptions: [String: String] { didSet { save(awakeSaverExceptions, "awakeSaverExceptions") } }
    var awakeDarkensLid: Bool { didSet { save(awakeDarkensLid, "awakeDarkensLid") } }
    /// How long a trigger ended by hand stays ended, in seconds. Zero is until its rule has let go.
    var awakeRestartAfter: TimeInterval { didSet { save(awakeRestartAfter, "awakeRestartAfter") } }
    /// While nobody is here: when to lock the screen, and how often to move the mouse, in
    /// seconds. Zero is never.
    var awakeLockAfter: TimeInterval { didSet { save(awakeLockAfter, "awakeLockAfter") } }
    var awakeMoveEvery: TimeInterval { didSet { save(awakeMoveEvery, "awakeMoveEvery") } }
    /// Drives to keep from sleeping, by id, with their names.
    var awakeDrives: [String: String] { didSet { save(awakeDrives, "awakeDrives") } }
    var awakeKeepsHistory: Bool { didSet { save(awakeKeepsHistory, "awakeKeepsHistory") } }
    var menuIcon: MenuIcon { didSet { save(menuIcon.rawValue, "menuIcon") } }
    /// Draw the user's own image in one color, as macOS draws its own icons.
    var menuIconIsPlain: Bool { didSet { save(menuIconIsPlain, "menuIconIsPlain") } }
    /// Goes up when the user's own image is another one.
    var menuIconVersion = 0
    /// Say so when the Mac starts to be kept awake, and when that ends. No sound is empty.
    var awakeNotifies: Bool { didSet { save(awakeNotifies, "awakeNotifies") } }
    var awakeStartSound: String { didSet { save(awakeStartSound, "awakeStartSound") } }
    var awakeEndSound: String { didSet { save(awakeEndSound, "awakeEndSound") } }
    /// By `HotKeys.Action`.
    var hotKeys: [String: HotKey] { didSet { if let data = try? JSONEncoder().encode(hotKeys) { save(data, "hotKeys") } } }
    /// Run when the Mac starts to be kept awake, and when that ends. Empty for none.
    var awakeStartScript: String { didSet { save(awakeStartScript, "awakeStartScript") } }
    var awakeEndScript: String { didSet { save(awakeEndScript, "awakeEndScript") } }
    var awakeAtLaunch: LaunchTimer { didSet { save(awakeAtLaunch.rawValue, "awakeAtLaunch") } }
    /// What a right-click on the menu bar icon, the menu's own switch, and the key start.
    var awakeSwitch: LaunchTimer { didSet { save(awakeSwitch.rawValue, "awakeSwitch") } }
    var awakeShowsTime: Bool { didSet { save(awakeShowsTime, "awakeShowsTime") } }
    // What ends a timer early. A session is only ever ended by its chat.
    var awakeEndsOnSleep: Bool { didSet { save(awakeEndsOnSleep, "awakeEndsOnSleep") } }
    var awakeEndsOnUserSwitch: Bool { didSet { save(awakeEndsOnUserSwitch, "awakeEndsOnUserSwitch") } }
    /// Let the Mac sleep until a usage limit resets.
    var awakeSleepsAtLimit: Bool { didSet { save(awakeSleepsAtLimit, "awakeSleepsAtLimit") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        watchClaude = defaults.object(forKey: "watchClaude") as? Bool ?? true
        watchCodex = defaults.object(forKey: "watchCodex") as? Bool ?? true
        visibility = defaults.string(forKey: "visibility").flatMap(Visibility.init) ?? .stayWhileWorking
        tuckAfter = defaults.object(forKey: "tuckAfter") as? Double ?? 5
        codexPetID = defaults.string(forKey: "codexPetID") ?? PetCatalog.preferredPetID()
        newCircleSide = defaults.string(forKey: "newCircleSide").flatMap(IslandSide.init) ?? .left
        dock = defaults.data(forKey: "dock").flatMap { try? JSONDecoder().decode(IslandDock.self, from: $0) } ?? IslandDock()
        pasteSends = defaults.object(forKey: "pasteSends") as? Bool ?? true
        meterStyle = defaults.string(forKey: "meterStyle").flatMap(MeterStyle.init) ?? .rings
        awakeWhenNeeded = defaults.string(forKey: "awakeWhenNeeded").flatMap(AwakePolicy.WhenNeeded.init) ?? .wait
        awakeWait = defaults.object(forKey: "awakeWait") as? Double ?? 1800
        awakeWithLidClosed = defaults.object(forKey: "awakeWithLidClosed") as? Bool ?? true
        awakeWithDisplayOn = defaults.object(forKey: "awakeWithDisplayOn") as? Bool ?? false
        awakeBatteryFloor = defaults.object(forKey: "awakeBatteryFloor") as? Int ?? 15
        awakeStopsInLowPower = defaults.object(forKey: "awakeStopsInLowPower") as? Bool ?? false
        awakeHeatLimit = (defaults.object(forKey: "awakeHeatLimit") as? Int).flatMap(Heat.init) ?? .hot
        awakeSaverAfter = defaults.object(forKey: "awakeSaverAfter") as? Double ?? 0
        awakeSaverExceptions = defaults.dictionary(forKey: "awakeSaverExceptions") as? [String: String] ?? [:]
        awakeDarkensLid = defaults.object(forKey: "awakeDarkensLid") as? Bool ?? true
        awakeRestartAfter = defaults.object(forKey: "awakeRestartAfter") as? Double ?? 0
        awakeLockAfter = defaults.object(forKey: "awakeLockAfter") as? Double ?? 0
        awakeMoveEvery = defaults.object(forKey: "awakeMoveEvery") as? Double ?? 0
        awakeDrives = defaults.dictionary(forKey: "awakeDrives") as? [String: String] ?? [:]
        awakeKeepsHistory = defaults.object(forKey: "awakeKeepsHistory") as? Bool ?? true
        menuIcon = defaults.string(forKey: "menuIcon").flatMap(MenuIcon.init) ?? .circles
        menuIconIsPlain = defaults.object(forKey: "menuIconIsPlain") as? Bool ?? true
        awakeNotifies = defaults.object(forKey: "awakeNotifies") as? Bool ?? false
        awakeStartSound = defaults.string(forKey: "awakeStartSound") ?? ""
        awakeEndSound = defaults.string(forKey: "awakeEndSound") ?? ""
        hotKeys = defaults.data(forKey: "hotKeys").flatMap { try? JSONDecoder().decode([String: HotKey].self, from: $0) } ?? [:]
        awakeStartScript = defaults.string(forKey: "awakeStartScript") ?? ""
        awakeEndScript = defaults.string(forKey: "awakeEndScript") ?? ""
        awakeAtLaunch = defaults.string(forKey: "awakeAtLaunch").flatMap(LaunchTimer.init) ?? .off
        awakeSwitch = defaults.string(forKey: "awakeSwitch").flatMap(LaunchTimer.init) ?? .agents
        awakeShowsTime = defaults.object(forKey: "awakeShowsTime") as? Bool ?? false
        awakeEndsOnSleep = defaults.object(forKey: "awakeEndsOnSleep") as? Bool ?? true
        awakeEndsOnUserSwitch = defaults.object(forKey: "awakeEndsOnUserSwitch") as? Bool ?? false
        awakeSleepsAtLimit = defaults.object(forKey: "awakeSleepsAtLimit") as? Bool ?? true
    }

    func isWatching(_ kind: AgentKind) -> Bool { kind == .claude ? watchClaude : watchCodex }

    /// How long news stays out before its circle tucks away, or nil when it never does.
    var tucksAfter: TimeInterval? { visibility == .popThenTuck ? tuckAfter : nil }

    var awakePolicy: AwakePolicy {
        AwakePolicy(whenNeeded: awakeWhenNeeded, neededWait: awakeWait, batteryFloor: awakeBatteryFloor, stopsInLowPowerMode: awakeStopsInLowPower,
                    heatLimit: awakeHeatLimit, sleepsAtLimit: awakeSleepsAtLimit)
    }

    private func save(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        onChange()
    }
}

/// What to start whenever the app does, or with one click.
enum LaunchTimer: String, CaseIterable, Identifiable {
    case off, agents, halfHour, hour, twoHours, fiveHours, forever
    var id: Self { self }

    func end(from now: Date) -> AwakeSession.End? {
        switch self {
        case .off: nil
        case .agents: .agents
        case .halfHour: .date(now + 1800)
        case .hour: .date(now + 3600)
        case .twoHours: .date(now + 7200)
        case .fiveHours: .date(now + 18000)
        case .forever: .never
        }
    }
}
