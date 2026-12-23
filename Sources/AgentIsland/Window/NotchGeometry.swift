import AppKit

/// Where the notch is, and where the circles sit beside it.
///
/// The overlay window is only as wide as the island needs, and everything here is in
/// panel coordinates: origin at the window's top left, y growing downward.
struct NotchGeometry: Equatable {
    /// How many circles fit on one side before they cover too many menu items.
    static let maximumPerSide = 4
    /// Wide enough that a settled circle reads as separate from the notch, given how
    /// far the liquid blurs.
    private static let gap: CGFloat = 12
    private static let spacing: CGFloat = 8

    /// The window at its tallest, with a card dropped down, in screen coordinates.
    var panelFrame: CGRect
    var notchRect: CGRect
    /// False on a screen without a notch, where one is drawn.
    var hasRealNotch: Bool

    /// - Parameters:
    ///   - notch: The notch from its left edge, measured on the screen.
    init(screen: CGRect, notch: CGRect, hasRealNotch: Bool) {
        // The window hugs the island: the notch plus room for the circles on each side.
        let extent = Self.gap + CGFloat(Self.maximumPerSide) * (Self.circleDiameter(notch.height) + Self.spacing) + 16
        let width = min(screen.width, notch.width + extent * 2)
        let x = min(max(0, notch.minX - extent), screen.width - width)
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
        let notch = CGRect(x: (screen.frame.width - 190) / 2, y: 0, width: 190, height: max(NSStatusBar.system.thickness, 24))
        return NotchGeometry(screen: screen.frame, notch: notch, hasRealNotch: false)
    }

    private static func circleDiameter(_ notchHeight: CGFloat) -> CGFloat { max(20, min(34, notchHeight - 4)) }
    var circleDiameter: CGFloat { Self.circleDiameter(notchRect.height) }

    /// Everyday height: just the strip the circles live in.
    var compactHeight: CGFloat { notchRect.height + 22 }

    /// The centre of the circle `rank` places out from the notch on one side.
    func slotCenter(side: IslandSide, rank: Int) -> CGPoint {
        let offset = Self.gap + circleDiameter / 2 + CGFloat(rank) * (circleDiameter + Self.spacing)
        return CGPoint(x: side == .right ? notchRect.maxX + offset : notchRect.minX - offset, y: notchRect.midY)
    }

    /// Where a circle hides: tucked just inside that side's notch wall.
    func slotOrigin(side: IslandSide) -> CGPoint {
        let inside = circleDiameter * 0.35
        return CGPoint(x: side == .right ? notchRect.maxX - inside : notchRect.minX + inside, y: notchRect.midY)
    }

    /// Which side of the notch a point is on.
    func side(for x: CGFloat) -> IslandSide { x < notchRect.midX ? .left : .right }

    /// How many places out from the notch a point is on its side, as a fraction:
    /// 0 is the first place, 1 the second, negative is inside the notch.
    func fractionalRank(for x: CGFloat, side: IslandSide) -> CGFloat {
        let distance = side == .right ? x - notchRect.maxX : notchRect.minX - x
        return (distance - Self.gap - circleDiameter / 2) / (circleDiameter + Self.spacing)
    }
}
