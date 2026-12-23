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
        var bodies: Path
        var bounds: CGRect
        /// 1 is as liquid as it gets. The neck thins out on the way down to 0.
        var fluidity: Double
    }

    var size = CGSize.zero
    var notch = Path()
    var circles: [CGRect] = []
    var card: Body?
    var necks: [Neck] = []

    /// With this much, a neck thins just as the Dynamic Island's does while a circle
    /// pulls away, and is still a third of the circle thick when it has nearly arrived.
    static let blur: CGFloat = 8

    init() {}

    init(geometry: NotchGeometry, circles layouts: [CircleLayout], card: CardFrame?) {
        let layouts = layouts.filter { $0.progress > 0.01 }
        // Only as tall as it needs to be.
        size = CGSize(width: geometry.panelFrame.width, height: max(geometry.notchRect.height + 16, (card?.visible.maxY ?? 0) + 8).rounded())
        notch = geometry.notchPath
        circles = layouts.map { Self.round($0.rect) }
        self.card = card.map { Body(rect: Self.round($0.visible), cornerRadius: $0.cornerRadius) }

        // The bezel above the screen is as black as the notch, and flows with it.
        let top = geometry.notchRect.insetBy(dx: -6, dy: 0)
        var wall = notch
        wall.addRect(CGRect(x: top.minX, y: -30, width: top.width, height: 30))

        for (index, circle) in layouts.enumerated() {
            join(circles[index], wall, geometry.notchRect, circle.fluidity)
            for (neighbour, rect) in zip(layouts, circles).dropFirst(index + 1) {
                join(circles[index], Path(ellipseIn: rect), rect, circle.fluidity(with: neighbour))
            }
            if let card, card.id == circle.id, let body = self.card { join(circles[index], body.path, body.rect, card.fluidity) }
        }
    }

    /// Adds a neck between a circle and another body, if they flow and are near enough.
    private mutating func join(_ circle: CGRect, _ body: Path, _ bodyRect: CGRect, _ fluidity: Double) {
        guard fluidity > 0.02, circle.insetBy(dx: -2 * Self.blur, dy: -2 * Self.blur).intersects(bodyRect) else { return }
        var bodies = body
        bodies.addEllipse(in: circle)
        necks.append(Neck(bodies: bodies, bounds: circle.insetBy(dx: -3 * Self.blur, dy: -3 * Self.blur), fluidity: fluidity))
    }

    private static func round(_ rect: CGRect) -> CGRect {
        func round(_ value: CGFloat) -> CGFloat { (value * 4).rounded() / 4 }
        return CGRect(x: round(rect.minX), y: round(rect.minY), width: round(rect.width), height: round(rect.height))
    }
}

/// The black liquid: the notch, a disc per circle, and the card.
///
/// A neck is two bodies blurred together and cut off again at half strength or more.
/// Blurring one shape on its own never takes its half-strength edge outside the shape,
/// so the only place this can add any black is the gap between the two.
struct LiquidLayer: View, @MainActor Equatable {
    let shape: LiquidShape

    var body: some View {
        Canvas { context, _ in
            for neck in shape.necks {
                var context = context
                context.clip(to: Path(neck.bounds))
                context.addFilter(.alphaThreshold(min: 1 - neck.fluidity / 2, color: .black))
                context.addFilter(.blur(radius: LiquidShape.blur))
                context.drawLayer { $0.fill(neck.bodies, with: .color(.black)) }
            }
            context.fill(shape.notch, with: .color(.black))
            shape.circles.forEach { context.fill(Path(ellipseIn: $0), with: .color(.black)) }
            if let card = shape.card { context.fill(card.path, with: .color(.black)) }
        }
        .frame(width: shape.size.width, height: shape.size.height)
        .allowsHitTesting(false)
    }
}
