import AppKit
import SwiftUI
import Testing

@testable import AgentIsland

/// The island can be picked up and dropped at another edge, or on another display.
@Suite("Dragging the island")
@MainActor
struct FlightTests {
    /// A MacBook, and a larger display to the right of it whose top is higher.
    private let mac = IslandScreen(id: "mac", frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
                                   notch: CGRect(x: 663.5, y: 0, width: 185, height: 32), isBuiltIn: true)
    private let other = IslandScreen(id: "other", frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080), visibleFrame: CGRect(x: 1512, y: 0, width: 1920, height: 1050), isBuiltIn: false)
    private let start = Date()
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    private func island(_ dock: IslandDock = IslandDock(), displays: [IslandScreen]? = nil) throws -> IslandModel {
        // Where it is dropped is saved, and must not be where the next test finds it.
        let name = "flight-\(UUID())", defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let settings = IslandSettings(defaults: defaults), displays = displays ?? [mac]
        settings.dock = dock
        let model = IslandModel(settings: settings)
        model.screens = { displays }
        model.geometry = NotchGeometry(dock, on: .chosen(for: dock, among: displays))
        model.handle(["a", "b", "c"].map { .hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: $0)) }, now: start)
        settings.onChange = { [weak model] in model?.placeIsland(flies: true) }
        return model
    }

    /// Where the island is on the desktop.
    private func place(_ model: IslandModel, at time: Double) -> CGRect {
        model.flight?.rect(at: at(time)) ?? model.geometry.islandRect.offsetBy(dx: model.geometry.origin.x, dy: model.geometry.origin.y)
    }

    /// Drags in 20 steps over half a second, and lets go after holding still. Points are from
    /// the top left of the MacBook's screen.
    private func drag(_ model: IslandModel, to end: CGPoint, from time: Double = 3) {
        let from = CGPoint(x: place(model, at: time).midX, y: place(model, at: time).midY), end = CGPoint(x: end.x, y: end.y - 982)
        model.grabBegan(at: from, now: at(time))
        for step in 1...20 {
            let t = Double(step) / 20
            model.grabMoved(to: CGPoint(x: from.x + (end.x - from.x) * t, y: from.y + (end.y - from.y) * t), now: at(time + t / 2))
        }
        model.grabMoved(to: end, now: at(time + 0.8))
        model.grabEnded(at: end, now: at(time + 0.8))
    }

    @discardableResult
    private func land(_ model: IslandModel, from time: Double) -> Double? {
        for step in stride(from: time, through: time + 3, by: 1.0 / 60) {
            model.landIsland(at: at(step))
            if model.flight == nil { return step - time }
        }
        return nil
    }

    @Test("Out of the notch to a side: it lands there, the circles ride inside, and it is remembered",
          arguments: [(IslandEdge.right, CGPoint(x: 1430, y: 400)), (.left, CGPoint(x: 60, y: 700))])
    func toASide(edge: IslandEdge, point: CGPoint) throws {
        let model = try island()
        #expect(model.isOnIsland(CGPoint(x: model.geometry.islandRect.midX, y: 10)))
        drag(model, to: point)
        #expect(model.flight != nil && model.isAnythingOut)
        #expect(model.bubbles.allSatisfy { !$0.motion.isOut })
        #expect(model.geometry.panelFrame == mac.frame, "a window it can cross the whole screen in")
        let took = try #require(land(model, from: 3.8))
        #expect(took < 1)

        #expect(model.geometry.edge == edge && model.geometry == NotchGeometry(model.settings.dock, on: mac))
        #expect(model.settings.dock.display == nil, "on the same display, so that is still automatic")
        #expect(abs(place(model, at: 6).midY - (point.y - 982)) < 1, "at the height it was let go")
        #expect(model.bubbles.allSatisfy { $0.motion.isOut })
        #expect(!model.isAnythingOut)
    }

    @Test("Back up to the top it becomes the notch again")
    func backToTheNotch() throws {
        let model = try island(IslandDock(edge: .right))
        drag(model, to: CGPoint(x: 800, y: 60))
        land(model, from: 3.8)
        #expect(model.geometry.form == .realNotch && model.geometry == NotchGeometry(on: mac))
    }

    @Test("On to another display, and it is a pill there")
    func acrossDisplays() throws {
        let model = try island(displays: [mac, other])
        drag(model, to: CGPoint(x: 2500, y: 20))
        #expect(model.geometry.panelFrame == other.frame)
        land(model, from: 3.8)
        #expect(model.geometry.form == .pill && model.settings.dock.display == "other")
        #expect(abs(place(model, at: 6).midX - 2472) < 1)

        drag(model, to: CGPoint(x: 1560, y: 500), from: 7)
        land(model, from: 7.8)
        #expect(model.geometry.edge == .left && model.geometry.panelFrame.minX == 1512)
        // Unplugged, it goes back to the Mac's own, and returns with the display.
        model.screens = { [mac] in [mac] }
        model.placeIsland(now: at(10))
        #expect(model.geometry.edge == .left && model.geometry.panelFrame.minX == 0)
        model.screens = { [mac, other] in [mac, other] }
        model.placeIsland(now: at(11))
        #expect(model.geometry.panelFrame.minX == 1512)
    }

    @Test("At a side it lands where it was let go, whichever part of it is held", arguments: [-0.45, -0.2, 0, 0.45])
    func landsUnderThePointer(hold: Double) throws {
        let model = try island(IslandDock(edge: .right)), before = place(model, at: 3)
        func grip(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY + rect.height * hold) }
        // A click whose pointer slips a little.
        model.grabBegan(at: grip(before), now: at(3))
        model.grabMoved(to: CGPoint(x: grip(before).x - 5, y: grip(before).y), now: at(3.1))
        model.grabEnded(at: CGPoint(x: grip(before).x - 5, y: grip(before).y), now: at(3.4))
        land(model, from: 3.4)
        #expect(abs(place(model, at: 7).midY - before.midY) < 3)

        // And one all the way across.
        let end = CGPoint(x: 60, y: -600), start = grip(place(model, at: 7))
        model.grabBegan(at: start, now: at(7))
        for step in 1...20 { model.grabMoved(to: CGPoint(x: start.x + (end.x - start.x) * Double(step) / 20, y: start.y + (end.y - start.y) * Double(step) / 20), now: at(7 + Double(step) / 40)) }
        model.grabMoved(to: end, now: at(8.5))
        let held = place(model, at: 8.5)
        model.grabEnded(at: end, now: at(8.5))
        land(model, from: 8.5)
        #expect(model.geometry.edge == .left && abs(place(model, at: 12).midY - held.midY) < 1, "right where it was in the hand")
        #expect(abs(grip(place(model, at: 12)).y - end.y) < 3)
    }

    @Test("A drag that stays on one display does not change which display it belongs to")
    func keepsItsDisplay() throws {
        // Its own is unplugged for now.
        let model = try island(IslandDock(display: "other"))
        #expect(model.geometry.form == .realNotch)
        drag(model, to: CGPoint(x: 1430, y: 400))
        land(model, from: 3.8)
        #expect(model.geometry.edge == .right && model.geometry.panelFrame.maxX == mac.frame.maxX)
        #expect(model.settings.dock.edge == .right && model.settings.dock.display == "other")
        model.screens = { [mac, other] in [mac, other] }
        model.placeIsland(now: at(8))
        #expect(model.geometry.panelFrame.maxX == other.frame.maxX, "back with it")

        // Off to another one, it belongs there.
        drag(model, to: CGPoint(x: 60, y: 400), from: 9)
        land(model, from: 9.8)
        #expect(model.settings.dock.display == "mac" && model.geometry.panelFrame.minX == 0)
    }

    @Test("The main display is the one with the menu bar, wherever the user is typing")
    func mainDisplay() {
        // macOS measures every other display from that one.
        #expect(IslandScreen.all[0].frame.origin == .zero)
    }

    @Test("It never jumps: not when it is picked up, nor let go, nor when it lands")
    func neverJumps() throws {
        let model = try island()
        let from = CGPoint(x: 756, y: 16 - 982)
        var last = place(model, at: 3)
        func step(_ time: Double, _ limit: CGFloat = 45) {
            let now = place(model, at: time)
            #expect(hypot(now.midX - last.midX, now.midY - last.midY) < limit && abs(now.width - last.width) < 30 && abs(now.height - last.height) < 30, "at \(time)")
            last = now
        }
        model.grabBegan(at: from, now: at(3))
        for frame in 1...60 {
            let t = Double(frame) / 60
            model.grabMoved(to: CGPoint(x: from.x + 700 * t, y: from.y + 400 * t), now: at(3 + t))
            step(3 + t)
        }
        model.grabEnded(at: CGPoint(x: from.x + 700, y: from.y + 400), now: at(4))
        for frame in 1...90 {
            let time = 4 + Double(frame) / 60
            model.landIsland(at: at(time))
            step(time)
        }
        #expect(model.flight == nil)
    }

    @Test("The pointer keeps hold of the same part of it while it changes shape")
    func keepsHold() throws {
        let model = try island(IslandDock(edge: .right)), rect = place(model, at: 3)
        // Near the bottom of it.
        let grip = CGPoint(x: rect.midX, y: rect.maxY - 8)
        model.grabBegan(at: grip, now: at(3))
        for (time, point) in [(3.1, CGPoint(x: grip.x - 30, y: grip.y)), (3.3, CGPoint(x: 800, y: -900)), (3.35, CGPoint(x: 800, y: -900)), (4, CGPoint(x: 800, y: -900))] {
            model.grabMoved(to: point, now: at(time))
            #expect(place(model, at: time).contains(point), "at \(time)")
        }
        #expect(place(model, at: 5).width > place(model, at: 5).height, "lying down by now")
    }

    @Test("A press that does not move is a click: on a ring at a side, on nothing at the top")
    func clicks() throws {
        let model = try island(IslandDock(edge: .left)), rect = place(model, at: 3)
        for (meter, y) in [(Meter.fiveHours, rect.minY + 14), (.week, rect.midY), (.context, rect.maxY - 14)] {
            model.grabBegan(at: CGPoint(x: rect.midX, y: y), now: at(3))
            model.grabMoved(to: CGPoint(x: rect.midX + 2, y: y), now: at(3.05))
            model.grabEnded(at: CGPoint(x: rect.midX + 2, y: y), now: at(3.1))
            #expect(model.openMeter == meter && model.flight == nil)
            #expect(!model.isOnIsland(CGPoint(x: model.geometry.islandRect.midX, y: model.geometry.islandRect.midY)), "an open one takes its own clicks")
            model.expand(nil, now: at(3.2))
        }
        let top = try island()
        top.grabBegan(at: CGPoint(x: 756, y: -970), now: at(3))
        top.grabEnded(at: CGPoint(x: 756, y: -970), now: at(3.1))
        #expect(top.flight == nil && top.openMeter == nil && top.settings.dock == IslandDock())
    }

    @Test("Choosing an edge in the settings sends it there, and a display that goes away ends any trip")
    func fromSettings() throws {
        let model = try island()
        model.settings.dock.edge = .right
        #expect(model.flight != nil && model.settings.dock.edge == .right)
        // Something else in the settings changes on the way.
        model.settings.tuckAfter = 7
        #expect(model.flight?.home.edge == .right)
        // It started now, not at this test's own time.
        for step in stride(from: 0, through: 3, by: 1.0 / 60) { model.landIsland(at: Date().addingTimeInterval(step)) }
        #expect(model.flight == nil && model.geometry.edge == .right)

        model.grabBegan(at: CGPoint(x: place(model, at: 9).midX, y: place(model, at: 9).midY), now: at(9))
        model.grabMoved(to: CGPoint(x: 900, y: -500), now: at(9.2))
        #expect(model.flight != nil)
        model.screens = { [other] in [other] }
        model.placeIsland(now: at(9.3))
        #expect(model.flight == nil && model.grab == nil && model.geometry.panelFrame.maxX == other.frame.maxX)
        model.grabMoved(to: CGPoint(x: 950, y: -500), now: at(9.4))
        model.grabEnded(at: CGPoint(x: 950, y: -500), now: at(9.5))
        #expect(model.flight == nil, "the rest of that drag does nothing")
    }

    @Test("The edge under it is the nearest one, and it takes a clear lead to change")
    func nearest() {
        func edge(_ x: CGFloat, _ y: CGFloat, _ current: IslandEdge = .top) -> IslandEdge {
            IslandDock(nearest: CGPoint(x: x, y: y - 982), middle: y - 982, on: mac, keeping: IslandDock(edge: current)).edge
        }
        #expect(edge(756, 100) == .top && edge(100, 500) == .left && edge(1400, 500) == .right)
        #expect(edge(300, 310, .top) == .top && edge(300, 310, .left) == .left)
        #expect(edge(-50, 300) == .left, "thrown past the edge")
    }

    @Test("It pulls out of the real notch as liquid, and nothing is left of that further off")
    func pullsOut() throws {
        let model = try island()
        model.grabBegan(at: CGPoint(x: 756, y: -966), now: at(3))
        func liquid(_ y: CGFloat, _ time: Double) throws -> LiquidShape {
            model.grabMoved(to: CGPoint(x: 756, y: y - 982), now: at(time))
            let flight = try #require(FlightFrame(of: model, at: at(time)))
            let circles = IslandLayout.circles(of: model, at: at(time))
            let shape = LiquidShape(geometry: model.geometry, circles: circles, card: nil, meters: MetersFrame(of: model, card: nil, at: at(time)), flight: flight)
            #expect(CGRect(origin: .zero, size: mac.frame.size).contains(shape.frame))
            return shape
        }
        let near = try liquid(50, 3.6), far = try liquid(200, 4.6)
        #expect(!near.necks.isEmpty && near.passedOpacity == 1, "the whole notch is there to pull out of")
        #expect(far.necks.isEmpty && far.passedOpacity == 0 && far.frame.height < 120, "and no more is drawn than there has to be")
    }

    @Test("An open card pours back into it when it is picked up, without a jump", arguments: [IslandEdge.top, .right, .left])
    func cardComesAlong(edge: IslandEdge) throws {
        for id in ["claude:a", "claude:c"] {
            let model = try island(IslandDock(edge: edge))
            /// The card and the whole island as they are drawn, on the desktop.
            func drawn(_ time: Double) -> (card: CGRect?, island: CGRect) {
                let circles = IslandLayout.circles(of: model, at: at(time)), card = CardFrame(of: model, circles: circles, at: at(time)), origin = model.geometry.origin
                let meters = MetersFrame(of: model, card: card, at: at(time))
                var island = model.geometry.islandRect
                if let meters, meters.isIsland { #expect(meters.ringClarity == 0 || meters.visible.width < 110, "the rings of a side island, in one that lies down") }
                if let meters { island = meters.isIsland ? meters.visible : island.union(meters.visible) }
                return (card?.visible.offsetBy(dx: origin.x, dy: origin.y), island.offsetBy(dx: origin.x, dy: origin.y))
            }
            model.expand(id, now: at(1))
            var last = drawn(3)
            #expect(try #require(last.card).width > 300)
            let grip = CGPoint(x: model.geometry.islandRect.midX + model.geometry.origin.x, y: model.geometry.islandRect.midY + model.geometry.origin.y)
            model.grabBegan(at: grip, now: at(3))
            for frame in 1...90 {
                let time = 3 + Double(frame) / 60, along = min(Double(frame) * 3, 100)
                model.grabMoved(to: CGPoint(x: grip.x, y: grip.y + along), now: at(time))
                model.putAwayClosedCard(at: at(time))
                let now = drawn(time)
                #expect(model.expandedID == nil && model.flight != nil || frame == 1)
                if let old = last.card, let new = now.card {
                    #expect(abs(new.minY - old.minY) < 30 && abs(new.maxY - old.maxY) < 40 && abs(new.width - old.width) < 60, "\(edge) \(id), frame \(frame)")
                } else if let old = last.card {
                    #expect(old.width < 60, "\(edge) \(id): it is gone only once it is as small as a circle, not at \(old.width)")
                }
                #expect(abs(now.island.minY - last.island.minY) < 25 && abs(now.island.height - last.island.height) < 25, "\(edge) \(id), frame \(frame)")
                last = now
            }
            #expect(last.card == nil)
            model.expand(id, now: at(4.6))
            #expect(model.expandedID == nil, "nothing opens on the way")
        }
    }

    @Test("A lost mouse-up lets go by itself, where the pointer last was")
    func lostRelease() throws {
        let model = try island()
        model.grabBegan(at: CGPoint(x: 756, y: -966), now: at(3))
        model.grabMoved(to: CGPoint(x: 1400, y: -500), now: at(3.2))
        model.checkHold(isButtonDown: true, now: at(3.3))
        model.checkHold(isButtonDown: false, now: at(3.4))
        #expect(model.grab != nil, "the real one may only be late")
        model.checkHold(isButtonDown: false, now: at(3.7))
        #expect(model.grab == nil && model.settings.dock.edge == .right)
        land(model, from: 3.7)
        #expect(!model.isAnythingOut && model.geometry.edge == .right)
        // The late one does nothing more, and nor does a press that never moved.
        model.grabEnded(at: CGPoint(x: 20, y: -500), now: at(5))
        #expect(model.settings.dock.edge == .right)
        let rect = place(model, at: 5)
        model.grabBegan(at: CGPoint(x: rect.midX, y: rect.midY), now: at(5))
        model.checkHold(isButtonDown: false, now: at(5.1))
        model.checkHold(isButtonDown: false, now: at(5.5))
        #expect(model.grab == nil && model.openMeter == nil)
        // A circle held the same way goes back too.
        let circle = try #require(model.bubbles.first).motion.restingPlace
        model.pressBegan(on: model.bubbles[0].id, at: circle, now: at(6))
        model.pressMoved(to: CGPoint(x: circle.x, y: circle.y + 20), now: at(6.1))
        model.checkHold(isButtonDown: false, now: at(6.2))
        #expect(model.press != nil)
        model.checkHold(isButtonDown: false, now: at(6.6))
        #expect(model.press == nil)
    }

    @Test("In the hand it is a touch thicker than it is anywhere it can go", arguments: [IslandEdge.top, .left, .right])
    func thicknessInHand(edge: IslandEdge) throws {
        for display in [mac, other] {
            let model = try island(IslandDock(edge: edge, display: display.id), displays: [mac, other]), from = place(model, at: 3), screen = display.desktopFrame
            let over = CGPoint(x: edge == .top ? screen.midX : edge == .left ? screen.minX + 80 : screen.maxX - 80, y: edge == .top ? screen.minY + 80 : screen.midY)
            model.grabBegan(at: CGPoint(x: from.midX, y: from.midY), now: at(3))
            model.grabMoved(to: over, now: at(3.1))
            let held = place(model, at: 6)
            #expect(model.flight?.dock.edge == edge)
            #expect(abs(min(held.width, held.height) - 40) < 0.1 && max(held.width, held.height) > 100, "\(display.id): \(held.size)")
        }
    }

    @Test("Circles go into it as large as they were, and come out as large as they are there", arguments: [IslandEdge.top, .right])
    func circlesKeepTheirSize(edge: IslandEdge) throws {
        // A taller notch, whose circles are larger than a pill's.
        var mac = mac
        (mac.notch, mac.visibleFrame) = (CGRect(x: 663.5, y: 0, width: 185, height: 37), CGRect(x: 0, y: 0, width: 1512, height: 945))
        let model = try island(IslandDock(edge: edge), displays: [mac]), from = place(model, at: 3), old = model.geometry.circleDiameter
        let grip = CGPoint(x: from.midX, y: from.midY), end = edge == .top ? CGPoint(x: 1420, y: -500) : CGPoint(x: 756, y: -940)
        model.grabBegan(at: grip, now: at(3))
        var seen = 0
        for frame in 1...12 {
            let time = 3 + Double(frame) / 60, share = Double(frame) / 12
            model.grabMoved(to: CGPoint(x: grip.x + (end.x - grip.x) * share, y: grip.y + (end.y - grip.y) * share), now: at(time))
            let circles = IslandLayout.circles(of: model, at: at(time))
            #expect(circles.allSatisfy { $0.diameter == old }, "\(edge), frame \(frame)")
            if model.geometry.edge != edge { seen += circles.count }
        }
        #expect(seen > 0, "some are still on their way in when it is over another edge")
        model.grabEnded(at: end, now: at(3.2))
        land(model, from: 3.2)
        let out = IslandLayout.circles(of: model, at: at(9))
        #expect(model.geometry.edge != edge && !out.isEmpty && model.geometry.circleDiameter != old)
        #expect(out.allSatisfy { $0.diameter == model.geometry.circleDiameter })
    }

    @Test("Held still before it is let go, it is put down and not thrown")
    func putDown() throws {
        let model = try island()
        model.grabBegan(at: CGPoint(x: 756, y: -966), now: at(3))
        for step in 1...10 { model.grabMoved(to: CGPoint(x: 756 + 30 * Double(step), y: -966 + 40 * Double(step)), now: at(3 + 0.01 * Double(step))) }
        model.grabEnded(at: CGPoint(x: 1056, y: -566), now: at(4))
        #expect(abs(try #require(model.flight).y.velocity(at: at(4))) < 1)
    }

    @Test("When its display goes away in mid-drag, the circles come out of it where it is now")
    func circlesStartOver() throws {
        let model = try island(displays: [mac, other])
        model.grabBegan(at: CGPoint(x: 756, y: -966), now: at(3))
        model.grabMoved(to: CGPoint(x: 2500, y: -500), now: at(3.2))
        #expect(model.geometry.panelFrame == other.frame)
        model.screens = { [mac] in [mac] }
        model.placeIsland(now: at(3.3))
        #expect(model.bubbles.count == 3)
        for bubble in model.bubbles {
            #expect(bubble.motion.isOut && bubble.motion.place(at: at(3.3)) == bubble.motion.restingPlace)
        }
    }

    @Test("The notch can be picked up with no agent about")
    func withNoAgents() throws {
        let model = try island()
        model.handle(["a", "b", "c"].map { .hook(HookEvent(kind: .claude, name: .sessionEnd, sessionID: $0)) }, now: at(1))
        model.rebuild(now: at(4))
        model.rebuild(now: at(8))
        #expect(model.bubbles.isEmpty)
        #expect(model.takesClicks(at: CGPoint(x: model.geometry.islandRect.midX, y: 10)))
        drag(model, to: CGPoint(x: 60, y: 500), from: 9)
        land(model, from: 9.8)
        #expect(model.geometry.edge == .left)
    }

    @Test("Real mouse events do the same, in a window that grows under the pointer")
    func mouseEvents() throws {
        // Out past every real display, since the window is a real one.
        let far = IslandScreen(id: "far", frame: CGRect(x: -9000, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: -9000, y: 0, width: 1512, height: 950), isBuiltIn: false)
        let model = try island(IslandDock(edge: .right), displays: [far])
        let view = IslandView(model: model), window = NotchPanel()
        window.contentView = view
        view.link?.invalidate()
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func fit() {
            window.setFrame(model.isAnythingOut ? model.geometry.panelFrame : model.geometry.compactFrame, display: false)
            view.draw(at: Date(), scale: 2)
        }
        /// At a point of the desktop, y growing upward as AppKit has it.
        func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: point), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            fit()
        }
        fit()
        #expect(window.frame == model.geometry.compactFrame)
        let rect = place(model, at: 3), grip = CGPoint(x: rect.midX, y: -rect.midY)
        try send(.leftMouseDown, grip)
        #expect(model.grab != nil)
        for step in 1...10 { try send(.leftMouseDragged, CGPoint(x: grip.x - 130 * Double(step), y: grip.y)) }
        #expect(model.flight != nil && window.frame == far.frame)
        let held = try #require(model.flight?.rect(at: Date()))
        #expect(abs(held.midX - (grip.x - 1300)) < 1, "under the pointer, not off by how far the window moved")
        try send(.leftMouseUp, CGPoint(x: grip.x - 1300, y: grip.y))
        #expect(model.grab == nil && model.settings.dock.edge == .left)
        for step in stride(from: 0, through: 3, by: 1.0 / 60) { model.landIsland(at: Date().addingTimeInterval(step)) }
        fit()
        #expect(model.flight == nil && window.frame == model.geometry.compactFrame && window.frame.minX == -9000)
    }
}
