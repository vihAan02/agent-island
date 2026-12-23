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
        let geometry = model.geometry
        return model.bubbles.compactMap { bubble in
            guard let side = bubble.side, !bubble.motion.isHidden(at: now) else { return nil }
            var layout = CircleLayout(session: bubble.session, side: side, rank: bubble.rank, center: .zero,
                                      diameter: geometry.circleDiameter, progress: 1, swell: bubble.motion.swell.value(at: now))
            let held = model.press.flatMap { $0.id == bubble.id ? $0.center : nil }
            let rest = bubble.motion.restingPlace, place = held ?? bubble.motion.place(at: now)
            layout.travel = smoothstep(hypot(place.x - rest.x, place.y - rest.y), from: 1, to: 16)
            // Out of the notch wall, towards a place on springs of its own. One being
            // dragged is simply where it is.
            if held == nil { layout.progress = bubble.motion.progress.value(at: now) }
            let start = geometry.slotOrigin(side: side)
            layout.center = CGPoint(x: start.x + (place.x - start.x) * layout.progress, y: start.y + (place.y - start.y) * layout.progress)
            // A swollen circle grows downwards rather than off the top of the screen.
            layout.center.y = max(layout.center.y, layout.diameter * layout.swell / 2 + 1)
            return layout
        }
    }

    /// The card hangs under the menu bar, centred on its circle but kept on screen.
    /// `details` runs from 0, folded, to 1, dropped down; it can pass 1 a little on its
    /// spring, and the card stretches with it.
    static func cardRect(around x: CGFloat, geometry: NotchGeometry, details: Double) -> CGRect {
        let size = ExpandedCard.size(details: details)
        let rightmost = max(12, geometry.panelFrame.width - size.width - 12)
        // Clear of a swollen circle above it.
        return CGRect(origin: CGPoint(x: min(max(x - size.width / 2, 12), rightmost), y: geometry.notchRect.maxY + 9), size: size)
    }
}

/// The card as it pours out of its circle.
struct CardFrame: Equatable {
    var id: String
    /// Where the full card goes.
    var full: CGRect
    /// How much of it there is so far, from the circle itself to all of it.
    var visible: CGRect
    var cornerRadius: CGFloat
    /// 0 is the circle, 1 the full card; on a spring, so it can pass 1 a little.
    var openness: Double
    var details: Double
    /// Its words come into view and into focus as it grows, and are gone the moment it closes.
    var clarity: Double
    /// It hangs clear of its circle, with edges of its own, once it has poured out.
    var fluidity: Double { 1 - smoothstep(openness, from: 0.55, to: 0.95) }

    @MainActor
    init?(of model: IslandModel, circles: [CircleLayout], at now: Date) {
        guard let id = model.cardID, let circle = circles.first(where: { $0.id == id }) else { return nil }
        self.id = id
        openness = model.cardOpenness.value(at: now)
        details = max(0, model.detailsOpenness.value(at: now))
        clarity = model.expandedID == id ? pow(min(max((openness - 0.4) / 0.6, 0), 1), 2) : 0
        full = IslandLayout.cardRect(around: circle.center.x, geometry: model.geometry, details: details)
        let start = circle.rect, t = max(0, openness)
        func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        visible = CGRect(x: blend(start.minX, full.minX), y: blend(start.minY, full.minY),
                         width: blend(start.width, full.width), height: blend(start.height, full.height))
        cornerRadius = start.width / 2 + (18 - start.width / 2) * min(t, 1)
    }
}
