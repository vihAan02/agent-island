import Foundation

/// Moving the island itself, to another edge or another display. Points are on the whole
/// desktop, as `IslandFlight` has them.
extension IslandModel {
    /// Whether a point, in the window, is on the island and could pick it up. An open one has
    /// other uses for a press.
    func isOnIsland(_ point: CGPoint) -> Bool {
        flight == nil && !(geometry.isVertical && openMeter != nil) && geometry.islandRect.contains(point)
    }

    func grabBegan(at point: CGPoint, now: Date = Date()) {
        let rect = geometry.islandRect.offsetBy(dx: geometry.origin.x, dy: geometry.origin.y)
        let hold = CGSize(width: (point.x - rect.midX) / rect.width, height: (point.y - rect.midY) / rect.height)
        grab = IslandGrab(start: point, hold: hold, samples: [(now, point)])
    }

    /// Past a few points the island comes along: out of the notch, or off its edge. The
    /// circles go back into it, and come out again where it lands.
    func grabMoved(to point: CGPoint, now: Date = Date()) {
        guard var grab else { return }
        grab.samples.append((now, point))
        grab.samples.removeAll { now.timeIntervalSince($0.time) > 0.12 }
        self.grab = grab
        guard flight != nil || hypot(point.x - grab.start.x, point.y - grab.start.y) >= 4 else { return }

        head(for: point, now: now)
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
        let velocity = releaseVelocity(grab.samples, share: CGPoint(x: 0.6, y: 0.6))
        // A flick carries on a little way.
        head(for: CGPoint(x: point.x + velocity.dx * 0.15, y: point.y + velocity.dy * 0.15), from: point, now: now)
        flight?.carry(to: point, hold: grab.hold)
        flight?.release(velocity: velocity, now: now)
        if let dock = flight?.dock { settings.dock = dock }
        onChange()
    }

    /// At a side, a click is on the ring that is there.
    private func clickIsland(at point: CGPoint, now: Date) {
        guard geometry.isVertical else { return expand(nil, now: now) }
        toggleMeter(SideMeters.meter(at: point.y - geometry.origin.y - geometry.islandRect.minY), now: now)
    }

    /// Works out where the island goes from a point, on the display that `spot` is on.
    private func head(for point: CGPoint, from spot: CGPoint? = nil, now: Date) {
        let screens = screens(), spot = spot ?? point
        guard let screen = screens.first(where: { $0.desktopFrame.contains(spot) })
                ?? screens.first(where: { $0.id == flight?.dock.display }) ?? screens.first else { return }
        // It has to be clearly nearer to another edge, or it would dither on the way.
        let dock = IslandDock(nearest: point, on: screen, keeping: flight?.dock ?? settings.dock)
        fly(to: dock, on: screen, now: now)
    }

    /// Heads for a place. The window covers that display for as long as it takes.
    private func fly(to dock: IslandDock, on screen: IslandScreen, now: Date) {
        let home = NotchGeometry(dock, on: screen), travelling = home.covering(screen.frame)
        var flight = self.flight ?? IslandFlight(from: geometry, to: dock, home: home, now: now)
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
            (grab, flight, notchPassed) = (nil, nil, nil)
            move(to: home, now: now)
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
    /// The edge a point on the desktop is nearest to. The bottom is not one of them.
    init(nearest point: CGPoint, on screen: IslandScreen, keeping current: IslandDock) {
        let frame = screen.desktopFrame
        var distances: [(edge: IslandEdge, distance: CGFloat)] = [(.top, point.y - frame.minY), (.left, point.x - frame.minX), (.right, frame.maxX - point.x)]
        for index in distances.indices where distances[index].edge == current.edge { distances[index].distance -= 30 }
        let edge = distances.min { $0.distance < $1.distance }!.edge
        self.init(edge: edge, along: edge == .top ? current.along : NotchGeometry.along(point.y - frame.minY, on: screen), display: screen.id.isEmpty ? nil : screen.id)
    }
}
