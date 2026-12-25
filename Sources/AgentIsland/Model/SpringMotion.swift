import Foundation

/// A damped spring along one axis, solved in closed form so it can be read at any
/// instant from a clock, and retargeted mid-flight without a jump in position or
/// speed. That is what gives the island its Dynamic Island feel: a circle thrown
/// or nudged overshoots a little, swings back, and settles.
struct SpringMotion: Equatable, Sendable {
    struct Tuning: Equatable, Sendable {
        /// Roughly how long one swing takes, in seconds.
        var response: Double
        /// 1 settles without overshoot; lower bounces more.
        var damping: Double

        // The Dynamic Island's own springs, fitted to recordings of its round circle in
        // the iPhone 17 simulator (iOS 27).

        /// A circle pulling out of the notch or landing after a throw, and one sliding in.
        static let emerge = Tuning(response: 0.56, damping: 0.7)
        static let retract = Tuning(response: 0.5, damping: 0.73)
        /// Circles making room for one another.
        static let reflow = Tuning(response: 0.47, damping: 0.88)
        /// The card pouring out of its circle or dropping down, and folding away.
        static let cardOpen = Tuning(response: 0.49, damping: 0.85)
        static let cardClose = Tuning(response: 0.45, damping: 0.93)

        /// A circle swelling under the pointer, which an iPhone does not have.
        static let hover = Tuning(response: 0.3, damping: 0.55)

        fileprivate var omega: Double { 2 * .pi / response }
        /// When the swing has died down to 1/2500 of where it began. That is a share of
        /// the distance, not a fixed one, so a spring from 0 to 1 that drives a
        /// 300-point card ends as smoothly as one that moves a circle.
        fileprivate var settleTime: TimeInterval { log(2500) / (damping * omega) }
    }

    /// Where the motion started, and how fast it was going then.
    private var from: Double
    private var speed: Double
    private(set) var to: Double
    private var start: Date
    private var tuning: Tuning

    /// A spring already at rest.
    init(at value: Double, now: Date) {
        self.init(from: value, to: value, velocity: 0, start: now, tuning: .reflow)
    }

    init(from: Double, to: Double, velocity: Double, start: Date, tuning: Tuning) {
        self.from = from
        self.to = to
        self.speed = velocity
        self.start = start
        self.tuning = tuning
    }

    func value(at date: Date) -> Double { to + state(at: date).displacement }
    func velocity(at date: Date) -> Double { state(at: date).velocity }
    func isSettled(at date: Date) -> Bool { date >= settlesAt }

    /// When it comes to rest, after which it needs no more frames.
    var settlesAt: Date {
        from == to && speed == 0 ? start : start.addingTimeInterval(tuning.settleTime)
    }

    /// Heads for a new target from wherever the motion is right now, keeping its speed.
    mutating func retarget(to target: Double, at date: Date, tuning: Tuning = .reflow) {
        guard target != to else { return }
        let (displacement, speed) = state(at: date)
        self = SpringMotion(from: to + displacement, to: target, velocity: speed, start: date, tuning: tuning)
    }

    /// The same motion, measured from somewhere else.
    mutating func shift(by distance: Double) {
        from += distance
        to += distance
    }

    /// Lets go of something held at `value` and moving at `velocity`, towards `target`.
    mutating func release(from value: Double, velocity: Double, to target: Double, at date: Date, tuning: Tuning = .emerge) {
        self = SpringMotion(from: value, to: target, velocity: velocity, start: date, tuning: tuning)
    }

    /// Displacement from `to`, and velocity, at a given moment.
    ///
    /// x(t) = e^(-ζωt) (x₀ cos ω_d t + (v₀ + ζωx₀)/ω_d sin ω_d t)
    /// v(t) = e^(-ζωt) (v₀ cos ω_d t − (ζωv₀ + ω²x₀)/ω_d sin ω_d t)
    private func state(at date: Date) -> (displacement: Double, velocity: Double) {
        let x0 = from - to
        let t = date.timeIntervalSince(start)
        guard t > 0 else { return (x0, speed) }
        guard !isSettled(at: date) else { return (0, 0) }

        let omega = tuning.omega, zeta = tuning.damping
        let omegaD = omega * (1 - zeta * zeta).squareRoot()
        let decay = exp(-zeta * omega * t)
        let cosine = cos(omegaD * t), sine = sin(omegaD * t)
        return (
            decay * (x0 * cosine + (speed + zeta * omega * x0) / omegaD * sine),
            decay * (speed * cosine - (zeta * omega * speed + omega * omega * x0) / omegaD * sine)
        )
    }
}

/// Smooth 0→1 ramp, used for fades.
func smoothstep(_ x: Double, from low: Double = 0, to high: Double = 1) -> Double {
    let t = min(max((x - low) / (high - low), 0), 1)
    return t * t * (3 - 2 * t)
}
