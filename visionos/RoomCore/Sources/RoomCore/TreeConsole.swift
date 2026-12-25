// The Mac console's Christmas trees: which tree and which spot on it a grid click means, which balls show
// in the Front view, where a new tree would go and whether it may, and the one-line text the AI reads per
// tree. Pure functions of `TreeState`s; tested in TreeTests.

import Foundation

/// A place on the foliage cone.
public struct TreeSpot: Hashable, Sendable {
    public var angle: Double
    public var t: Double
    public init(angle: Double, t: Double) { self.angle = angle; self.t = t }
}

public extension Tree {
    /// Whether a ball at this angle is on the half of the tree that faces the front of the room
    /// (what the Front view shows; the silhouette's left and right edges included).
    static func facesFront(_ angle: Double) -> Bool { cos(angle) >= -1e-9 }

    /// "red" → "Red" for menus.
    static func colorTitle(_ c: OrnamentColor) -> String { c.rawValue.prefix(1).uppercased() + c.rawValue.dropFirst() }

    /// "warm" → "Warm White", "red" → "Red" for menus.
    static func colorTitle(_ c: LightColor) -> String {
        c == .warm ? "Warm White" : c.rawValue.prefix(1).uppercased() + c.rawValue.dropFirst()
    }

    /// "Red" (ball) / "Warm White" (light) for "Remove This Ball (Red)".
    static func colorTitle(_ o: TreeOrnament) -> String {
        if let c = o.ballColor { return colorTitle(c) }
        if let c = o.lightColor { return colorTitle(c) }
        return o.color
    }

    static func lightsWord(_ l: TreeLights) -> String { l.rawValue }

    /// Highest and lowest allowed height (shared/tree.ts MIN_TREE_HEIGHT / MAX_TREE_HEIGHT).
    static let minHeight = 0.3
    static let maxHeight = 2.5

    /// Where tree.place would put a new tree for a click at (x, z) (shared/tree.ts placeTree with no height
    /// and no current tree): on the table / seat top under it or the floor, the default height for that support
    /// (kept under the ceiling), x and z clamped so the foliage stays inside the room.
    static func placement(x: Double, z: Double, room: RoomSize, landmarks: [Landmark]) -> (base: Vec3, height: Double) {
        let s0 = RoomMath.surfaceAt(landmarks, x: x, z: z)
        let y0 = s0.map { RoomMath.clamp(RoomMath.surfaceTop($0), 0, room.height) } ?? 0
        let hmax = min(maxHeight, (room.height - y0) / treeTotal)
        let h = max(0.05, min(RoomMath.clamp(s0 == nil ? defaultHeightFloor : defaultHeightSurface, minHeight, maxHeight), hmax))
        let r = foliageRadius * h
        func cl(_ v: Double, _ size: Double) -> Double { size > 2 * r ? RoomMath.clamp(v, r, size - r) : size / 2 }
        let cx = cl(x, room.width), cz = cl(z, room.depth)
        let y = RoomMath.surfaceAt(landmarks, x: cx, z: cz).map { RoomMath.clamp(RoomMath.surfaceTop($0), 0, room.height) } ?? 0
        return (Vec3(cx, y, cz), h)
    }

    /// Why "Place Christmas Tree Here" would be refused for a click at (x, z), as menu text, or nil when it may:
    /// "6 trees is the most" / "too close to Tree 2" (the server's rules: MAX_TREES, treesOverlap).
    static func placeRefusal(x: Double, z: Double, in s: RoomState) -> String? {
        if s.trees.count >= maxTrees { return "\(maxTrees) trees is the most" }
        let p = placement(x: x, z: z, room: s.room, landmarks: s.landmarks)
        if let o = s.trees.first(where: { overlap(p, ($0.base, $0.height)) }) { return "too close to \(o.name)" }
        return nil
    }

    /// Why moving `tree` to a click at (x, z) would be refused (overlapping another tree), or nil. Uses the
    /// new-tree placement, so it is a preview: the server keeps the tree's height on the same kind of support.
    static func moveRefusal(_ tree: TreeState, x: Double, z: Double, in s: RoomState) -> String? {
        var p = placement(x: x, z: z, room: s.room, landmarks: s.landmarks)
        if (p.base.y > 1e-6) == (tree.base.y > 1e-6) { p.height = tree.height }
        if let o = s.trees.first(where: { $0.id != tree.id && overlap(p, ($0.base, $0.height)) }) { return "too close to \(o.name)" }
        return nil
    }

    /// The tree a Front view click at room (x, y) means, and the spot on it: of the trees whose foliage
    /// triangle (grown by `slack`) holds the point, the ones reaching into the current layer's depth band
    /// (`layer`, drawn solid and on top) first, then the one whose trunk is nearest sideways relative to its
    /// width there (|x − base.x| / r(t)).
    static func pick(_ trees: [TreeState], frontX x: Double, y: Double, layer: ClosedRange<Double>, slack: Double = 0) -> (tree: TreeState, spot: TreeSpot)? {
        var best: (TreeState, TreeSpot, Int, Double)?
        for t in trees {
            guard let sp = t.spot(frontX: x, y: y, slack: slack) else { continue }
            let rank = t.touchesLayer(layer) ? 0 : 1
            let d = abs(x - t.base.x) / max(t.radius(at: sp.t), 1e-6)
            if best == nil || (rank, d) < (best!.2, best!.3) { best = (t, sp, rank, d) }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// The tree a Top view click at room (x, z) means, and the spot on it: of the trees whose foliage circle
    /// (grown by `slack`) holds the point, the one whose centre is nearest relative to its radius.
    static func pick(_ trees: [TreeState], topX x: Double, z: Double, slack: Double = 0) -> (tree: TreeState, spot: TreeSpot)? {
        var best: (TreeState, TreeSpot, Double)?
        for t in trees {
            guard let sp = t.spot(topX: x, z: z, slack: slack) else { continue }
            let d = ((x - t.base.x) * (x - t.base.x) + (z - t.base.z) * (z - t.base.z)).squareRoot() / max(t.foliageRadius, 1e-6)
            if best == nil || d < best!.2 { best = (t, sp, d) }
        }
        return best.map { ($0.0, $0.1) }
    }
}

public extension TreeState {
    /// Front view click at room (x, y): t from the height, the angle from the sideways offset on the side
    /// facing the front of the room (offset = r(t)·sin(angle), angle in −π/2…π/2, normalised to [0, 2π)).
    /// nil outside the foliage triangle grown by `slack` metres (the trunk is not foliage).
    func spot(frontX x: Double, y: Double, slack: Double = 0) -> TreeSpot? {
        let span = height - trunkHeight
        let raw = (y - foliageBottomY) / span
        guard raw >= -slack / span, raw <= 1 + slack / span else { return nil }
        let t = Tree.clamp01(raw)
        let r = radius(at: t)
        let dx = x - base.x
        guard abs(dx) <= r + slack else { return nil }
        let s = r > 1e-9 ? max(-1, min(1, dx / r)) : 0
        return TreeSpot(angle: Tree.normalizeAngle(asin(s)), t: t)
    }

    /// Top view click at room (x, z): the angle around the trunk, t from the distance to the centre
    /// (centre = tip, the foliage's rim = t 0). nil outside the foliage circle grown by `slack` metres.
    func spot(topX x: Double, z: Double, slack: Double = 0) -> TreeSpot? {
        let dx = x - base.x, dz = z - base.z
        let rho = (dx * dx + dz * dz).squareRoot()
        let r0 = foliageRadius
        guard rho <= r0 + slack else { return nil }
        let angle = rho < 1e-9 ? 0 : Tree.normalizeAngle(atan2(dx, -dz))
        return TreeSpot(angle: angle, t: 1 - min(rho, r0) / r0)
    }

    /// Front view: whether the foliage reaches into this depth band (lo ..< hi; otherwise the tree is drawn faint).
    func touchesLayer(_ band: ClosedRange<Double>) -> Bool {
        base.z + foliageRadius >= band.lowerBound && base.z - foliageRadius < band.upperBound
    }

    /// "x 2.70, z 2.00" (the trunk's position on the floor plan).
    var positionText: String { String(format: "x %.2f, z %.2f", base.x, base.z) }

    /// Where it stands: "on Table 2", "on the floor", or "at 0.40 m" (a surface that is gone).
    func supportText(_ landmarks: [Landmark]) -> String {
        if base.y < 1e-3 { return "on the floor" }
        if let s = RoomMath.surfaceAt(landmarks, x: base.x, z: base.z), abs(RoomMath.surfaceTop(s) - base.y) < 0.01 {
            return "on \(s.name)"
        }
        return String(format: "at %.2f m", base.y)
    }

    /// "7 balls (3 red, 2 gold, 2 blue)" / "1 ball (1 white)" / "no balls".
    var ballsText: String {
        let n = balls.count
        if n == 0 { return "no balls" }
        let parts = ornamentCounts.map { "\($0.count) \($0.color.rawValue)" }.joined(separator: ", ")
        return "\(n) ball\(n == 1 ? "" : "s") (\(parts))"
    }

    /// "5 lights (3 warm, 2 red)" / "1 light (1 blue)" / "no lights".
    var lightsText: String {
        let n = hungLights.count
        if n == 0 { return "no lights" }
        let parts = lightCounts.map { "\($0.count) \($0.color.rawValue)" }.joined(separator: ", ")
        return "\(n) light\(n == 1 ? "" : "s") (\(parts))"
    }

    /// One line of the console's tree strip (one per tree): "Tree 2: 0.60 m, on Table 2 at x 1.00, z 1.00 ·
    /// lights on · 5 lights (3 warm, 2 red) · 7 balls (3 red, 2 gold, 2 blue) · star on".
    func summary(_ landmarks: [Landmark]) -> String {
        "\(name): \(String(format: "%.2f", height)) m, \(supportText(landmarks)) at \(positionText) · lights \(Tree.lightsWord(lights)) · "
            + "\(lightsText) · \(ballsText) · star \(star ? "on" : "off")"
    }

    /// "Front half: 5 balls, 2 lights · back half: 2 balls, 0 lights (Top view shows all)".
    var sidesText: String {
        func n(_ k: Int, _ w: String) -> String { "\(k) \(w)\(k == 1 ? "" : "s")" }
        func side(_ front: Bool) -> String {
            let os = ornaments.filter { Tree.facesFront($0.angle) == front }
            let l = os.filter(\.isLight).count
            return "\(n(os.count - l, "ball")), \(n(l, "light"))"
        }
        return "Front half: \(side(true)) · back half: \(side(false)) (Top view shows all)"
    }
}
