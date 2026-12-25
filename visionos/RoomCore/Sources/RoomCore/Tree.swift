// Christmas tree shape (mirrors shared/tree.ts; contract in docs/protocol.md "圣诞树坐标").
//
// `base` is the centre of the bottom of the trunk. With h = height (base to tip):
//   trunk:   cylinder of radius trunkRadius·h from base.y to base.y + trunkHeight·h
//   foliage: one cone from y0 = base.y + trunkHeight·h (radius foliageRadius·h) to the tip at base.y + h.
//            t ∈ [0, 1] runs up it: y(t) = y0 + t·(h − trunkHeight·h), r(t) = foliageRadius·h·(1 − t).
// Angle (radians about +y, [0, 2π)): 0 faces the front of the room (−z), π/2 faces +x, π faces +z.
//   point(angle, t) = (base.x + r(t)·sin(angle), y(t), base.z − r(t)·cos(angle))
// The headset draws branches whose tips reach the cone; balls, lights and the wire between lights sit on it.

import Foundation

public enum Tree {
    public static let trunkHeight = 0.12
    public static let trunkRadius = 0.035
    public static let foliageRadius = 0.36
    public static let ballRadius = 0.022
    public static let starLift = 0.04
    public static let starRadius = 0.06
    public static let maxOrnamentT = 0.92
    public static let maxOrnaments = 200
    public static let defaultHeightFloor = 1.5
    public static let defaultHeightSurface = 0.6
    /// Bulb radius as a fraction of the height (shared/tree.ts BULB_RADIUS).
    public static let bulbRadius = 0.007
    /// Wire between two lights hung one after the other (shared/tree.ts WIRE_*): only when they are at
    /// most wireMaxSpan·h apart; wireSegments segments; sags by wireSag of the straight distance.
    public static let wireMaxSpan = 0.4
    public static let wireSegments = 12
    public static let wireSag = 0.12
    /// The whole tree, star included, reaches base.y + treeTotal·h (shared/tree.ts TREE_TOTAL).
    public static let treeTotal = 1 + starLift + starRadius
    /// How many trees the room holds at most (shared/tree.ts MAX_TREES).
    public static let maxTrees = 6

    /// Whether two trees overlap (shared/tree.ts treesOverlap): their foliage footprints (circles of radius
    /// foliageRadius·h about the base, in x-z) intersect and their heights (base.y … base.y + treeTotal·h)
    /// overlap. Touching is allowed.
    public static func overlap(_ a: (base: Vec3, height: Double), _ b: (base: Vec3, height: Double)) -> Bool {
        let dx = a.base.x - b.base.x, dz = a.base.z - b.base.z
        guard (dx * dx + dz * dz).squareRoot() < foliageRadius * (a.height + b.height) - 1e-9 else { return false }
        return a.base.y < b.base.y + treeTotal * b.height - 1e-9 && b.base.y < a.base.y + treeTotal * a.height - 1e-9
    }

    /// Display colours of the balls (same hex as shared/tree.ts ORNAMENT_HEX).
    public static func hex(_ c: OrnamentColor) -> String {
        switch c {
        case .red: "#d62828"
        case .gold: "#e3a400"
        case .silver: "#b8bfc7"
        case .blue: "#1f5fd6"
        case .green: "#3ccf6e"
        case .white: "#f5f5f0"
        }
    }

    /// Display colours of lit bulbs (same hex as shared/tree.ts LIGHT_HEX).
    public static func hex(_ c: LightColor) -> String {
        switch c {
        case .warm: "#ffd38f"
        case .red: "#ff3b30"
        case .green: "#34c759"
        case .blue: "#2f7bff"
        case .yellow: "#ffcc00"
        case .pink: "#ff4fa3"
        }
    }

    /// The display colour of a ball or light.
    public static func hex(_ o: TreeOrnament) -> String {
        if let c = o.ballColor { return hex(c) }
        if let c = o.lightColor { return hex(c) }
        return "#ffffff"
    }

    public static func normalizeAngle(_ a: Double) -> Double {
        let t = 2 * Double.pi
        let r = (a.truncatingRemainder(dividingBy: t) + t).truncatingRemainder(dividingBy: t)
        return r >= t - 1e-12 ? 0 : r
    }

    static func clamp01(_ t: Double) -> Double { min(1, max(0, t)) }

    /// The headset's "Christmas tree in front of me": 1.2 m ahead of the head along the floor (y 0; the
    /// server lifts it onto a table or seat under that point and picks the height). No head pose: the
    /// room's front centre area.
    public static let startDistance = 1.2
    public static func startPosition(head: HeadPose?, room: RoomSize) -> Vec3 {
        var p = Vec3(room.width / 2, 0, min(1.5, room.depth / 2))
        if let head {
            let f = head.forward
            let flat = (f.x * f.x + f.z * f.z).squareRoot()
            if flat > 0.1 {
                p = Vec3(head.pos.x + f.x / flat * startDistance, 0, head.pos.z + f.z / flat * startDistance)
            }
        }
        return RoomGeometry.clamp(p, to: room)
    }

    /// Radius of the foliage cone at t.
    public static func radius(height h: Double, t: Double) -> Double { foliageRadius * h * (1 - clamp01(t)) }
}

public extension TreeState {
    var trunkHeight: Double { Tree.trunkHeight * height }
    var trunkRadius: Double { Tree.trunkRadius * height }
    /// Bottom radius of the foliage cone.
    var foliageRadius: Double { Tree.foliageRadius * height }
    /// Height of the bottom of the foliage.
    var foliageBottomY: Double { base.y + trunkHeight }
    var tipY: Double { base.y + height }
    var ballRadius: Double { Tree.ballRadius * height }
    var starRadius: Double { Tree.starRadius * height }
    var starPosition: Vec3 { Vec3(base.x, base.y + height * (1 + Tree.starLift), base.z) }

    func radius(at t: Double) -> Double { Tree.radius(height: height, t: t) }

    /// Height of the cone at t.
    func y(at t: Double) -> Double { foliageBottomY + Tree.clamp01(t) * (height - trunkHeight) }

    /// A point on the cone at (angle, t), `out` metres further out horizontally.
    func conePoint(angle: Double, t: Double, out: Double = 0) -> Vec3 {
        let r = radius(at: t) + out
        return Vec3(base.x + r * sin(angle), y(at: t), base.z - r * cos(angle))
    }

    /// Centre of a ball hung at (angle, t) (t clamped to 0...maxOrnamentT like the server).
    func ornamentPosition(angle: Double, t: Double) -> Vec3 {
        conePoint(angle: angle, t: min(Tree.maxOrnamentT, max(0, t)))
    }

    func position(of o: TreeOrnament) -> Vec3 { ornamentPosition(angle: o.angle, t: o.t) }

    /// (angle, t) of a point on or near the foliage (the headset's tap): angle from the direction
    /// around the trunk, t from the height. nil below the foliage or above the tip.
    func coneSpot(_ p: Vec3) -> (angle: Double, t: Double)? {
        let t = (p.y - foliageBottomY) / (height - trunkHeight)
        guard t >= -0.02, t <= 1.02 else { return nil }
        return (Tree.normalizeAngle(atan2(p.x - base.x, -(p.z - base.z))), Tree.clamp01(t))
    }

    var bulbRadius: Double { Tree.bulbRadius * height }

    /// The lights in the order they were hung.
    var hungLights: [TreeOrnament] { ornaments.filter(\.isLight) }

    /// The wire from light a to light b (hung one after the other): wireSegments + 1 points on the cone,
    /// or nil when they are more than wireMaxSpan·h apart. Same formula as shared/tree.ts wirePath:
    /// shortest way round (Δangle in (−π, π]), t(u) = lerp − sag·sin(πu), sag = wireSag·distance/(h − trunk).
    func wirePath(from a: (angle: Double, t: Double), to b: (angle: Double, t: Double)) -> [Vec3]? {
        let ta = min(Tree.maxOrnamentT, max(0, a.t)), tb = min(Tree.maxOrnamentT, max(0, b.t))
        let pa = conePoint(angle: a.angle, t: ta), pb = conePoint(angle: b.angle, t: tb)
        let chord = ((pb.x - pa.x) * (pb.x - pa.x) + (pb.y - pa.y) * (pb.y - pa.y) + (pb.z - pa.z) * (pb.z - pa.z)).squareRoot()
        guard chord <= Tree.wireMaxSpan * height + 1e-9 else { return nil }
        var d = Tree.normalizeAngle(b.angle - a.angle)
        if d > .pi { d -= 2 * .pi }
        let sag = Tree.wireSag * chord / (height - trunkHeight)
        let n = Tree.wireSegments
        return (0...n).map { i in
            if i == 0 { return pa }
            if i == n { return pb }
            let u = Double(i) / Double(n)
            return conePoint(angle: a.angle + u * d, t: max(0, ta + u * (tb - ta) - sag * sin(.pi * u)))
        }
    }

    /// Every wire: one per pair of lights hung one after the other that are close enough.
    var wires: [[Vec3]] {
        let ls = hungLights
        guard ls.count > 1 else { return [] }
        return (1..<ls.count).compactMap { i in wirePath(from: (ls[i - 1].angle, ls[i - 1].t), to: (ls[i].angle, ls[i].t)) }
    }

    /// Ball counts per colour in palette order, colours with none left out.
    var ornamentCounts: [(color: OrnamentColor, count: Int)] {
        OrnamentColor.allCases.compactMap { c in
            let n = ornaments.filter { $0.ballColor == c }.count
            return n > 0 ? (c, n) : nil
        }
    }

    /// Light counts per colour in palette order, colours with none left out.
    var lightCounts: [(color: LightColor, count: Int)] {
        LightColor.allCases.compactMap { c in
            let n = ornaments.filter { $0.lightColor == c }.count
            return n > 0 ? (c, n) : nil
        }
    }

    var balls: [TreeOrnament] { ornaments.filter { !$0.isLight } }
}

public extension TreeState {
    /// Where a ray (origin o, direction d) first meets the foliage: the cone's side or its bottom disc (not the
    /// trunk or star). Distance along the unit direction and the point; nil on a miss or when o is inside the
    /// foliage. Same as shared/tree.ts rayFoliageHit.
    func rayHit(origin o: Vec3, direction d: Vec3) -> (dist: Double, point: Vec3)? {
        let l = (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
        guard l > 1e-12 else { return nil }
        let u = Vec3(d.x / l, d.y / l, d.z / l)
        let span = height - trunkHeight
        guard span > 1e-9 else { return nil }
        let r0 = foliageRadius, k = r0 / span
        let ox = o.x - base.x, oz = o.z - base.z, h0 = tipY - o.y
        if h0 >= 0, h0 <= span, (ox * ox + oz * oz).squareRoot() <= k * h0 { return nil }
        var best = Double.infinity
        let a = u.x * u.x + u.z * u.z - k * k * u.y * u.y
        let b = 2 * (ox * u.x + oz * u.z + k * k * h0 * u.y)
        let c = ox * ox + oz * oz - k * k * h0 * h0
        var roots: [Double] = []
        if abs(a) < 1e-12 {
            if abs(b) > 1e-12 { roots.append(-c / b) }
        } else {
            let disc = b * b - 4 * a * c
            if disc >= 0 { let q = disc.squareRoot(); roots += [(-b - q) / (2 * a), (-b + q) / (2 * a)] }
        }
        for s in roots where s >= 0 && s < best {
            let h = h0 - s * u.y
            if h >= -1e-9, h <= span + 1e-9 { best = s }
        }
        if abs(u.y) > 1e-12 {
            let s = (foliageBottomY - o.y) / u.y
            let px = ox + s * u.x, pz = oz + s * u.z
            if s >= 0, s < best, (px * px + pz * pz).squareRoot() <= r0 { best = s }
        }
        guard best.isFinite else { return nil }
        return (best, Vec3(o.x + best * u.x, o.y + best * u.y, o.z + best * u.z))
    }
}

public extension Tree {
    /// The nearest tree foliage the ray from `tip` toward `target` meets before reaching the target, with the
    /// spot there (shared/tree.ts pointingTreeHit; the server runs it and sends the result as `targetTree`).
    static func pointingHit(tip: Vec3, target: Vec3, _ trees: [TreeState]) -> (tree: TreeState, point: Vec3, spot: TreeSpot)? {
        let d = Vec3(target.x - tip.x, target.y - tip.y, target.z - tip.z)
        let len = (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
        guard len > 1e-9 else { return nil }
        var best: (TreeState, Vec3, Double)?
        for t in trees {
            if let h = t.rayHit(origin: tip, direction: d), h.dist <= len + 1e-6, best == nil || h.dist < best!.2 { best = (t, h.point, h.dist) }
        }
        guard let (t, p, _) = best else { return nil }
        let y0 = t.foliageBottomY
        let raw = (p.y - y0) / (t.height - t.trunkHeight)
        return (t, p, TreeSpot(angle: normalizeAngle(atan2(p.x - t.base.x, -(p.z - t.base.z))), t: clamp01(raw)))
    }
}

public extension RoomState {
    /// The tree with this id, if it is still there.
    func tree(id: String) -> TreeState? { trees.first { $0.id == id } }
}
