import Foundation

/// Moving the island itself, to another edge or another display. Points are on the whole
/// desktop, as `IslandFlight` has them.
extension IslandModel {
    /// Whether a point, in the window, is on the island and could pick it up. An open one has
    /// other uses for a press.
    func isOnIsland(_ point: CGPoint) -> Bool {
        flight == nil && !(geometry.isVertical && openMeter != nil) && geometry.islandRect.contains(point)
    }

    /// Where the island is on the desktop, with the meters that hang from it.
    private func islandOnDesktop(at now: Date) -> CGRect {
        var rect = geometry.islandRect.offsetBy(dx: geometry.origin.x, dy: geometry.origin.y)
        if !geometry.isVertical, cardID != nil {
            let unfolded = meterOpenness.map { max(0, $0.value(at: now)) }
            rect.size.height += IslandLayout.metersRect(meterStyle, geometry: geometry, unfolded: unfolded, rooms: meterRooms.map { $0.value(at: now) }).height * max(0, cardOpenness.value(at: now))
        }
        return rect
    }

    func grabBegan(at point: CGPoint, now: Date = Date()) {
        let rect = islandOnDesktop(at: now)
        let hold = CGSize(width: (point.x - rect.midX) / rect.width, height: (point.y - rect.midY) / rect.height)
        grab = IslandGrab(start: point, hold: hold, samples: [(now, point)])
        onChange()
    }

    /// Past a few points the island comes along: out of the notch, or off its edge. The
    /// circles go back into it, and come out again where it lands.
    func grabMoved(to point: CGPoint, now: Date = Date()) {
        guard var grab else { return }
        grab.samples.removeAll { now.timeIntervalSince($0.time) > 0.12 }
        grab.samples.append((now, point))
        self.grab = grab
        guard flight != nil || hypot(point.x - grab.start.x, point.y - grab.start.y) >= 4 else { return }

        head(for: point, hold: grab.hold, now: now)
        flight?.reshape(isHeld: true, now: now)
        flight?.carry(to: point, hold: grab.hold)
        onChange()
    }

    /// A press that never moved is a click. A drag throws the island to the edge it is over,
    /// and that is where it lives from now on.
    func grabEnded(at point: CGPoint, now: Date = Date()) {
        guard let grab else { return }
        self.grab = nil
        guard flight != nil else { return clickIsland(at: point, now: now) }
        // Held still first, it is put down rather than thrown.
        let velocity = releaseVelocity(grab.samples.filter { now.timeIntervalSince($0.time) <= 0.12 }, share: CGPoint(x: 0.6, y: 0.6))
        // A flick carries on a little way.
        head(for: CGPoint(x: point.x + velocity.dx * 0.15, y: point.y + velocity.dy * 0.15), from: point, hold: grab.hold, now: now)
        flight?.carry(to: point, hold: grab.hold)
        flight?.release(velocity: velocity, now: now)
        if var dock = flight?.dock {
            // Dropped on the display it was on, it stays with the one the user chose: that can be
            // one that is unplugged for now, or whichever suits best.
            if dock.display == IslandScreen.chosen(for: settings.dock, among: screens()).id { dock.display = settings.dock.display }
            settings.dock = dock
        }
        onChange()
    }

    /// The system can lose the end of a drag, and the window would go on covering the display
    /// and taking every click. So this looks at the button itself, for as long as something is
    /// held, and lets go a moment after it came up if nothing else has.
    func checkHold(isButtonDown: Bool, now: Date) {
        guard grab != nil || press != nil, !isButtonDown else { return buttonUpSince = nil }
        guard let since = buttonUpSince else { return buttonUpSince = now }
        guard now.timeIntervalSince(since) > 0.25 else { return }
        buttonUpSince = nil
        // What never moved is not a click this late.
        if flight == nil { grab = nil }
        if press?.center == nil { press = nil }
        if let grab { grabEnded(at: grab.last, now: now) }
        if let press { pressEnded(at: press.samples.last?.point ?? press.start, now: now) }
        onChange()
    }

    /// At a side, a click is on the ring that is there.
    private func clickIsland(at point: CGPoint, now: Date) {
        guard geometry.isVertical else { return expand(nil, now: now) }
        toggleMeter(SideMeters.meter(at: point.y - geometry.origin.y - geometry.islandRect.minY), now: now)
    }

    /// Works out where the island goes from a point, on the display that `spot` is on.
    private func head(for point: CGPoint, from spot: CGPoint? = nil, hold: CGSize, now: Date) {
        let screens = screens(), spot = spot ?? point
        guard let screen = screens.first(where: { $0.desktopFrame.contains(spot) })
                ?? screens.first(where: { $0.id == flight?.dock.display }) ?? screens.first else { return }
        // It has to be clearly nearer to another edge, or it would dither on the way.
        // Its middle is not where the pointer is, unless that is where it is held.
        let middle = point.y - hold.height * (SideMeters.length + IslandFlight.swelling)
        let dock = IslandDock(nearest: point, middle: middle, on: screen, keeping: flight?.dock ?? settings.dock)
        fly(to: dock, on: screen, now: now)
    }

    /// Heads for a place. The window covers that display for as long as it takes.
    private func fly(to dock: IslandDock, on screen: IslandScreen, now: Date) {
        let home = NotchGeometry(dock, on: screen), travelling = home.covering(screen.frame)
        // An open card pours back into the island, and its meters go along.
        let start = islandOnDesktop(at: now)
        if self.flight == nil { expand(nil, now: now) }
        var flight = self.flight ?? IslandFlight(from: start, to: dock, home: home, circleDiameter: geometry.circleDiameter, now: now)
        (flight.dock, flight.home) = (dock, home)
        self.flight = flight
        notchPassed = screen.notch == nil ? nil : NotchGeometry(on: screen).covering(screen.frame)
        // Not for every point along the same edge.
        if geometry.panelFrame != travelling.panelFrame || geometry.edge != travelling.edge { move(to: travelling, now: now) }
    }

    /// Puts the island where the settings want it, on whichever displays there are now.
    /// To another edge of the same display it flies.
    func placeIsland(flies: Bool = false, now: Date = Date()) {
        let screens = screens(), screen = IslandScreen.chosen(for: settings.dock, among: screens)
        let home = NotchGeometry(settings.dock, on: screen)
        if flies, let flight {
            // It is on its way there already, or somebody has it in their hand.
            if grab != nil || flight.home == home { return }
        } else if flies, home == geometry {
            return
        }
        if flies, screen.frame.contains(CGPoint(x: geometry.panelFrame.midX, y: geometry.panelFrame.midY)) {
            fly(to: settings.dock, on: screen, now: now)
            flight?.release(velocity: .zero, now: now)
            onChange()
        } else {
            // Circles that were inside it come out of it where it is now.
            let startsOver = flight != nil
            (grab, flight, notchPassed) = (nil, nil, nil)
            move(to: home, startsOver: startsOver, now: now)
        }
    }

    /// Settles the island in once it has arrived, and lets the circles out.
    func landIsland(at now: Date) {
        guard grab == nil, let flight, flight.hasLanded(at: now) else { return }
        move(to: flight.home, now: now)
        (self.flight, notchPassed) = (nil, nil)
        rebuild(now: now)
    }
}

extension IslandDock {
    /// The edge a point on the desktop is nearest to, with the island's middle at the height of
    /// `middle`. The bottom is not one of them.
    init(nearest point: CGPoint, middle: CGFloat, on screen: IslandScreen, keeping current: IslandDock) {
        let frame = screen.desktopFrame
        var distances: [(edge: IslandEdge, distance: CGFloat)] = [(.top, point.y - frame.minY), (.left, point.x - frame.minX), (.right, frame.maxX - point.x)]
        for index in distances.indices where distances[index].edge == current.edge { distances[index].distance -= 30 }
        let edge = distances.min { $0.distance < $1.distance }!.edge
        self.init(edge: edge, along: edge == .top ? current.along : NotchGeometry.along(middle - frame.minY, on: screen), display: screen.id.isEmpty ? nil : screen.id)
    }
}
