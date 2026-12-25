// Automatic room calibration: fit the room box and furniture boxes to the planes
// ARKit detected (PlaneDetectionProvider), instead of two pinches.
//
// Input is plain values (world space, right-handed, y up, metres): each plane's
// class, alignment and boundary points, plus the head's position and forward.
// Output is the same `RoomFrame` two-pinch calibration produces (origin at the
// front-left-floor corner, depth = room +z = "into the room"), furniture as
// axis-aligned boxes in room coordinates (landmark semantics: centre + w/h/d),
// and readable text about what the fit is based on.

import Foundation
import simd

/// One detected plane, already in world space.
public struct ScannedPlane: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, CaseIterable {
        case wall, floor, ceiling, table, seat, door, window, other
    }
    public enum Alignment: Hashable, Sendable { case horizontal, vertical, slanted }

    public var kind: Kind
    public var alignment: Alignment
    /// Boundary (or mesh) points of the plane, world space. At least 3 for a usable plane.
    public var points: [SIMD3<Float>]

    public init(kind: Kind, alignment: Alignment, points: [SIMD3<Float>]) {
        self.kind = kind; self.alignment = alignment; self.points = points
    }

    /// Rectangle corners from a centre, two in-plane unit axes and the side lengths along them.
    public init(kind: Kind, alignment: Alignment, center: SIMD3<Float>,
                axisU: SIMD3<Float>, axisV: SIMD3<Float>, sizeU: Float, sizeV: Float) {
        let u = axisU * (sizeU / 2), v = axisV * (sizeV / 2)
        self.init(kind: kind, alignment: alignment,
                  points: [center - u - v, center + u - v, center + u + v, center - u + v])
    }
}

/// A furniture box proposed by the scan, in room coordinates (same meaning as a landmark).
public struct ScannedFurniture: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, CaseIterable {
        case table, seat, door, window
        public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    public var kind: Kind
    public var name: String
    /// Box centre, room coordinates.
    public var center: Vec3
    /// Sizes along room x, y, z.
    public var w: Double, h: Double, d: Double

    public init(kind: Kind, name: String, center: Vec3, w: Double, h: Double, d: Double) {
        self.kind = kind; self.name = name; self.center = center; self.w = w; self.h = h; self.d = d
    }
}

public struct RoomScanResult: Hashable, Sendable {
    public var frame: RoomFrame
    public var furniture: [ScannedFurniture]
    public var floorFound: Bool
    public var ceilingFound: Bool
    public var wallCount: Int
    /// Room sides (`left`, `right`, `front`, `back`) with no wall near them: taken from the floor extent or a default.
    public var guessedSides: [String]
    /// Other things the fit had to guess, as short sentences.
    public var notes: [String]

    public var size: RoomSize { frame.size }

    /// e.g. `floor, ceiling, 3 walls, 2 tables, 1 seat, 1 door`, or `nothing yet`.
    public var foundText: String {
        var parts: [String] = []
        if floorFound { parts.append("floor") }
        if ceilingFound { parts.append("ceiling") }
        if wallCount > 0 { parts.append(Self.count(wallCount, "wall")) }
        for k in ScannedFurniture.Kind.allCases {
            let n = furniture.filter { $0.kind == k }.count
            if n > 0 { parts.append(Self.count(n, k.rawValue)) }
        }
        return parts.isEmpty ? "nothing yet" : parts.joined(separator: ", ")
    }

    /// e.g. `4.12 m wide x 2.60 m high x 5.30 m deep`.
    public var sizeText: String {
        String(format: "%.2f m wide x %.2f m high x %.2f m deep", size.width, size.height, size.depth)
    }

    /// Notes plus the guessed sides, one sentence each.
    public var guessText: String? {
        var all = notes
        if !guessedSides.isEmpty {
            all.append("No wall seen at the \(guessedSides.joined(separator: ", ")) side\(guessedSides.count > 1 ? "s" : ""), so \(guessedSides.count > 1 ? "they come" : "it comes") from the floor or a default.")
        }
        return all.isEmpty ? nil : all.joined(separator: " ")
    }

    private static func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
}

public enum RoomScanFitter {
    /// Room sides are clamped to this range (the server's minimum is 0.5 m).
    public static let minSide = 0.5
    public static let maxSide = 12.0
    /// Planes smaller than this on a side are ignored.
    public static let minPlaneSide: Float = 0.2
    /// Assumed eye height above the floor when no floor plane is found.
    public static let assumedEyeHeight: Float = 1.6
    public static let defaultHeight = 2.5
    /// A wall counts as closing a side when it is within this distance of that side.
    public static let wallSideTolerance: Float = 0.3
    /// Thickness given to door and window boxes.
    public static let thinBox = 0.05
    /// At most this many furniture boxes (the server allows 100 landmarks in all).
    public static let maxFurniture = 40

    /// Names the scan gives to furniture: `Table 3`, `Seat 1`, `Door 2`, `Window 1`; also the console's split parts of
    /// them (`Seat 1 B`, a letter B–Z, and `Seat 1 B B` from an older console that added a letter per split), so a new
    /// scan replaces those too.
    public static func isAutoLandmarkName(_ name: String) -> Bool {
        let parts = partBaseName(name).split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, let n = Int(parts[1]), n > 0, String(n) == parts[1] else { return false }
        return ScannedFurniture.Kind.allCases.contains { $0.title == parts[0] }
    }

    /// The name a split part belongs to: every trailing ` B` … ` Z` taken off (`Seat 1 B` and `Seat 1 B B` → `Seat 1`).
    /// A name that is only a letter is kept.
    public static func partBaseName(_ name: String) -> String {
        var s = Substring(name)
        while s.count >= 3, let last = s.unicodeScalars.last, last.value >= 66, last.value <= 90,
              s.unicodeScalars.dropLast().last == " " {
            let base = s.dropLast(2)
            if base.isEmpty || base.hasSuffix(" ") { break }
            s = base
        }
        return String(s)
    }

    public static func fit(planes: [ScannedPlane], headPosition: SIMD3<Float>,
                           headForward: SIMD3<Float>?) -> RoomScanResult {
        var notes: [String] = []
        let usable = planes.filter { $0.points.count >= 3 }

        // Floor: the lowest large floor plane (else the largest floor plane).
        let floors = usable.filter { $0.kind == .floor && $0.alignment == .horizontal }
            .map { (plane: $0, y: meanY($0.points), area: footprintArea($0.points)) }
            .filter { $0.y < headPosition.y - 0.3 }
        let floor = floors.filter { $0.area >= 0.5 }.min { $0.y < $1.y } ?? floors.max { $0.area < $1.area }
        let floorY: Float
        if let floor { floorY = floor.y } else {
            floorY = headPosition.y - assumedEyeHeight
            notes.append(String(format: "Floor not seen yet, so it is guessed %.1f m below your eyes.", assumedEyeHeight))
        }

        // Ceiling: the largest ceiling plane at a sensible height above the floor.
        let ceiling = usable.filter { $0.kind == .ceiling && $0.alignment == .horizontal }
            .map { (y: meanY($0.points), area: footprintArea($0.points)) }
            .filter { Double($0.y - floorY) >= 1.0 && Double($0.y - floorY) <= maxSide }
            .max { $0.area < $1.area }
        let height: Double
        if let ceiling { height = Double(ceiling.y - floorY) } else {
            height = defaultHeight
            notes.append(String(format: "Ceiling not seen yet, so the height is %.1f m.", defaultHeight))
        }

        // Walls: vertical planes classified wall, with their horizontal direction and size.
        struct Wall { var points: [SIMD3<Float>]; var angle: Float; var weight: Float }
        let walls: [Wall] = usable.filter { $0.kind == .wall && $0.alignment == .vertical }.compactMap { p in
            let (angle, length) = principalAxis(p.points)
            let ys = p.points.map(\.y)
            let tall = (ys.max() ?? 0) - (ys.min() ?? 0)
            guard length >= minPlaneSide, tall >= minPlaneSide else { return nil }
            return Wall(points: p.points, angle: angle, weight: length * tall)
        }

        // Dominant wall direction, folding directions 90 degrees apart together (angle * 4).
        var family: Float
        let flatForward = headForward.map { SIMD2<Float>($0.x, $0.z) }.flatMap { simd_length($0) > 0.1 ? simd_normalize($0) : nil }
        if !walls.isEmpty {
            var acc = SIMD2<Float>.zero
            for w in walls { acc += w.weight * SIMD2(cos(4 * w.angle), sin(4 * w.angle)) }
            family = atan2(acc.y, acc.x) / 4
        } else {
            family = flatForward.map { atan2($0.y, $0.x) } ?? atan2(-1, 0)
            notes.append("No walls seen yet, so the box is lined up with where you look.")
        }
        // Of the four axis directions, depth is the one closest to where the user faces.
        let facing = flatForward ?? SIMD2<Float>(0, -1)
        if flatForward == nil { notes.append("Look into the room (not up or down) to set which side is the front.") }
        var best = family, bestDot = -Float.infinity
        for k in 0..<4 {
            let a = family + Float(k) * .pi / 2
            let dot = simd_dot(SIMD2(cos(a), sin(a)), facing)
            if dot > bestDot { bestDot = dot; best = a }
        }
        let depthDir = SIMD3<Float>(cos(best), 0, sin(best))
        let yaw = RoomFrame.yaw(facing: depthDir) ?? 0

        // Extents: bounding rectangle of wall and floor points in that orientation.
        let probe = RoomFrame(origin: SIMD3(0, floorY, 0), yaw: yaw, size: .default)
        let floorPoints = usable.filter { $0.kind == .floor && $0.alignment == .horizontal && abs(meanY($0.points) - floorY) < 0.15 }
            .flatMap(\.points)
        let wallLocal = walls.map { $0.points.map { probe.worldToRoom($0) } }
        let all = wallLocal.flatMap { $0 } + floorPoints.map { probe.worldToRoom($0) }
        var lo = SIMD2<Double>(.infinity, .infinity), hi = SIMD2<Double>(-.infinity, -.infinity)
        for p in all { lo = simd_min(lo, SIMD2(p.x, p.z)); hi = simd_max(hi, SIMD2(p.x, p.z)) }
        if all.isEmpty {
            // Nothing to measure: the default 4 x 4 m with the user at the middle of the front edge.
            let h = probe.worldToRoom(headPosition)
            lo = SIMD2(h.x - 2, h.z); hi = SIMD2(h.x + 2, h.z + 4)
        }
        // Clamp each side to [minSide, maxSide] about its centre.
        for i in 0..<2 {
            let c = (lo[i] + hi[i]) / 2
            let s = min(max(hi[i] - lo[i], minSide), maxSide)
            lo[i] = c - s / 2; hi[i] = c + s / 2
        }
        let size = RoomSize(width: hi.x - lo.x, height: min(max(height, minSide), maxSide), depth: hi.y - lo.y)

        // Which sides have a wall near them (a wall parallel to that side).
        var guessed: [String] = []
        let sides: [(name: String, axis: Int, value: Double)] = [
            ("left", 0, lo.x), ("right", 0, hi.x), ("front", 1, lo.y), ("back", 1, hi.y),
        ]
        for side in sides {
            let closed = wallLocal.contains { pts in
                let vals = pts.map { side.axis == 0 ? $0.x : $0.z }
                let other = pts.map { side.axis == 0 ? $0.z : $0.x }
                let spread = (vals.max()! - vals.min()!), run = (other.max()! - other.min()!)
                let mean = vals.reduce(0, +) / Double(vals.count)
                return spread < run && abs(mean - side.value) <= Double(wallSideTolerance)
            }
            if !closed { guessed.append(side.name) }
        }

        let origin = probe.roomToWorld(Vec3(lo.x, 0, lo.y))
        let frame = RoomFrame(origin: origin, yaw: yaw, size: size)
        let furniture = furnitureBoxes(usable, frame: frame)
        return RoomScanResult(frame: frame, furniture: furniture, floorFound: floor != nil,
                              ceilingFound: ceiling != nil, wallCount: walls.count,
                              guessedSides: walls.isEmpty ? [] : guessed, notes: notes)
    }

    // MARK: furniture

    struct Box: Equatable {
        var kind: ScannedFurniture.Kind
        var lo: SIMD3<Double>, hi: SIMD3<Double>
    }

    static func furnitureBoxes(_ planes: [ScannedPlane], frame: RoomFrame) -> [ScannedFurniture] {
        let room = frame.size
        let roomHi = SIMD3(room.width, room.height, room.depth)
        let margin = 0.1
        var boxes: [Box] = []
        for p in planes {
            let kind: ScannedFurniture.Kind
            switch p.kind {
            case .table: kind = .table
            case .seat: kind = .seat
            case .door: kind = .door
            case .window: kind = .window
            default: continue
            }
            let pts = p.points.map { frame.worldToRoom($0).simd }
            var lo = pts.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
            var hi = pts.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) }
            let minSide = Double(minPlaneSide)
            switch kind {
            case .table, .seat:
                guard hi.x - lo.x >= minSide, hi.z - lo.z >= minSide else { continue }
                let top = pts.map(\.y).reduce(0, +) / Double(pts.count)
                guard top >= 0.05 else { continue }
                lo.y = 0; hi.y = top
            case .door, .window:
                let run = max(hi.x - lo.x, hi.z - lo.z)
                guard run >= minSide, hi.y - lo.y >= minSide else { continue }
                // Thin along the wall's normal (the shorter horizontal side).
                let axis = hi.x - lo.x < hi.z - lo.z ? 0 : 2
                if hi[axis] - lo[axis] < thinBox {
                    let c = (hi[axis] + lo[axis]) / 2
                    lo[axis] = c - thinBox / 2; hi[axis] = c + thinBox / 2
                }
            }
            // Keep boxes inside or touching the room, clipped to it.
            guard lo.x <= roomHi.x + margin, hi.x >= -margin, lo.y <= roomHi.y + margin, hi.y >= -margin,
                  lo.z <= roomHi.z + margin, hi.z >= -margin else { continue }
            lo = simd_clamp(lo, .zero, roomHi); hi = simd_clamp(hi, .zero, roomHi)
            guard simd_reduce_min(hi - lo) > 0.01 else { continue }
            boxes.append(Box(kind: kind, lo: lo, hi: hi))
        }

        // Merge near-duplicates of the same class (overlapping or within 5 cm, similar top height).
        var merged = true
        while merged {
            merged = false
            outer: for i in boxes.indices {
                for j in boxes.indices where j > i && boxes[j].kind == boxes[i].kind {
                    let a = boxes[i], b = boxes[j]
                    let gap = 0.05
                    let touching = a.lo.x <= b.hi.x + gap && b.lo.x <= a.hi.x + gap
                        && a.lo.y <= b.hi.y + gap && b.lo.y <= a.hi.y + gap
                        && a.lo.z <= b.hi.z + gap && b.lo.z <= a.hi.z + gap
                    let sameHeight = a.kind == .door || a.kind == .window || abs(a.hi.y - b.hi.y) < 0.1
                    guard touching, sameHeight else { continue }
                    boxes[i] = Box(kind: a.kind, lo: simd_min(a.lo, b.lo), hi: simd_max(a.hi, b.hi))
                    boxes.remove(at: j)
                    merged = true
                    break outer
                }
            }
        }

        // Stable numbering: front to back, then left to right, then bottom to top.
        boxes.sort { a, b in
            let ca = (a.lo + a.hi) / 2, cb = (b.lo + b.hi) / 2
            if ca.z != cb.z { return ca.z < cb.z }
            if ca.x != cb.x { return ca.x < cb.x }
            return ca.y < cb.y
        }
        var numbers: [ScannedFurniture.Kind: Int] = [:]
        var out: [ScannedFurniture] = []
        for b in boxes.prefix(maxFurniture) {
            let n = (numbers[b.kind] ?? 0) + 1
            numbers[b.kind] = n
            let c = (b.lo + b.hi) / 2, s = b.hi - b.lo
            out.append(ScannedFurniture(kind: b.kind, name: "\(b.kind.title) \(n)", center: Vec3(c), w: s.x, h: s.y, d: s.z))
        }
        return out
    }

    // MARK: geometry helpers

    static func meanY(_ pts: [SIMD3<Float>]) -> Float { pts.map(\.y).reduce(0, +) / Float(max(pts.count, 1)) }

    /// Horizontal principal direction (angle in the x-z plane, atan2(z, x)) and the points' extent along it.
    static func principalAxis(_ pts: [SIMD3<Float>]) -> (angle: Float, length: Float) {
        let n = Float(pts.count)
        let mx = pts.map(\.x).reduce(0, +) / n, mz = pts.map(\.z).reduce(0, +) / n
        var cxx: Float = 0, czz: Float = 0, cxz: Float = 0
        for p in pts { let dx = p.x - mx, dz = p.z - mz; cxx += dx * dx; czz += dz * dz; cxz += dx * dz }
        let angle = 0.5 * atan2(2 * cxz, cxx - czz)
        let dir = SIMD2<Float>(cos(angle), sin(angle))
        let proj = pts.map { simd_dot(SIMD2($0.x, $0.z), dir) }
        return (angle, (proj.max() ?? 0) - (proj.min() ?? 0))
    }

    /// Area of the points' horizontal bounding rectangle along their principal axes.
    static func footprintArea(_ pts: [SIMD3<Float>]) -> Float {
        let (angle, length) = principalAxis(pts)
        let perp = SIMD2<Float>(-sin(angle), cos(angle))
        let proj = pts.map { simd_dot(SIMD2($0.x, $0.z), perp) }
        return length * ((proj.max() ?? 0) - (proj.min() ?? 0))
    }
}
