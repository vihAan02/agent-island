import Foundation

/// The island on its way from one place to another: in the user's hand, or thrown.
///
/// Everything here is measured on the whole desktop, with y growing downward, so that it
/// means the same whichever window or display the island is drawn in.
struct IslandFlight {
    /// Its centre and its size.
    var x: SpringMotion, y: SpringMotion
    var width: SpringMotion, height: SpringMotion
    /// The pointer, and where it holds the island, from its centre in shares of its size.
    private var held: (point: CGPoint, hold: CGSize)?
    /// Where it would go if it were let go of now, or where it is going.
    var dock: IslandDock
    var home: NotchGeometry
    /// How large its circles were when it set off. They go into it as they are, and come out as
    /// large as they are where it lands.
    let circleDiameter: CGFloat

    /// Sets off from where the island is.
    init(from rect: CGRect, to dock: IslandDock, home: NotchGeometry, circleDiameter: CGFloat, now: Date) {
        (x, y) = (SpringMotion(at: rect.midX, now: now), SpringMotion(at: rect.midY, now: now))
        (width, height) = (SpringMotion(at: rect.width, now: now), SpringMotion(at: rect.height, now: now))
        (self.dock, self.home, self.circleDiameter) = (dock, home, circleDiameter)
    }

    func rect(at now: Date) -> CGRect {
        let size = CGSize(width: max(1, width.value(at: now)), height: max(1, height.value(at: now)))
        // In the hand it is by the same part, however large it is just then.
        let center = held.map { CGPoint(x: $0.point.x - $0.hold.width * size.width, y: $0.point.y - $0.hold.height * size.height) }
            ?? CGPoint(x: x.value(at: now), y: y.value(at: now))
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    private var target: CGRect { home.islandRect.offsetBy(dx: home.origin.x, dy: home.origin.y) }

    /// How much larger it is in the hand.
    static let swelling: CGFloat = 4

    /// Takes the shape it has at the edge it is over, so it shows where it would go. In the
    /// hand it is a little larger, as an iPhone's is under a finger.
    mutating func reshape(isHeld: Bool, now: Date) {
        // Nothing the size of a notch is any good to carry around, so that becomes a pill too.
        let size = isHeld ? CGSize(width: min(target.width, 126) + Self.swelling, height: (home.isVertical ? target.height : NotchGeometry.thickness) + Self.swelling) : target.size
        width.retarget(to: size.width, at: now, tuning: .cardOpen)
        height.retarget(to: size.height, at: now, tuning: .cardOpen)
    }

    mutating func carry(to point: CGPoint, hold: CGSize) { held = (point, hold) }

    /// Lets go of it, on to where it goes, at the speed it had.
    mutating func release(velocity: CGVector, now: Date) {
        let rect = rect(at: now)
        held = nil
        x.release(from: rect.midX, velocity: velocity.dx, to: target.midX, at: now)
        y.release(from: rect.midY, velocity: velocity.dy, to: target.midY, at: now)
        reshape(isHeld: false, now: now)
    }

    /// As good as there. The last of a spring takes longer than anyone can see.
    func hasLanded(at now: Date) -> Bool {
        [x, y, width, height].allSatisfy { abs($0.value(at: now) - $0.to) < 1 && abs($0.velocity(at: now)) < 40 }
    }
}

/// The pointer holding on to the island. It moves once it has been dragged a few points.
struct IslandGrab {
    var start: CGPoint
    /// From the island's centre to the pointer, as shares of its size.
    var hold: CGSize
    var samples: [(time: Date, point: CGPoint)]
    var last: CGPoint { samples.last?.point ?? start }
}
