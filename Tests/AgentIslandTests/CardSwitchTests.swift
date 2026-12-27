import AppKit
import SwiftUI
import Testing

@testable import AgentIsland

/// One card for whichever circle was clicked last, and the notch reaching down beside it.
@Suite("Switching cards, and the meters under the notch")
@MainActor
struct CardSwitchTests {
    private let geometry = NotchGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                         notch: CGRect(x: 663.5, y: 0, width: 185, height: 32), form: .realNotch)
    private let start = Date()
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    /// Two circles on the left, `a` and `b`, and `c` on the right.
    private func island(_ settings: IslandSettings = IslandSettings()) throws -> IslandModel {
        let model = IslandModel(settings: settings)
        model.geometry = geometry
        model.handle(["a", "b", "c"].map { .hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: $0)) }, now: start)
        for (id, side) in [("a", IslandSide.left), ("b", .left), ("c", .right)] {
            model.arrangement = try #require(model.arrangement.moving("claude:\(id)", to: side, at: 0))
        }
        model.rebuild(now: start)
        return model
    }

    private func click(_ id: String, in model: IslandModel, at time: Double) throws {
        let circle = try #require(model.bubbles.first { $0.id == "claude:\(id)" }).motion.restingPlace
        model.pressBegan(on: try #require(model.circle(at: circle)), at: circle, now: at(time))
        model.pressEnded(at: circle, now: at(time))
    }

    private func card(_ model: IslandModel, at time: Double) throws -> CardFrame {
        try #require(CardFrame(of: model, circles: IslandLayout.circles(of: model, at: at(time)), at: at(time)))
    }

    @Test("Clicking another circle turns the open card into that one's, without closing it")
    func turns() throws {
        let model = try island()
        try click("a", in: model, at: 3)
        let before = try card(model, at: 6)
        try click("b", in: model, at: 6)
        #expect(model.expandedID == "claude:b")

        for step in stride(from: 6, through: 8, by: 1.0 / 60) {
            let card = try card(model, at: step)
            #expect(card.id == "claude:b")
            #expect(card.visible == before.visible, "the card itself stays where it is")
        }
        #expect(try card(model, at: 6).faces.map(\.id) == ["claude:a"], "it starts out as the old one")
        let halfway = try card(model, at: 6.12).faces
        #expect(halfway.count == 2 && halfway[0].shift.width * halfway[1].shift.width < 0, "one slides out as the other slides in")
        let after = try card(model, at: 8)
        #expect(after.faces == [.init(id: "claude:b", clarity: 1, shift: .zero)])
        #expect(!model.isCardMoving(at: at(8)))
    }

    @Test("Across the notch, the card slides over in one go")
    func crosses() throws {
        let model = try island()
        try click("a", in: model, at: 3)
        try click("c", in: model, at: 6)
        let places = try stride(from: 6, through: 8, by: 1.0 / 60).map { try card(model, at: $0).visible }
        #expect(places.first!.maxX < geometry.islandRect.minX && places.last!.minX > geometry.islandRect.maxX)
        #expect(zip(places, places.dropFirst()).allSatisfy { abs($1.minX - $0.minX) < 60 }, "no jumps")
        #expect(places.allSatisfy { abs($0.width - 320) < 0.5 }, "it never folds up on the way")
        #expect(try card(model, at: 6).crossing == 0)
        #expect(try card(model, at: 6.12).crossing > 0.9)
        #expect(try card(model, at: 8).crossing == 0)
    }

    @Test("A click before the card is out, or back again halfway, does not make it jump")
    func quickClicks() throws {
        let model = try island()
        try click("a", in: model, at: 3)
        for (id, time) in [("c", 3.1), ("b", 3.2), ("c", 3.3), ("b", 3.36)] {
            let before = try card(model, at: time)
            try click(id, in: model, at: time)
            let after = try card(model, at: time)
            #expect(abs(before.visible.minX - after.visible.minX) < 1 && abs(before.visible.width - after.visible.width) < 1, "at \(time)")
        }
        // Going straight back carries on from how far it had turned.
        let turned = try card(model, at: 3.44).faces.first { $0.id == "claude:c" }
        try click("c", in: model, at: 3.44)
        let back = try card(model, at: 3.44).faces.first { $0.id == "claude:c" }
        #expect(abs((turned?.clarity ?? 0) - (back?.clarity ?? 0)) < 0.05)
        #expect(try card(model, at: 6).faces.map(\.id) == ["claude:c"])
    }

    @Test("The card goes along when its own circle changes sides")
    func followsItsCircle() throws {
        let model = try island()
        try click("a", in: model, at: 3)
        model.arrangement = try #require(model.arrangement.moving("claude:a", to: .right, at: 0))
        model.rebuild(now: at(6))
        #expect(try card(model, at: 6).visible.maxX < geometry.islandRect.minX, "without a jump")
        #expect(try card(model, at: 8).visible == model.cardRect, "clicks are taken where it is drawn")

        // Closed, dropped on the other side, and clicked again before it has folded away.
        model.expand(nil, now: at(8))
        model.arrangement = try #require(model.arrangement.moving("claude:a", to: .left, at: 0))
        model.rebuild(now: at(8.05))
        model.expand("claude:a", now: at(8.1))
        #expect(try card(model, at: 11).visible == model.cardRect)
    }

    @Test("A chat that is dropped down stays down for the next agent")
    func keepsChatOpen() throws {
        let model = try island()
        try click("a", in: model, at: 3)
        model.setDetailsOpen(true, now: at(4))
        try click("b", in: model, at: 6)
        #expect(model.detailsOpen)
        #expect(try card(model, at: 6.1).full.height == ExpandedCard.size(details: 1).height)

        try click("b", in: model, at: 8)
        #expect(model.expandedID == nil && !model.detailsOpen, "the same circle again closes it")
        try click("a", in: model, at: 12)
        #expect(!model.detailsOpen, "and the next one opens folded")
    }

    /// An island where circles tuck away five seconds after their news, and which looks again
    /// only when it said it would.
    private func tuckingIsland(_ body: @MainActor (IslandModel, @MainActor (Double) -> Void) throws -> Void) throws {
        let suite = "test.agentisland.tuck", defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = IslandSettings(defaults: defaults)
        (settings.visibility, settings.tuckAfter) = (.popThenTuck, 5)
        let model = try island(settings)
        try body(model) { end in
            while let next = model.nextLook, next < at(end) { model.rebuild(now: next + 0.01) }
        }
    }

    @Test("The others close up around a circle that has tucked itself away")
    func closesUp() throws {
        try tuckingIsland { model, wait in
            model.handle([.hook(HookEvent(kind: .claude, name: .permissionRequest, sessionID: "a"))], now: at(1))
            @MainActor func rank() -> Int? { model.bubbles.first { $0.id == "claude:a" }?.rank }
            #expect(rank() == 1, "b is between it and the notch")
            wait(20)
            #expect(model.bubbles.first { $0.id == "claude:b" }?.motion.isOut == false)
            #expect(rank() == 0)
        }
    }

    @Test("A circle that was only out for its card goes in once that closes")
    func tucksAfterCard() throws {
        try tuckingIsland { model, wait in
            model.expand("claude:b", now: at(1))
            @MainActor func isOut() -> Bool? { model.bubbles.first { $0.id == "claude:b" }?.motion.isOut }
            wait(20)
            #expect(isOut() == true)
            model.expand(nil, now: at(20))
            wait(30)
            #expect(isOut() == false)
        }
    }

    @Test("Opening the chat closes its card")
    func opensChat() throws {
        let model = try island()
        var opened: [String] = []
        model.opener = { opened.append($0.id) }
        try click("a", in: model, at: 3)
        model.open(id: "claude:a")
        #expect(opened == ["claude:a"])
        #expect(model.expandedID == nil)
    }

    @Test("The activity list stays on the newest row, except while the user reads further up")
    func followsActivity() throws {
        let model = try island(), id = "claude:a", session = try #require(model.sessionOnCard(id))
        func say(_ count: Int) { model.activity[id, default: []] += (0..<count).map { ActivityItem(kind: .tool, text: "Bash(\($0))") } }
        say(40)
        let window = NSWindow(contentRect: CGRect(x: -4000, y: 200, width: 320, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CardDetails(model: model, session: session))
        func find(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first }
        func wait(_ seconds: Double = 0.25) {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        wait()
        let list = try #require(window.contentView.flatMap(find))
        func left() -> CGFloat { (list.documentView?.frame.height ?? 0) - list.documentVisibleRect.maxY }
        /// What a swipe comes down to. macOS plays a real one only on a screen that is on.
        func swipe(to y: CGFloat) {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: list)
            list.contentView.scroll(to: CGPoint(x: 0, y: y))
            list.reflectScrolledClipView(list.contentView)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: list)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: list)
            wait()
        }
        #expect(abs(left()) < 3)
        say(3)
        wait()
        #expect(abs(left()) < 3, "new rows come into view")
        swipe(to: 200)
        let up = left()
        #expect(up > 60)
        say(3)
        wait()
        #expect(left() > up + 20, "nothing moves under somebody who is reading: \(left()), \(up)")
        swipe(to: (list.documentView?.frame.height ?? 0) - list.documentVisibleRect.height)
        #expect(abs(left()) < 3)
        say(3)
        wait()
        #expect(abs(left()) < 3, "back at the end, it follows again: \(left())")
    }

    @Test("The notch reaches down with the card, beside it, and goes back up with it")
    func notchHangs() throws {
        let model = try island()
        func bottom(_ time: Double) -> CGFloat {
            let circles = IslandLayout.circles(of: model, at: at(time)), card = CardFrame(of: model, circles: circles, at: at(time))
            let meters = MetersFrame(of: model, card: card, at: at(time))
            return LiquidShape(geometry: geometry, circles: circles, card: card, meters: meters).notch.boundingRect.maxY
        }
        #expect(abs(bottom(3) - 32) < 0.1)
        #expect(model.metersRect == nil)
        for id in ["a", "b", "c"] {
            model.expand("claude:\(id)", now: at(3))
            let card = try #require(model.cardRect), meters = try #require(model.metersRect)
            #expect(!card.intersects(meters), "\(id)")
            #expect(card.minX >= 12 && card.maxX <= geometry.panelFrame.width - 12, "\(id) stays in the window")
        }
        #expect(abs(bottom(6) - model.metersRect!.maxY) < 0.3)
        model.toggleMeter(.week, now: at(6))
        #expect(abs(bottom(8) - bottom(6) - MeterDetails.height(lines: 1)) < 0.3, "further for a meter that is unfolded, by what it has to say")
        #expect(abs(bottom(8) - model.metersRect!.maxY) < 0.3)
        model.expand(nil, now: at(8))
        #expect(abs(bottom(10) - 32) < 0.3)
        model.putAwayClosedCard(at: at(10))
        #expect(model.openMeter == nil && model.cardID == nil)
    }

    @Test("One meter is unfolded at a time, and stays so from one agent to the next")
    func oneMeterAtATime() throws {
        let model = try island()
        try click("a", in: model, at: 3)
        model.toggleMeter(.fiveHours, now: at(5))
        model.toggleMeter(.context, now: at(6))
        #expect(model.openMeter == .context)
        #expect(model.meterOpenness.map { $0.value(at: at(8)) } == [0, 0, 1])
        try click("c", in: model, at: 8)
        #expect(model.openMeter == .context)
        model.toggleMeter(.context, now: at(9))
        #expect(model.openMeter == nil)
    }

    @Test("The rings keep their order and their distance, whichever of them is a bar", arguments: [140.0, 185, 220])
    func ringsKeepApart(width: CGFloat) {
        for unfolded in [[0, 0, 0], [1, 0, 0], [0, 1, 0], [0, 0, 1], [0.5, 0, 0.5], [0.3, 0.75, 0], [0, 0.02, 1.03]] {
            let places = MeterRings.places(width: width, unfolded: unfolded)
            #expect(places.first!.minX >= 5 && places.last!.maxX <= width - 5, "\(unfolded)")
            #expect(zip(places, places.dropFirst()).allSatisfy { $1.minX - $0.maxX >= 7.9 }, "\(unfolded)")
            #expect(abs(places.first!.minX - (width - places.last!.maxX)) < 0.01, "in the middle")
        }
    }

    @Test("A ring unrolls into a bar as wide as its place, without tearing")
    func unrolls() {
        let ring = MeterLine(unrolled: 0).path(in: CGRect(x: 0, y: 0, width: 24, height: 24))
        #expect(abs(ring.boundingRect.width - 20) < 0.1 && abs(ring.boundingRect.height - 20) < 0.1)
        #expect(ring.currentPoint.map { abs($0.x - 12) < 0.1 && abs($0.y - 2) < 0.1 } == true, "round to where it began")
        let bar = MeterLine(unrolled: 1).path(in: CGRect(x: 0, y: 0, width: 105, height: 24)).boundingRect
        #expect(bar.minX == 2 && bar.maxX == 103 && bar.height == 0)
    }

    @Test("The newest figures win, whatever order they come in")
    func newestLimits() throws {
        let model = try island()
        func limits(_ used: Double, _ time: Double) -> UsageLimits { UsageLimits(week: .init(used: used, length: UsageLimits.week), readAt: at(time)) }
        model.note(limits(0.4, 10), for: .codex)
        model.note(limits(0.2, 5), for: .codex)
        model.note(nil, for: .codex)
        #expect(model.limits[.codex]?.week?.used == 0.4)
        #expect(model.limits[.claude] == nil)
    }

    @Test("Codex figures in an old thread that is read again leave its timeline whole")
    func oldFigures() throws {
        let model = try island()
        try click("a", in: model, at: 3)
        model.toggleMeter(.week, now: at(4))
        func event(_ hoursAgo: Double, _ kind: CodexEvent.Kind) -> AgentEvent { .codex(CodexEvent(threadID: "old", kind: kind, at: at(-hoursAgo * 3600))) }
        func said(_ text: String, _ hoursAgo: Double) -> AgentEvent { event(hoursAgo, .message(ActivityItem(kind: .tool, text: text, at: at(-hoursAgo * 3600)))) }
        func used(_ share: Double, _ hoursAgo: Double) -> AgentEvent {
            event(hoursAgo, .usage(nil, UsageLimits(week: .init(used: share, length: UsageLimits.week), readAt: at(-hoursAgo * 3600))))
        }
        model.handle([event(9, .taskStarted), said("one", 9), used(0.1, 8.9), said("two", 8.8), used(0.2, 8.7), said("three", 8.6), event(8.5, .taskComplete),
                      event(0, .taskStarted), said("four", 0)], now: start.addingTimeInterval(5))
        #expect(model.activity["codex:old"]?.map(\.text) == ["one", "two", "three", "four"])
        #expect(model.limits[.codex]?.week?.used == 0.2)
        #expect(model.bubbles.contains { $0.id == "codex:old" && $0.motion.isOut })
    }

    @Test("The meters come back as bars when the settings ask for them, with the next card")
    func followsSetting() throws {
        let suite = "test.agentisland.meters", defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = IslandSettings(defaults: defaults), model = try island(settings)
        #expect(settings.meterStyle == .rings, "until told otherwise")
        try click("a", in: model, at: 3)
        let rings = try #require(model.metersRect)

        // A press in the settings window closes the card, and the choice comes a moment later.
        model.expand(nil, now: at(6))
        func height(_ time: Double) throws -> CGFloat { try #require(MetersFrame(of: model, card: card(model, at: time), at: at(time))).visible.height }
        let before = try height(6.08)
        settings.meterStyle = .bars
        model.rebuild(now: at(6.08))
        #expect(try height(6.08) == before, "without a jump on its way up")
        model.putAwayClosedCard(at: at(8))

        try click("b", in: model, at: 8)
        let bars = try #require(model.metersRect)
        #expect(bars.height > rings.height + 20)
        #expect(bars.width == rings.width && bars.minY == rings.minY)
        #expect(IslandSettings(defaults: defaults).meterStyle == .bars, "and after a relaunch")
        defaults.set("dials", forKey: "meterStyle")
        #expect(IslandSettings(defaults: defaults).meterStyle == .rings, "for anything it does not know")
    }

    @Test("Real clicks on the rings unroll them, and the rest of the menu bar stays free")
    func clicksLandOnRings() async throws {
        let model = try island(), clicks = Clicks(on: model)
        defer { clicks.window.orderOut(nil) }
        try await clicks.openCard("claude:a")
        let meters = try #require(model.metersRect)
        func place(_ meter: Meter) -> CGPoint {
            let place = MeterRings.places(width: meters.width, unfolded: Meter.allCases.map { $0 == model.openMeter ? 1 : 0 })[meter.rawValue]
            return CGPoint(x: meters.minX + place.midX, y: meters.minY + place.midY)
        }
        try await clicks.send(to: place(.fiveHours))
        #expect(model.openMeter == .fiveHours)
        try await clicks.send(to: place(.context))
        #expect(model.openMeter == .context, "a ring beside the one that is a bar")
        try await clicks.send(to: place(.week))
        #expect(model.openMeter == .week)
        try await clicks.send(to: CGPoint(x: meters.midX, y: meters.minY + MeterRings.height + 10))
        #expect(model.openMeter == nil, "on what it says, to roll it up again")
        #expect(model.expandedID == "claude:a", "the card stays")
        #expect(!model.takesClicks(at: CGPoint(x: geometry.islandRect.maxX + 60, y: 60)), "nothing there, so nothing taken")
    }

    @Test("Real clicks on the bars unfold them too")
    func clicksLandOnBars() async throws {
        let model = try island(), clicks = Clicks(on: model)
        defer { clicks.window.orderOut(nil) }
        try await clicks.openCard("claude:a", meters: .bars)
        let meters = try #require(model.metersRect)
        /// So far down the bars, which are 20 points each, and more for one that is unfolded.
        func down(_ y: CGFloat) -> CGPoint { CGPoint(x: meters.midX, y: meters.minY + MeterBars.overhang + y) }
        // Nothing is known yet, which is one line for each.
        let room = MeterDetails.height(lines: 1)
        try await clicks.send(to: down(10))
        #expect(model.openMeter == .fiveHours)
        try await clicks.send(to: down(20 + room + 10))
        #expect(model.openMeter == .week, "the next one, which had moved down")
        try await clicks.send(to: down(20 + 20 + room + 10))
        #expect(model.openMeter == .context)
        try await clicks.send(to: down(20 + 20 + 20 + room / 2))
        #expect(model.openMeter == nil, "on what it says, to fold it up again")
        #expect(model.expandedID == "claude:a", "the card stays")
    }
}

/// A box with less to say is smaller, and the pointer is then somewhere else on the island, or
/// outside it.
@Suite("Clicking a bar twice in the same place")
@MainActor
struct SecondClickTests {
    private nonisolated static let places: [IslandEdge] = [.top, .left, .right]

    /// Three lines about the first of them, and one about the second.
    @Test("folds it up again, and moving on lets go of that", arguments: places, [(Meter.week, Meter.context), (.fiveHours, .week)])
    func folds(edge: IslandEdge, meters: (first: Meter, second: Meter)) async throws {
        let screen = IslandScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
                                  notch: CGRect(x: 663.5, y: 0, width: 185, height: 32), isBuiltIn: true)
        let model = IslandModel(settings: IslandSettings()), now = Date()
        model.geometry = NotchGeometry(IslandDock(edge: edge), on: screen)
        model.handle([.hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: "a"))], now: now)
        let window = UsageLimits.Window(used: 0.4, resetsAt: now.addingTimeInterval(7200), length: meters.first == .week ? UsageLimits.week : UsageLimits.fiveHours)
        model.note(meters.first == .week ? UsageLimits(week: window, readAt: now) : UsageLimits(fiveHours: window, readAt: now), for: .claude)

        let clicks = Clicks(on: model)
        defer { clicks.window.orderOut(nil) }
        if edge == .top { try await clicks.openCard("claude:a", meters: .bars) }
        model.toggleMeter(meters.first)
        try await clicks.settle()
        let black = try #require(model.metersRect), room = MeterDetails.height(lines: 3)
        #expect(black.height == MeterBars.height + room + (edge == .top ? MeterBars.overhang : MeterBars.margin) + MeterBars.margin, "three lines")
        // On its row, which is below everything the first one says.
        let top = black.minY + (edge == .top ? MeterBars.overhang : MeterBars.margin), row = top + 20 * CGFloat(meters.second.rawValue) + room
        let spot = CGPoint(x: black.midX, y: row + 12)

        try await clicks.send(to: spot)
        #expect(model.openMeter == meters.second)
        try await clicks.send(to: spot)
        #expect(model.openMeter == nil, "the same one again")
        #expect(model.expandedID == (edge == .top ? "claude:a" : nil), "and nothing else")

        // The pointer goes away, and comes back to what is there now.
        model.toggleMeter(meters.first)
        try await clicks.settle()
        try await clicks.send(to: spot)
        #expect(model.openMeter == meters.second)
        model.setPointer(CGPoint(x: spot.x, y: spot.y - 5))
        model.setPointer(spot)
        #expect(!model.isOnClickedMeter(spot))
        #expect(model.takesClicks(at: spot) == model.metersRect!.contains(spot), "only the black")
        if meters.second == .week {
            try await clicks.send(to: spot)
            #expect(model.openMeter == .context, "which is there by then")
        }
    }
}

/// An island in a real window, out of sight, that takes real clicks.
@MainActor
private struct Clicks {
    let model: IslandModel
    let window = NotchPanel()
    private let view: IslandView
    private let height: CGFloat

    init(on model: IslandModel) {
        self.model = model
        view = IslandView(model: model)
        height = model.geometry.isVertical ? model.geometry.panelFrame.height : 500
        window.setFrame(CGRect(x: -4000, y: 200, width: model.geometry.panelFrame.width, height: height), display: false)
        window.contentView = view
        view.link?.invalidate()
        window.orderFrontRegardless()
        view.draw(at: Date().addingTimeInterval(5), scale: 2)
    }

    func openCard(_ id: String, meters: MeterStyle = .rings) async throws {
        try await send(to: try #require(model.bubbles.first { $0.id == id }).motion.restingPlace)
        #expect(model.expandedID == id)
        model.meterStyle = meters
        try await settle()
    }

    /// Clicks, and waits for everything to stop moving.
    func send(to point: CGPoint) async throws {
        model.setPointer(point)
        #expect(model.takesClicks(at: point))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: point.x, y: height - point.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        try await Task.sleep(for: .milliseconds(100))
        try await settle()
    }

    func settle() async throws {
        view.draw(at: Date().addingTimeInterval(5), scale: 2)
        try await Task.sleep(for: .milliseconds(100))
    }
}
