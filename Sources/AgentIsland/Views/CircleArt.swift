import AppKit
import SwiftUI

/// The still pictures circles are made of, each drawn once and kept.
@MainActor
enum CircleArt {
    private enum Kind: Hashable { case clawd(ClawdPose, Color), standIn, light(EffortTier, Color, halo: Bool) }
    private struct Key: Hashable { var kind: Kind, side: CGFloat, scale: CGFloat }
    private static var cache: [Key: CGImage] = [:]

    /// A square picture, `side` points across.
    private static func cached(_ kind: Kind, _ side: CGFloat, _ scale: CGFloat, _ draw: (CGContext) -> Void) -> CGImage? {
        let key = Key(kind: kind, side: side, scale: scale)
        if let image = cache[key] { return image }
        cache[key] = CGImage.draw(CGSize(width: side, height: side), scale: scale, draw)
        return cache[key]
    }

    // MARK: - Mascots

    /// Clawd fills this much of a circle's width.
    static func clawdSize(in diameter: CGFloat) -> CGSize {
        CGSize(width: diameter * 0.66, height: diameter * 0.44)
    }

    /// Clawd in one pose. His blocks end on whole pixels of the screen, so his edges
    /// are as crisp as they are in the terminal.
    static func clawd(_ pose: ClawdPose, color: Color, diameter: CGFloat, scale: CGFloat) -> CGImage? {
        cached(.clawd(pose, color), diameter, scale) { context in
            let frame = ClawdFrame(pose), size = clawdSize(in: diameter)
            // Measured from the middle of his body, so he comes out symmetric.
            func x(_ column: Int) -> CGFloat {
                ((CGFloat(column) - 9.5) * size.width / CGFloat(ClawdFrame.width) * scale).rounded() / scale + diameter / 2
            }
            func y(_ row: Int) -> CGFloat {
                ((2.5 - CGFloat(row)) * size.height / CGFloat(ClawdFrame.height) * scale).rounded() / scale + diameter / 2
            }
            context.setFillColor(color.cg)
            for row in 0..<ClawdFrame.height {
                for column in 0..<ClawdFrame.width where frame.isSet(x: column, y: row) {
                    context.fill(CGRect(x: x(column), y: y(row + 1), width: x(column + 1) - x(column), height: y(row) - y(row + 1)))
                }
            }
        }
    }

    /// Stands in for the Codex pet when the Codex app is not installed.
    static func standIn(diameter: CGFloat, scale: CGFloat) -> CGImage? {
        cached(.standIn, diameter, scale) { context in
            let head = CGRect(x: diameter * 0.23, y: diameter * 0.29, width: diameter * 0.54, height: diameter * 0.42)
            context.addPath(CGPath(roundedRect: head, cornerWidth: diameter * 0.13, cornerHeight: diameter * 0.13, transform: nil))
            context.setFillColor(IslandStyle.codex.cg)
            context.fillPath()
            context.setFillColor(CGColor(gray: 0, alpha: 0.8))
            for side in [-0.11, 0.11] {
                context.fillEllipse(in: CGRect(x: diameter * (0.5 + side - 0.035), y: diameter * 0.465, width: diameter * 0.07, height: diameter * 0.07))
            }
        }
    }

    // MARK: - Effort light

    /// The light that orbits the ring, one picture per effort level, to be turned.
    struct Light {
        /// Seconds per turn.
        var period: Double
        /// One or more comets, or a gradient going all the way round.
        var stops: [(at: Double, color: Color)]
        /// A soft halo in the same colors, which breathes.
        var hasHalo = false

        static func of(_ effort: EffortTier, _ color: Color) -> Light {
            // Paler than the ring it runs along, or it could not be told apart from it.
            let bright = color.mix(with: .white, by: 0.6)
            return switch effort {
            case .low: comets(1, tail: 0.20, bright.opacity(0.6), period: 4)
            case .medium: comets(1, tail: 0.24, bright.opacity(0.8), period: 3)
            case .high: comets(2, tail: 0.24, bright.opacity(0.9), period: 2.2)
            case .xhigh: comets(3, tail: 0.22, bright, period: 1.6)
            case .max:
                Light(period: 1.9, stops: [(0, bright.opacity(0)), (0.25, bright), (0.5, bright.opacity(0)), (0.75, bright), (1, bright.opacity(0))],
                      hasHalo: true)
            case .ultra:
                Light(period: 2.4, stops: IslandStyle.ultraHues.enumerated().map { (Double($0) / 4, $1) }, hasHalo: true)
            }
        }

        /// Comets fade in along their tail and stop short at the head.
        private static func comets(_ count: Int, tail: Double, _ color: Color, period: Double) -> Light {
            Light(period: period, stops: (0..<count).flatMap { index in
                let end = Double(index + 1) / Double(count)
                return [(end - tail, color.opacity(0)), (end - 0.012, color), (end, color.opacity(0))]
            })
        }
    }

    /// Paints a light around a ring of the given width. The picture is larger than the
    /// circle by `lightMargin` all round.
    static func light(_ effort: EffortTier, _ color: Color, halo: Bool, diameter: CGFloat, scale: CGFloat) -> CGImage? {
        let side = diameter + 2 * lightMargin
        return cached(.light(effort, color, halo: halo), side, scale) { context in
            let light = Light.of(effort, color)
            // Top to bottom, so it runs clockwise.
            context.translateBy(x: 0, y: side)
            context.scaleBy(x: 1, y: -1)
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: light.stops.map(\.color.cg) as CFArray,
                                            locations: light.stops.map { CGFloat($0.at) }) else { return }
            // A halo is a few rings, each wider and fainter, so it has no edge.
            for (width, alpha) in halo ? [(6.4, 0.18), (5.0, 0.22), (3.6, 0.3)] : [(ringWidth + 0.3, 1.0)] {
                context.saveGState()
                context.addEllipse(in: CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: lightMargin + ringInset, dy: lightMargin + ringInset))
                context.setLineWidth(width)
                context.replacePathWithStrokedPath()
                context.clip()
                context.setAlpha(alpha)
                CGContextDrawConicGradient(context, gradient, CGPoint(x: side / 2, y: side / 2), 0)
                context.restoreGState()
            }
        }
    }

    static let lightMargin: CGFloat = 4
    /// The middle of every ring lies this far inside the circle's edge.
    static let ringInset: CGFloat = 1.1
    static let ringWidth: CGFloat = 1.9
}

extension Color {
    @MainActor private static var resolved: [Color: CGColor] = [:]

    /// For Core Animation and Core Graphics.
    @MainActor var cg: CGColor {
        if let known = Self.resolved[self] { return known }
        let color = NSColor(self).usingColorSpace(.sRGB)?.cgColor ?? .black
        Self.resolved[self] = color
        return color
    }
}
