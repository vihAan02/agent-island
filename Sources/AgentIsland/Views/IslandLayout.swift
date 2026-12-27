import Foundation

/// Where one circle is right now, and how far out of the notch it has come.
struct CircleLayout: Identifiable, Equatable {
    var session: AgentSession
    var side: IslandSide
    /// Places out from the notch, among the circles showing on its side.
    var rank: Int
    var center: CGPoint
    var diameter: CGFloat
    /// 0 is fully tucked inside the notch, 1 fully out.
    var progress: Double
    /// Grows a touch while the pointer rests on it.
    var swell: Double
    /// How far it is from its own place, from 0, in it, to 1, some way off.
    var travel: Double = 0

    var id: String { session.id }
    /// The mascot comes into view, and into focus, only as the circle pulls clear of the notch.
    var contentOpacity: Double { smoothstep(progress, from: 0.7, to: 0.95) }
    var contentFocus: Double { smoothstep(progress, from: 0.75, to: 1) }
    var contentScale: Double { (0.62 + 0.38 * min(max(progress, 0), 1)) * swell }
    var rect: CGRect {
        CGRect(origin: center, size: .zero).insetBy(dx: -diameter * swell / 2, dy: -diameter * swell / 2)
    }

    /// 1 while it comes out of the notch or goes back in. It lets go only on arrival.
    private var emergence: Double { 1 - smoothstep(progress, from: 0.97, to: 1) }
    /// How liquid it is, from 0, rigid, to 1. Only a circle on the move is liquid at all.
    var fluidity: Double { max(emergence, travel) }
    /// And between it and another circle. Two that make room together keep their distance,
    /// so neither has a reason to flow.
    func fluidity(with other: CircleLayout) -> Double {
        max(emergence, other.emergence, abs(travel - other.travel))
    }
}

/// Turns the island's springs into places, at any given moment.
enum IslandLayout {
    @MainActor
    static func circles(of model: IslandModel, at now: Date) -> [CircleLayout] {
        let geometry = model.geometry, carried = FlightFrame(of: model, at: now)
        return model.bubbles.compactMap { bubble in
            guard let side = bubble.side, !bubble.motion.isHidden(at: now) else { return nil }
            var layout = CircleLayout(session: bubble.session, side: side, rank: bubble.rank, center: .zero,
                                      diameter: model.flight?.circleDiameter ?? geometry.circleDiameter, progress: 1, swell: bubble.motion.swell.value(at: now))
            let held = model.press.flatMap { $0.id == bubble.id ? $0.center : nil }
            let rest = bubble.motion.restingPlace, place = held ?? bubble.motion.place(at: now)
            layout.travel = smoothstep(hypot(place.x - rest.x, place.y - rest.y), from: 1, to: 16)
            // Out of the notch wall, towards a place on springs of its own. One being
            // dragged is simply where it is.
            if held == nil { layout.progress = bubble.motion.progress.value(at: now) }
            // Into an island that is on its way, wherever that is.
            let start = carried.map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) } ?? geometry.slotOrigin(side: side)
            layout.center = CGPoint(x: start.x + (place.x - start.x) * layout.progress, y: start.y + (place.y - start.y) * layout.progress)
            // A swollen circle grows downwards rather than off the top of the screen.
            layout.center.y = max(layout.center.y, layout.diameter * layout.swell / 2 + 1)
            return layout
        }
    }

    /// The card hangs under the menu bar, beneath the circles on its side and clear of the
    /// notch, which reaches down next to it. `side` runs from 0, the left, to 1, the right.
    /// `details` runs from 0, folded, to 1, dropped down; it can pass 1 a little on its
    /// spring, and the card stretches with it.
    ///
    /// At a side of the screen it opens beside its circle, and `side` is how far down the window
    /// that one is, from 0 to 1.
    static func cardRect(side: Double, geometry: NotchGeometry, details: Double) -> CGRect {
        let size = ExpandedCard.size(details: details), notch = geometry.islandRect
        if geometry.isVertical {
            let height = geometry.panelFrame.height, lowest = max(NotchGeometry.cardMargin, height - NotchGeometry.cardMargin - size.height)
            let y = min(max(side * height - ExpandedCard.size(details: 0).height / 2, NotchGeometry.cardMargin), lowest)
            return CGRect(origin: CGPoint(x: geometry.edge == .left ? notch.maxX + NotchGeometry.cardGap : notch.minX - NotchGeometry.cardGap - size.width, y: y), size: size)
        }
        // On a narrow screen, it stays on the screen first.
        let left = max(NotchGeometry.cardMargin, notch.minX - NotchGeometry.cardGap - size.width)
        let right = min(geometry.panelFrame.width - NotchGeometry.cardMargin - size.width, notch.maxX + NotchGeometry.cardGap)
        // Clear of a swollen circle above it.
        return CGRect(origin: CGPoint(x: left + (right - left) * side, y: notch.maxY + NotchGeometry.cardGap), size: size)
    }

    /// The island at a side of the screen, once it is open, with so much room for what its open
    /// meter says. It grows away from the edge.
    static func openIsland(_ geometry: NotchGeometry, room: CGFloat) -> CGRect {
        let island = geometry.islandRect, size = SideMeters.openSize(room: room)
        return CGRect(x: geometry.edge == .left ? island.minX : island.maxX - size.width, y: island.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The meters hang from the notch, exactly as wide as it is.
    static func metersRect(_ style: MeterStyle, geometry: NotchGeometry, unfolded: [Double], rooms: [Double]) -> CGRect {
        let notch = geometry.islandRect
        return CGRect(x: notch.minX, y: notch.maxY, width: notch.width, height: NotchMeters.height(style, unfolded: unfolded, rooms: rooms))
    }
}

/// The card as it pours out of its circle.
struct CardFrame: Equatable {
    /// What one circle has on the card. There are two while the card turns from one
    /// circle to another.
    struct Face: Equatable, Identifiable {
        var id: String
        /// It comes into view, and into focus, as this goes to 1.
        var clarity: Double
        /// It slides in from the side its circle is on, and out the other way.
        var shift: CGSize
    }

    var id: String
    var faces: [Face]
    /// Where the full card goes.
    var full: CGRect
    /// How much of it there is so far, from the circle itself to all of it.
    var visible: CGRect
    var cornerRadius: CGFloat
    /// 0 is the circle, 1 the full card; on a spring, so it can pass 1 a little.
    var openness: Double
    var details: Double
    /// It hangs clear of its circle, with edges of its own, once it has poured out. One that
    /// turns to another circle takes a drop from that one too.
    var fluidity: Double
    /// How liquid it is with the notch, which it only is on its way across.
    var crossing: Double

    /// How much there is to see of what a turning card is turning to. What it turns away
    /// from goes the same way, backwards.
    static func arrival(_ turn: Double) -> Double { smoothstep(turn, from: 0.35, to: 1) }

    @MainActor
    init?(of model: IslandModel, circles: [CircleLayout], at now: Date) {
        guard let id = model.cardID, let circle = circles.first(where: { $0.id == id }) else { return nil }
        self.id = id
        openness = model.cardOpenness.value(at: now)
        details = max(0, model.detailsOpenness.value(at: now))
        let side = model.cardSide.value(at: now), turn = model.cardTurn.value(at: now)
        let geometry = model.geometry
        full = IslandLayout.cardRect(side: side, geometry: geometry, details: details)
        // Beside the island, it never passes over it.
        crossing = geometry.isVertical ? 0 : min(1, max(0, 6 * side * (1 - side)))
        let isTurning = !model.cardTurn.isSettled(at: now)
        fluidity = max(1 - smoothstep(openness, from: 0.55, to: 0.95), isTurning ? sin(.pi * min(max(turn, 0), 1)) : 0)

        // Its words come into view as it grows, and are gone the moment it closes.
        let clarity = model.expandedID == id ? pow(min(max((openness - 0.4) / 0.6, 0), 1), 2) : 0
        faces = [Face(id: id, clarity: clarity, shift: .zero)]
        let stray = geometry.turned(CGPoint(x: model.cardStray.value(at: now), y: 0)), start = circle.rect.offsetBy(dx: stray.x, dy: stray.y)
        if isTurning, let from = model.turningFrom {
            let isFromTheRight = circles.first { $0.id == from.id }.map { geometry.turned($0.center).x > geometry.turned(circle.center).x } ?? false
            func shift(_ share: Double) -> CGSize {
                let slide = geometry.turned(CGPoint(x: (isFromTheRight ? -40 : 40) * share, y: 0))
                return CGSize(width: slide.x, height: slide.y)
            }
            faces = [Face(id: from.id, clarity: clarity * from.clarity * Self.arrival(1 - turn), shift: shift(-turn)),
                     Face(id: id, clarity: clarity * Self.arrival(turn), shift: shift(1 - turn))].filter { $0.clarity > 0.001 }
        }
        let t = max(0, openness)
        func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        visible = CGRect(x: blend(start.minX, full.minX), y: blend(start.minY, full.minY),
                         width: blend(start.width, full.width), height: blend(start.height, full.height))
        cornerRadius = start.width / 2 + (18 - start.width / 2) * min(t, 1)
    }
}

/// The meters as they come down out of the notch, which they do along with the card. At a
/// side of the screen this is the whole island, which always has them.
struct MetersFrame: Equatable {
    /// The circle whose agent they are about.
    var id: String
    var style: MeterStyle
    /// How far each one is unfolded, and how much room it needs for what it then says.
    var unfolded: [Double]
    var rooms: [Double]
    /// Where they go, and how much of that there is so far.
    var full: CGRect
    var visible: CGRect
    var clarity: Double
    /// The same for the small rings of an island at a side.
    var ringClarity = 0.0
    /// It is the whole island, rather than what hangs from it.
    var isIsland = false

    @MainActor
    init?(of model: IslandModel, card: CardFrame?, at now: Date) {
        unfolded = model.meterOpenness.map { max(0, $0.value(at: now)) }
        rooms = model.meterRooms.map { $0.value(at: now) }
        isIsland = model.geometry.isVertical || model.flight != nil
        if let flight = FlightFrame(of: model, at: now) {
            // The rings are there as soon as it stands on end, and not for being tall alone.
            (id, style, full, visible, clarity) = (model.islandSession.id, .bars, flight.rect, flight.rect, 0)
            ringClarity = smoothstep(flight.rect.height, from: 45, to: 78) * (1 - smoothstep(flight.rect.width, from: 60, to: 110))
            return
        }
        if model.geometry.isVertical {
            let openness = model.islandOpenness.value(at: now), island = model.geometry.islandRect
            (id, style) = (model.islandSession.id, .bars)
            // Between two meters it is as large as both together make it, so it never dips.
            let share = unfolded.reduce(0, +)
            let open = IslandLayout.openIsland(model.geometry, room: share < 0.01 ? rooms[0] : zip(unfolded, rooms).map(*).reduce(0, +) / share)
            func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * openness }
            full = open
            visible = CGRect(x: blend(island.minX, open.minX), y: blend(island.minY, open.minY),
                             width: blend(island.width, open.width), height: blend(island.height, open.height))
            clarity = smoothstep(openness, from: 0.4, to: 0.95)
            ringClarity = 1 - smoothstep(openness, from: 0, to: 0.4)
            return
        }
        guard let card else { return nil }
        id = card.id
        style = model.meterStyle
        full = IslandLayout.metersRect(style, geometry: model.geometry, unfolded: unfolded, rooms: rooms)
        visible = full
        visible.size.height *= max(0, card.openness)
        // They are out of sight while the card passes over them, and back with the figures of
        // whoever it went to.
        clarity = smoothstep(card.openness, from: 0.45, to: 0.95) * (1 - card.crossing)
    }
}

/// The island on its way to another place, in the window that covers the display.
struct FlightFrame: Equatable {
    var rect: CGRect
    /// The real notch, if that display has one.
    var notch: NotchGeometry?
}

extension FlightFrame {
    @MainActor
    init?(of model: IslandModel, at now: Date) {
        guard let flight = model.flight else { return nil }
        rect = flight.rect(at: now).offsetBy(dx: -model.geometry.origin.x, dy: -model.geometry.origin.y)
        notch = model.notchPassed
    }
}
