import Foundation

/// Which side of the notch a circle sits on.
enum IslandSide: String, Sendable, CaseIterable {
    case left, right

    var opposite: IslandSide { self == .left ? .right : .left }
}

/// Which circles sit on which side of the notch, in order out from the notch.
///
/// New circles land next to the notch on the preferred side and push the others
/// outward. A side holds `capacity` circles; beyond that a new one goes to the other
/// side, and beyond both it waits inside the notch until there is room. Dragging a
/// circle moves it to a side and a position, if that side has room.
struct IslandArrangement: Equatable, Sendable {
    private(set) var left: [String] = []
    private(set) var right: [String] = []
    /// Circles with no room on either side. They stay inside the notch.
    private(set) var waiting: [String] = []

    var capacity = 4
    var preferredSide = IslandSide.left

    init(capacity: Int = 4, preferredSide: IslandSide = .left) {
        self.capacity = capacity
        self.preferredSide = preferredSide
    }

    func ids(on side: IslandSide) -> [String] { side == .left ? left : right }

    func side(of id: String) -> IslandSide? {
        left.contains(id) ? .left : right.contains(id) ? .right : nil
    }

    /// Brings the arrangement in step with the live circles: newcomers go next to the
    /// notch, and the gone make room.
    mutating func sync(with ids: [String]) {
        for id in left + right + waiting where !ids.contains(id) { remove(id) }
        ids.forEach { add($0) }
    }

    /// Places a new circle next to the notch, on the preferred side if it has room.
    mutating func add(_ id: String) {
        guard side(of: id) == nil, !waiting.contains(id) else { return }
        waiting.append(id)
        promoteWaiting()
    }

    /// Takes a circle away, and lets the longest-waiting one out if that made room.
    mutating func remove(_ id: String) {
        take(id)
        promoteWaiting()
    }

    /// Moves a circle to `side`, at `index` out from the notch.
    ///
    /// - Returns: false, changing nothing, when that side is already full.
    @discardableResult
    mutating func move(_ id: String, to side: IslandSide, at index: Int) -> Bool {
        guard let current = self.side(of: id), current == side || ids(on: side).count < capacity else { return false }
        take(id)
        insert(id, on: side, at: min(max(index, 0), ids(on: side).count))
        return true
    }

    /// The arrangement if `id` were dropped on `side` at `index`, or nil when it
    /// could not go there. Used to make room while a circle is being dragged.
    func moving(_ id: String, to side: IslandSide, at index: Int) -> IslandArrangement? {
        var copy = self
        return copy.move(id, to: side, at: index) ? copy : nil
    }

    private mutating func take(_ id: String) {
        left.removeAll { $0 == id }
        right.removeAll { $0 == id }
        waiting.removeAll { $0 == id }
    }

    private mutating func insert(_ id: String, on side: IslandSide, at index: Int) {
        if side == .left { left.insert(id, at: index) } else { right.insert(id, at: index) }
    }

    private mutating func promoteWaiting() {
        while let next = waiting.first,
              let side = [preferredSide, preferredSide.opposite].first(where: { ids(on: $0).count < capacity }) {
            waiting.removeFirst()
            insert(next, on: side, at: 0)
        }
    }
}
