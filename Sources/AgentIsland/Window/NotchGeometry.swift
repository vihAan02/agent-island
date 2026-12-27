import AppKit
import SwiftUI

/// Where the island is, and where the circles sit beside it.
///
/// On the Mac's own display it is the notch. A display that was plugged in has none, so
/// there it floats free of the edge as a pill, like the Dynamic Island of an iPhone.
///
/// At a side of the screen it is a pill standing on end, a little wider than its circles,
/// which line up above and below it.
///
/// Every pill is as thick as every other. The circles beside it are smaller, as they are
/// beside the notch.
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

    /// How thick a pill is, wherever it is: about as thick as the one on an iPhone.
    static let thickness: CGFloat = 36
    /// A circle beside a pill: as large as one beside the notch of a MacBook Pro.
    private static let pillCircle: CGFloat = 28
    /// Between a pill at a side and the edge of the screen: as far, for its size, as the one on
    /// an iPhone is from the top.
    private static let edgeGap: CGFloat = 10
    /// Between a pill at the top and the edge, at the least. It is thicker than most menu bars,
    /// and reaches a few points past them.
    private static let topGap: CGFloat = 3

    var edge = IslandEdge.top
    /// The window at its largest, with a card open, in screen coordinates.
    var panelFrame: CGRect
    /// The notch or the pill, with no card open.
    var islandRect: CGRect
    var form: Form
    var circleDiameter: CGFloat

    /// - Parameters:
    ///   - notch: The notch or the pill, measured from the left edge of the screen.
    init(screen: CGRect, notch: CGRect, form: Form) {
        circleDiameter = form == .pill ? Self.pillCircle : Self.circleDiameter(notch.height)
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
    static func current(_ dock: IslandDock = IslandDock()) -> NotchGeometry { NotchGeometry(dock, on: .chosen(for: dock, among: IslandScreen.all)) }

    init(_ dock: IslandDock = IslandDock(), on screen: IslandScreen) {
        if dock.edge != .top {
            self.init(side: dock.edge, along: dock.along, on: screen)
            return
        }
        if let notch = screen.notch {
            self.init(screen: screen.frame, notch: notch, form: .realNotch)
            return
        }
        // Level with the menu bar.
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY, height = menuBar > 0 ? menuBar : NSStatusBar.system.thickness
        // A notch is as tall as the menu bar, and in the real one's proportions. A pill floats
        // just clear of the edge, and is as wide as the meters need.
        let size = screen.isBuiltIn ? CGSize(width: (height * 185 / 32).rounded(), height: height) : CGSize(width: 150, height: Self.thickness)
        let island = CGRect(x: ((screen.frame.width - size.width) / 2).rounded(), y: screen.isBuiltIn ? 0 : max(Self.topGap, (height - size.height) / 2), width: size.width, height: size.height)
        self.init(screen: screen.frame, notch: island, form: screen.isBuiltIn ? .drawnNotch : .pill)
    }

    /// How far a side's circles go, at most, which makes room for all of them, moved aside for
    /// an open island.
    private static let sideReach = SideMeters.largestSize.height / 2 + CGFloat(maximumPerSide) * (pillCircle + gap) + 6

    /// How far along a side the island is with its centre this far down the screen.
    static func along(_ center: CGFloat, on screen: IslandScreen) -> Double {
        let space = screen.visibleFrame, room = space.height - sideReach * 2
        return room <= 0 ? 0.5 : min(max((center - (screen.frame.maxY - space.maxY) - sideReach) / room, 0), 1)
    }

    /// The top left corner of the window on the whole desktop, with y growing downward.
    var origin: CGPoint { CGPoint(x: panelFrame.minX, y: -panelFrame.maxY) }

    /// The same island in the same place, in a window as large as this.
    func covering(_ frame: CGRect) -> NotchGeometry {
        var copy = self
        copy.panelFrame = frame
        copy.islandRect = islandRect.offsetBy(dx: origin.x - copy.origin.x, dy: origin.y - copy.origin.y)
        return copy
    }

    /// Beside the Dock, if that is at the same edge.
    private init(side: IslandEdge, along: Double, on screen: IslandScreen) {
        let space = screen.visibleFrame, island = CGSize(width: Self.thickness, height: SideMeters.length)
        let reach = Self.sideReach, center = (reach * 2 >= space.height ? space.height / 2 : reach + (space.height - reach * 2) * min(max(along, 0), 1)).rounded()
        let width = Self.edgeGap + island.width + Self.cardGap + ExpandedCard.size(details: 0).width + Self.cardMargin, height = min(500, space.height)
        let top = min(max(0, center - height / 2), space.height - height).rounded()
        panelFrame = CGRect(x: side == .left ? space.minX : space.maxX - width, y: space.maxY - top - height, width: width, height: height)
        islandRect = CGRect(x: side == .left ? Self.edgeGap : width - Self.edgeGap - island.width, y: center - top - island.height / 2, width: island.width, height: island.height)
        (edge, form, circleDiameter) = (side, .pill, Self.pillCircle)
    }

    var isVertical: Bool { edge != .top }

    /// Swaps a point's two directions at a side of the screen, and swaps them back. That way
    /// `x` always runs along the line of circles, and `y` across it.
    func turned(_ point: CGPoint) -> CGPoint { isVertical ? CGPoint(x: point.y, y: point.x) : point }
    /// The island, and how long the window is, turned the same way.
    var strip: CGRect { isVertical ? CGRect(x: islandRect.minY, y: islandRect.minX, width: islandRect.height, height: islandRect.width) : islandRect }
    var stripLength: CGFloat { isVertical ? panelFrame.height : panelFrame.width }

    private static func circleDiameter(_ notchHeight: CGFloat) -> CGFloat { max(20, min(34, notchHeight - 4)) }

    /// The outline of the island, reaching further down the screen by `extra`.
    func outline(hanging extra: CGFloat = 0) -> Path { form == .pill ? pill(hanging: extra) : notch(hanging: extra) }

    /// Its ends are half circles, until it opens up. Then its corners stay rounder than the
    /// card's, as those of an iPhone's do.
    private func pill(hanging extra: CGFloat) -> Path {
        var rect = islandRect
        rect.size.height += extra
        return Self.pill(rect)
    }

    private static let openCorner: CGFloat = 22
    /// How round the island's corners are once it is open.
    var openCorner: CGFloat { form == .pill ? Self.openCorner : 14.44 * islandRect.height / 32 }

    static func pill(_ rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: min(rect.width / 2, rect.height / 2, openCorner), style: .continuous)
    }

    /// The outline of the notch, as macOS itself has it for a MacBook Pro: bottom corners
    /// that curve over 14.4 points, and a flare where the sides meet the top of the screen.
    /// It scales with the display.
    private func notch(hanging extra: CGFloat, flares: Bool = true) -> Path {
        let (left, right, bottom, unit) = (islandRect.minX, islandRect.maxX, islandRect.maxY + extra, islandRect.height / 32)
        return Path { path in
            // Down one side and up the other: `x` measures inwards from each wall.
            func point(_ side: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: side + (side == left ? x : -x) * unit, y: y) }
            func up(_ y: CGFloat) -> CGFloat { bottom - y * unit }
            if flares {
                path.move(to: point(left, -6.81, 0))
                path.addCurve(to: point(left, 0, 6.82 * unit), control1: point(left, -1.53, 0), control2: point(left, 0, 1.53 * unit))
            } else {
                path.move(to: point(left, 0, -30))
            }
            path.addLine(to: point(left, 0, up(14.43)))
            path.addCurve(to: point(left, 3.02, up(3.01)), control1: point(left, 0, up(9.88)), control2: point(left, -0.2, up(6.23)))
            path.addCurve(to: point(left, 14.44, bottom), control1: point(left, 6.24, up(-0.2)), control2: point(left, 9.88, bottom))
            path.addLine(to: point(right, 14.44, bottom))
            path.addCurve(to: point(right, 3.02, up(3.01)), control1: point(right, 9.88, bottom), control2: point(right, 6.24, up(-0.2)))
            path.addCurve(to: point(right, 0, up(14.43)), control1: point(right, -0.2, up(6.23)), control2: point(right, 0, up(9.88)))
            if flares {
                path.addLine(to: point(right, 0, 6.82 * unit))
                path.addCurve(to: point(right, -6.81, 0), control1: point(right, 0, 1.53 * unit), control2: point(right, -1.53, 0))
            } else {
                path.addLine(to: point(right, 0, -30))
            }
            path.closeSubpath()
        }
    }

    /// What liquid runs into: the notch going on up into the bezel, which is as black. It has no
    /// hollow corners, which would fill up and stick out beside the notch.
    func wall(hanging extra: CGFloat = 0) -> Path { form == .pill ? pill(hanging: extra) : notch(hanging: extra, flares: false) }

    /// The window with nothing open: just the strip the circles live in.
    var compactFrame: CGRect {
        var frame = panelFrame
        if isVertical {
            frame.size.width = Self.edgeGap + islandRect.width + 18
            if edge == .right { frame.origin.x = panelFrame.maxX - frame.width }
        } else {
            frame.size.height = islandRect.maxY + 22
            frame.origin.y = panelFrame.maxY - frame.height
        }
        return frame
    }

    /// The centre of the circle `rank` places out from the island on one side, which is
    /// above it for the left one at a side of the screen. An open island needs `room`.
    func slotCenter(side: IslandSide, rank: Int, room: CGFloat = 0) -> CGPoint {
        let offset = room + Self.gap + circleDiameter / 2 + CGFloat(rank) * (circleDiameter + Self.gap)
        return turned(CGPoint(x: side == .right ? strip.maxX + offset : strip.minX - offset, y: strip.midY))
    }

    /// Where a circle hides: just inside that end of the island, with nothing showing.
    func slotOrigin(side: IslandSide) -> CGPoint {
        let inside = circleDiameter / 2 + 1
        return turned(CGPoint(x: side == .right ? strip.maxX - inside : strip.minX + inside, y: strip.midY))
    }

    /// Which side of the island a turned point is on.
    func side(for x: CGFloat) -> IslandSide { x < strip.midX ? .left : .right }

    /// How many places out from the island a turned point is on its side, as a fraction:
    /// 0 is the first place, 1 the second, negative is inside the island.
    func fractionalRank(for x: CGFloat, side: IslandSide) -> CGFloat {
        let distance = side == .right ? x - strip.maxX : strip.minX - x
        return (distance - Self.gap - circleDiameter / 2) / (circleDiameter + Self.gap)
    }
}
