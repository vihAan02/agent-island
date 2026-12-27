import AppKit
import SwiftUI
import Testing

@testable import AgentIsland

/// At a side of the screen the island stands on end, a little wider than a circle, with the
/// meters in it as rings.
@Suite("The island at a side of the screen")
@MainActor
struct SideTests {
    private let screen = IslandScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
                                      notch: CGRect(x: 663.5, y: 0, width: 185, height: 32), isBuiltIn: true)
    private let start = Date()
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    private func island(_ edge: IslandEdge, sessions: Int = 3, along: Double = 0.5) -> IslandModel {
        let model = IslandModel(settings: IslandSettings())
        model.geometry = NotchGeometry(IslandDock(edge: edge, along: along), on: screen)
        model.handle((0..<sessions).map { .hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: "s\($0)")) }, now: start)
        return model
    }

    private func shape(_ model: IslandModel, at time: Double) -> (liquid: LiquidShape, card: CardFrame?, island: MetersFrame) {
        let circles = IslandLayout.circles(of: model, at: at(time)), card = CardFrame(of: model, circles: circles, at: at(time))
        let meters = MetersFrame(of: model, card: card, at: at(time))!
        return (LiquidShape(geometry: model.geometry, circles: circles, card: card, meters: meters), card, meters)
    }

    @Test("It is a little wider than a circle, stands on end, and is smaller than the notch", arguments: [IslandEdge.left, .right])
    func size(edge: IslandEdge) {
        let geometry = NotchGeometry(IslandDock(edge: edge), on: screen), island = geometry.islandRect
        #expect(island.width == 36 && geometry.circleDiameter == 28, "as thick as every other pill, with circles as large")
        #expect(island.height > 2 * island.width && island.width * island.height < 185 * 32)
        let onScreen = island.offsetBy(dx: geometry.panelFrame.minX, dy: 0)
        #expect(edge == .left ? onScreen.minX == 10 : onScreen.maxX == 1502, "just clear of its edge")
        for side in IslandSide.allCases {
            let slot = geometry.slotCenter(side: side, rank: 0)
            #expect(slot.x == island.midX, "the circles line up with it")
            #expect(side == .left ? slot.y < island.minY : slot.y > island.maxY, "above it and below it")
        }
    }

    @Test("Wherever it sits, all eight circles and an open island stay on the screen", arguments: [0, 0.3, 1, 7])
    func fits(along: Double) {
        let model = island(.right, sessions: 8, along: along)
        model.toggleMeter(.week, now: at(3))
        let window = CGRect(origin: .zero, size: model.geometry.panelFrame.size)
        #expect(screen.visibleFrame.contains(model.geometry.panelFrame))
        #expect(model.bubbles.count { $0.motion.isOut } == 8)
        for circle in IslandLayout.circles(of: model, at: at(6)) { #expect(window.contains(circle.rect), "\(circle.rank)") }
    }

    @Test("It keeps clear of a Dock at the same edge")
    func dock() {
        var screen = screen
        screen.visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 950)
        #expect(NotchGeometry(IslandDock(edge: .right), on: screen).panelFrame.maxX == 1440)
    }

    @Test("With nothing open, the window is only the strip, and it grows away from its edge", arguments: [IslandEdge.left, .right])
    func window(edge: IslandEdge) {
        let geometry = NotchGeometry(IslandDock(edge: edge), on: screen), (small, large) = (geometry.compactFrame, geometry.panelFrame)
        #expect(small.width < 70 && small.height == large.height)
        #expect(edge == .left ? small.minX == large.minX : small.maxX == large.maxX)

        // What is drawn stays where it is on the screen.
        let model = island(edge), view = IslandView(model: model), window = NotchPanel()
        window.contentView = view
        defer { window.orderOut(nil) }
        let circle = model.bubbles[0].motion.restingPlace
        for frame in [small, large, small] {
            window.setFrame(frame, display: false)
            view.draw(at: at(3), scale: 2)
            let local = CGPoint(x: large.minX + circle.x - frame.minX, y: frame.height - circle.y)
            #expect(view.hitTest(local) === view, "its circle is still under the pointer")
        }
    }

    @Test("Clicking a ring opens the island on that meter, another turns it, and the same one closes it")
    func opens() {
        let model = island(.right), geometry = model.geometry
        #expect(shape(model, at: 3).island.visible == geometry.islandRect && !model.isAnythingOut)
        #expect(shape(model, at: 3).island.ringClarity == 1)

        model.toggleMeter(.fiveHours, now: at(3))
        let open = shape(model, at: 6).island
        #expect(open.visible.size == SideMeters.openSize(room: MeterDetails.height(lines: 1)) && open.visible.maxX == geometry.islandRect.maxX, "away from the edge")
        #expect(open.clarity == 1 && open.ringClarity == 0 && open.unfolded == [1, 0, 0])
        #expect(model.isAnythingOut)

        model.toggleMeter(.context, now: at(6))
        #expect(shape(model, at: 9).island.unfolded == [0, 0, 1])
        #expect(shape(model, at: 9).island.visible == open.visible, "it stays as large as it was")

        model.toggleMeter(.context, now: at(9))
        #expect(model.isAnythingOut, "the window stays until it has folded up")
        model.putAwayClosedCard(at: at(12))
        #expect(!model.isAnythingOut && shape(model, at: 12).island.visible == geometry.islandRect)
    }

    /// Five hours and a week, with three lines to say about each, or two once they have reset.
    private func limits(readAt time: Double, resetsIn left: TimeInterval = 7200) -> UsageLimits {
        UsageLimits(fiveHours: .init(used: 0.4, resetsAt: at(time + left), length: UsageLimits.fiveHours),
                    week: .init(used: 0.7, resetsAt: at(time + 90_000), length: UsageLimits.week), readAt: at(time))
    }

    @Test("The open island is as tall as what it says, and the circles sit right beside it", arguments: [IslandEdge.left, .right])
    func fitsItsWords(edge: IslandEdge) {
        let model = island(edge)
        func height(_ lines: Int) -> CGFloat { SideMeters.openSize(room: MeterDetails.height(lines: lines)).height }
        func gaps(_ time: Double) -> [CGFloat] {
            let shape = shape(model, at: time), island = shape.island.visible
            return shape.liquid.circles.map { $0.midY < island.midY ? island.minY - $0.maxY : $0.minY - island.maxY }.filter { $0 < 20 }
        }
        func isBeside(_ time: Double) -> Bool { !gaps(time).isEmpty && gaps(time).allSatisfy { abs($0 - 8) < 0.01 } }

        // Figures from before a reset: "Has reset since", and when that was looked up.
        model.note(limits(readAt: -50_000), for: .claude, now: at(2))
        model.toggleMeter(.fiveHours, now: at(3))
        #expect(shape(model, at: 6).island.visible.height == height(2) && isBeside(6))
        #expect(model.metersRect == shape(model, at: 6).island.visible, "which is where it takes clicks")

        // The new ones come in while it is open.
        model.note(limits(readAt: 6), for: .claude, now: at(6))
        #expect(shape(model, at: 6).island.visible.height == height(2), "without a jump")
        #expect((height(2) + 1..<height(3)).contains(shape(model, at: 6.15).island.visible.height))
        #expect(shape(model, at: 9).island.visible.height == height(3) && isBeside(9))
        #expect(model.metersRect == shape(model, at: 9).island.visible)

        // Nothing is known of its context yet, which takes one line. On the way there it only shrinks.
        model.toggleMeter(.context, now: at(9))
        let turning = stride(from: 9, through: 12, by: 0.02).map { shape(model, at: $0).island.visible.height }
        #expect(turning.allSatisfy { $0 > height(1) - 3 && $0 < height(3) + 3 })
        #expect(turning.last == height(1) && isBeside(12))

        // Its first answer says more.
        let id = model.islandSession.nativeID
        model.handle([.claudeTranscript(sessionID: id, signal: .context(ContextUse(tokens: 187_000, model: "claude-opus-5-6", size: 1_000_000)), at: at(12))], now: at(12))
        #expect(shape(model, at: 15).island.visible.height == height(3) && isBeside(15), "at once, and not with the next news")
        #expect(SideMeters.largestSize.height == height(3))
    }

    @Test("The circles make room for the open island, and come back")
    func makesRoom() {
        let model = island(.left)
        let before = model.bubbles.map(\.motion.restingPlace)
        model.toggleMeter(.week, now: at(3))
        let liquid = shape(model, at: 6).liquid
        for circle in liquid.circles { #expect(!circle.insetBy(dx: 0, dy: -7).intersects(liquid.notch.boundingRect)) }
        #expect(liquid.necks.isEmpty)
        // A click anywhere else.
        model.expand(nil, now: at(6))
        #expect(model.openMeter == nil && model.bubbles.map(\.motion.restingPlace) == before)
    }

    @Test("The island and a card are never open together")
    func oneAtATime() {
        let model = island(.right), id = model.bubbles[0].id
        model.toggleMeter(.week, now: at(3))
        model.expand(id, now: at(6))
        #expect(model.openMeter == nil && model.expandedID == id)
        model.toggleMeter(.context, now: at(9))
        #expect(model.openMeter == .context && model.expandedID == nil)
        // The card has folded up by now, which has nothing to do with the island.
        model.putAwayClosedCard(at: at(12))
        #expect(model.openMeter == .context && model.cardID == nil)
    }

    @Test("A card opens beside its own circle, and moves along to another one's", arguments: [IslandEdge.left, .right])
    func card(edge: IslandEdge) throws {
        let model = island(edge), island = model.geometry.islandRect, window = CGRect(origin: .zero, size: model.geometry.panelFrame.size)
        var tops: [CGFloat] = []
        for bubble in model.bubbles {
            model.expand(bubble.id, now: at(3))
            let card = try #require(shape(model, at: 6).card)
            #expect(edge == .left ? card.visible.minX == island.maxX + 9 : card.visible.maxX == island.minX - 9)
            #expect((card.visible.minY...card.visible.maxY).contains(bubble.motion.restingPlace.y), "level with its circle")
            #expect(card.crossing == 0 && window.contains(card.visible))
            #expect(model.cardRect == card.visible, "it takes clicks where it is")
            tops.append(card.visible.minY)
            model.expand(nil, now: at(6))
            model.putAwayClosedCard(at: at(9))
        }
        let places = model.bubbles.map(\.motion.restingPlace.y)
        #expect(zip(places, tops).sorted { $0.0 < $1.0 }.map(\.1) == tops.sorted() && Set(tops).count == 3)

        model.expand(model.bubbles[0].id, now: at(10))
        model.expand(model.bubbles[2].id, now: at(13))
        let ways = stride(from: 13.0, through: 15, by: 1 / 60).compactMap { shape(model, at: $0).card?.visible.minY }
        #expect(ways.first == tops[0] && abs(ways.last! - tops[2]) < 0.01)
        #expect(zip(ways, ways.dropFirst()).allSatisfy { abs($1 - $0) < 40 }, "without a jump")
        // Dropped down, it still fits.
        model.setDetailsOpen(true, now: at(16))
        #expect(window.contains(shape(model, at: 19).card!.visible))
    }

    @Test("Nothing in the window is ever drawn past it, which would push the liquid out from under the circles")
    func staysInside() {
        for edge in [IslandEdge.left, .right] {
            let model = island(edge, sessions: 8)
            model.expand(model.bubbles[7].id, now: at(3))
            #expect(CGRect(origin: .zero, size: model.geometry.panelFrame.size).contains(shape(model, at: 6).liquid.frame))
        }
    }

    @Test("A circle can be dragged past the island, from above it to below it")
    func drags() {
        let model = island(.right), first = model.bubbles[0], from = first.motion.restingPlace
        #expect(first.side == .left)
        model.pressBegan(on: first.id, at: from, now: at(3))
        let below = CGPoint(x: from.x - 60, y: model.geometry.islandRect.maxY + 20)
        model.pressMoved(to: below, now: at(3.3))
        #expect(abs(model.press!.center!.x - from.x) < 10, "it keeps to the line")
        #expect(abs(model.press!.center!.y - below.y) < 0.01)
        model.pressEnded(at: below, now: at(4))
        #expect(model.arrangement.side(of: first.id) == .right)
        #expect(model.bubbles.first { $0.id == first.id }!.motion.restingPlace == model.geometry.slotCenter(side: .right, rank: 0))
    }

    @Test("It takes clicks on itself and its circles, and lets the rest through")
    func clicks() {
        let model = island(.right), geometry = model.geometry
        #expect(model.takesClicks(at: CGPoint(x: geometry.islandRect.midX, y: geometry.islandRect.midY)))
        #expect(!model.takesClicks(at: CGPoint(x: geometry.islandRect.minX - 40, y: geometry.islandRect.midY)))
        model.toggleMeter(.week, now: at(3))
        #expect(model.takesClicks(at: CGPoint(x: geometry.islandRect.minX - 40, y: geometry.islandRect.midY)), "once it reaches there")
    }

    @Test("The rings are about the agent whose card was opened last, or else the latest one")
    func follows() {
        let model = island(.left)
        #expect(IslandModel(settings: IslandSettings()).islandSession.id.isEmpty, "with nobody there it still has something to show")
        model.handle([.hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: "late"))], now: at(5))
        #expect(model.islandSession.id == "claude:late")
        model.expand("claude:s1", now: at(6))
        model.expand(nil, now: at(7))
        #expect(model.islandSession.id == "claude:s1")
    }

    @Test("The limits are looked up often while they are read, seldom while Claude works, and never otherwise")
    func limits() {
        let model = island(.right, sessions: 1)
        #expect(model.limitsWanted?.1 == 600)
        model.toggleMeter(.week, now: at(1))
        #expect(model.limitsWanted?.1 == 120)
        model.expand(nil, now: at(2))
        model.note(UsageLimits(fiveHours: nil, week: nil, readAt: at(2)), for: .claude)
        model.handle([.hook(HookEvent(kind: .claude, name: .stop, sessionID: "s0"))], now: at(3))
        #expect(model.limitsWanted == nil)
        model.geometry = NotchGeometry(on: screen)
        model.handle([.hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: "s0"))], now: at(4))
        #expect(model.limitsWanted == nil, "at the notch, only for a card")
    }

    @Test("Plan mode is work too, but not a plan that waits for an answer")
    func limitsInPlanMode() {
        let model = island(.right, sessions: 1)
        model.note(UsageLimits(fiveHours: nil, week: nil, readAt: at(0)), for: .claude)
        var hook = HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: "s0")
        hook.permissionMode = "plan"
        model.handle([.hook(hook)], now: at(1))
        #expect(model.sessions.first?.status == .plan && model.limitsWanted?.1 == 600)
        (hook.name, hook.toolName) = (.preToolUse, "ExitPlanMode")
        model.handle([.hook(hook)], now: at(2))
        #expect(model.reducer.progress(of: "claude:s0")?.stage != .working && model.limitsWanted == nil)
    }

    @Test("With nobody at work and no figures to be had, it gives up looking")
    func limitsNeverKnown() {
        let model = island(.right, sessions: 1)
        model.handle([.hook(HookEvent(kind: .claude, name: .stop, sessionID: "s0"))], now: at(1))
        #expect(model.limitsWanted != nil)
        model.limitsTries = 3
        #expect(model.limitsWanted == nil)
        model.handle([.hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: "s0"))], now: at(2))
        #expect(model.limitsWanted?.1 == 600, "it is worth another look once Claude works")
        model.note(UsageLimits(fiveHours: nil, week: nil, readAt: at(3)), for: .claude)
        #expect(model.limitsTries == 0)
    }

    @Test("Changing the edge puts the island there with nothing open, and it is remembered")
    func settings() throws {
        let name = "side-\(UUID())", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = IslandSettings(defaults: defaults)
        #expect(settings.dock == IslandDock() && settings.dock.edge == .top, "until told otherwise")
        settings.dock = IslandDock(edge: .left, along: 0.2, display: "A")
        #expect(IslandSettings(defaults: defaults).dock == settings.dock)
        #expect(IslandModel(settings: settings).geometry.edge == .left)

        let model = island(.top)
        model.expand(model.bubbles[0].id, now: at(3))
        model.geometry = NotchGeometry(IslandDock(edge: .right), on: screen)
        #expect(model.expandedID == nil && model.cardID == nil && !model.isAnythingOut)
        #expect(model.bubbles.allSatisfy { $0.motion.isOut }, "the circles come along")
    }

    @Test("It keeps to the display it was put on, and stands in for it on the best other one")
    func displays() {
        func display(_ id: String, notch: CGRect? = nil) -> IslandScreen {
            IslandScreen(id: id, frame: screen.frame, visibleFrame: screen.visibleFrame, notch: notch, isBuiltIn: notch != nil)
        }
        let (main, mac, other) = (display("main"), display("mac", notch: CGRect(x: 663, y: 0, width: 185, height: 32)), display("other"))
        #expect(IslandScreen.chosen(for: IslandDock(), among: [main, mac]).id == "mac")
        #expect(IslandScreen.chosen(for: IslandDock(), among: [main, other]).id == "main")
        #expect(IslandScreen.chosen(for: IslandDock(display: "other"), among: [main, mac, other]).id == "other")
        #expect(IslandScreen.chosen(for: IslandDock(display: "other"), among: [main, mac]).id == "mac", "while it is unplugged")
        #expect(IslandScreen.chosen(for: IslandDock(display: ""), among: [display("")]).id == "")
    }
}
