import AppKit
import Observation

/// The user's triggers, and which of them hold right now.
///
/// Nothing is read unless a trigger that is on asks about it, and nothing at all while
/// none is.
@MainActor
@Observable
final class Triggers {
    private(set) var all: [AwakeTrigger] = []
    /// The ones that hold.
    private(set) var met: Set<AwakeTrigger.ID> = []
    /// Ended by hand while they held. Each stays out of it until its rule has let go.
    private(set) var heldBack: Set<AwakeTrigger.ID> = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var load = ProcessorLoad()
    @ObservationIgnored private var last: (sensors: Set<Sensor>, read: Surroundings)?
    @ObservationIgnored private let meetings = Meetings()
    @ObservationIgnored private var folders: FolderWatch?
    @ObservationIgnored private var scripts: ScriptRunner?
    @ObservationIgnored private var signals = Signals()
    @ObservationIgnored private var speed = NetworkSpeed()
    @ObservationIgnored private var connections: ConnectionReader?
    /// Called when a reading that was being waited for is in.
    @ObservationIgnored var onChange: @MainActor @Sendable () -> Void = {}
    private static let storageKey = "awakeTriggers", focusKey = "awakeFocusIsOn"
    /// How often to read what does not announce itself.
    static let interval: TimeInterval = 10
    /// A busy agent has the app look several times a second, which says nothing new here.
    private static let fresh: TimeInterval = 2

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        all = SavedList.read(from: defaults.data(forKey: Self.storageKey))
    }

    // MARK: - Changing them

    /// Adds one, or changes the one with its id.
    func save(_ trigger: AwakeTrigger) {
        if let index = all.firstIndex(where: { $0.id == trigger.id }) { all[index] = trigger } else { all.append(trigger) }
        // What was ended was the old one.
        heldBack.remove(trigger.id)
        store()
    }

    func remove(_ id: AwakeTrigger.ID) {
        all.removeAll { $0.id == id }
        store()
    }

    /// Ends the ones that hold, by hand.
    func holdBack(_ ids: Set<AwakeTrigger.ID>) { heldBack.formUnion(ids.intersection(met)) }

    private func store() { defaults.set(try? JSONEncoder().encode(all), forKey: Self.storageKey) }

    // MARK: - Looking

    /// The ones that keep the Mac awake.
    var holding: [AwakeTrigger] { all.filter { $0.isOn && met.contains($0.id) && !heldBack.contains($0.id) } }

    /// Works out which hold. Returns when to look again, or nil if only something that
    /// announces itself can change that.
    func look(power: PowerReading, now: Date) -> Date? {
        let conditions = all.filter(\.isOn).flatMap(\.rule.all)
        guard !conditions.isEmpty else {
            if !met.isEmpty { met = [] }
            if !heldBack.isEmpty { heldBack = [] }
            (folders, scripts, connections) = (nil, nil, nil)
            return nil
        }
        let sensors = Set(conditions.compactMap(\.sensor))
        judge(read(sensors, power: power, now: now))
        return conditions.compactMap { $0.nextChange(after: now, .current) }.min().map { sensors.isEmpty ? $0 : min($0, now + Self.interval) }
            ?? (sensors.isEmpty ? nil : now + Self.interval)
    }

    func judge(_ surroundings: Surroundings) {
        let answers = Dictionary(uniqueKeysWithValues: all.filter(\.isOn).map { ($0.id, $0.rule.holds(in: surroundings)) })
        let new = Set(answers.filter { $0.value == true }.keys)
        if new != met { met = new }
        // Not being able to tell, as just after a sleep, is not letting go.
        let kept = heldBack.intersection(answers.filter { $0.value != false }.keys)
        if kept != heldBack { heldBack = kept }
    }

    func read(_ sensors: Set<Sensor>, power: PowerReading, now: Date) -> Surroundings {
        if let last, last.sensors == sensors, (0..<Self.fresh).contains(now.timeIntervalSince(last.read.date)) {
            var surroundings = last.read
            (surroundings.date, surroundings.power) = (now, power)
            return surroundings
        }
        var surroundings = Surroundings(date: now, power: power)
        defer { last = (sensors, surroundings) }
        watch(sensors)
        for sensor in sensors {
            switch sensor {
            case .calendar: surroundings.isInMeeting = meetings.isInMeeting(at: now)
            case .displays: (surroundings.displays, surroundings.isMirroring) = Displays.read().map { ($0.count, $0.isMirroring) } ?? (nil, nil)
            case .idle: surroundings.idle = ScreenCare.idleTime
            case .cpu: surroundings.cpu = load.read(at: now)
            case .capture: (surroundings.isPlayingSound, surroundings.isCapturing) = (Capture.isPlayingSound(), Capture.isCapturing())
            case .focus: surroundings.isFocused = defaults.bool(forKey: Self.focusKey)
            case .apps:
                surroundings.apps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                surroundings.appInFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            case .signals: surroundings.signals = signals
            case .usb: surroundings.usb = Set(Devices.usb().map(\.id))
            case .bluetooth: surroundings.bluetooth = Devices.bluetooth()?.connected
            case .audioOutput: surroundings.audioOutput = Devices.audioOutput()?.id
            case .drives: surroundings.drives = Set(Devices.drives().map(\.id))
            case .wifi: surroundings.wifi = Network.wifi()
            case .addresses:
                let interfaces = Network.interfaces()
                (surroundings.addresses, surroundings.hasVPN) = (interfaces.map(\.address), Network.hasVPN(interfaces))
            case .nameServers: surroundings.nameServers = Network.nameServers()
            case .traffic: surroundings.traffic = speed.read(at: now)
            case .connections:
                let reader = connections ?? ConnectionReader { [weak self] in
                    self?.last = nil
                    self?.onChange()
                }
                connections = reader
                surroundings.connections = reader.connections(now: now)
            case .logins: surroundings.hasRemoteLogin = Network.hasRemoteLogin()
            case .program(let name): surroundings.programs[name] = AwakeEnds.isRunning(process: name)
            case .folder(let path): surroundings.folders[path] = folders?.lastChange(in: path)
            case .script(let path, let seconds): surroundings.scripts[path] = scripts?.answer(of: path, every: Double(seconds), now: now)
            }
        }
        return surroundings
    }

    /// Starts and stops the readers that go on between looks.
    private func watch(_ sensors: Set<Sensor>) {
        let paths = Set(sensors.compactMap { if case .folder(let path) = $0 { path } else { nil } })
        if folders == nil, !paths.isEmpty { folders = FolderWatch() }
        folders?.watch(paths)
        let own = Set(sensors.compactMap { if case .script(let path, _) = $0 { path } else { nil } })
        if scripts == nil, !own.isEmpty {
            scripts = ScriptRunner { [weak self] in
                self?.last = nil
                self?.onChange()
            }
        }
        scripts?.keep(own)
    }

    /// Told by a link. Any trigger with that signal looks again.
    func setSignal(_ name: String, _ isOn: Bool, at now: Date = Date()) {
        signals.set(name, isOn, at: now)
        last = nil
    }

    /// Told by the Focus filter, which macOS runs when a Focus with it goes on or off.
    func setFocused(_ isOn: Bool) {
        defaults.set(isOn, forKey: Self.focusKey)
        last = nil
    }
}
