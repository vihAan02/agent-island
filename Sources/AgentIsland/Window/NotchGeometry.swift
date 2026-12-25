import AppKit
import SwiftUI

/// A display, and what the island needs to know about it.
struct IslandScreen: Equatable {
    var frame: CGRect
    /// What the menu bar and the Dock leave free.
    var visibleFrame: CGRect
    /// Its notch, from the left edge of the screen.
    var notch: CGRect?
    /// The Mac's own display, rather than one that was plugged in.
    var isBuiltIn: Bool

    @MainActor
    init(_ screen: NSScreen) {
        frame = screen.frame
        visibleFrame = screen.visibleFrame
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        isBuiltIn = number.map { CGDisplayIsBuiltin($0) != 0 } ?? false
        if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            notch = CGRect(x: left.width, y: 0, width: screen.frame.width - left.width - right.width, height: screen.safeAreaInsets.top)
        }
    }

    init(frame: CGRect, visibleFrame: CGRect, notch: CGRect? = nil, isBuiltIn: Bool) {
        (self.frame, self.visibleFrame, self.notch, self.isBuiltIn) = (frame, visibleFrame, notch, isBuiltIn)
    }

    /// The one with a notch, or else the main one.
    @MainActor
    static var preferred: IslandScreen {
        let screens = NSScreen.screens.map(IslandScreen.init)
        return screens.first { $0.notch != nil } ?? NSScreen.main.map(IslandScreen.init) ?? screens.first
            ?? IslandScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950), isBuiltIn: true)
    }
}

/// Where the island is, and where the circles sit beside it.
///
/// On the Mac's own display it is the notch. A display that was plugged in has none, so
/// there it floats free of the edge as a pill, like the Dynamic Island of an iPhone.
///
/// The overlay window is only as wide as the island needs, and everything here is in
/// panel coordinates: origin at the window's top left, y growing downward.
struct NotchGeometry: Equatable {
    enum Form { case realNotch, drawnNotch, pill }

    /// How many circles fit on one side before they cover too many menu items.
    static let maximumPerSide = 4
    /// Between two circles, and between the first one and the island.
    private static let gap: CGFloat = 8
    /// Between the card and the island, and between it and the edge of the window.
    static let cardGap: CGFloat = 9
    static let cardMargin: CGFloat = 12

    /// The window at its tallest, with a card dropped down, in screen coordinates.
    var panelFrame: CGRect
    /// The notch or the pill, with no card open.
    var islandRect: CGRect
    var form: Form
    var circleDiameter: CGFloat

    /// - Parameters:
    ///   - notch: The notch or the pill, measured from the left edge of the screen.
    init(screen: CGRect, notch: CGRect, form: Form) {
        // A pill is as thick as the circles beside it.
        circleDiameter = form == .pill ? notch.height : Self.circleDiameter(notch.height)
        // The window hugs the island: the notch plus room on each side for the circles, or
        // for a card beside it.
        let extent = max(CGFloat(Self.maximumPerSide) * (circleDiameter + Self.gap) + 28,
                         ExpandedCard.size(details: 0).width + Self.cardGap + Self.cardMargin)
        let width = min(screen.width, (notch.width + extent * 2).rounded(.up))
        // Windows only sit on whole points, and a notch can start between two.
        let x = min(max(0, notch.minX - extent), screen.width - width).rounded(.down)
        panelFrame = CGRect(x: screen.minX + x, y: screen.maxY - 500, width: width, height: 500)
        islandRect = notch.offsetBy(dx: -x, dy: 0)
        self.form = form
    }

    @MainActor
    static func current() -> NotchGeometry { NotchGeometry(on: .preferred) }

    init(on screen: IslandScreen) {
        if let notch = screen.notch {
            self.init(screen: screen.frame, notch: notch, form: .realNotch)
            return
        }
        // Level with the menu bar.
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY, height = menuBar > 0 ? menuBar : NSStatusBar.system.thickness
        // A notch is as tall as the menu bar, and in the real one's proportions. A pill floats
        // in the middle of it, and is as wide as the meters need.
        let size = screen.isBuiltIn ? CGSize(width: (height * 185 / 32).rounded(), height: height) : CGSize(width: 150, height: Self.circleDiameter(height))
        let island = CGRect(x: ((screen.frame.width - size.width) / 2).rounded(), y: (height - size.height) / 2, width: size.width, height: size.height)
        self.init(screen: screen.frame, notch: island, form: screen.isBuiltIn ? .drawnNotch : .pill)
    }

    private static func circleDiameter(_ notchHeight: CGFloat) -> CGFloat { max(20, min(34, notchHeight - 4)) }

    /// The outline of the island, reaching further down the screen by `extra`.
    func outline(hanging extra: CGFloat = 0) -> Path { form == .pill ? pill(hanging: extra) : notch(hanging: extra) }

    /// Its ends are half circles, until it opens up. Then its corners stay rounder than the
    /// card's, as those of an iPhone's do.
    private func pill(hanging extra: CGFloat) -> Path {
        var rect = islandRect
        rect.size.height += extra
        return Path(roundedRect: rect, cornerRadius: min(rect.width / 2, rect.height / 2, 22), style: .continuous)
    }

    /// The outline of the notch, as macOS itself has it for a MacBook Pro: bottom corners
    /// that curve over 14.4 points, and a flare where the sides meet the top of the screen.
    /// It scales with the display.
    private func notch(hanging extra: CGFloat) -> Path {
        let (left, right, bottom, unit) = (islandRect.minX, islandRect.maxX, islandRect.maxY + extra, islandRect.height / 32)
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
    var compactHeight: CGFloat { islandRect.maxY + 22 }

    /// The centre of the circle `rank` places out from the island on one side.
    func slotCenter(side: IslandSide, rank: Int) -> CGPoint {
        let offset = Self.gap + circleDiameter / 2 + CGFloat(rank) * (circleDiameter + Self.gap)
        return CGPoint(x: side == .right ? islandRect.maxX + offset : islandRect.minX - offset, y: islandRect.midY)
    }

    /// Where a circle hides: just inside that end of the island, with nothing showing.
    func slotOrigin(side: IslandSide) -> CGPoint {
        let inside = circleDiameter / 2 + 1
        return CGPoint(x: side == .right ? islandRect.maxX - inside : islandRect.minX + inside, y: islandRect.midY)
    }

    /// Which side of the island a point is on.
    func side(for x: CGFloat) -> IslandSide { x < islandRect.midX ? .left : .right }

    /// How many places out from the island a point is on its side, as a fraction:
    /// 0 is the first place, 1 the second, negative is inside the island.
    func fractionalRank(for x: CGFloat, side: IslandSide) -> CGFloat {
        let distance = side == .right ? x - islandRect.maxX : islandRect.minX - x
        return (distance - Self.gap - circleDiameter / 2) / (circleDiameter + Self.gap)
    }
}
