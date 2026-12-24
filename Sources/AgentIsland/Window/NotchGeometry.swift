import AppKit
import SwiftUI

/// Where the notch is, and where the circles sit beside it.
///
/// The overlay window is only as wide as the island needs, and everything here is in
/// panel coordinates: origin at the window's top left, y growing downward.
struct NotchGeometry: Equatable {
    /// How many circles fit on one side before they cover too many menu items.
    static let maximumPerSide = 4
    /// Between two circles, and between the first one and the notch.
    private static let gap: CGFloat = 8
    /// Between the card and the notch, and between it and the edge of the window.
    static let cardGap: CGFloat = 9
    static let cardMargin: CGFloat = 12

    /// The window at its tallest, with a card dropped down, in screen coordinates.
    var panelFrame: CGRect
    var notchRect: CGRect
    /// False on a screen without a notch, where one is drawn.
    var hasRealNotch: Bool

    /// - Parameters:
    ///   - notch: The notch from its left edge, measured on the screen.
    init(screen: CGRect, notch: CGRect, hasRealNotch: Bool) {
        // The window hugs the island: the notch plus room on each side for the circles, or
        // for a card beside it.
        let extent = max(CGFloat(Self.maximumPerSide) * (Self.circleDiameter(notch.height) + Self.gap) + 28,
                         ExpandedCard.size(details: 0).width + Self.cardGap + Self.cardMargin)
        let width = min(screen.width, (notch.width + extent * 2).rounded(.up))
        // Windows only sit on whole points, and a notch can start between two.
        let x = min(max(0, notch.minX - extent), screen.width - width).rounded(.down)
        panelFrame = CGRect(x: screen.minX + x, y: screen.maxY - 500, width: width, height: 500)
        notchRect = notch.offsetBy(dx: -x, dy: 0)
        self.hasRealNotch = hasRealNotch
    }

    /// Measures the screen with a notch, or else the main one, where a notch of
    /// ordinary size is made up.
    @MainActor
    static func current() -> NotchGeometry {
        let notched = NSScreen.screens.first { $0.safeAreaInsets.top > 0 && $0.auxiliaryTopLeftArea != nil }
        guard let screen = notched ?? NSScreen.main ?? NSScreen.screens.first else {
            return NotchGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: CGRect(x: 661, y: 0, width: 190, height: 32), hasRealNotch: false)
        }
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea, notched != nil {
            let notch = CGRect(x: left.width, y: 0, width: screen.frame.width - left.width - right.width, height: screen.safeAreaInsets.top)
            return NotchGeometry(screen: screen.frame, notch: notch, hasRealNotch: true)
        }
        // As tall as the menu bar, so it hangs level with it, and in the real one's proportions.
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        let height = menuBar > 0 ? menuBar : NSStatusBar.system.thickness, width = (height * 185 / 32).rounded()
        let notch = CGRect(x: ((screen.frame.width - width) / 2).rounded(), y: 0, width: width, height: height)
        return NotchGeometry(screen: screen.frame, notch: notch, hasRealNotch: false)
    }

    private static func circleDiameter(_ notchHeight: CGFloat) -> CGFloat { max(20, min(34, notchHeight - 4)) }
    var circleDiameter: CGFloat { Self.circleDiameter(notchRect.height) }

    /// The outline of the notch, as macOS itself has it for a MacBook Pro: bottom corners
    /// that curve over 14.4 points, and a flare where the sides meet the top of the screen.
    /// It scales with the display.
    var notchPath: Path { notchPath(hanging: 0) }

    /// The same notch, reaching further down the screen.
    func notchPath(hanging extra: CGFloat) -> Path {
        let (left, right, bottom, unit) = (notchRect.minX, notchRect.maxX, notchRect.maxY + extra, notchRect.height / 32)
        return Path { path in
            // Down one side and up the other: `x` measures inwards from each wall.
            func point(_ side: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: side + (side == left ? x : -x) * unit, y: y) }
            func up(_ y: CGFloat) -> CGFloat { bottom - y * unit }
            path.move(to: point(left, -6.81, 0))
            path.addCurve(to: point(left, 0, 6.82 * unit), control1: point(left, -1.53, 0), control2: point(left, 0, 1.53 * unit))
            path.addLine(to: point(left, 0, up(14.43)))
            path.addCurve(to: point(left, 3.02, up(3.01)), control1: point(left, 0, up(9.88)), control2: point(left, -0.2, up(6.23)))
            path.addCurve(to: point(left, 14.44, bottom), control1: point(left, 6.24, up(-0.2)), control2: point(left, 9.88, bottom))
            path.addLine(to: point(right, 14.44, bottom))
            path.addCurve(to: point(right, 3.02, up(3.01)), control1: point(right, 9.88, bottom), control2: point(right, 6.24, up(-0.2)))
            path.addCurve(to: point(right, 0, up(14.43)), control1: point(right, -0.2, up(6.23)), control2: point(right, 0, up(9.88)))
            path.addLine(to: point(right, 0, 6.82 * unit))
            path.addCurve(to: point(right, -6.81, 0), control1: point(right, 0, 1.53 * unit), control2: point(right, -1.53, 0))
            path.closeSubpath()
        }
    }

    /// Everyday height: just the strip the circles live in.
    var compactHeight: CGFloat { notchRect.height + 22 }

    /// The centre of the circle `rank` places out from the notch on one side.
    func slotCenter(side: IslandSide, rank: Int) -> CGPoint {
        let offset = Self.gap + circleDiameter / 2 + CGFloat(rank) * (circleDiameter + Self.gap)
        return CGPoint(x: side == .right ? notchRect.maxX + offset : notchRect.minX - offset, y: notchRect.midY)
    }

    /// Where a circle hides: just inside that side's notch wall, with nothing showing.
    func slotOrigin(side: IslandSide) -> CGPoint {
        let inside = circleDiameter / 2 + 1
        return CGPoint(x: side == .right ? notchRect.maxX - inside : notchRect.minX + inside, y: notchRect.midY)
    }

    /// Which side of the notch a point is on.
    func side(for x: CGFloat) -> IslandSide { x < notchRect.midX ? .left : .right }

    /// How many places out from the notch a point is on its side, as a fraction:
    /// 0 is the first place, 1 the second, negative is inside the notch.
    func fractionalRank(for x: CGFloat, side: IslandSide) -> CGFloat {
        let distance = side == .right ? x - notchRect.maxX : notchRect.minX - x
        return (distance - Self.gap - circleDiameter / 2) / (circleDiameter + Self.gap)
    }
}
