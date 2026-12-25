// The console's "seen from where I stand" picture of a Christmas tree, and the side words used in its menus and
// strip. Pure functions; tested in TreeSideTests.
//
// The viewer stands at bearing b from the trunk (same convention as ornament angles: 0 = toward the front of the
// room, π/2 = +x, π = the far wall; b = atan2(head.x − base.x, −(head.z − base.z))). Looking at the trunk, their
// right is R = (cos b, 0, sin b). A spot (angle a, t) on the cone is seen at
//   u = r(t)·sin(a − b)   (metres sideways, + = the viewer's right)
//   y = y(t)              (height, up = up)
// and is on the half facing the viewer when cos(a − b) ≥ 0. A click at (u, y) on that picture means
//   t from y, a = b + asin(u / r(t)) (on the near half).
// With b = 0 this is the Front view's mapping (TreeState.spot(frontX:y:)).

import Foundation

public extension Tree {
    /// How far (degrees) the head's bearing must move before the console turns the picture (hysteresis).
    static let reaimDegrees = 10.0
    /// The picture's bearing is rounded to this many degrees when it is re-aimed.
    static let bearingStepDegrees = 5.0

    /// Whether a spot at this angle is on the half of the tree facing a viewer at bearing `b`.
    static func facesViewer(_ angle: Double, bearing b: Double) -> Bool { cos(angle - b) >= -1e-9 }

    /// Smallest difference between two angles, radians in [0, π].
    static func angleDistance(_ a: Double, _ b: Double) -> Double {
        let d = normalizeAngle(a - b)
        return d > .pi ? 2 * .pi - d : d
    }

    /// The bearing the picture should use: `current` while the head stays within `reaimDegrees` of it; otherwise
    /// (or the first time) the head's bearing rounded to `bearingStepDegrees`. nil when there is no head bearing.
    static func stableBearing(current: Double?, raw: Double?) -> Double? {
        guard let raw else { return nil }
        if let current, angleDistance(current, raw) <= reaimDegrees * .pi / 180 { return current }
        let step = bearingStepDegrees * .pi / 180
        return normalizeAngle((raw / step).rounded() * step)
    }

    /// Where the viewer is relative to the tree, in room words: "front", "front-right", "right", "back-right",
    /// "back", "back-left", "left", "front-left" (eight 45° sectors of the bearing).
    static func sideWord(_ bearing: Double) -> String {
        let words = ["front", "front-right", "right", "back-right", "back", "back-left", "left", "front-left"]
        let sector = Int((normalizeAngle(bearing) / (.pi / 4)).rounded()) % 8
        return words[sector]
    }

    /// "(my side)" or "(far side from me)" for a menu item hanging at this angle; "" without a bearing.
    static func sideSuffix(_ angle: Double, bearing: Double?) -> String {
        guard let bearing else { return "" }
        return facesViewer(angle, bearing: bearing) ? " (my side)" : " (far side from me)"
    }

    /// "upper left, my side" / "middle, far side": the height third of t (lower, middle, upper), left / right as
    /// the viewer sees it (|sin(a − b)| > 1/3; centre left out), and which half. Without a bearing the front of
    /// the room is the viewer and the side reads "front side" / "back side".
    static func spotWords(_ spot: TreeSpot, bearing: Double?) -> String {
        let b = bearing ?? 0
        let v = spot.t < 1.0 / 3 ? "lower" : spot.t < 2.0 / 3 ? "middle" : "upper"
        let s = sin(spot.angle - b)
        let h = s < -1.0 / 3 ? " left" : s > 1.0 / 3 ? " right" : ""
        let near = facesViewer(spot.angle, bearing: b)
        let side = bearing == nil ? (near ? "front side" : "back side") : (near ? "my side" : "far side")
        return "\(v)\(h), \(side)"
    }
}

public extension TreeState {
    /// Bearing from the trunk to a room point (ornament-angle convention), nil within 1 cm of the trunk's axis.
    func bearing(to p: Vec3) -> Double? {
        let dx = p.x - base.x, dz = p.z - base.z
        guard (dx * dx + dz * dz).squareRoot() > 0.01 else { return nil }
        return Tree.normalizeAngle(atan2(dx, -dz))
    }

    /// Horizontal distance from the trunk's axis to a room point.
    func horizontalDistance(to p: Vec3) -> Double {
        let dx = p.x - base.x, dz = p.z - base.z
        return (dx * dx + dz * dz).squareRoot()
    }

    /// The bearing of the connected headset's head from this tree, or nil (no headset, no pose, at the trunk).
    func headBearing(in s: RoomState) -> Double? {
        guard let hs = s.headset, hs.connected, let head = hs.head else { return nil }
        return bearing(to: head.pos)
    }

    /// A spot as seen from bearing `b`: sideways u (+ = the viewer's right), height y, and whether it is on the
    /// half facing the viewer.
    func sideView(_ spot: TreeSpot, bearing b: Double) -> (u: Double, y: Double, near: Bool) {
        let tt = min(Tree.maxOrnamentT, max(0, spot.t))
        return (radius(at: tt) * sin(spot.angle - b), y(at: tt), Tree.facesViewer(spot.angle, bearing: b))
    }

    /// A room point as seen from bearing `b` (for the wire and pointing marker): sideways u and height y, and
    /// whether it is on the viewer's side of the trunk's axis.
    func sideView(point p: Vec3, bearing b: Double) -> (u: Double, y: Double, near: Bool) {
        let dx = p.x - base.x, dz = p.z - base.z
        let u = dx * cos(b) + dz * sin(b)
        let toward = dx * sin(b) - dz * cos(b)
        return (u, p.y, toward >= -1e-9)
    }

    /// A click at (u, y) on the picture seen from bearing `b` → the spot on the half facing the viewer. nil
    /// outside the foliage triangle grown by `slack` metres.
    func spot(sideU u: Double, y: Double, bearing b: Double, slack: Double = 0) -> TreeSpot? {
        let span = height - trunkHeight
        let raw = (y - foliageBottomY) / span
        guard raw >= -slack / span, raw <= 1 + slack / span else { return nil }
        let t = Tree.clamp01(raw)
        let r = radius(at: t)
        guard abs(u) <= r + slack else { return nil }
        let s = r > 1e-9 ? max(-1, min(1, u / r)) : 0
        return TreeSpot(angle: Tree.normalizeAngle(b + asin(s)), t: t)
    }

    /// The picture's heading: "Tree 1, seen from where I stand (I am 1.8 m away, to its back-left)", or the
    /// fallback that shows the side facing the front of the room and says why.
    func sideViewTitle(bearing: Double?, in s: RoomState) -> String {
        guard let hs = s.headset, hs.connected else {
            return "\(name): Headset not connected: showing the side facing the front of the room"
        }
        guard let head = hs.head else {
            return "\(name): Headset waiting for its pose: showing the side facing the front of the room"
        }
        guard let bearing else {
            return "\(name): I am at its trunk: showing the side facing the front of the room"
        }
        let d = horizontalDistance(to: head.pos)
        return "\(name), seen from where I stand (I am \(String(format: "%.1f", d)) m away, to its \(Tree.sideWord(bearing)))"
    }

    /// Ball and light counts on the half facing bearing b and on the other half: "5 balls, 2 lights".
    func sideCounts(bearing b: Double) -> (near: String, far: String) {
        func n(_ k: Int, _ w: String) -> String { "\(k) \(w)\(k == 1 ? "" : "s")" }
        func side(_ near: Bool) -> String {
            let os = ornaments.filter { Tree.facesViewer($0.angle, bearing: b) == near }
            let l = os.filter(\.isLight).count
            return "\(n(os.count - l, "ball")), \(n(l, "light"))"
        }
        return (side(true), side(false))
    }

    /// The strip's second line. With a head bearing: "My side: 5 balls, 2 lights · far side: 2 balls, 0 lights
    /// (zoom to Tree 1 to see my side)"; without: the front / back halves (`sidesText`).
    func sidesText(bearing: Double?) -> String {
        guard let bearing else { return sidesText }
        let c = sideCounts(bearing: bearing)
        return "My side: \(c.near) · far side: \(c.far) (zoom to \(name) to see my side)"
    }
}

public extension RoomMath {
    /// "Tree 1, upper left, my side" when the hand points at a tree still in the state (bearing from the head now).
    static func treePointingSpot(_ h: HandState, _ s: RoomState) -> String? {
        guard let p = h.targetTree, let t = s.tree(id: p.tree) else { return nil }
        return "\(t.name), \(Tree.spotWords(p.spot, bearing: t.headBearing(in: s)))"
    }
}
