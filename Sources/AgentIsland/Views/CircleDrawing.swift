import AppKit
import SwiftUI

/// One circle: mascot, effort light and status ring, as a few small layers.
///
/// The pictures are drawn once. After that a frame only turns, moves or fades them,
/// which the window server does, so a working agent costs next to nothing.
@MainActor
final class CircleDrawing {
    let layer = CALayer()
    /// Everything a running slash command covers up.
    private let usual = CALayer()
    let mascot = CALayer()
    private let light = CALayer()
    private let halo = CALayer()
    private let ring = CALayer()
    private let glow = CALayer()
    private let sweep = CAShapeLayer()
    private let embers = (0..<6).map { _ in CALayer() }
    private let spinner = CALayer()
    private let spokes = (0..<8).map { _ in CALayer() }
    private let blink = CALayer()
    private let blinkGlow = CALayer()

    private var size: (diameter: CGFloat, scale: CGFloat) = (0, 0)
    private var ringColor: Color?

    init() {
        layer.backgroundColor = .black
        usual.sublayers = [halo, light, glow, ring, sweep, mascot] + embers
        spinner.sublayers = spokes + [blinkGlow, blink]
        layer.sublayers = [usual, spinner]
        sweep.fillColor = nil
        sweep.lineCap = .round
        sweep.lineWidth = 2.4
        for (index, ember) in embers.enumerated() {
            ember.bounds.size = CGSize(width: 1.8, height: 1.8)
            ember.cornerRadius = 0.9
            ember.backgroundColor = IslandStyle.ultraHues[index % IslandStyle.ultraHues.count].cg
        }
        (spokes + [blink, blinkGlow]).forEach { $0.backgroundColor = nil }
        spokes.forEach { $0.backgroundColor = .white }
        blink.borderColor = .white
        blinkGlow.borderColor = .white
    }

    /// Whether a session's circle has anything moving in it.
    static func isAnimated(_ session: AgentSession, at now: Date) -> Bool {
        switch session.status {
        case .working, .plan, .question: true
        case .error: session.kind == .codex || now.timeIntervalSince(session.statusChangedAt) < 1.7
        case .complete: now.timeIntervalSince(session.statusChangedAt) < 1.8
        case .idle, .waiting: false
        }
    }

    /// Draws the circle as it is at one moment.
    /// - Parameter clock: Seconds on a clock every circle shares, so they stay in step.
    func update(_ session: AgentSession, pet: String, diameter: CGFloat, scale: CGFloat, clock: Double, now: Date) {
        // Turning or moving a layer is never to be animated behind our back.
        CATransaction.setDisableActions(true)
        if size != (diameter, scale) { lay(out: diameter, scale) }
        let seconds = max(0, now.timeIntervalSince(session.statusChangedAt))

        // A running slash command takes the whole circle over, fading in as it starts.
        // What fades out is the circle as it was, ring color and all.
        let command = session.isRunningCommand ? smoothstep(now.timeIntervalSince(session.command?.startedAt ?? now), to: 0.3) : 0
        var session = session
        session.command = nil
        usual.isHidden = command == 1
        usual.opacity = Float(1 - command)
        spinner.isHidden = command == 0
        if command > 0 { drawSpinner(clock, appear: command) }
        if command < 1 {
            drawMascot(session, pet, clock, seconds)
            drawLight(session, clock)
            drawRing(session, clock, seconds)
        }
    }

    private func lay(out diameter: CGFloat, _ scale: CGFloat) {
        size = (diameter, scale)
        let bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter), center = CGPoint(x: diameter / 2, y: diameter / 2)
        layer.bounds = bounds
        layer.cornerRadius = diameter / 2
        for layer in [usual, spinner, mascot] {
            layer.bounds = bounds
            layer.position = center
        }
        for layer in [light, halo] {
            layer.bounds = bounds.insetBy(dx: -CircleArt.lightMargin, dy: -CircleArt.lightMargin)
            layer.position = center
        }
        func circle(_ layer: CALayer, width: CGFloat) {
            let side = diameter - 2 * CircleArt.ringInset + width
            layer.bounds.size = CGSize(width: side, height: side)
            layer.position = center
            layer.cornerRadius = side / 2
            layer.borderWidth = width
        }
        for layer in [ring, blink] { circle(layer, width: CircleArt.ringWidth) }
        for layer in [glow, blinkGlow] { circle(layer, width: 5.5) }

        sweep.frame = bounds
        sweep.contentsScale = scale
        // Starts at the top and runs clockwise.
        let path = CGMutablePath()
        path.addArc(center: center, radius: diameter / 2 - CircleArt.ringInset, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)
        sweep.path = path

        for (index, spoke) in spokes.enumerated() {
            let angle = Double(index) / 8 * 2 * .pi, width = diameter * 0.085
            spoke.bounds.size = CGSize(width: width, height: diameter * 0.16 + width)
            spoke.cornerRadius = width / 2
            spoke.position = CGPoint(x: center.x + sin(angle) * diameter * 0.23, y: center.y - cos(angle) * diameter * 0.23)
            spoke.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
        }
    }

    // MARK: - Parts

    private func drawMascot(_ session: AgentSession, _ pet: String, _ clock: Double, _ seconds: Double) {
        let (diameter, scale) = size
        var picture: CGImage?, side = diameter, offset = CGSize.zero

        switch session.kind {
        case .claude:
            let animation = ClawdAnimation.animation(for: session.status, secondsInStatus: seconds)
            picture = CircleArt.clawd(animation.pose(at: clock), color: session.status == .error ? IslandStyle.error : IslandStyle.claude,
                                      diameter: diameter, scale: scale)
            let moved = animation.offset(at: clock, secondsInStatus: seconds), clawd = CircleArt.clawdSize(in: diameter)
            offset.width = moved.columns * clawd.width / CGFloat(ClawdFrame.width)
            offset.height = moved.rows * clawd.height / CGFloat(ClawdFrame.height)
        case .codex:
            let animation = PetAnimation.animation(for: session.status, secondsInStatus: seconds)
            switch PetStore.shared.frame(pet: pet, row: animation.row, column: animation.frame(at: clock)) {
            case .image(let image): (picture, side) = (image, diameter * 0.8)
            // The first time, a pet takes a second to get out of the Codex app. The last
            // one stays until then.
            case .loading: return
            case .missing: picture = CircleArt.standIn(diameter: diameter, scale: scale)
            }
        }
        if mascot.contents as AnyObject? !== picture { mascot.contents = picture }
        mascot.contentsGravity = .resizeAspect
        mascot.bounds.size = CGSize(width: side, height: side)
        // Moves by whole pixels, which keeps the edges sharp.
        mascot.position = CGPoint(x: diameter / 2 + (offset.width * scale).rounded() / scale,
                                  y: diameter / 2 + (offset.height * scale).rounded() / scale)
        mascot.opacity = session.status == .idle ? 0.6 : 1
    }

    /// The effort light: over the ring while the agent works, and otherwise a hint of
    /// it standing still behind the ring.
    private func drawLight(_ session: AgentSession, _ clock: Double) {
        let isActive = session.status == .working || session.status == .plan
        let color = IslandStyle.brand(session.kind), effort = session.effort
        let art = CircleArt.Light.of(effort, color)
        let turn = isActive ? clock.truncatingRemainder(dividingBy: art.period) / art.period * 2 * .pi : 0
        let breath = isActive ? 0.5 + 0.5 * sin(clock * 1.9) : 0.5

        show(CircleArt.light(effort, color, halo: false, diameter: size.diameter, scale: size.scale), in: light)
        light.transform = CATransform3DMakeRotation(turn, 0, 0, 1)
        light.opacity = isActive ? 1 : 0.25
        light.zPosition = session.status == .working ? 1 : 0

        show(art.hasHalo ? CircleArt.light(effort, color, halo: true, diameter: size.diameter, scale: size.scale) : nil, in: halo)
        halo.transform = light.transform
        halo.opacity = Float((effort == .ultra ? 0.65 + 0.35 * breath : 0.35 + 0.4 * breath) * (isActive ? 1 : 0.25))

        // Ultra throws sparks. Each runs its own slightly out-of-step loop.
        for (index, ember) in embers.enumerated() {
            ember.isHidden = !(effort == .ultra && isActive)
            guard !ember.isHidden else { continue }
            let phase = Double(index) * 0.618
            let life = (clock * 0.55 + phase).truncatingRemainder(dividingBy: 1)
            let angle = phase * 2 * .pi + clock * 1.1 + life * 0.6
            let radius = size.diameter / 2 * (1 + life * 0.55)
            ember.position = CGPoint(x: size.diameter / 2 + cos(angle) * radius, y: size.diameter / 2 + sin(angle) * radius)
            ember.opacity = Float((1 - life) * (1 - life) * 0.9)
        }
    }

    private func show(_ picture: CGImage?, in layer: CALayer) {
        if layer.contents as AnyObject? !== picture { layer.contents = picture }
    }

    private func drawRing(_ session: AgentSession, _ clock: Double, _ seconds: Double) {
        let color = IslandStyle.ring(for: session)
        if ringColor != color {
            // One color runs into the next.
            if ringColor != nil {
                for layer in [ring, glow] {
                    let fade = CABasicAnimation(keyPath: "borderColor")
                    fade.fromValue = layer.presentation()?.borderColor ?? layer.borderColor
                    fade.duration = 0.25
                    layer.add(fade, forKey: "color")
                }
            }
            ringColor = color
            ring.borderColor = color.cg
            glow.borderColor = color.cg
            sweep.strokeColor = color.mix(with: .white, by: 0.7).cg
        }

        let breath = 0.5 + 0.5 * sin(clock * 2.4)
        let opacity = switch session.status {
        // Breathing, so it reads as waiting rather than stalled.
        case .question: 0.55 + 0.45 * breath
        // Two quick flashes, then solid.
        case .error: seconds < 0.6 && sin(seconds * 22) <= 0 ? 0.25 : 0.95
        case .idle, .waiting: 0.45
        case .working, .plan, .complete: 0.9
        }
        let pulse = session.status == .question ? 0.98 + 0.04 * breath : 1
        ring.opacity = Float(opacity)
        glow.opacity = Float(session.status.demandsAttention || session.status == .complete ? opacity * 0.22 : 0)
        ring.transform = CATransform3DMakeScale(pulse, pulse, 1)
        glow.transform = ring.transform

        // A single sweep around the ring when a turn lands.
        sweep.isHidden = session.status != .complete || seconds > 0.9
        sweep.strokeEnd = smoothstep(seconds, to: 0.6)
        sweep.opacity = Float(1 - smoothstep(seconds, from: 0.55, to: 0.9))
    }

    /// While a slash command such as `/compact` runs, the circle is a white activity
    /// spinner: eight spokes lit one after the next, stepping rather than turning, the
    /// way the system's own spinner does, inside a ring that blinks.
    private func drawSpinner(_ clock: Double, appear: Double) {
        spinner.opacity = Float(appear)
        spinner.transform = CATransform3DMakeScale(0.8 + 0.2 * appear, 0.8 + 0.2 * appear, 1)
        let lit = Int(clock * 12) % 8
        for (index, spoke) in spokes.enumerated() {
            // How many steps ago this spoke was the lit one; the tail fades out behind it.
            spoke.opacity = Float(max(0.2, 1 - Double((lit - index + 8) % 8) * 0.13))
        }
        // A blink rather than a breath: mostly off, with a quick bright pulse.
        let pulse = pow(0.5 + 0.5 * cos(clock * 2 * .pi / 1.1), 3)
        blink.opacity = Float(0.28 + 0.67 * pulse)
        blinkGlow.opacity = Float(0.14 * pulse)
    }
}

/// A circle on its own, for the window's list. It keeps still while out of sight.
struct CircleBadge: NSViewRepresentable {
    let session: AgentSession
    let pet: String

    func makeNSView(context: Context) -> BadgeView { BadgeView() }
    func updateNSView(_ view: BadgeView, context: Context) { (view.session, view.pet) = (session, pet) }

    final class BadgeView: NSView {
        private let circle = CircleDrawing()
        private var link: CADisplayLink?
        var pet = ""
        var session: AgentSession? { didSet { if session != oldValue { link?.isPaused = false } } }

        override var isFlipped: Bool { true }

        override func viewDidMoveToWindow() {
            wantsLayer = true
            layer?.addSublayer(circle.layer)
            link?.invalidate()
            link = window == nil ? nil : displayLink(target: self, selector: #selector(draw(link:)))
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 15)
            link?.add(to: .main, forMode: .common)
        }

        @objc private func draw(link: CADisplayLink) {
            guard let session else { return }
            let now = Date(), side = min(bounds.width, bounds.height)
            circle.update(session, pet: pet, diameter: side, scale: window?.backingScaleFactor ?? 2, clock: IslandClock.seconds(at: now), now: now)
            circle.layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            link.isPaused = !CircleDrawing.isAnimated(session, at: now) && !PetStore.shared.isLoading
        }
    }
}

/// One clock for everything that loops, so mascots, rings and sparks stay in step.
enum IslandClock {
    private static let start = Date()
    static func seconds(at date: Date) -> Double { max(0, date.timeIntervalSince(start)) }
}
