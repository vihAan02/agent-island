import Foundation
import Observation

/// One circle on screen: a session, where it sits, and how it is moving.
struct Bubble: Identifiable, Equatable {
    var session: AgentSession
    var motion: CircleMotion
    /// The side it sits on, or nil while it waits inside the notch for room.
    var side: IslandSide?
    /// Places out from the notch, among the circles showing on that side.
    var rank: Int

    var id: String { session.id }
}

/// Owns the reducer, the watchers, and the display state of the island.
///
/// Nothing here runs on a clock. Events from the watchers and the hooks come in, one
/// timer wakes it for the next thing that comes due, and `onChange` tells the panel
/// to draw. The rest is in `IslandModel+Pointer`, `IslandModel+Replies`, and
/// `IslandModel+Usage`.
@MainActor
@Observable
final class IslandModel {
    /// Sessions with a circle, leaving out the ones on their way out.
    private(set) var sessions: [AgentSession] = []
    /// Every circle, moving or not. The panel reads these frame by frame.
    @ObservationIgnored private(set) var bubbles: [Bubble] = []

    /// The circle whose card is open. Clicking the circle opens and closes it; only
    /// clicking the card itself opens the chat. A click anywhere else closes it too.
    private(set) var expandedID: String?
    /// The circle whose card is drawn: the open one, or one still folding away.
    @ObservationIgnored private(set) var cardID: String?
    /// 0 is the circle, 1 the full card. On a spring, so the circle pours down into
    /// the card and back up into itself.
    @ObservationIgnored private(set) var cardOpenness = SpringMotion(at: 0, now: .distantPast)
    /// The card's drop-down: the question or plan waiting, the timeline, and a field
    /// for the next message.
    private(set) var detailsOpen = false
    @ObservationIgnored private(set) var detailsOpenness = SpringMotion(at: 0, now: .distantPast)
    /// The side of the notch the card hangs on, from 0, the left, to 1, the right.
    @ObservationIgnored private(set) var cardSide = SpringMotion(at: 0, now: .distantPast)
    /// Clicking another circle turns the open card into that circle's: from 0, all the old
    /// one, to 1, all the new one.
    @ObservationIgnored private(set) var cardTurn = SpringMotion(at: 1, now: .distantPast)
    /// How far the point it pours out of still is from its circle, for a card that was given
    /// to another circle before it was all the way out.
    @ObservationIgnored private(set) var cardStray = SpringMotion(at: 0, now: .distantPast)
    /// The circle it is turning away from, and how much of its card there was to see.
    @ObservationIgnored private(set) var turningFrom: (id: String, clarity: Double)?

    /// Lines changed in each session folder, for the card.
    private(set) var diffs: [String: DiffState] = [:]
    @ObservationIgnored private var diffsReadAt: [String: Date] = [:]

    // Used by IslandModel+Pointer.
    @ObservationIgnored var hoveredID: String?
    /// True while the pointer is at the notch, which pulls tucked circles back out.
    @ObservationIgnored var isPeeking = false
    /// Where the pointer is, if that is near the island.
    @ObservationIgnored var pointer: CGPoint?
    @ObservationIgnored var press: Press?

    // Used by IslandModel+Flight.
    @ObservationIgnored var grab: IslandGrab?
    @ObservationIgnored var flight: IslandFlight?
    /// When the mouse button came up, if something is still held.
    @ObservationIgnored var buttonUpSince: Date?
    /// The real notch of the display it is passing over, which it pulls out of and runs into.
    @ObservationIgnored var notchPassed: NotchGeometry?
    /// The displays there are, except in tests.
    @ObservationIgnored var screens: @MainActor () -> [IslandScreen] = { IslandScreen.all }

    // Used by IslandModel+Replies.
    var asks: [String: PendingReply] = [:]
    var wakeChannels: [String: HookReplyChannel] = [:]
    var queuedMessages: [String: String] = [:]
    var pasting: Set<String> = []
    var replyNotices: [String: String] = [:]
    var activity: [String: [ActivityItem]] = [:]
    var drafts: [String: String] = [:]
    var picks: [String: [String: Set<String>]] = [:]

    // Used by IslandModel+Usage.
    var limits: [AgentKind: UsageLimits] = [:]
    /// How the meters look, for as long as this card is open.
    @ObservationIgnored var meterStyle = MeterStyle.rings
    /// The meter under the notch that is unfolded, and how far each of them is.
    var openMeter: Meter?
    /// Where it was clicked, until the pointer moves on.
    var openedAt: CGPoint?
    @ObservationIgnored var meterOpenness = Meter.allCases.map { _ in SpringMotion(at: 0, now: .distantPast) }
    /// How much room each of them needs once it is, which changes with what it has to say.
    @ObservationIgnored var meterRooms = Meter.allCases.map { _ in SpringMotion(at: MeterDetails.height(lines: MeterReading.mostLines), now: .distantPast) }
    @ObservationIgnored var limitsCheckedAt = Date.distantPast
    /// How often that was in a row with nothing to show for it.
    @ObservationIgnored var limitsTries = 0
    /// At a side of the screen, the island always shows the meters, and opens to say more:
    /// from 0, the rings, to 1, all of it.
    @ObservationIgnored var islandOpenness = SpringMotion(at: 0, now: .distantPast)
    /// It is open, or still folding up.
    @ObservationIgnored var isIslandOut = false
    /// The circle whose card was opened last. The island goes on showing that agent.
    var lastOpened: String?

    /// Where the notch is. The panel sets it, and sets it again when screens change.
    var geometry: NotchGeometry {
        get { place }
        set { move(to: newValue) }
    }
    @ObservationIgnored private var place = NotchGeometry.current()

    func move(to new: NotchGeometry, startsOver: Bool = false, now: Date = Date()) {
        if startsOver { bubbles = [] }
        let old = place
        guard new != old else { return startsOver ? rebuild(now: now) : () }
        place = new
        if new.edge != old.edge { putAway() }
        if cardID != nil, new.isVertical {
            // A card on its way in stays where it is too, though the window is another size.
            let y = IslandLayout.cardRect(side: cardSide.value(at: now), geometry: old, details: max(0, detailsOpenness.value(at: now))).minY
            cardSide = SpringMotion(at: (y + old.origin.y - new.origin.y + ExpandedCard.size(details: 0).height / 2) / new.panelFrame.height, now: now)
        }
        // Its circles are still on their way in, and stay where they are on the screen.
        if flight != nil {
            for index in bubbles.indices { bubbles[index].motion.shift(dx: old.origin.x - new.origin.x, dy: old.origin.y - new.origin.y) }
        }
        rebuild(now: now)
    }

    /// Which circles sit on which side, in order out from the notch.
    @ObservationIgnored var arrangement = IslandArrangement(capacity: NotchGeometry.maximumPerSide)

    /// Called when there is something new to draw.
    @ObservationIgnored var onChange: () -> Void = {}

    let settings: IslandSettings
    /// What keeps the Mac awake until the chosen sessions finish.
    let awake = AwakeController()
    @ObservationIgnored var reducer = SessionReducer()
    /// The gap between the two clocks, which grows by however long the Mac sleeps.
    @ObservationIgnored private var clockGap: TimeInterval?
    @ObservationIgnored private var hookServer: HookSocketServer?
    @ObservationIgnored private var claudeWatcher: ClaudeWatcher?
    @ObservationIgnored private var codexWatcher: CodexWatcher?
    @ObservationIgnored private var timer: Timer?
    /// When the timer goes off.
    @ObservationIgnored private(set) var nextLook: Date?
    /// How a chat is opened, except in tests.
    @ObservationIgnored var opener: @MainActor (AgentSession) -> Void = SessionOpener.open

    init(settings: IslandSettings) {
        self.settings = settings
        place = .current(settings.dock)
    }


    // MARK: - Lifecycle

    func start() {
        let server = HookSocketServer { [weak self] link in
            Task { @MainActor in self?.follow(link) }
        } onEvent: { [weak self] hook, reply in
            // With no model to hold it, the reply channel closes and the hook goes on
            // without an answer.
            Task { @MainActor in self?.handle(hook, reply: reply) }
        }
        do {
            try server.start()
            hookServer = server
        } catch {
            NSLog("Agent Island: hook socket unavailable: \(error)")
        }
        settings.onChange = { [weak self] in
            self?.syncWatchers()
            self?.placeIsland(flies: true)
            self?.rebuild()
        }
        awake.onTurn = { [weak self] in self?.tell($0) }
        awake.start(settings: settings) { [weak self] in self?.rebuild() }
        syncWatchers()
        rebuild()
    }

    /// Starts and stops the watchers to match the settings.
    ///
    /// Switching an agent off sends its circles back into the notch. Switching it on
    /// starts a fresh watcher, whose first scan brings live sessions straight back.
    private func syncWatchers() {
        let emit: @Sendable ([AgentEvent]) -> Void = { [weak self] events in
            Task { @MainActor in self?.handle(events) }
        }
        if settings.watchClaude != (claudeWatcher != nil) {
            prepare(.claude, on: settings.watchClaude)
            claudeWatcher = settings.watchClaude ? ClaudeWatcher(emit: emit) : nil
        }
        if settings.watchCodex != (codexWatcher != nil) {
            prepare(.codex, on: settings.watchCodex)
            codexWatcher = settings.watchCodex ? CodexWatcher(emit: emit) : nil
        }
    }

    private func prepare(_ kind: AgentKind, on: Bool) {
        if on { reducer.dropRetiring(kind: kind) } else { reducer.retireAll(kind: kind) }
    }

    // MARK: - Events

    func handle(_ events: [AgentEvent], now: Date = Date()) {
        // Hooks keep arriving whatever the toggles say, and a watcher that was just
        // stopped can still have an event in flight.
        for event in events where settings.isWatching(event.kind) {
            record(event)
            reducer.apply(event, now: now)
            if case .hook(let hook) = event { claudeWatcher?.heard(hook) }
        }
        dropSettledAsks()
        rebuild(now: now)
    }

    /// Tells the sessions if the Mac has slept since the last time. Goes by the clocks, since
    /// the app can also run for a moment in the middle of a sleep, when nothing says so.
    func noteSleep(now: Date, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let ahead = now.timeIntervalSince1970 - uptime
        if let clockGap, ahead - clockGap > 60 { reducer.noteWake(at: now) }
        clockGap = ahead
    }

    /// Recomputes who is out, where everyone sits, and when to look again.
    func rebuild(now: Date = Date()) {
        noteSleep(now: now)
        reducer.tick(now: now)
        // A circle goes for good once its session has ended and it is out of sight. One
        // that merely tucked itself away keeps its place.
        for bubble in bubbles where bubble.session.isRetiring && bubble.motion.isHidden(at: now) && press?.id != bubble.id {
            let isRetiring = reducer.session(id: bubble.id)?.isRetiring
            if isRetiring == true { reducer.drop(id: bubble.id) }
            if isRetiring != false { forget(bubble.session) }
        }

        let visible = reducer.visibleSessions
        let motions = Dictionary(uniqueKeysWithValues: bubbles.map { ($0.id, $0.motion) })
        arrangement.preferredSide = settings.newCircleSide
        arrangement.sync(with: visible.map(\.id))
        if let press, !visible.contains(where: { $0.id == press.id }) { self.press = nil }
        if let expandedID, visible.first(where: { $0.id == expandedID })?.isRetiring != false { closeCard(now: now) }

        // Retiring or tucking slides a circle in; news, a peek, or switching tucking off
        // brings it back out.
        let placement = press?.preview ?? arrangement
        let out = flight != nil ? [] : Set(visible.filter { session in
            let isHeld = press?.id == session.id || expandedID == session.id
            return !session.isRetiring && placement.side(of: session.id) != nil && (isHeld
                || !CircleMotion.shouldTuck(session, tuckAfter: settings.tucksAfter, isPeeking: isPeeking, now: now))
        }.map(\.id))
        // Places count only the circles showing, so the rest close up around a tucked
        // one. While dragging, the others make room for the drop.
        let showing = out.union(motions.filter { !$0.value.isHidden(at: now) }.keys)
        makeMeterRoom(among: visible.filter { !$0.isRetiring }, now: now)

        bubbles = visible.map { session in
            let id = session.id, side = placement.side(of: id)
            let rank = side.map { placement.ids(on: $0).prefix { $0 != id }.filter(showing.contains).count } ?? 0
            let place = geometry.slotCenter(side: side ?? .left, rank: rank, room: islandRoom)
            var motion = motions[id] ?? CircleMotion(at: place, now: now)
            motion.move(to: place, at: now)
            motion.setOut(out.contains(id), at: now)
            motion.setHovered(hoveredID == id, at: now)
            return Bubble(session: session, motion: motion, side: side, rank: rank)
        }.sorted { ($0.side == .left ? 0 : $0.side == .right ? 1 : 2, $0.rank) < ($1.side == .left ? 0 : $1.side == .right ? 1 : 2, $1.rank) }

        let live = bubbles.map(\.session).filter { !$0.isRetiring }
        if live != sessions { sessions = live }
        if let expandedID {
            // The card goes to whichever side its circle is on.
            let side = cardSide(of: expandedID)
            if cardSide.to != side { cardSide.retarget(to: side, at: now, tuning: .cardOpen) }
            refreshDiff(for: expandedID, now: now)
        }
        // Only when it is really watching, and not in a test or a demo.
        if claudeWatcher != nil, let (session, interval) = limitsWanted { refreshLimits(for: session, every: interval, now: now) }
        scheduleRebuild(now: now, awakeLook: awake.update(from: reducer, settings: settings, now: now))
        onChange()
    }

    /// Sets the one timer for whatever comes due next.
    private func scheduleRebuild(now: Date, awakeLook: Date?) {
        var due = [reducer.nextDue, awakeLook]
        for bubble in bubbles {
            // The others close up around one that is on its way in, once it has got there.
            if bubble.session.isRetiring || !bubble.motion.isOut && !bubble.motion.isHidden(at: now) {
                due.append(bubble.motion.settlesAt)
            } else if let tucksAfter = settings.tucksAfter, bubble.motion.isOut, !bubble.session.status.demandsAttention,
                      !isPeeking, press?.id != bubble.id, expandedID != bubble.id {
                due.append(bubble.session.statusChangedAt.addingTimeInterval(tucksAfter))
            }
        }
        if let session = expandedID.flatMap(reducer.session), session.status == .working || session.status == .plan,
           let readAt = diffsReadAt[session.cwd] {
            due.append(readAt.addingTimeInterval(Self.diffInterval))
        }
        if claudeWatcher != nil, let (session, interval) = limitsWanted, session.kind == .claude {
            due.append(limitsCheckedAt.addingTimeInterval(interval))
        }
        nextLook = due.compactMap(\.self).min()
        timer?.invalidate()
        timer = nextLook.map { date in
            let wait = max(0.02, date.timeIntervalSince(now) + 0.01)
            let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuild() }
            }
            timer.tolerance = min(1, wait * 0.1)
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
    }

    /// Sends a circle that was just let go of on to its place, at the speed it had.
    func throwCircle(_ id: String, from point: CGPoint, velocity: CGVector, now: Date) {
        guard let index = bubbles.firstIndex(where: { $0.id == id }) else { return }
        bubbles[index].motion.land(at: bubbles[index].motion.restingPlace, from: point, velocity: velocity, at: now)
        onChange()
    }

    /// Drops everything kept for a session that has gone.
    private func forget(_ session: AgentSession) {
        forgetConversation(session.id)
        if session.kind == .claude { claudeWatcher?.ended(session: session.nativeID) }
    }

    /// Hides a circle until its session next gets a message.
    func dismiss(id: String) {
        reducer.dismiss(id: id)
        rebuild()
    }

    /// Opens the chat itself, which leaves nothing for the card to say.
    func open(id: String) {
        if let session = reducer.session(id: id) { opener(session) }
        expand(nil)
    }

    /// A one-line roll call, for the menu and the window.
    var summary: String {
        guard !sessions.isEmpty else { return "No agents running" }
        let working = sessions.count { $0.status == .working }
        let waiting = sessions.count { $0.status == .question }
        var parts = ["\(sessions.count) session\(sessions.count == 1 ? "" : "s")"]
        if working > 0 { parts.append("\(working) working") }
        if waiting > 0 { parts.append("\(waiting) waiting for you") }
        return parts.joined(separator: " \u{00b7} ")
    }

    // MARK: - Card

    /// Opens a circle's card, or closes the open one. With a card already out, that card
    /// turns into the new circle's.
    func expand(_ id: String?, now: Date = Date()) {
        // Not on an island that is on its way somewhere.
        guard id == nil || flight == nil else { return }
        let didFold = foldIsland(now: now)
        guard id != expandedID else { return didFold ? rebuild(now: now) : () }
        guard let id else {
            closeCard(now: now)
            // Its circle was only out for the card, and may have to go back in.
            return rebuild(now: now)
        }
        let staysDropped = expandedID != nil && detailsOpen, isOut = cardID != nil
        // Never under an open card, or one that a click in the settings has just closed: the
        // notch would jump from one size to the other.
        if expandedID == nil { meterStyle = settings.meterStyle }
        (expandedID, lastOpened) = (id, id)
        if let cardID, cardID != id {
            let turned = cardTurn.value(at: now)
            // Going back to the one it was just leaving picks up from there.
            let isBack = turningFrom?.id == id && !cardTurn.isSettled(at: now)
            turningFrom = (cardID, isBack ? 1 : CardFrame.arrival(turned))
            cardTurn = SpringMotion(from: isBack ? 1 - turned : 0, to: 1, velocity: isBack ? -cardTurn.velocity(at: now) : 0,
                                    start: now, tuning: .cardOpen)
            let places = [cardID, id].compactMap { id in bubbles.first { $0.id == id }.map { geometry.turned($0.motion.place(at: now)).x } }
            let stray = cardStray.value(at: now) + (places.count == 2 ? places[0] - places[1] : 0)
            cardStray = SpringMotion(from: stray, to: 0, velocity: cardStray.velocity(at: now), start: now, tuning: .cardOpen)
        } else if !isOut {
            cardOpenness = SpringMotion(at: 0, now: now)
            cardSide = SpringMotion(at: cardSide(of: id), now: now)
            cardStray = SpringMotion(at: 0, now: now)
        }
        cardID = id
        cardOpenness.retarget(to: 1, at: now, tuning: .cardOpen)
        // A question or a plan waiting on the user opens straight onto it, and a card
        // that was dropped down stays that way.
        setDetailsOpen(asks[id] != nil || staysDropped, animated: isOut, now: now)
        diffsReadAt = [:]
        rebuild(now: now)
    }

    /// Folds the card back into its circle.
    private func closeCard(now: Date) {
        expandedID = nil
        cardOpenness.retarget(to: 0, at: now, tuning: .cardClose)
        setDetailsOpen(false, now: now)
    }

    func setDetailsOpen(_ open: Bool, animated: Bool = true, now: Date = Date()) {
        detailsOpen = open
        if animated {
            detailsOpenness.retarget(to: open ? 1 : 0, at: now, tuning: open ? .cardOpen : .cardClose)
        } else {
            detailsOpenness = SpringMotion(at: open ? 1 : 0, now: now)
        }
        onChange()
    }

    /// Where the card of a circle goes, as `IslandLayout.cardRect` takes it.
    func cardSide(of id: String) -> Double {
        guard let bubble = bubbles.first(where: { $0.id == id }) else { return 0 }
        return geometry.isVertical ? bubble.motion.restingPlace.y / geometry.panelFrame.height : bubble.side == .right ? 1 : 0
    }

    /// Whether the island takes more than the strip its circles are in.
    var isAnythingOut: Bool { cardID != nil || isIslandOut || flight != nil }

    /// Drops whatever is open at once, for an island that is somewhere else now.
    private func putAway() {
        (expandedID, cardID, turningFrom, openMeter, press) = (nil, nil, nil, nil, nil)
        (detailsOpen, isIslandOut, hoveredID, isPeeking) = (false, false, nil, false)
        cardOpenness = SpringMotion(at: 0, now: .distantPast)
        islandOpenness = cardOpenness
        meterOpenness = Meter.allCases.map { _ in cardOpenness }
    }

    /// Lets the card go once it has folded back into its circle, and an island at a side of
    /// the screen once it is back to its rings.
    func putAwayClosedCard(at now: Date) {
        if isIslandOut, openMeter == nil, islandOpenness.isSettled(at: now) {
            isIslandOut = false
            onChange()
        }
        guard cardID != nil, expandedID == nil, cardOpenness.isSettled(at: now) else { return }
        (cardID, turningFrom) = (nil, nil)
        cardTurn = SpringMotion(at: 1, now: now)
        // At a side, the meters have nothing to do with the card.
        if !geometry.isVertical {
            openMeter = nil
            for index in meterOpenness.indices { meterOpenness[index] = SpringMotion(at: 0, now: now) }
        }
        onChange()
    }

    /// Whether the card, or the notch above it, still has somewhere to go.
    func isCardMoving(at now: Date) -> Bool {
        if flight != nil { return true }
        let card = cardID == nil ? [] : [cardOpenness, detailsOpenness, cardSide, cardTurn, cardStray]
        return isAnythingOut && (card + [islandOpenness] + meterOpenness + meterRooms).contains { !$0.isSettled(at: now) }
    }

    /// The session a card is about, which can be one that is just leaving.
    func sessionOnCard(_ id: String) -> AgentSession? {
        sessions.first { $0.id == id } ?? bubbles.first { $0.id == id }?.session
    }

    private static let diffInterval: TimeInterval = 3

    /// Reads the session folder's `+x −y` off the main thread, at most every few seconds.
    private func refreshDiff(for id: String, now: Date) {
        guard let cwd = reducer.session(id: id)?.cwd, !cwd.isEmpty else { return }
        if let readAt = diffsReadAt[cwd], now.timeIntervalSince(readAt) < Self.diffInterval { return }
        diffsReadAt[cwd] = now
        Task {
            let stat = await Task.detached(priority: .utility) { GitDiffStat.compute(in: cwd) }.value
            let state = stat.map(DiffState.ready) ?? .unavailable
            if diffs[cwd] != state { diffs[cwd] = state }
        }
    }

    #if DEBUG
    func showDiff(_ state: DiffState, for cwd: String) { diffs[cwd] = state }
    #endif
}
