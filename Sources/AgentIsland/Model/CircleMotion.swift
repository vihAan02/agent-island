import CoreGraphics
import Foundation

/// Everything about one circle that moves: how far out of the notch it is, where it
/// rests, and how much it swells under the pointer. Each part is a spring that can
/// change its mind mid-flight, so nothing ever jumps.
struct CircleMotion: Equatable, Sendable {
    /// 0 is tucked inside the notch, 1 fully out.
    private(set) var progress: SpringMotion
    private(set) var x: SpringMotion
    private(set) var y: SpringMotion
    /// 1, or a touch more while hovered.
    private(set) var swell: SpringMotion

    static let hoverSwell = 1.14

    /// A circle starts inside the notch, with its place already decided.
    init(at place: CGPoint, now: Date) {
        progress = SpringMotion(at: 0, now: now)
        x = SpringMotion(at: place.x, now: now)
        y = SpringMotion(at: place.y, now: now)
        swell = SpringMotion(at: 1, now: now)
    }

    /// Out of the notch, or on its way out.
    var isOut: Bool { progress.to == 1 }
    /// Where it is heading, or already sits.
    var restingPlace: CGPoint { CGPoint(x: x.to, y: y.to) }

    func place(at date: Date) -> CGPoint { CGPoint(x: x.value(at: date), y: y.value(at: date)) }

    /// Back inside the notch and still. It needs no frames, and takes up no place.
    func isHidden(at date: Date) -> Bool { !isOut && progress.isSettled(at: date) }

    func isMoving(at date: Date) -> Bool { settlesAt > date }

    var settlesAt: Date {
        isOut ? max(progress.settlesAt, x.settlesAt, y.settlesAt, swell.settlesAt) : progress.settlesAt
    }

    mutating func setOut(_ out: Bool, at date: Date) {
        progress.retarget(to: out ? 1 : 0, at: date, tuning: out ? .emerge : .retract)
    }

    mutating func setHovered(_ hovered: Bool, at date: Date) {
        swell.retarget(to: hovered ? Self.hoverSwell : 1, at: date, tuning: .hover)
    }

    /// Glides to a new place. Nobody sees a hidden circle move; it just comes out there.
    mutating func move(to place: CGPoint, at date: Date) {
        if isHidden(at: date) {
            x = SpringMotion(at: place.x, now: date)
            y = SpringMotion(at: place.y, now: date)
        } else {
            x.retarget(to: place.x, at: date)
            y.retarget(to: place.y, at: date)
        }
    }

    /// The same place on the screen, in a window that is somewhere else.
    mutating func shift(dx: Double, dy: Double) {
        x.shift(by: dx)
        y.shift(by: dy)
    }

    /// Thrown from where it was let go, at the speed it had.
    mutating func land(at place: CGPoint, from point: CGPoint, velocity: CGVector, at date: Date) {
        x.release(from: point.x, velocity: velocity.dx, to: place.x, at: date)
        y.release(from: point.y, velocity: velocity.dy, to: place.y, at: date)
    }

    /// Whether a circle should hide in the notch right now.
    ///
    /// - Parameters:
    ///   - tuckAfter: How long news stays out before the circle tucks back, or nil
    ///     when circles stay out for as long as the agent works.
    ///   - isPeeking: The pointer is at the notch, which holds every circle out.
    static func shouldTuck(_ session: AgentSession, tuckAfter: TimeInterval?, isPeeking: Bool, now: Date) -> Bool {
        guard let tuckAfter, !session.isRetiring, !isPeeking else { return false }
        // Anything still waiting on you stays out until it is answered.
        guard !session.status.demandsAttention else { return false }
        return now.timeIntervalSince(session.statusChangedAt) > tuckAfter
    }
}
