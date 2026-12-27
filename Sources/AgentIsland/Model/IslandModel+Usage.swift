import Foundation

/// The meters under the notch: the plan's limits, and the context of the open card's agent.
extension IslandModel {
    /// Figures older than this are fetched again, for as long as a card is open.
    static let limitsInterval: TimeInterval = 120
    /// And for the rings of an island at a side, which are always there, while Claude works.
    static let ringsInterval: TimeInterval = 600

    /// Unfolds a meter to say more, or folds it up again. One is open at a time.
    func toggleMeter(_ meter: Meter, now: Date = Date()) {
        // Something else than the pointer can do this too.
        openedAt = pointer.flatMap { metersRect?.contains($0) == true ? $0 : nil }
        if geometry.isVertical { return toggleIsland(meter, now: now) }
        makeMeterRoom(among: sessions, now: now)
        openMeter = openMeter == meter ? nil : meter
        unfoldMeters(now: now)
        onChange()
    }

    private func unfoldMeters(now: Date) {
        for meter in Meter.allCases {
            let isOpen = meter == openMeter
            meterOpenness[meter.rawValue].retarget(to: isOpen ? 1 : 0, at: now, tuning: isOpen ? .cardOpen : .cardClose)
        }
    }

    /// Gives every meter the room it needs for what it has to say. One that is in view grows or
    /// shrinks to it.
    func makeMeterRoom(among sessions: [AgentSession], now: Date) {
        let session = geometry.isVertical ? islandSession(among: sessions) : cardID.flatMap { id in sessions.first { $0.id == id } ?? sessionOnCard(id) }
        guard let session else { return }
        for (index, reading) in MeterReading.all(session: session, limits: limits[session.kind], now: now).enumerated() {
            let room = MeterDetails.height(lines: reading.lines.count)
            if isAnythingOut, meterOpenness[index].value(at: now) > 0.01 {
                meterRooms[index].retarget(to: room, at: now)
            } else {
                meterRooms[index] = SpringMotion(at: room, now: now)
            }
        }
    }

    // MARK: - At a side of the screen

    /// Opens the island on one of its meters, turns it to another, or folds it up again. It
    /// and a card are never open together.
    private func toggleIsland(_ meter: Meter, now: Date) {
        if openMeter == meter { return expand(nil, now: now) }
        if expandedID != nil { expand(nil, now: now) }
        makeMeterRoom(among: sessions, now: now)
        openMeter = meter
        if isIslandOut {
            unfoldMeters(now: now)
        } else {
            meterOpenness = Meter.allCases.map { SpringMotion(at: $0 == meter ? 1 : 0, now: now) }
        }
        isIslandOut = true
        islandOpenness.retarget(to: 1, at: now, tuning: .cardOpen)
        rebuild(now: now)
    }

    /// False when it was not open. The circles still have to be told.
    func foldIsland(now: Date) -> Bool {
        guard geometry.isVertical, openMeter != nil else { return false }
        openMeter = nil
        islandOpenness.retarget(to: 0, at: now, tuning: .cardClose)
        return true
    }

    /// How far the circles move aside for the open island.
    var islandRoom: CGFloat {
        guard geometry.isVertical, let openMeter else { return 0 }
        return (SideMeters.openSize(room: meterRooms[openMeter.rawValue].to).height - geometry.islandRect.height) / 2
    }

    /// Whose figures the island shows: the agent whose card was opened last, or else the one
    /// that something happened to last.
    var islandSession: AgentSession { islandSession(among: sessions) }

    private func islandSession(among sessions: [AgentSession]) -> AgentSession {
        sessions.first { $0.id == lastOpened } ?? sessions.max { ($0.statusChangedAt, $0.id) < ($1.statusChangedAt, $1.id) }
            ?? AgentSession(id: "", kind: limits[.claude] == nil && limits[.codex] != nil ? .codex : .claude)
    }

    /// Whose limits to look up, and how often, if they show anywhere.
    var limitsWanted: (AgentSession, TimeInterval)? {
        if let session = expandedID.flatMap(reducer.session) { return (session, Self.limitsInterval) }
        guard geometry.isVertical else { return nil }
        if openMeter != nil { return (islandSession, Self.limitsInterval) }
        // In plan mode too, but not while a plan or a question waits for an answer.
        let isWorking = sessions.contains { $0.kind == .claude && reducer.progress(of: $0.id)?.stage == .working }
        // With nobody at work and nothing known, a few tries are enough. There may be no plan.
        return isWorking || limits[.claude] == nil && limitsTries < 3 ? (islandSession, Self.ringsInterval) : nil
    }

    /// Keeps the newest figures for each agent's plan. False if these are not.
    @discardableResult
    func keep(_ new: UsageLimits?, for kind: AgentKind) -> Bool {
        guard let new, new.readAt > limits[kind]?.readAt ?? .distantPast else { return false }
        limits[kind] = new
        if kind == .claude { limitsTries = 0 }
        return true
    }

    /// Keeps them and shows them.
    func note(_ new: UsageLimits?, for kind: AgentKind, now: Date = Date()) {
        guard keep(new, for: kind) else { return }
        // An open meter may have more to say now, or less, and the circles make room for that.
        if openMeter != nil { rebuild(now: now) } else { onChange() }
    }

    /// Looks up the Claude plan's limits while they show. Codex writes its own
    /// down after every answer, so those come in with everything else it does.
    func refreshLimits(for session: AgentSession, every interval: TimeInterval, now: Date) {
        guard session.kind == .claude, now.timeIntervalSince(limitsCheckedAt) >= interval else { return }
        limitsCheckedAt = now
        limitsTries += 1
        let pid = session.pid
        Task {
            // What is on disk shows at once, and is often recent enough.
            note(await Task.detached(priority: .utility) { ClaudeLimits.read() }.value, for: .claude)
            if let readAt = limits[.claude]?.readAt, now.timeIntervalSince(readAt) < interval { return }
            note(await Task.detached(priority: .utility) { ClaudeLimits.refresh(pid: pid) }.value, for: .claude)
        }
    }
}
