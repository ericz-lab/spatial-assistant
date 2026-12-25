// Room / layer / view maths for the control surfaces. A port of shared/coords.ts
// (same definitions and thresholds; see docs/protocol.md), plus the two 2D views
// the Mac app draws:
//
// - Front view: one depth layer seen from the front. u (0..1) left to right is x,
//   v (0..1) top to bottom is y from the ceiling down: x = u * width, y = (1 - v) * height.
// - Top view: the whole room seen from above, far wall at the top. u is x,
//   v top to bottom goes from the back wall to the front: x = u * width, z = (1 - v) * depth.

import Foundation

public enum RoomMath {
    /// Within this half-angle of the head's forward vector a point counts as "Likely in view".
    public static let inViewHalfAngleDeg = 45.0
    /// "Come back to me" puts the cursor this far in front of the head.
    public static let comeBackDistance = 0.6
    /// While following a hand the server keeps the cursor this far above the fingertip (FOLLOW_HAND_OFFSET).
    public static let followHandOffset = 0.08
    /// "Step the way I'm pointing" moves the cursor this far.
    public static let stepDistance = 0.30
    public static let minLayers = 1
    public static let maxLayers = 64

    public static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)) }

    // MARK: layers

    public static func layerThickness(_ room: RoomSize, _ layerCount: Int) -> Double {
        room.depth / Double(max(1, layerCount))
    }

    /// Centre depth of a 1-based layer; out-of-range layers clamp.
    public static func layerCenterZ(_ layer: Int, _ room: RoomSize, _ layerCount: Int) -> Double {
        let n = max(1, layerCount)
        let i = min(max(layer, 1), n)
        return (Double(i) - 0.5) * room.depth / Double(n)
    }

    /// 1-based layer containing depth z; points outside the box map to the nearest layer.
    /// A point exactly on a boundary belongs to the deeper layer.
    public static func zToLayer(_ z: Double, _ room: RoomSize, _ layerCount: Int) -> Int {
        let n = max(1, layerCount)
        guard room.depth > 0 else { return 1 }
        let i = Int((z / room.depth * Double(n)).rounded(.down)) + 1
        return min(max(i, 1), n)
    }

    /// First and last layer of a box with centre depth z and depth d (d = 0: the layer of z).
    public static func layerSpan(z: Double, d: Double, _ room: RoomSize, _ layerCount: Int) -> ClosedRange<Int> {
        let half = max(0, d) / 2
        let first = zToLayer(z - half, room, layerCount)
        guard half > 0 else { return first...first }
        let t = layerThickness(room, layerCount)
        let lastRaw = Int(((z + half) / t - 1e-9).rounded(.up))
        let last = min(max(max(first, lastRaw), 1), max(1, layerCount))
        return first...last
    }

    public static func layers(of lm: Landmark, _ room: RoomSize, _ layerCount: Int) -> ClosedRange<Int> {
        layerSpan(z: lm.z, d: lm.d, room, layerCount)
    }

    /// Whether a cube reaches into a layer's slab (same test the web console used).
    public static func cube(_ o: CubeObject, touchesLayer layer: Int, _ room: RoomSize, _ layerCount: Int) -> Bool {
        let zc = layerCenterZ(layer, room, layerCount)
        return abs(o.z - zc) <= o.size / 2 + layerThickness(room, layerCount) / 2
    }

    // MARK: 2D views

    /// Front view: grid point (u, v in 0..1, v from the top) to room x, y.
    public static func frontUVToXY(u: Double, v: Double, _ room: RoomSize) -> (x: Double, y: Double) {
        (clamp(u, 0, 1) * room.width, (1 - clamp(v, 0, 1)) * room.height)
    }

    /// Front view: room x, y to grid u, v (not clamped).
    public static func frontXYToUV(x: Double, y: Double, _ room: RoomSize) -> (u: Double, v: Double) {
        (x / room.width, 1 - y / room.height)
    }

    /// Top view: grid point (u, v in 0..1, v from the top = back wall) to room x, z.
    public static func topUVToXZ(u: Double, v: Double, _ room: RoomSize) -> (x: Double, z: Double) {
        (clamp(u, 0, 1) * room.width, (1 - clamp(v, 0, 1)) * room.depth)
    }

    /// Top view: room x, z to grid u, v (not clamped).
    public static func topXZToUV(x: Double, z: Double, _ room: RoomSize) -> (u: Double, v: Double) {
        (x / room.width, 1 - z / room.depth)
    }

    // MARK: surfaces (tables and seats; same as shared/coords.ts)

    /// The server keeps the cursor at least this far above a table or seat top it is over (CURSOR_SURFACE_CLEARANCE).
    public static let cursorSurfaceClearance = 0.08
    /// The cursor's centre never goes below this height (CURSOR_MIN_Y): the sprite's radius 0.06 m plus its 0.008 m bob.
    public static let cursorMinY = 0.07

    /// Kind `table` or `seat`, or no kind and the scan's auto name `Table N` / `Seat N`.
    public static func isSurface(_ lm: Landmark) -> Bool {
        if let k = lm.kind { return k == "table" || k == "seat" }
        let parts = lm.name.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "Table" || parts[0] == "Seat",
              let n = Int(parts[1]), n > 0, String(n) == parts[1] else { return false }
        return true
    }

    /// Height of a landmark box's top face.
    public static func surfaceTop(_ lm: Landmark) -> Double { lm.y + lm.h / 2 }

    /// The surface whose x/z footprint contains (x, z) (edges included); the highest top if several.
    public static func surfaceAt(_ landmarks: [Landmark], x: Double, z: Double) -> Landmark? {
        var best: Landmark?
        for lm in landmarks where isSurface(lm) && abs(x - lm.x) <= lm.w / 2 && abs(z - lm.z) <= lm.d / 2 {
            if best == nil || surfaceTop(lm) > surfaceTop(best!) { best = lm }
        }
        return best
    }

    /// Over a surface and lower than its top + `cursorSurfaceClearance`: raised to that height.
    public static func liftAboveSurfaces(_ p: Vec3, _ landmarks: [Landmark]) -> Vec3 {
        guard let s = surfaceAt(landmarks, x: p.x, z: p.z) else { return p }
        let minY = surfaceTop(s) + cursorSurfaceClearance
        return p.y < minY ? Vec3(p.x, minY, p.z) : p
    }

    /// Where the server puts the cursor for a cursor.set to p: in the room, off the floor, above surfaces.
    public static func placeCursor(_ p: Vec3, _ room: RoomSize, _ landmarks: [Landmark]) -> Vec3 {
        let c = clampToRoom(p, room)
        let low = Vec3(c.x, max(c.y, min(cursorMinY, room.height)), c.z)
        let l = liftAboveSurfaces(low, landmarks)
        return l.y > room.height ? Vec3(l.x, room.height, l.z) : l
    }

    // MARK: pointing at tables and seats

    /// Where a pointing ray lands: the nearest table or seat box it enters (any face), else the
    /// room-box hit (`RoomGeometry.rayBoxHit`); nil when it misses the room. Same as shared/coords.ts pointingHit.
    public static func pointingHit(origin o: Vec3, direction: Vec3, _ room: RoomSize,
                                   _ landmarks: [Landmark]) -> (target: Vec3, landmark: Landmark?)? {
        guard let boxHit = RoomGeometry.rayBoxHit(origin: o, direction: direction, room: room) else { return nil }
        let d = normalized(direction)
        var best: (t: Double, lm: Landmark)?
        for lm in landmarks where isSurface(lm) {
            if let t = rayEnterBox(o, d, lm), best == nil || t < best!.t { best = (t, lm) }
        }
        guard let best else { return (boxHit, nil) }
        return (clampToRoom(Vec3(o.x + d.x * best.t, o.y + d.y * best.t, o.z + d.z * best.t), room), best.lm)
    }

    /// Distance along unit ray `d` from `o` to where it enters the landmark's box; nil on a miss
    /// or when `o` is inside the box.
    static func rayEnterBox(_ o: Vec3, _ d: Vec3, _ lm: Landmark) -> Double? {
        let lo = [lm.x - lm.w / 2, lm.y - lm.h / 2, lm.z - lm.d / 2]
        let hi = [lm.x + lm.w / 2, lm.y + lm.h / 2, lm.z + lm.d / 2]
        let oa = [o.x, o.y, o.z], va = [d.x, d.y, d.z]
        var tNear = -Double.infinity, tFar = Double.infinity
        for i in 0..<3 {
            if abs(va[i]) < 1e-12 {
                if oa[i] < lo[i] || oa[i] > hi[i] { return nil }
                continue
            }
            var t1 = (lo[i] - oa[i]) / va[i], t2 = (hi[i] - oa[i]) / va[i]
            if t1 > t2 { swap(&t1, &t2) }
            tNear = max(tNear, t1); tFar = min(tFar, t2)
            if tNear > tFar { return nil }
        }
        return tNear >= 0 ? tNear : nil
    }

    /// A point counts as near a side of a table or seat within this distance (m), or a quarter
    /// of that side's length if smaller (so a small seat is not "near" everything).
    public static let nearEdgeDistance = 0.15

    /// Where on a table or seat a point is, in grid words (left/right = x, front = small z):
    /// "Table 2, near front-left corner", "Table 2, front edge", or "Table 2, top".
    public static func landmarkSpot(_ lm: Landmark, at p: Vec3) -> String {
        let tx = min(nearEdgeDistance, lm.w / 4), tz = min(nearEdgeDistance, lm.d / 4)
        let xWord = p.x - (lm.x - lm.w / 2) <= tx ? "left" : (lm.x + lm.w / 2) - p.x <= tx ? "right" : nil
        let zWord = p.z - (lm.z - lm.d / 2) <= tz ? "front" : (lm.z + lm.d / 2) - p.z <= tz ? "back" : nil
        switch (zWord, xWord) {
        case let (z?, x?): return "\(lm.name), near \(z)-\(x) corner"
        case let (z?, nil): return "\(lm.name), \(z) edge"
        case let (nil, x?): return "\(lm.name), \(x) edge"
        case (nil, nil): return "\(lm.name), top"
        }
    }

    /// The text of a hand's target: on a tree still in the state, "Tree 1, upper left, my side"
    /// (`treePointingSpot`); on a landmark still in the state, its `landmarkSpot` text.
    public static func pointingSpot(_ h: HandState, _ s: RoomState) -> String? {
        if let tree = treePointingSpot(h, s) { return tree }
        guard let id = h.targetLandmark, let t = h.target, let lm = s.landmarks.first(where: { $0.id == id }) else { return nil }
        return landmarkSpot(lm, at: t)
    }

    // MARK: head

    public static func clampToRoom(_ p: Vec3, _ room: RoomSize) -> Vec3 { RoomGeometry.clamp(p, to: room) }

    static func normalized(_ v: Vec3) -> Vec3 {
        let l = (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
        return l > 0 ? Vec3(v.x / l, v.y / l, v.z / l) : Vec3(0, 0, 1)
    }

    /// Angle in degrees between the head's forward vector and the direction from head to point.
    public static func angleFromForwardDeg(head: Vec3, forward: Vec3, point: Vec3) -> Double {
        let to = Vec3(point.x - head.x, point.y - head.y, point.z - head.z)
        if to.x == 0 && to.y == 0 && to.z == 0 { return 0 }
        let a = normalized(forward), b = normalized(to)
        let c = clamp(a.x * b.x + a.y * b.y + a.z * b.z, -1, 1)
        return acos(c) * 180 / .pi
    }

    public static func isInView(head: Vec3, forward: Vec3, point: Vec3, halfAngleDeg: Double = inViewHalfAngleDeg) -> Bool {
        angleFromForwardDeg(head: head, forward: forward, point: point) <= halfAngleDeg
    }

    static let horizon = ["front", "front right", "right", "back right", "back", "back left", "left", "front left"]

    /// "front", "front left", ..., "up", "down" — see facingLabel in shared/coords.ts.
    public static func facingLabel(_ forward: Vec3) -> String {
        let horiz = (forward.x * forward.x + forward.z * forward.z).squareRoot()
        if abs(forward.y) > horiz { return forward.y > 0 ? "up" : "down" }
        let az = atan2(forward.x, -forward.z)
        let sector = Int((az / (.pi / 4)).rounded())
        return horizon[((sector % 8) + 8) % 8]
    }

    /// Point `dist` metres in front of the head, clamped into the room.
    public static func pointInFront(head: Vec3, forward: Vec3, _ room: RoomSize, dist: Double = comeBackDistance) -> Vec3 {
        let f = normalized(forward)
        return clampToRoom(Vec3(head.x + f.x * dist, head.y + f.y * dist, head.z + f.z * dist), room)
    }

    // MARK: status lines (Slice wording)

    /// "Layer 15 · Facing front left", "Not connected", or "Connected · waiting for pose", with
    /// " · 2 headsets connected, using the one with hand tracking" appended when more than one is open.
    public static func headsetStatus(_ s: RoomState) -> String {
        guard let hs = s.headset, hs.connected else { return "Not connected" }
        let base: String
        if let head = hs.head {
            base = "Layer \(zToLayer(head.pos.z, s.room, s.layerCount)) · Facing \(facingLabel(head.forward))"
        } else {
            base = "Connected · waiting for pose"
        }
        guard let n = hs.count, n >= 2 else { return base }
        let tracked = hs.hands.map { handTracked($0.left) || handTracked($0.right) } ?? false
        let which = hs.head == nil ? "waiting for one to send a pose"
            : tracked ? "using the one with hand tracking" : "using one (no hands in view)"
        return "\(base) · \(n) headsets connected, \(which)"
    }

    private static func handTracked(_ h: HandState) -> Bool { h.indexTip != nil || h.palm != nil }

    /// "Layer 9 · 0.97 m · Likely in view" (just "Layer 9" without a head pose).
    public static func cursorStatus(_ s: RoomState) -> String {
        let layer = zToLayer(s.cursor.z, s.room, s.layerCount)
        guard let hs = s.headset, hs.connected, let head = hs.head else { return "Layer \(layer)" }
        let d = head.pos.distance(to: s.cursor)
        let view = isInView(head: head.pos, forward: head.forward, point: s.cursor) ? "Likely in view" : "Out of view"
        return "Layer \(layer) · \(String(format: "%.2f", d)) m · \(view)"
    }

    /// The hand currently pointing into the box (right wins if both), with its target and the
    /// landmark text when the target is on a table or seat (`pointingSpot`).
    public static func pointingHand(_ s: RoomState) -> (side: String, target: Vec3, spot: String?)? {
        guard let hs = s.headset, hs.connected, hs.head != nil, let hands = hs.hands else { return nil }
        if hands.right.pointing, let t = hands.right.target { return ("Right", t, pointingSpot(hands.right, s)) }
        if hands.left.pointing, let t = hands.left.target { return ("Left", t, pointingSpot(hands.left, s)) }
        return nil
    }

    /// The pointing buttons' subtitle while no hand points.
    public static let notPointingText = "Not pointing — point with one finger, other fingers curled"

    /// "Left · Layer 15 · X 44% Y 73%": x as a share of the width, y of the height; with a
    /// landmark text: "Right · Table 2, near front-left corner · Layer 15".
    public static func pointingSubtitle(side: String, target t: Vec3, spot: String? = nil, _ s: RoomState) -> String {
        let layer = zToLayer(t.z, s.room, s.layerCount)
        if let spot { return "\(side) · \(spot) · Layer \(layer)" }
        let px = Int((clamp(t.x / s.room.width, 0, 1) * 100).rounded())
        let py = Int((clamp(t.y / s.room.height, 0, 1) * 100).rounded())
        return "\(side) · Layer \(layer) · X \(px)% Y \(py)%"
    }

    // MARK: step the way I'm pointing

    /// The pointing hand (right wins, as in `pointingHand`) and the unit direction from its
    /// fingertip to its target. Nil when no hand points or the fingertip is missing.
    public static func pointingDirection(_ s: RoomState) -> (side: String, direction: Vec3)? {
        guard let hs = s.headset, hs.connected, hs.head != nil, let hands = hs.hands else { return nil }
        for (side, h) in [("Right", hands.right), ("Left", hands.left)] {
            guard h.pointing, let tip = h.indexTip, let t = h.target else { continue }
            let d = Vec3(t.x - tip.x, t.y - tip.y, t.z - tip.z)
            let l = (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
            guard l > 1e-9 else { continue }
            return (side, Vec3(d.x / l, d.y / l, d.z / l))
        }
        return nil
    }

    /// The cursor moved `dist` metres along `direction` (normalised here), clamped into the room.
    public static func step(cursor c: Vec3, direction: Vec3, _ room: RoomSize, dist: Double = stepDistance) -> Vec3 {
        let d = normalized(direction)
        return clampToRoom(Vec3(c.x + d.x * dist, c.y + d.y * dist, c.z + d.z * dist), room)
    }

    /// A direction in room words: x is right/left, y up/down, z away (into the room, +z) / toward
    /// (the front wall, -z). "mostly left" when one axis dominates, "left and up" when the
    /// second axis is at least half as strong.
    public static func directionWords(_ d: Vec3) -> String {
        let axes: [(mag: Double, word: String)] = [
            (abs(d.x), d.x >= 0 ? "right" : "left"),
            (abs(d.y), d.y >= 0 ? "up" : "down"),
            (abs(d.z), d.z >= 0 ? "away" : "toward"),
        ].sorted { $0.mag > $1.mag }
        guard axes[0].mag > 0 else { return "nowhere" }
        if axes[1].mag >= axes[0].mag * 0.5 { return "\(axes[0].word) and \(axes[1].word)" }
        return "mostly \(axes[0].word)"
    }

    /// "Right hand · mostly left · 0.30 m".
    public static func stepSubtitle(side: String, direction: Vec3, dist: Double = stepDistance) -> String {
        "\(side) hand · \(directionWords(direction)) · \(String(format: "%.2f", dist)) m"
    }

    // MARK: go to targets

    /// "Go to Chessboard" / "Go to Block Tower" put the cursor this far above the board / tower top.
    public static let goToHoverHeight = 0.15

    /// Above the chessboard's centre (the board's `y` is its top face).
    public static func chessboardHover(_ b: ChessBoardPose) -> Vec3 {
        Vec3(b.x, b.y + goToHoverHeight, b.z)
    }

    /// Height of the tower's top: the highest block top (its centre + half the block height,
    /// as blocks lie flat), or the base plate's top when there are no blocks.
    public static func towerTop(_ t: TowerState) -> Double {
        t.blocks.map { $0.y + t.size.h / 2 }.max() ?? t.base.y
    }

    /// Above the tower's base centre, `goToHoverHeight` over its top.
    public static func towerHover(_ t: TowerState) -> Vec3 {
        Vec3(t.base.x, towerTop(t) + goToHoverHeight, t.base.z)
    }

    /// How far outside a tree's foliage (at mid height) its Go to point is.
    public static let treeGoToClearance = 0.20
    /// Height of a dice set's Go to point over its tray.
    public static let diceGoToHeight = 0.25
    /// How far in front of the browser page its Go to point is.
    public static let browserGoToDistance = 0.25

    /// Go to a tree: beside it at mid height (t = 0.5), `treeGoToClearance` outside the foliage, on the side of the
    /// headset user (their bearing from the trunk), or in front of it (−z) without a head pose. When the room's
    /// walls would push that point into the foliage, the quarter turns to either side and then the far side are
    /// tried; the first that stays outside wins.
    public static func treeGoTo(_ t: TreeState, _ s: RoomState) -> Vec3 {
        let b = t.headBearing(in: s) ?? 0
        let minDist = t.radius(at: 0.5) + 0.05
        var first: Vec3?
        for turn in [0.0, .pi / 2, -.pi / 2, .pi] {
            let p = RoomGeometry.clamp(t.conePoint(angle: b + turn, t: 0.5, out: treeGoToClearance), to: s.room)
            if first == nil { first = p }
            if t.horizontalDistance(to: p) >= minDist { return p }
        }
        return first!
    }

    /// Go to a dice set: `diceGoToHeight` above the middle of its tray.
    public static func diceGoTo(_ d: DiceSet, _ room: RoomSize) -> Vec3 {
        RoomGeometry.clamp(Vec3(d.base.x, d.base.y + diceGoToHeight, d.base.z), to: room)
    }

    /// Go to the browser panel: `browserGoToDistance` in front of the page's centre (the way the page faces).
    public static func browserGoTo(_ b: BrowserState, _ room: RoomSize) -> Vec3 {
        let n = b.normal
        return RoomGeometry.clamp(Vec3(b.pos.x + n.x * browserGoToDistance, b.pos.y, b.pos.z + n.z * browserGoToDistance), to: room)
    }

    /// A Go to subtitle in the landmarks' style: "tree · Layer 12".
    public static func goToSubtitle(_ kind: String, z: Double, _ s: RoomState) -> String {
        "\(kind) · Layer \(zToLayer(z, s.room, s.layerCount))"
    }

    /// A landmark's Go to subtitle: "table · Layer 12", or "Layer 12" without a kind.
    public static func landmarkGoToSubtitle(_ lm: Landmark, _ s: RoomState) -> String {
        let layer = "Layer \(zToLayer(lm.z, s.room, s.layerCount))"
        guard let k = lm.kind, !k.isEmpty else { return layer }
        return "\(k) · \(layer)"
    }

    // MARK: nudge (relative to the user; same as shared/coords.ts nudgeVector / nudge)

    /// `closer` never brings the cursor nearer than this (horizontally) to the head.
    public static let nudgeMinHeadDistance = 0.30

    public enum NudgeDirection: String, CaseIterable, Sendable {
        case left, right, up, down, closer, further
        /// Button title: "Left", "Closer", …
        public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    /// The headset's head pose when a headset is connected and has sent one.
    public static func nudgeHead(_ s: RoomState) -> HeadPose? {
        guard let hs = s.headset, hs.connected else { return nil }
        return hs.head
    }

    /// Unit direction and length of one nudge. With a head pose: f = forward with y zeroed
    /// (straight up/down: +z); right = (f.z, 0, -f.x), left the opposite; up/down = ±y;
    /// further/closer = ± the horizontal head→cursor direction (f when nearer than 0.05 m).
    /// `closer` stops at `nudgeMinHeadDistance` from the head (length 0 when already there).
    /// Without a head pose: room axes (left -x, right +x, further +z, closer -z).
    public static func nudgeVector(_ dir: NudgeDirection, cursor c: Vec3, head: HeadPose?,
                                   dist: Double = stepDistance) -> (direction: Vec3, length: Double) {
        guard let head else {
            switch dir {
            case .left: return (Vec3(-1, 0, 0), dist)
            case .right: return (Vec3(1, 0, 0), dist)
            case .up: return (Vec3(0, 1, 0), dist)
            case .down: return (Vec3(0, -1, 0), dist)
            case .closer: return (Vec3(0, 0, -1), dist)
            case .further: return (Vec3(0, 0, 1), dist)
            }
        }
        let fl = (head.forward.x * head.forward.x + head.forward.z * head.forward.z).squareRoot()
        let f = fl < 0.1 ? Vec3(0, 0, 1) : Vec3(head.forward.x / fl, 0, head.forward.z / fl)
        let dx = c.x - head.pos.x, dz = c.z - head.pos.z
        let h = (dx * dx + dz * dz).squareRoot()
        let u = h < 0.05 ? f : Vec3(dx / h, 0, dz / h)
        switch dir {
        case .right: return (Vec3(f.z, 0, -f.x), dist)
        case .left: return (Vec3(-f.z, 0, f.x), dist)
        case .up: return (Vec3(0, 1, 0), dist)
        case .down: return (Vec3(0, -1, 0), dist)
        case .further: return (u, dist)
        case .closer: return (Vec3(-u.x, 0, -u.z), min(dist, max(0, h - nudgeMinHeadDistance)))
        }
    }

    /// The cursor after one nudge, clamped into the room (the server's placeCursor still lifts it).
    public static func nudge(_ dir: NudgeDirection, cursor c: Vec3, head: HeadPose?, _ room: RoomSize,
                             dist: Double = stepDistance) -> Vec3 {
        let (d, l) = nudgeVector(dir, cursor: c, head: head, dist: dist)
        return clampToRoom(Vec3(c.x + d.x * l, c.y + d.y * l, c.z + d.z * l), room)
    }

    /// Why a nudge button is disabled: "Already next to you" when `closer` cannot move; else nil.
    public static func nudgeDisabledReason(_ dir: NudgeDirection, cursor c: Vec3, head: HeadPose?) -> String? {
        guard dir == .closer, head != nil, nudgeVector(dir, cursor: c, head: head).length < 1e-6 else { return nil }
        return "Already next to you"
    }

    /// "0.30 m per click · left/right as you (the headset wearer) see it", or
    /// "0.30 m per click · room axes (no headset)".
    public static func nudgeSubtitle(head: HeadPose?, dist: Double = stepDistance) -> String {
        let d = String(format: "%.2f m per click", dist)
        return head == nil ? "\(d) · room axes (no headset)" : "\(d) · left/right as you (the headset wearer) see it"
    }

    /// "Nudge cursor left 0.30 m, as the user sees it" / "… 0.30 m, along the room axes".
    public static func nudgeAccessibilityLabel(_ dir: NudgeDirection, head: HeadPose?, dist: Double = stepDistance) -> String {
        let what: String
        switch dir {
        case .closer: what = head == nil ? "closer (toward the front wall)" : "closer to the user"
        case .further: what = head == nil ? "further (toward the back wall)" : "further from the user"
        default: what = dir.rawValue
        }
        return "Nudge cursor \(what) \(String(format: "%.2f", dist)) m, " + (head == nil ? "along the room axes" : "as the user sees it")
    }

    // MARK: follow

    /// The hand the server follows in "hand" mode ("left" / "right"), as the server publishes it
    /// in `state.followHand`; nil when not following a hand or no hand was seen yet.
    public static func followedHand(_ s: RoomState) -> String? {
        s.follow == .hand ? s.followHand : nil
    }

    /// "Following: your right hand", "Following: 0.60 m in front of you", "Following: off", or why
    /// the cursor is not moving: "Following: hand not in view — cursor is waiting",
    /// "Following: your right hand is not in view — cursor is waiting",
    /// "Following: you — no headset pose, cursor is waiting".
    public static func followStatus(_ s: RoomState) -> String {
        switch s.follow {
        case .off:
            return "Following: off"
        case .hand:
            guard s.headset?.connected == true, let side = followedHand(s) else {
                return "Following: hand not in view — cursor is waiting"
            }
            let hands = s.headset?.hands
            let tracked = (side == "right" ? hands?.right.indexTip : hands?.left.indexTip) != nil
            return tracked ? "Following: your \(side) hand" : "Following: your \(side) hand is not in view — cursor is waiting"
        case .head:
            guard s.headset?.connected == true, s.headset?.head != nil else {
                return "Following: you — no headset pose, cursor is waiting"
            }
            return String(format: "Following: %.2f m in front of you", comeBackDistance)
        }
    }

    // MARK: chessboard footprint

    /// Corners of the board slab (10 x 11 cells) on the floor plan, as room (x, z).
    public static func boardCorners(_ b: ChessBoardPose) -> [(x: Double, z: Double)] {
        let hw = 5 * b.cell, hd = 5.5 * b.cell
        return [(-hw, -hd), (hw, -hd), (hw, hd), (-hw, hd)].map { l in
            let p = b.localToRoom(lx: l.0, lz: l.1)
            return (p.x, p.z)
        }
    }

    /// The x range the board slab covers inside the depth band zMin..zMax, or nil if it misses it.
    public static func boardXRange(_ b: ChessBoardPose, zMin: Double, zMax: Double) -> ClosedRange<Double>? {
        let poly = boardCorners(b)
        var xs: [Double] = []
        for i in 0..<poly.count {
            let a = poly[i], c = poly[(i + 1) % poly.count]
            if a.z >= zMin && a.z <= zMax { xs.append(a.x) }
            for zc in [zMin, zMax] where (a.z - zc) * (c.z - zc) < 0 {
                let t = (zc - a.z) / (c.z - a.z)
                xs.append(a.x + (c.x - a.x) * t)
            }
        }
        guard let lo = xs.min(), let hi = xs.max() else { return nil }
        return lo...hi
    }
}
