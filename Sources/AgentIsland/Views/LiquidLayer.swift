import SwiftUI

/// Exactly what the liquid needs to draw itself, and nothing that changes every frame.
///
/// Values are rounded to a quarter point so a settled island produces an identical
/// input frame after frame, which lets SwiftUI skip the canvas entirely.
struct LiquidShape: Equatable {
    var size = CGSize.zero
    /// The notch body, swelling sideways while a circle is pulling away from it.
    var notch = CGRect.zero
    var circles: [CGRect] = []
    var card: CGRect?
    var cornerRadius: CGFloat = 0
    /// More blur means a longer, stringier neck.
    var blur: CGFloat = 0

    init() {}

    init(geometry: NotchGeometry, circles: [CircleLayout], card: CardFrame?) {
        func round(_ value: CGFloat) -> CGFloat { (value * 4).rounded() / 4 }
        func round(_ rect: CGRect) -> CGRect {
            CGRect(x: round(rect.minX), y: round(rect.minY), width: round(rect.width), height: round(rect.height))
        }
        // Only as tall as it needs to be: all of it is blurred every frame it moves.
        size = CGSize(width: geometry.panelFrame.width, height: round(max(geometry.notchRect.height + 16, (card?.visible.maxY ?? 0) + 8)))

        let left = IslandLayout.bulge(circles, side: .left), right = IslandLayout.bulge(circles, side: .right)
        // It runs off the top so the blur cannot round the edge that meets the bezel.
        notch = round(CGRect(x: geometry.notchRect.minX - left, y: -24, width: geometry.notchRect.width + left + right,
                             height: geometry.notchRect.height + 24))
        self.circles = circles.filter { $0.progress > 0.01 }.map { round($0.rect) }
        self.card = card.map { round($0.visible) }
        cornerRadius = round(card?.cornerRadius ?? 0)
        // An open card hangs close under the row. Less blur keeps the two apart, so their
        // edges stay straight.
        blur = round(5.5 - 3.5 * smoothstep(card?.openness ?? 0, from: 0.55))
    }
}

/// The black liquid: the notch itself plus one blob per circle, blurred together and
/// then hard-thresholded so they fuse and separate like a droplet pulling off the bezel.
struct LiquidLayer: View, @MainActor Equatable {
    let shape: LiquidShape

    var body: some View {
        Canvas { context, _ in
            context.addFilter(.alphaThreshold(min: 0.42, color: .black))
            context.addFilter(.blur(radius: shape.blur))
            context.drawLayer { layer in
                var path = Path(roundedRect: shape.notch, cornerRadius: 10, style: .continuous)
                shape.circles.forEach { path.addEllipse(in: $0) }
                layer.fill(path, with: .color(.black))
                if let card = shape.card {
                    layer.fill(Path(roundedRect: card, cornerRadius: shape.cornerRadius, style: .continuous), with: .color(.black))
                }
            }
        }
        .frame(width: shape.size.width, height: shape.size.height)
        .allowsHitTesting(false)
    }
}
