import AppKit
import SwiftUI

/// The liquid, with the card that pours out of it and the meters that hang from the notch.
struct IslandContent: View, @MainActor Equatable {
    let model: IslandModel
    var shape = LiquidShape()
    var card: CardFrame?
    var meters: MetersFrame?

    static func == (a: Self, b: Self) -> Bool { a.shape == b.shape && a.card == b.card && a.meters == b.meters }

    var body: some View {
        ZStack(alignment: .topLeading) {
            LiquidLayer(shape: shape).equatable()
            if let meters, meters.isIsland {
                SideMeters(model: model, meters: meters)
                    .offset(x: meters.visible.minX, y: meters.visible.minY)
            } else if let meters, meters.clarity > 0, let session = model.sessionOnCard(meters.id) {
                NotchMeters(model: model, session: session, style: meters.style, width: meters.full.width, unfolded: meters.unfolded, rooms: meters.rooms)
                    .frame(width: meters.full.width, height: meters.full.height, alignment: .top)
                    .frame(height: meters.visible.height, alignment: .top)
                    .clipped()
                    .blur(radius: 6 * (1 - meters.clarity))
                    .opacity(meters.clarity)
                    .offset(x: meters.visible.minX, y: meters.visible.minY)
            }
            if let card {
                ZStack(alignment: .topLeading) {
                    // The card passes over the meters on its way across, and hides them.
                    if card.crossing > 0 { Color.black }
                    ForEach(card.faces) { face in
                        if let session = model.sessionOnCard(face.id) {
                            ExpandedCard(model: model, session: session, details: card.details)
                                .offset(face.shift)
                                .blur(radius: 6 * (1 - face.clarity))
                                .opacity(face.clarity)
                                .allowsHitTesting(face.id == card.id && card.openness > 0.9)
                        }
                    }
                }
                .frame(width: card.full.width, height: card.full.height, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: card.cornerRadius, style: .continuous))
                // The words grow with the card, so they always fit inside it.
                .scaleEffect(min(card.visible.width / card.full.width, card.visible.height / card.full.height), anchor: .top)
                .offset(x: card.visible.midX - card.full.width / 2, y: card.visible.minY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
    }
}

/// The island: the liquid and the card in SwiftUI, with the circles as layers on top.
///
/// A display link draws it, at the screen's own pace while something moves, half that
/// while a mascot works, and not at all when everything is still. Presses on circles
/// are handled here rather than in SwiftUI, because a drag has to keep going when the
/// pointer leaves the circle it started on.
final class IslandView: NSView {
    private let model: IslandModel
    /// As large as the window gets, with everything where it will be then.
    private let stage = Stage()
    private let hosting: FirstClickHostingView
    private let circles = CirclesView()
    private var drawings: [String: CircleDrawing] = [:]
    private(set) var link: CADisplayLink?
    private var hasNews = true

    /// Called before drawing whenever something other than time has changed.
    var onNews: () -> Void = {}
    /// Called with the pointer over the island, wherever it goes.
    var onPointer: () -> Void = {}

    init(model: IslandModel) {
        self.model = model
        hosting = FirstClickHostingView(rootView: IslandContent(model: model))
        super.init(frame: .zero)
        for view in [hosting, circles] as [NSView] {
            view.autoresizingMask = [.width, .height]
            stage.addSubview(view)
        }
        addSubview(stage)
        model.onChange = { [weak self] in self?.setNeedsFrame() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// The window grows away from its edge of the screen. From the right one that is to the
    /// left, and nothing in it may move.
    private func placeStage() {
        let width = model.geometry.edge == .right ? model.geometry.panelFrame.width : bounds.width
        let place = CGRect(x: bounds.width - width, y: 0, width: width, height: bounds.height)
        if stage.frame != place { stage.frame = place }
    }

    override func layout() {
        super.layout()
        placeStage()
    }

    // MARK: - Drawing

    override func viewDidMoveToWindow() {
        link?.invalidate()
        link = window == nil ? nil : displayLink(target: self, selector: #selector(frame(link:)))
        link?.add(to: .main, forMode: .common)
    }

    func setNeedsFrame() {
        hasNews = true
        link?.isPaused = false
    }

    @objc private func frame(link: CADisplayLink) {
        let now = Date()
        model.checkHold(isButtonDown: NSEvent.pressedMouseButtons & 1 != 0, now: now)
        model.putAwayClosedCard(at: now)
        model.landIsland(at: now)
        if hasNews {
            hasNews = false
            onNews()
        }
        draw(at: now, scale: window?.backingScaleFactor ?? 2)

        let isMoving = model.bubbles.contains { $0.motion.isMoving(at: now) } || model.press != nil || model.grab != nil
            || model.isCardMoving(at: now)
        let isWorking = model.bubbles.contains { $0.motion.isOut && CircleDrawing.isAnimated($0.session, at: now) }
        let rate: Float = isMoving ? 60 : 30
        if link.preferredFrameRateRange.preferred != rate {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: isMoving ? 120 : rate, preferred: rate)
        }
        link.isPaused = !isMoving && !isWorking && !hasNews && !PetStore.shared.isLoading
    }

    /// Draws the island as it is at one moment.
    func draw(at now: Date, scale: CGFloat) {
        placeStage()
        let layouts = IslandLayout.circles(of: model, at: now)
        let card = CardFrame(of: model, circles: layouts, at: now)
        let meters = MetersFrame(of: model, card: card, at: now)
        let content = IslandContent(model: model, shape: LiquidShape(geometry: model.geometry, circles: layouts, card: card, meters: meters, flight: FlightFrame(of: model, at: now)),
                                    card: card, meters: meters)
        if hosting.rootView != content {
            hosting.rootView = content
            // Now, not later in the run loop, so the liquid and the circles in it show
            // up in the same frame.
            hosting.layoutSubtreeIfNeeded()
        }

        CATransaction.setDisableActions(true)
        for id in drawings.keys where !layouts.contains(where: { $0.id == id }) { drawings.removeValue(forKey: id)?.layer.removeFromSuperlayer() }
        for layout in layouts {
            let drawing = drawings[layout.id] ?? CircleDrawing()
            if drawings[layout.id] == nil {
                drawings[layout.id] = drawing
                circles.layer?.addSublayer(drawing.layer)
            }
            drawing.layer.opacity = Float(layout.contentOpacity)
            guard layout.contentOpacity > 0 else { continue }
            drawing.update(layout.session, pet: model.settings.codexPetID, diameter: layout.diameter, scale: scale,
                           clock: IslandClock.seconds(at: now), now: now)
            drawing.layer.position = layout.center
            drawing.layer.transform = CATransform3DMakeScale(layout.contentScale, layout.contentScale, 1)
            // Out of focus is few pixels, smoothed over.
            drawing.layer.shouldRasterize = layout.contentFocus < 1
            drawing.layer.rasterizationScale = scale * (0.2 + 0.8 * layout.contentFocus)
            // The one being dragged passes over the others.
            drawing.layer.zPosition = model.press?.id == layout.id ? 10 : 0
        }
    }

    // MARK: - The pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onPointer() }
    override func mouseExited(with event: NSEvent) { onPointer() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // A press on a circle is ours before any of SwiftUI's own views can have it.
        let point = stage.convert(point, from: superview)
        return model.isOnClickedMeter(point) || model.circle(at: point) != nil || model.isOnIsland(point) ? self : hosting.hitTest(point)
    }

    /// The button is down where the open meter was clicked.
    private var isOnMeter = false

    override func mouseDown(with event: NSEvent) {
        let point = stage.convert(event.locationInWindow, from: nil)
        isOnMeter = model.isOnClickedMeter(point)
        if isOnMeter { return }
        if let id = model.circle(at: point) {
            model.pressBegan(on: id, at: point)
        } else if model.isOnIsland(point) {
            model.grabBegan(at: Self.desktopPoint(event))
        }
    }

    /// Where the pointer is on the whole desktop, with y growing downward. A window that moves
    /// along with the pointer is nothing to measure from.
    private static func desktopPoint(_ event: NSEvent) -> CGPoint {
        guard let point = event.cgEvent?.unflippedLocation else { return CGPoint(x: NSEvent.mouseLocation.x, y: -NSEvent.mouseLocation.y) }
        return CGPoint(x: point.x, y: -point.y)
    }

    override func mouseDragged(with event: NSEvent) {
        if model.grab != nil { return model.grabMoved(to: Self.desktopPoint(event)) }
        model.pressMoved(to: stage.convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        if isOnMeter {
            isOnMeter = false
            if let meter = model.openMeter, model.isOnClickedMeter(stage.convert(event.locationInWindow, from: nil)) { model.toggleMeter(meter) }
            return
        }
        if model.grab != nil { return model.grabEnded(at: Self.desktopPoint(event)) }
        model.pressEnded(at: stage.convert(event.locationInWindow, from: nil))
    }

    /// The card's buttons and field work on the first click, without the app in front.
    private final class FirstClickHostingView: NSHostingView<IslandContent> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private final class Stage: NSView {
        override var isFlipped: Bool { true }
    }

    /// Holds the circles' layers, and lets every click through.
    private final class CirclesView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    }
}
