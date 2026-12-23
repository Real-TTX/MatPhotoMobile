import CoreGraphics

/// A finger drawn over the tiles of a grid while photos are chosen: everything from the tile it began on to the one it is on now, in the order of the grid. Begun on
/// a photo not chosen it chooses them, begun on a chosen one it takes them out; drawn back, those left behind are again as they were.
struct DrawnSelection {
    private let order: [String]
    private let places: [String: Int]
    private let start: Int
    private let before: Set<String>
    let chooses: Bool

    init?(from id: String, order: [String], selection: Set<String>) {
        let places = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
        guard let start = places[id] else { return nil }
        self.order = order
        self.places = places
        self.start = start
        before = selection
        chooses = !selection.contains(id)
    }

    /// Whether the photo was there when the finger came down: one a sync has just brought is passed over.
    func knows(_ id: String) -> Bool { places[id] != nil }

    func selection(to id: String) -> Set<String> {
        guard let end = places[id] else { return before }
        let drawn = order[min(start, end)...max(start, end)]
        return chooses ? before.union(drawn) : before.subtracting(drawn)
    }
}

/// Where the tiles on the screen are, in the space of their grid. Not observed: the finger asks for it, no view does.
final class TileFrames {
    private(set) var frames: [String: CGRect] = [:]
    /// The tile the finger was on last: it tells its place many times a second, and only another tile changes anything.
    var last: String?

    subscript(id: String) -> CGRect? {
        get { frames[id] }
        set { frames[id] = newValue }
    }

    /// The tile at a place; beside the last tile of a row that one. Nil between the days.
    func tile(at point: CGPoint) -> String? {
        let row = frames.filter { $0.value.minY <= point.y && point.y <= $0.value.maxY }
        if let hit = row.first(where: { $0.value.minX <= point.x && point.x <= $0.value.maxX }) { return hit.key }
        let left = row.filter { $0.value.maxX < point.x }.max { $0.value.maxX < $1.value.maxX }
        return (left ?? row.min { $0.value.minX < $1.value.minX })?.key
    }
}

/// How fast the grid runs on while a finger drawn over it is near its upper or lower edge.
enum EdgeScroll {
    static let zone: CGFloat = 80

    /// Points a second, negative upwards. `y`: the finger, `visible`: the part of the grid that is not under a bar.
    static func speed(at y: CGFloat, in visible: ClosedRange<CGFloat>) -> CGFloat {
        guard visible.upperBound - visible.lowerBound > zone * 3 else { return 0 }
        let above = visible.lowerBound + zone - y, below = y - (visible.upperBound - zone)
        if above > 0 { return -min(above / zone, 1) * 1100 }
        if below > 0 { return min(below / zone, 1) * 1100 }
        return 0
    }
}
