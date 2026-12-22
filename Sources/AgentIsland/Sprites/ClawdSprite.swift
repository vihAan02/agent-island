import Foundation

/// Claude's mascot, rebuilt from the quadrant-block shapes the CLI draws it with.
///
/// Each character cell is two sub-pixels wide and two tall, and a terminal cell is
/// about twice as tall as it is wide, so a sub-pixel is drawn twice as tall as it is
/// wide. The result is an 18 x 6 grid of sub-pixels.
enum ClawdPose: String, Sendable, CaseIterable {
    case standing, lookLeft, lookRight, armsUp

    /// Head, torso, and feet, exactly as the CLI composes them.
    fileprivate var rows: [String] {
        let torso = "▝▜██████▀", feet = " ▝▝   ▝▝ "
        return switch self {
        case .standing: [" ▐▛███▛█", torso, feet]
        case .lookLeft: [" ▐▟███▟█", torso, feet]
        case .lookRight: [" ▐█▟███▟", torso, feet]
        case .armsUp: ["▗▟▛███▛█▄", " ▜██████▘", feet]
        }
    }
}

struct ClawdFrame: Sendable, Equatable {
    static let width = 18
    static let height = 6
    /// Row-major, true where the body is drawn. The gaps are Clawd's eyes.
    private(set) var pixels = [Bool](repeating: false, count: width * height)

    /// Expands rows of block characters into the sub-pixel grid.
    init(rows: [String]) {
        for (row, line) in rows.enumerated() {
            for (column, character) in line.enumerated() {
                guard let mask = Self.quadrants[character] else { continue }
                for bit in 0..<4 where mask & (1 << bit) != 0 {
                    pixels[(row * 2 + bit / 2) * Self.width + column * 2 + bit % 2] = true
                }
            }
        }
    }

    init(_ pose: ClawdPose) { self.init(rows: pose.rows) }

    func isSet(x: Int, y: Int) -> Bool { pixels[y * Self.width + x] }

    /// The quarters each block character fills: 1 upper left, 2 upper right,
    /// 4 lower left, 8 lower right.
    private static let quadrants: [Character: Int] = [
        "▘": 1, "▝": 2, "▖": 4, "▗": 8, "▀": 3, "▄": 12, "▌": 5, "▐": 10,
        "▚": 9, "▞": 6, "▛": 7, "▜": 11, "▙": 13, "▟": 14, "█": 15,
    ]
}

/// How Clawd moves for each status: a pose loop plus a little procedural motion.
struct ClawdAnimation: Sendable, Equatable {
    enum Motion: Sendable, Equatable {
        case none
        /// A small vertical bob, `amplitude` in half rows.
        case bob(amplitude: Double, period: Double)
        /// Side to side, in columns, dying down.
        case shake(amplitude: Double, period: Double)
        /// Hops of `height` half rows.
        case hop(height: Double, period: Double)
    }

    var poses: [ClawdPose]
    var frameDuration = 1.0
    var motion: Motion

    func pose(at time: Double) -> ClawdPose {
        poses[max(0, Int(time / frameDuration)) % poses.count]
    }

    /// How far the body has moved, in columns and rows.
    func offset(at time: Double, secondsInStatus: Double) -> (columns: Double, rows: Double) {
        switch motion {
        case .none:
            return (0, 0)
        case .bob(let amplitude, let period):
            return (0, sin(time / period * 2 * .pi) * amplitude / 2)
        case .shake(let amplitude, let period):
            return (sin(time / period * 2 * .pi) * amplitude * max(0, 1 - secondsInStatus / 1.6), 0)
        case .hop(let height, let period):
            // A parabola reads as a hop far better than a sine. Timed from the status
            // change, so it always starts and lands on the ground.
            let t = (secondsInStatus / period).truncatingRemainder(dividingBy: 1)
            return (0, -4 * t * (1 - t) * height / 2)
        }
    }

    static func animation(for status: AgentStatus, secondsInStatus: Double) -> ClawdAnimation {
        switch status {
        case .working:
            // Head flicks left and right like it is reading, with a typing bob.
            ClawdAnimation(poses: [.lookLeft, .standing, .lookRight, .standing], frameDuration: 0.34,
                           motion: .bob(amplitude: 0.5, period: 0.68))
        case .question:
            ClawdAnimation(poses: [.armsUp, .standing], frameDuration: 0.42, motion: .bob(amplitude: 0.35, period: 0.84))
        case .plan:
            ClawdAnimation(poses: [.lookLeft, .lookLeft, .standing, .lookRight, .lookRight, .standing],
                           frameDuration: 0.5, motion: .none)
        case .error:
            ClawdAnimation(poses: [.standing], motion: .shake(amplitude: 0.6, period: 0.16))
        case .complete where secondsInStatus < 3 * 0.46:
            ClawdAnimation(poses: [.armsUp], motion: .hop(height: 1.6, period: 0.46))
        case .complete, .idle, .waiting:
            ClawdAnimation(poses: [.standing], motion: .none)
        }
    }
}
