// The Mac console's wall decorations: which wall a right-click hangs on in each view, whether the server would
// take it (too big, overlapping), which item a click means, and the text the AI reads per item. Pure functions;
// tested in DecorConsoleTests. Geometry is in Decor.swift.

import Foundation

public extension DecorKind {
    /// Menu titles: "Picture Frame", "Wreath", "Clock", "Chinese Knot", "Fu Sign (福)", "Stocking", "Bunting".
    var menuTitle: String {
        switch self {
        case .frame: "Picture Frame"
        case .fu: "Fu Sign (福)"
        default: label
        }
    }
}

public extension FrameStyle {
    /// "Wood", "Black", "Gold", "White".
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public extension DecorSize {
    /// "Small", "Medium", "Large".
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public extension DecorWall {
    /// "Back Wall", "Left Wall", …
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() + " Wall" }
}

/// Where a right-click hangs a new item: the wall and the spot on it (u along the wall; the height is the click's
/// in Front view and `Decor.defaultHeight` in Top view).
public struct DecorTarget: Hashable, Sendable {
    public var wall: DecorWall
    public var u: Double
    /// nil: use the kind's default height.
    public var y: Double?
    public init(wall: DecorWall, u: Double, y: Double?) { self.wall = wall; self.u = u; self.y = y }

    /// "Hang on Back Wall".
    public var menuTitle: String { "Hang on \(wall.title)" }

    /// The height an item of this kind and size is hung at.
    public func height(_ kind: DecorKind, _ size: DecorSize = .medium, _ room: RoomSize) -> Double {
        y ?? Decor.defaultHeight(kind, size, room)
    }

    /// The room point to send with decor.add / decor.move (on the wall plane, so the server's nearest wall agrees).
    public func point(_ kind: DecorKind, _ size: DecorSize = .medium, _ room: RoomSize) -> Vec3 {
        Decor.point(wall, u: u, y: height(kind, size, room), room)
    }
}

public extension Decor {
    /// Eye level, where Top view hangs things (bunting goes near the ceiling).
    static let eyeLevel = 1.5

    /// Front view: how close to the room's left or right edge (metres) a click must be to mean that side wall.
    static let sideWallEdge = 0.15

    /// Height a Top view click hangs an item at: eye level (bunting: its top 0.15 m under the ceiling), kept on the wall.
    static func defaultHeight(_ kind: DecorKind, _ size: DecorSize, _ room: RoomSize) -> Double {
        let h = dims(kind, size).h
        let y = kind == .bunting ? room.height - 0.15 - h / 2 : eyeLevel
        return room.height >= h ? RoomMath.clamp(y, h / 2, room.height - h / 2) : room.height / 2
    }

    /// Front view right-click at room (x, y) in the layer centred at `layerZ`: the back wall at (x, y), or the left /
    /// right wall at (layerZ, y) when the click is within `edge` metres of that side of the room.
    static func frontTarget(x: Double, y: Double, layerZ: Double, _ room: RoomSize, edge: Double = sideWallEdge) -> DecorTarget {
        if x <= edge { return DecorTarget(wall: .left, u: layerZ, y: y) }
        if x >= room.width - edge { return DecorTarget(wall: .right, u: layerZ, y: y) }
        return DecorTarget(wall: .back, u: x, y: y)
    }

    /// Top view right-click at room (x, z): the nearest wall, at the click's place along it, at the default height.
    static func topTarget(x: Double, z: Double, _ room: RoomSize) -> DecorTarget {
        let wall = nearestWall(Vec3(x, eyeLevel, z), room)
        return DecorTarget(wall: wall, u: wall == .back || wall == .front ? x : z, y: nil)
    }

    /// The item as the server would place it: sized for its kind, moved onto the wall (clampOnWall).
    static func placed(_ item: DecorState, wall: DecorWall, u: Double, y: Double, _ room: RoomSize) -> DecorState {
        var it = item
        it.wall = wall
        let c = clampOnWall(wall, u: u, y: y, w: it.w, h: it.h, room)
        it.u = c.u; it.y = c.y
        return it
    }

    /// Why the server would refuse this item where it is (already placed on its wall), as menu text, or nil:
    /// "too big for the left wall", "overlaps Frame 2". `ignoring` is the item's own id when it is moved or changed.
    static func refusal(_ item: DecorState, among items: [DecorState], _ room: RoomSize, ignoring: String? = nil) -> String? {
        if !fits(item.wall, w: item.w, h: item.h, room) { return "too big for the \(item.wall.label)" }
        if let o = items.first(where: { $0.id != ignoring && overlap($0, item) }) { return "overlaps \(o.name)" }
        return nil
    }

    /// Why hanging a new item of this kind at the target would be refused, or nil.
    static func addRefusal(_ kind: DecorKind, at t: DecorTarget, size: DecorSize = .medium, mat: Bool = false,
                           in items: [DecorState], _ room: RoomSize) -> String? {
        if items.count >= maxDecor { return "\(maxDecor) decorations is the most" }
        let it = DecorState(id: "", name: "", kind: kind, wall: t.wall, u: t.u, y: 0, size: size, mat: mat)
        let p = placed(it, wall: t.wall, u: t.u, y: t.height(kind, size, room), room)
        return refusal(p, among: items, room)
    }

    /// Why moving that item to the target would be refused, or nil.
    static func moveRefusal(_ item: DecorState, to t: DecorTarget, in items: [DecorState], _ room: RoomSize) -> String? {
        let p = placed(item, wall: t.wall, u: t.u, y: t.height(item.kind, item.size, room), room)
        return refusal(p, among: items, room, ignoring: item.id)
    }

    /// Why changing its size (and for a frame its mat) would be refused, or nil. The centre stays, moved back onto the wall.
    static func changeRefusal(_ item: DecorState, size: DecorSize? = nil, mat: Bool? = nil, in items: [DecorState], _ room: RoomSize) -> String? {
        let it = DecorState(id: item.id, name: item.name, kind: item.kind, wall: item.wall, u: item.u, y: item.y,
                            size: size ?? item.size, style: item.style, mat: mat ?? item.mat, image: item.image, aspect: item.aspect)
        return refusal(placed(it, wall: it.wall, u: it.u, y: it.y, room), among: items, room, ignoring: item.id)
    }

    /// The item a Front view click at room (x, y) means. Back and front wall items are their w × h rectangles; side
    /// wall items are strips `sideWidth` metres wide at the room's left and right edges. Items reaching into the
    /// current layer (`band`) first, then the back wall's, then the rest; among those the smallest.
    static func pick(_ items: [DecorState], frontX x: Double, y: Double, band: ClosedRange<Double>, _ room: RoomSize,
                     sideWidth: Double, slack: Double = 0) -> DecorState? {
        var best: (DecorState, Int, Double)?
        for it in items {
            guard abs(y - it.y) <= it.h / 2 + slack else { continue }
            let hit: Bool = switch it.wall {
            case .back, .front: abs(x - it.u) <= it.w / 2 + slack
            case .left: x <= max(it.d, sideWidth) + slack
            case .right: x >= room.width - max(it.d, sideWidth) - slack
            }
            guard hit else { continue }
            let rank = it.touchesLayer(band, room) ? 0 : it.wall == .back ? 1 : 2
            let area = it.w * it.h
            if best == nil || (rank, area) < (best!.1, best!.2) { best = (it, rank, area) }
        }
        return best?.0
    }

    /// The item a Top view click at room (x, z) means: each item is a strip `thickness` metres deep along its wall.
    static func pick(_ items: [DecorState], topX x: Double, z: Double, _ room: RoomSize, thickness: Double, slack: Double = 0) -> DecorState? {
        var best: (DecorState, Double)?
        for it in items {
            let c = coords(it.wall, Vec3(x, 0, z), room)
            guard abs(c.u - it.u) <= it.w / 2 + slack, c.out >= -slack, c.out <= max(it.d, thickness) + slack else { continue }
            let area = it.w * it.h
            if best == nil || area < best!.1 { best = (it, area) }
        }
        return best?.0
    }
}

public extension DecorState {
    /// Front view: whether its box reaches into this depth band.
    func touchesLayer(_ band: ClosedRange<Double>, _ room: RoomSize) -> Bool {
        let b = box(room)
        return b.max.z >= band.lowerBound && b.min.z < band.upperBound
    }

    /// Where along its wall: "x 1.20" (back / front) or "z 2.50" (left / right).
    var alongText: String { String(format: wall == .back || wall == .front ? "x %.2f" : "z %.2f", u) }

    /// One line for the console: "Frame 1: back wall at x 1.20, 1.50 m up · medium 0.39 × 0.50 m · gold, mat ·
    /// picture 1600 × 1200" (frames: "no picture" when empty; the size when known).
    func statusText(pictureSize: (width: Int, height: Int)? = nil) -> String {
        var s = "\(name): \(wall.label) at \(alongText), " + String(format: "%.2f m up", y) + " · \(size.rawValue) "
            + String(format: "%.2f × %.2f m", w, h)
        guard isFrame else { return s }
        s += " · \(style.rawValue)\(mat ? ", mat" : "")"
        if image == nil { return s + " · no picture" }
        if let p = pictureSize { return s + " · picture \(p.width) × \(p.height)" }
        return s + " · picture"
    }
}
