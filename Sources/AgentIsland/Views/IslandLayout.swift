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

    var id: String { session.id }
    /// The mascot fades in only once the circle has pulled clear of the notch.
    var contentOpacity: Double { smoothstep(progress, from: 0.45, to: 0.85) }
    var contentScale: Double { (0.62 + 0.38 * min(max(progress, 0), 1)) * swell }
    var rect: CGRect {
        CGRect(origin: center, size: .zero).insetBy(dx: -diameter * swell / 2, dy: -diameter * swell / 2)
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
            if let press = model.press, press.id == bubble.id, let center = press.center {
                layout.center = center
            } else {
                // Out of the notch wall, towards a resting place on springs of its own.
                layout.progress = bubble.motion.progress.value(at: now)
                let start = geometry.slotOrigin(side: side), end = bubble.motion.place(at: now)
                layout.center = CGPoint(x: start.x + (end.x - start.x) * layout.progress,
                                        y: start.y + (end.y - start.y) * layout.progress)
            }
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
        // Far enough below the row not to fuse with the circles beside the one it came from.
        return CGRect(origin: CGPoint(x: min(max(x - size.width / 2, 12), rightmost), y: geometry.notchRect.maxY + 9), size: size)
    }

    /// How far the notch wall swells on one side while a circle is pulling away. This is
    /// the part that reads as the bezel stretching.
    static func bulge(_ circles: [CircleLayout], side: IslandSide) -> CGFloat {
        circles.filter { $0.side == side && $0.rank == 0 }
            .map { 7 * sin(min(max($0.progress / 0.65, 0), 1) * .pi) }.max() ?? 0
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

    @MainActor
    init?(of model: IslandModel, circles: [CircleLayout], at now: Date) {
        guard let id = model.cardID, let circle = circles.first(where: { $0.id == id }) else { return nil }
        self.id = id
        openness = model.cardOpenness.value(at: now)
        details = max(0, model.detailsOpenness.value(at: now))
        full = IslandLayout.cardRect(around: circle.center.x, geometry: model.geometry, details: details)
        let start = circle.rect, t = max(0, openness)
        func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        visible = CGRect(x: blend(start.minX, full.minX), y: blend(start.minY, full.minY),
                         width: blend(start.width, full.width), height: blend(start.height, full.height))
        cornerRadius = start.width / 2 + (18 - start.width / 2) * min(t, 1)
    }
}
