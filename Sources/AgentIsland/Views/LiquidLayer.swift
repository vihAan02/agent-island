import SwiftUI

/// Exactly what the liquid needs to draw itself, and nothing that changes every frame.
///
/// Every body has rigid edges, and is always drawn to them. The liquid only ever adds
/// a neck between two bodies, while one of them has a reason to flow.
///
/// Values are rounded to a quarter point so a settled island produces an identical
/// input frame after frame, which lets SwiftUI skip the canvas entirely.
struct LiquidShape: Equatable {
    struct Body: Equatable {
        var rect: CGRect
        var cornerRadius: CGFloat
        var path: Path { Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous) }
    }
    /// Two bodies running together, by as much as one of them flows.
    struct Neck: Equatable {
        /// Drawn one after the other: in a single path, two that overlap could cancel out.
        var bodies: [Path]
        var bounds: CGRect
        /// 1 is as liquid as it gets. The neck thins out on the way down to 0.
        var fluidity: Double
    }

    /// As much of the window as there is anything to draw in.
    var frame = CGRect.zero
    var notch = Path()
    /// The real notch, while the island is on its way near it. That is black whatever is drawn, but
    /// a neck needs all of it to end at, and pictures of the screen don't have it.
    var passed = Path()
    var passedOpacity = 0.0
    var circles: [CGRect] = []
    var card: Body?
    var necks: [Neck] = []

    /// With this much, a neck thins just as the Dynamic Island's does while a circle
    /// pulls away, and is still a third of the circle thick when it has nearly arrived.
    static let blur: CGFloat = 8

    init() {}

    init(geometry: NotchGeometry, circles layouts: [CircleLayout], card: CardFrame?, meters: MetersFrame? = nil, flight: FlightFrame? = nil) {
        let layouts = layouts.filter { $0.progress > 0.01 }
        circles = layouts.map { Self.round($0.rect) }
        self.card = card.map { Body(rect: Self.round($0.visible), cornerRadius: $0.cornerRadius) }
        // At a side the island itself grows. At the top, the meters hang from it.
        let isAlone = geometry.isVertical || flight != nil, hanging = ((meters?.visible.height ?? 0) * 4).rounded() / 4
        let island = isAlone ? Self.round(flight?.rect ?? meters?.visible ?? geometry.islandRect) : geometry.islandRect
        if isAlone {
            notch = NotchGeometry.pill(island)
            let bodies = circles + [self.card?.rect].compactMap(\.self)
            // Never past the window, which would push everything in it aside.
            frame = bodies.reduce(island) { $0.union($1) }.insetBy(dx: flight == nil ? -12 : -30, dy: flight == nil ? -12 : -30)
            if let real = flight?.notch {
                // It fades in before a neck can reach it.
                let gap = hypot(max(0, island.minX - real.islandRect.maxX, real.islandRect.minX - island.maxX),
                                max(0, island.minY - real.islandRect.maxY, real.islandRect.minY - island.maxY))
                passedOpacity = 1 - smoothstep(gap, from: 3 * Self.blur, to: 8 * Self.blur)
                if passedOpacity > 0 {
                    passed = real.outline()
                    frame = frame.union(passed.boundingRect)
                }
            }
            frame = frame.integral.intersection(CGRect(origin: .zero, size: geometry.panelFrame.size))
        } else {
            notch = geometry.outline(hanging: hanging)
            // Only as tall as it needs to be.
            let height = max(geometry.islandRect.maxY + 16, (card?.visible.maxY ?? 0) + 8, (meters?.visible.maxY ?? 0) + 8).rounded()
            frame = CGRect(x: 0, y: 0, width: geometry.panelFrame.width, height: height)
        }
        let wall = isAlone ? notch : geometry.wall(hanging: hanging)
        // It pulls out of the notch like a circle does, and runs back into it.
        if let real = flight?.notch { join(notch, island, real.wall(), real.islandRect, 1) }
        for (index, circle) in layouts.enumerated() {
            let rect = circles[index], disc = Path(ellipseIn: rect)
            join(disc, rect, wall, island, circle.fluidity)
            for (neighbour, other) in zip(layouts, circles).dropFirst(index + 1) {
                join(disc, rect, Path(ellipseIn: other), other, circle.fluidity(with: neighbour))
            }
            if let card, card.id == circle.id, let body = self.card { join(disc, rect, body.path, body.rect, card.fluidity) }
        }
        if let card, let meters, let body = self.card { join(body.path, body.rect, wall, meters.visible, card.crossing) }
    }

    /// Adds a neck between two bodies, if they flow and are near enough. It is only drawn
    /// around the first.
    private mutating func join(_ body: Path, _ rect: CGRect, _ other: Path, _ otherRect: CGRect, _ fluidity: Double) {
        guard fluidity > 0.02, rect.insetBy(dx: -2 * Self.blur, dy: -2 * Self.blur).intersects(otherRect) else { return }
        necks.append(Neck(bodies: [other, body], bounds: rect.insetBy(dx: -3 * Self.blur, dy: -3 * Self.blur), fluidity: fluidity))
    }

    private static func round(_ rect: CGRect) -> CGRect {
        func round(_ value: CGFloat) -> CGFloat { (value * 4).rounded() / 4 }
        return CGRect(x: round(rect.minX), y: round(rect.minY), width: round(rect.width), height: round(rect.height))
    }
}

/// The black liquid: the notch and what hangs from it, a disc per circle, and the card.
///
/// A neck is two bodies blurred together and cut off again at half strength or more.
/// Blurring one shape on its own never takes its half-strength edge outside the shape,
/// so the only place this can add any black is the gap between the two.
struct LiquidLayer: View, @MainActor Equatable {
    let shape: LiquidShape

    var body: some View {
        Canvas { context, _ in
            context.translateBy(x: -shape.frame.minX, y: -shape.frame.minY)
            for neck in shape.necks {
                var context = context
                context.clip(to: Path(neck.bounds))
                context.addFilter(.alphaThreshold(min: 1 - neck.fluidity / 2, color: .black))
                context.addFilter(.blur(radius: LiquidShape.blur))
                context.drawLayer { layer in neck.bodies.forEach { layer.fill($0, with: .color(.black)) } }
            }
            if shape.passedOpacity > 0 { context.fill(shape.passed, with: .color(.black.opacity(shape.passedOpacity))) }
            context.fill(shape.notch, with: .color(.black))
            shape.circles.forEach { context.fill(Path(ellipseIn: $0), with: .color(.black)) }
            if let card = shape.card { context.fill(card.path, with: .color(.black)) }
        }
        .frame(width: shape.frame.width, height: shape.frame.height)
        .offset(x: shape.frame.minX, y: shape.frame.minY)
        .allowsHitTesting(false)
    }
}
