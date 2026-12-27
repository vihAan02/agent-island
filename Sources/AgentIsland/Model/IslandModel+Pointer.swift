import Foundation

/// A press on a circle, which becomes a drag once the pointer moves far enough.
struct Press {
    var id: String
    var start: CGPoint
    /// From the pointer to the circle's centre, so the circle does not jump.
    var grab: CGVector
    /// Where the circle is while it is being dragged, or nil until it is.
    var center: CGPoint?
    /// Where everyone would sit if it were dropped right now.
    var preview: IslandArrangement?
    var samples: [(time: Date, point: CGPoint)]
}

/// What the pointer does to the island. Points are in panel coordinates.
extension IslandModel {
    // MARK: - Hit testing

    /// The circle under a point, if any.
    func circle(at point: CGPoint) -> String? {
        let radius = geometry.circleDiameter / 2 + 4
        return bubbles.first { bubble in
            let center = bubble.motion.restingPlace
            return bubble.motion.isOut && hypot(point.x - center.x, point.y - center.y) <= radius
        }?.id
    }

    /// The open card's frame, once it has dropped down as far as it is going.
    var cardRect: CGRect? {
        bubbles.first { $0.id == expandedID }.map {
            IslandLayout.cardRect(side: cardSide(of: $0.id), geometry: geometry, details: detailsOpen ? 1 : 0)
        }
    }

    /// What hangs from the notch while a card is open, the same way. At a side of the screen,
    /// the island itself.
    var metersRect: CGRect? {
        let rooms = meterRooms.map(\.to)
        if geometry.isVertical { return openMeter.map { IslandLayout.openIsland(geometry, room: rooms[$0.rawValue]) } ?? geometry.islandRect }
        return expandedID == nil ? nil : IslandLayout.metersRect(meterStyle, geometry: geometry, unfolded: Meter.allCases.map { $0 == openMeter ? 1 : 0 }, rooms: rooms)
    }

    /// Whether a point is where the open meter was clicked. A box with less to say is smaller,
    /// and can leave the pointer outside it or on the next one. A second click still folds up
    /// the meter that the first one opened.
    func isOnClickedMeter(_ point: CGPoint) -> Bool {
        openMeter != nil && openedAt.map { hypot(point.x - $0.x, point.y - $0.y) < 4 } == true
    }

    private func isOnCard(_ point: CGPoint) -> Bool {
        cardRect?.contains(point) == true || metersRect?.contains(point) == true || isOnClickedMeter(point)
    }

    /// Whether the island should take a click at a point, rather than the menu bar or
    /// whatever else is underneath. A drag holds on to the pointer wherever it goes.
    func takesClicks(at point: CGPoint) -> Bool {
        press?.center != nil || circle(at: point) != nil || isOnCard(point) || isOnIsland(point)
    }

    // MARK: - Hovering

    /// Called with the pointer's position, or nil when it is elsewhere.
    ///
    /// Pointing anywhere at the island peeks: every tucked circle slides back out for as
    /// long as the pointer is there.
    func setPointer(_ point: CGPoint?) {
        pointer = point
        if openedAt != nil, point.map(isOnClickedMeter) != true { openedAt = nil }
        // A drag owns the pointer until it lets go.
        guard press?.center == nil, flight == nil else { return }
        let hovered = point.flatMap(circle(at:))
        let peeking = point.map { hovered != nil || isOnCard($0) || isAtIsland($0) } ?? false
        guard hovered != hoveredID || peeking != isPeeking else { return }
        (hoveredID, isPeeking) = (hovered, peeking)
        rebuild()
    }

    /// Pointing just beside the island starts a peek. Once the circles are out, the zone
    /// widens to cover all of them, so the pointer can travel out to the far ones
    /// without the island tucking them away underneath it.
    private func isAtIsland(_ point: CGPoint) -> Bool {
        let reach = geometry.circleDiameter, strip = geometry.strip, point = geometry.turned(point)
        var (left, right) = (strip.minX - reach, strip.maxX + reach)
        for bubble in bubbles where isPeeking && bubble.side != nil {
            left = min(left, geometry.turned(bubble.motion.restingPlace).x - reach)
            right = max(right, geometry.turned(bubble.motion.restingPlace).x + reach)
        }
        // All the way to the edge of the screen.
        let across = geometry.edge == .right ? strip.minY - 4...geometry.panelFrame.width : 0...strip.maxY + 4
        return (left...right).contains(point.x) && across.contains(point.y)
    }

    // MARK: - Pressing and dragging

    /// The pointer went down on a circle.
    func pressBegan(on id: String, at point: CGPoint, now: Date = Date()) {
        guard let bubble = bubbles.first(where: { $0.id == id }) else { return }
        let center = bubble.motion.place(at: now)
        press = Press(id: id, start: point, grab: CGVector(dx: center.x - point.x, dy: center.y - point.y), samples: [(now, point)])
        onChange()
    }

    /// The pointer moved while down. Past a few points, the circle comes with it and the
    /// others make room where it would land.
    func pressMoved(to point: CGPoint, now: Date = Date()) {
        guard var press else { return }
        press.samples.append((now, point))
        press.samples.removeAll { now.timeIntervalSince($0.time) > 0.12 }
        defer { onChange() }

        let starts = press.center == nil
        guard !starts || hypot(point.x - press.start.x, point.y - press.start.y) >= 4 else {
            self.press = press
            return
        }
        let center = dragCenter(point, press)
        let preview = arrangementForDrop(of: press.id, at: geometry.turned(center).x)
        let moves = preview != press.preview
        (press.center, press.preview) = (center, preview)
        self.press = press
        if starts {
            hoveredID = nil
            expand(nil, now: now)
        }
        if starts || moves { rebuild(now: now) }
    }

    /// The pointer came up. A press that never moved is a click, which opens the card or
    /// closes it. A drag lands the circle on the side it was let go over, thrown with
    /// the speed it had.
    func pressEnded(at point: CGPoint, now: Date = Date()) {
        guard let press else { return }
        self.press = nil
        guard press.center != nil else { return expand(expandedID == press.id ? nil : press.id, now: now) }

        let center = dragCenter(point, press)
        let velocity = releaseVelocity(press.samples, share: geometry.turned(CGPoint(x: 0.6, y: 0.3)))
        // A flick carries on a little way, the way a thrown thing would.
        if let landed = arrangementForDrop(of: press.id, at: geometry.turned(CGPoint(x: center.x + velocity.dx * 0.15, y: center.y + velocity.dy * 0.15)).x) { arrangement = landed }
        rebuild(now: now)
        throwCircle(press.id, from: center, velocity: velocity, now: now)
        setPointer(point)
    }

    /// The arrangement if the dragged circle landed at `x`, or nil when that side is full.
    private func arrangementForDrop(of id: String, at x: CGFloat) -> IslandArrangement? {
        let side = geometry.side(for: x)
        let rank = max(0, Int(geometry.fractionalRank(for: x, side: side).rounded()))
        // Places count circles showing; the arrangement also holds tucked ones.
        let others = arrangement.ids(on: side).filter { $0 != id }
        let out = Set(bubbles.filter(\.motion.isOut).map(\.id))
        let index = others.indices.filter { out.contains(others[$0]) }.dropFirst(rank).first
        return arrangement.moving(id, to: side, at: index ?? others.count)
    }

    /// Where the dragged circle is drawn: under the pointer, held to the strip with some
    /// give at the edges, like rubber.
    private func dragCenter(_ point: CGPoint, _ press: Press) -> CGPoint {
        let wanted = geometry.turned(CGPoint(x: point.x + press.grab.dx, y: point.y + press.grab.dy))
        let inset = geometry.circleDiameter / 2 + 2
        let (low, high) = (inset, geometry.stripLength - inset)
        var x = wanted.x
        if x < low { x = low - 10 * tanh((low - x) / 30) }
        if x > high { x = high + 10 * tanh((x - high) / 30) }
        let rest = geometry.strip.midY
        return geometry.turned(CGPoint(x: x, y: rest + 9 * tanh((wanted.y - rest) / 28)))
    }

    /// Pointer speed over the last few samples, in points per second. Most of the throw
    /// carries over, not all of it: the Dynamic Island is restrained. Across the strip it only
    /// nudges, since that is shallow.
    func releaseVelocity(_ samples: [(time: Date, point: CGPoint)], share: CGPoint) -> CGVector {
        guard let first = samples.first, let last = samples.last else { return .zero }
        let time = last.time.timeIntervalSince(first.time)
        guard time > 0.008 else { return .zero }
        func speed(_ distance: CGFloat) -> CGFloat { min(max(distance / time, -2500), 2500) }
        return CGVector(dx: speed(last.point.x - first.point.x) * share.x, dy: speed(last.point.y - first.point.y) * share.y)
    }
}
