// Procedural models of the wall decorations (DecorRenderer): picture frames with a real moulding profile and mitred
// corners, an evergreen wreath with berries, pine cones, baubles and a satin bow, a round wall clock with its hands,
// a woven Chinese knot with its tassel, the 福 diamond, a felt Christmas stocking with a fur cuff, and festive
// bunting. Pure geometry (Foundation + simd + RoomCore only, no RealityKit), so the same code also runs in a Mac
// test harness; DecorRenderer turns the parts into meshes.
//
// Item-local frame: the origin is the item's centre on the wall plane, +x is "right" for someone facing the wall,
// +y up, +z out of the wall into the room. Everything lies in the item's box: |x| ≤ w/2, |y| ≤ h/2, 0 ≤ z ≤ d
// (Decor.swift sizes). Seeded random, so the same kind and size always give the same model.

import CoreGraphics
import Foundation
import RoomCore
import simd

/// Small deterministic random generator (SplitMix64).
struct DecorRandom {
    private var s: UInt64
    init(seed: UInt64) { s = seed }
    mutating func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform in a...b.
    mutating func f(_ a: Float, _ b: Float) -> Float { a + (b - a) * Float(next() >> 40) / Float(1 << 24) }
    mutating func chance(_ p: Float) -> Bool { f(0, 1) < p }
}

/// One mesh part being built: positions, normals, uvs, triangles (counter-clockwise from the front).
struct DecorPart: Sendable {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var uvs: [SIMD2<Float>] = []
    var indices: [UInt32] = []

    var triangles: Int { indices.count / 3 }

    @discardableResult
    mutating func vertex(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ uv: SIMD2<Float>) -> UInt32 {
        positions.append(p); normals.append(n); uvs.append(uv)
        return UInt32(positions.count - 1)
    }

    mutating func tri(_ a: UInt32, _ b: UInt32, _ c: UInt32) { indices += [a, b, c] }

    /// A quad from four corners in order around it; wound so its front faces `facing`.
    mutating func quad(_ p: [SIMD3<Float>], _ n: [SIMD3<Float>], _ uv: [SIMD2<Float>], facing: SIMD3<Float>) {
        let i = (0..<4).map { vertex(p[$0], n[$0], uv[$0]) }
        if simd_dot(simd_cross(p[1] - p[0], p[2] - p[0]), facing) >= 0 {
            tri(i[0], i[1], i[2]); tri(i[0], i[2], i[3])
        } else {
            tri(i[0], i[2], i[1]); tri(i[0], i[3], i[2])
        }
    }

    /// A flat quad with one normal and planar uvs from x, y / `tile`.
    mutating func flat(_ p: [SIMD3<Float>], normal: SIMD3<Float>, tile: Float = 1, uv: [SIMD2<Float>]? = nil) {
        let uvs = uv ?? p.map { SIMD2<Float>($0.x / tile, $0.y / tile) }
        quad(p, Array(repeating: normal, count: 4), uvs, facing: normal)
    }

    /// Everything of `o`, transformed by `m` (normals by its inverse transpose).
    mutating func append(_ o: DecorPart, _ m: simd_float4x4 = matrix_identity_float4x4) {
        let base = UInt32(positions.count)
        let m3 = simd_float3x3(SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                               SIMD3<Float>(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                               SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z))
        let nm = simd_transpose(simd_inverse(m3))
        let flip = simd_determinant(m3) < 0
        for i in o.positions.indices {
            let p = m * SIMD4<Float>(o.positions[i], 1)
            positions.append(SIMD3<Float>(p.x, p.y, p.z))
            let n = nm * o.normals[i]
            normals.append(simd_length(n) > 1e-12 ? simd_normalize(n) : SIMD3<Float>(0, 0, 1))
            uvs.append(o.uvs[i])
        }
        var k = 0
        while k + 2 < o.indices.count {
            let a = o.indices[k] + base, b = o.indices[k + 1] + base, c = o.indices[k + 2] + base
            if flip { tri(a, c, b) } else { tri(a, b, c) }
            k += 3
        }
    }

    /// Per-vertex tangents (direction of increasing u) and bitangents (increasing v), for normal maps.
    func tangentFrames() -> (tangents: [SIMD3<Float>], bitangents: [SIMD3<Float>]) {
        var t = [SIMD3<Float>](repeating: .zero, count: positions.count)
        var b = t
        var k = 0
        while k + 2 < indices.count {
            let i0 = Int(indices[k]), i1 = Int(indices[k + 1]), i2 = Int(indices[k + 2])
            k += 3
            let e1 = positions[i1] - positions[i0], e2 = positions[i2] - positions[i0]
            let d1 = uvs[i1] - uvs[i0], d2 = uvs[i2] - uvs[i0]
            let det = d1.x * d2.y - d2.x * d1.y
            guard abs(det) > 1e-12 else { continue }
            let r = 1 / det
            let tu = (e1 * d2.y - e2 * d1.y) * r
            let tv = (e2 * d1.x - e1 * d2.x) * r
            for i in [i0, i1, i2] { t[i] += tu; b[i] += tv }
        }
        for i in t.indices {
            let n = normals[i]
            var tt = t[i] - n * simd_dot(n, t[i])
            if simd_length(tt) < 1e-9 {
                tt = simd_cross(abs(n.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0), n)
            }
            tt = simd_normalize(tt)
            var bb = simd_cross(n, tt)
            if simd_dot(bb, b[i]) < 0 { bb = -bb }
            t[i] = tt; b[i] = bb
        }
        return (t, b)
    }

    // MARK: primitives

    /// A surface of revolution about +y. Each polyline is (radius, y), smooth inside, with a hard edge where two
    /// meet; ordered so the outside is on the right of travel (bottom to top for an outer wall). v runs along the
    /// whole profile by arc length (0...vScale), u around (0...uScale).
    mutating func lathe(_ polylines: [[SIMD2<Float>]], sides: Int, uScale: Float = 1, vScale: Float = 1,
                        arc: ClosedRange<Float> = 0...(2 * .pi)) {
        var total: Float = 0
        for pl in polylines { for i in 1..<pl.count { total += simd_distance(pl[i], pl[i - 1]) } }
        var acc: Float = 0
        for pl in polylines where pl.count > 1 {
            let base = UInt32(positions.count)
            var vs: [Float] = [acc]
            for i in 1..<pl.count { acc += simd_distance(pl[i], pl[i - 1]); vs.append(acc) }
            var pn: [SIMD2<Float>] = []
            for i in pl.indices {
                let d = pl[min(pl.count - 1, i + 1)] - pl[max(0, i - 1)]
                var n = SIMD2<Float>(d.y, -d.x)
                if simd_length(n) < 1e-9 { n = SIMD2<Float>(0, 1) }
                pn.append(simd_normalize(n))
            }
            for j in 0...sides {
                let a = arc.lowerBound + (arc.upperBound - arc.lowerBound) * Float(j) / Float(sides)
                let c = cos(a), s = sin(a)
                for (i, p) in pl.enumerated() {
                    vertex(SIMD3<Float>(p.x * c, p.y, p.x * s), SIMD3<Float>(pn[i].x * c, pn[i].y, pn[i].x * s),
                           SIMD2<Float>(Float(j) / Float(sides) * uScale, (total > 0 ? vs[i] / total : 0) * vScale))
                }
            }
            let m = UInt32(pl.count)
            for j in 0..<UInt32(sides) {
                for i in 0..<(m - 1) {
                    let a = base + j * m + i, b = base + (j + 1) * m + i
                    tri(a, a + 1, b + 1); tri(a, b + 1, b)
                }
            }
        }
    }

    /// A tube along a polyline, radius per point, `sides` around; frames are parallel-transported so it does not
    /// twist. u runs around (0...1), v along (`vPerMetre`).
    mutating func tube(_ pts: [SIMD3<Float>], radii: [Float], sides: Int, vPerMetre: Float, closed: Bool = false) {
        guard pts.count > 1 else { return }
        let base = UInt32(positions.count)
        var v: Float = 0
        var s = SIMD3<Float>.zero
        for i in pts.indices {
            let prev = closed ? pts[(i - 1 + pts.count) % pts.count] : pts[max(i - 1, 0)]
            let next = closed ? pts[(i + 1) % pts.count] : pts[min(i + 1, pts.count - 1)]
            var d = next - prev
            if simd_length(d) < 1e-9 { d = SIMD3<Float>(0, 1, 0) }
            d = simd_normalize(d)
            if i == 0 {
                let ref: SIMD3<Float> = abs(d.z) < 0.9 ? [0, 0, 1] : [1, 0, 0]
                s = simd_normalize(simd_cross(d, ref))
            } else {
                s = s - d * simd_dot(s, d)
                s = simd_length(s) > 1e-6 ? simd_normalize(s) : simd_normalize(simd_cross(d, [0, 0, 1]))
                v += simd_distance(pts[i], pts[i - 1]) * vPerMetre
            }
            let u = simd_cross(s, d)
            for j in 0...sides {
                let a = Float(j) / Float(sides) * 2 * .pi
                let n = s * cos(a) + u * sin(a)
                vertex(pts[i] + n * radii[i], n, SIMD2<Float>(Float(j) / Float(sides), v))
            }
        }
        let m = UInt32(sides + 1)
        let rows = UInt32(pts.count - 1)
        for i in 0..<rows {
            for j in 0..<UInt32(sides) {
                let a = base + i * m + j, b = base + (i + 1) * m + j
                tri(a, b, b + 1); tri(a, b + 1, a + 1)
            }
        }
        if closed {
            let a0 = base + rows * m, b0 = base
            for j in 0..<UInt32(sides) { tri(a0 + j, b0 + j, b0 + j + 1); tri(a0 + j, b0 + j + 1, a0 + j + 1) }
        }
    }

    /// A parametric surface p(u, v) on a nu × nv grid (u, v in 0...1); normals from ∂u × ∂v (fallback `up` where
    /// that degenerates); `uv` maps the parameters to texture coordinates.
    mutating func surface(_ nu: Int, _ nv: Int, up: SIMD3<Float> = [0, 0, 1], flip: Bool = false,
                          _ f: (Float, Float) -> SIMD3<Float>, uv: (Float, Float) -> SIMD2<Float>) {
        let base = UInt32(positions.count)
        let e: Float = 1e-3
        for j in 0...nv {
            for i in 0...nu {
                let u = Float(i) / Float(nu), v = Float(j) / Float(nv)
                let p = f(u, v)
                let du = f(min(1, u + e), v) - f(max(0, u - e), v)
                let dv = f(u, min(1, v + e)) - f(u, max(0, v - e))
                var n = simd_cross(du, dv)
                n = simd_length(n) > 1e-14 ? simd_normalize(n) : up
                if flip { n = -n }
                vertex(p, n, uv(u, v))
            }
        }
        let m = UInt32(nu + 1)
        for j in 0..<UInt32(nv) {
            for i in 0..<UInt32(nu) {
                let a = base + j * m + i, b = a + 1, c = a + m + 1, d = a + m
                if flip { tri(a, c, b); tri(a, d, c) } else { tri(a, b, c); tri(a, c, d) }
            }
        }
    }

    /// A ribbon along `pts` with half-width vectors `half` (left edge p − half, right edge p + half), two faces
    /// `thickness` apart (front along T × half). With `notch`, the end is cut into a V that deep. v along (m · vPerMetre).
    mutating func ribbon(_ pts: [SIMD3<Float>], half: [SIMD3<Float>], thickness: Float, vPerMetre: Float, notch: Float? = nil) {
        guard pts.count > 1 else { return }
        var v: [Float] = [0]
        for i in 1..<pts.count { v.append(v[i - 1] + simd_distance(pts[i], pts[i - 1]) * vPerMetre) }
        var tan: [SIMD3<Float>] = []
        for i in pts.indices {
            let d = pts[min(i + 1, pts.count - 1)] - pts[max(i - 1, 0)]
            tan.append(simd_length(d) > 1e-9 ? simd_normalize(d) : [0, -1, 0])
        }
        for side in [Float(1), -1] {
            for i in 0..<(pts.count - 1) {
                for col in 0..<2 {
                    // Columns: left → mid, mid → right.
                    func at(_ r: Int, _ c: Int) -> (SIMD3<Float>, SIMD3<Float>, SIMD2<Float>) {
                        let n = simd_normalize(simd_cross(tan[r], half[r])) * side
                        var p = pts[r] + half[r] * Float(c - 1) + n * (thickness / 2)
                        if let notch, r == pts.count - 1, c == 1 { p -= tan[r] * notch }
                        return (p, n, SIMD2<Float>(Float(c) / 2, v[r]))
                    }
                    let a = at(i, col), b = at(i, col + 1), c = at(i + 1, col + 1), d = at(i + 1, col)
                    quad([a.0, b.0, c.0, d.0], [a.1, b.1, c.1, d.1], [a.2, b.2, c.2, d.2], facing: (a.1 + c.1) / 2)
                }
            }
        }
    }

    /// A convex polygon (counter-clockwise, x-y) extruded from z0 to z1: the top face and the side walls.
    mutating func extrude(_ poly: [SIMD2<Float>], z0: Float, z1: Float) {
        let c = poly.reduce(SIMD2<Float>.zero, +) / Float(poly.count)
        let ci = vertex(SIMD3<Float>(c, z1), [0, 0, 1], c)
        let ids = poly.map { vertex(SIMD3<Float>($0, z1), [0, 0, 1], $0) }
        for i in poly.indices { tri(ci, ids[i], ids[(i + 1) % poly.count]) }
        for i in poly.indices {
            let a = poly[i], b = poly[(i + 1) % poly.count]
            let e = b - a
            let n = simd_normalize(SIMD3<Float>(e.y, -e.x, 0))
            quad([SIMD3<Float>(a, z0), SIMD3<Float>(b, z0), SIMD3<Float>(b, z1), SIMD3<Float>(a, z1)],
                 [n, n, n, n], [[0, 0], [1, 0], [1, 1], [0, 1]], facing: n)
        }
    }

    /// A sphere (lathe), squashed by `scale`, at `c`.
    mutating func sphere(_ c: SIMD3<Float>, radius r: Float, sides: Int, rings: Int, scale: SIMD3<Float> = [1, 1, 1],
                         rotation: simd_quatf = simd_quatf(angle: 0, axis: [0, 0, 1])) {
        var s = DecorPart()
        let prof: [SIMD2<Float>] = (0...rings).map { i in
            let a = Float(i) / Float(rings) * .pi - .pi / 2
            return [r * cos(a), r * sin(a)]
        }
        s.lathe([prof], sides: sides)
        var m = simd_float4x4(rotation) * simd_float4x4(diagonal: SIMD4<Float>(scale, 1))
        m.columns.3 = SIMD4<Float>(c, 1)
        append(s, m)
    }
}

/// Material slots of the decoration models (DecorRenderer has one material per slot, the picture per frame).
enum DecorSlot: Int, CaseIterable, Sendable {
    case moulding, backing, mat, matCore, picture, glass
    case needles, wreathCore, berry, cone, coneBody, baubleGold, baubleRed, baubleCap, ribbon
    case clockCase, clockBezel, dial, clockGlass, handBlack, handRed
    case cord, cordGold, bead, tassel
    case fuPaper
    case felt, furBase, furShell1, furShell2, furShell3
    case flag0, flag1, flag2, flag3, flag4, twine
    case shadow
}

/// A decoration's model: parts by material slot, plus where its contact shadow goes.
struct DecorModel: Sendable {
    private(set) var parts: [(slot: DecorSlot, part: DecorPart)] = []
    /// The shadow quad's rectangle (metres, item-local x-y) once `finish` ran.
    private(set) var shadowRect = CGRect.zero
    private(set) var shadowDepth: Float = 0

    var triangles: Int { parts.reduce(0) { $0 + $1.part.triangles } }

    mutating func add(_ slot: DecorSlot, _ p: DecorPart, _ m: simd_float4x4 = matrix_identity_float4x4) {
        guard !p.indices.isEmpty else { return }
        if let i = parts.firstIndex(where: { $0.slot == slot }) {
            parts[i].part.append(p, m)
        } else {
            var q = DecorPart()
            q.append(p, m)
            parts.append((slot, q))
        }
    }

    /// The silhouette of everything but glass, for painting the shadow (x-y triangles).
    func silhouette() -> [(SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)] {
        var out: [(SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)] = []
        for (slot, p) in parts where slot != .glass && slot != .clockGlass && slot != .shadow {
            var k = 0
            while k + 2 < p.indices.count {
                let a = p.positions[Int(p.indices[k])], b = p.positions[Int(p.indices[k + 1])], c = p.positions[Int(p.indices[k + 2])]
                out.append((SIMD2(a.x, a.y), SIMD2(b.x, b.y), SIMD2(c.x, c.y)))
                k += 3
            }
        }
        return out
    }

    /// Adds the contact-shadow quad just off the wall behind the item: its bounds grown by a soft margin.
    mutating func finish(depth d: Float) {
        var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
        for (_, p) in parts { for q in p.positions { lo = simd_min(lo, SIMD2(q.x, q.y)); hi = simd_max(hi, SIMD2(q.x, q.y)) } }
        guard lo.x < hi.x else { return }
        let margin = 1.2 * d + 0.01
        lo -= margin; hi += margin
        lo.y -= d * 0.25
        shadowRect = CGRect(x: CGFloat(lo.x), y: CGFloat(lo.y), width: CGFloat(hi.x - lo.x), height: CGFloat(hi.y - lo.y))
        shadowDepth = d
        var s = DecorPart()
        let z: Float = 0.0002
        s.flat([[lo.x, lo.y, z], [hi.x, lo.y, z], [hi.x, hi.y, z], [lo.x, hi.y, z]], normal: [0, 0, 1],
               uv: [[0, 0], [1, 0], [1, 1], [0, 1]])
        add(.shadow, s)
    }
}

enum DecorMesh {
    static let yToZ = simd_float4x4(simd_quatf(angle: .pi / 2, axis: [1, 0, 0]))

    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4<Float>(t, 1)
        return m
    }

    /// Rotation taking +y to `dir` (and +x toward `side`, made perpendicular), then translation to `at`.
    static func place(at: SIMD3<Float>, y dir: SIMD3<Float>, x side: SIMD3<Float>) -> simd_float4x4 {
        let yv = simd_normalize(dir)
        var xv = side - yv * simd_dot(side, yv)
        xv = simd_length(xv) > 1e-6 ? simd_normalize(xv) : simd_normalize(simd_cross(yv, [0, 0, 1]))
        let zv = simd_cross(xv, yv)
        return simd_float4x4(SIMD4<Float>(xv, 0), SIMD4<Float>(yv, 0), SIMD4<Float>(zv, 0), SIMD4<Float>(at, 1))
    }

    // MARK: picture frames

    /// The moulding's cross-section per style: polylines (t, z), t from the outer edge (0) to the sight edge (1)
    /// in units of the moulding width, z in units of the frame depth. Each polyline is smooth; corners between them.
    static func frameProfile(_ s: FrameStyle) -> [[SIMD2<Float>]] {
        switch s {
        case .wood:
            return [
                [[0, 0], [0, 0.62]],
                [[0, 0.62], [0.04, 0.80], [0.12, 0.92], [0.24, 0.99], [0.36, 1.0], [0.48, 0.97], [0.58, 0.88]],
                [[0.58, 0.88], [0.60, 0.74]],
                [[0.60, 0.74], [0.75, 0.70], [0.86, 0.66]],
                [[0.86, 0.66], [1.0, 0.50]],
                [[1.0, 0.50], [1.0, 0.30]],
            ]
        case .black:
            return [
                [[0, 0], [0, 0.93]],
                [[0, 0.93], [0.015, 0.985], [0.05, 1.0]],
                [[0.05, 1.0], [0.80, 1.0]],
                [[0.80, 1.0], [0.83, 0.985], [0.85, 0.96]],
                [[0.85, 0.96], [1.0, 0.76]],
                [[1.0, 0.76], [1.0, 0.30]],
            ]
        case .white:
            return [
                [[0, 0], [0, 0.70]],
                [[0, 0.70], [0.05, 0.88], [0.15, 0.97], [0.28, 1.0], [0.40, 0.97]],
                [[0.40, 0.97], [0.50, 0.86], [0.62, 0.80], [0.74, 0.80]],
                [[0.74, 0.80], [0.78, 0.86], [0.84, 0.87], [0.88, 0.82]],
                [[0.88, 0.82], [1.0, 0.62]],
                [[1.0, 0.62], [1.0, 0.30]],
            ]
        case .gold:
            return [
                [[0, 0], [0, 0.60]],
                [[0, 0.60], [0.03, 0.72], [0.08, 0.76], [0.13, 0.72], [0.15, 0.66]],              // rope bead
                [[0.15, 0.66], [0.19, 0.82], [0.28, 0.96], [0.40, 1.0], [0.52, 0.96], [0.60, 0.84]], // leaf torus
                [[0.60, 0.84], [0.62, 0.74]],
                [[0.62, 0.74], [0.65, 0.81], [0.70, 0.83], [0.75, 0.81], [0.78, 0.74]],              // pearls
                [[0.78, 0.74], [0.92, 0.70]],
                [[0.92, 0.70], [1.0, 0.56]],
                [[1.0, 0.56], [1.0, 0.30]],
            ]
        }
    }

    /// Where the gold profile's ornament runs (v ranges), for painting its texture.
    struct GoldBands: Sendable { var rope: ClosedRange<Float>; var leaf: ClosedRange<Float>; var pearl: ClosedRange<Float> }

    /// Arc-length v of each profile point (shared by the mesh and the gold texture), measured with t stretched 1.2×.
    static func profileV(_ prof: [[SIMD2<Float>]]) -> [[Float]] {
        var total: Float = 0
        func len(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { simd_length((b - a) * SIMD2<Float>(1.2, 1)) }
        for pl in prof { for i in 1..<pl.count { total += len(pl[i - 1], pl[i]) } }
        var acc: Float = 0
        return prof.map { pl in
            var vs: [Float] = [acc / total]
            for i in 1..<pl.count { acc += len(pl[i - 1], pl[i]); vs.append(acc / total) }
            return vs
        }
    }

    static let goldBands: GoldBands = {
        let v = profileV(frameProfile(.gold))
        return GoldBands(rope: v[1].first!...v[1].last!, leaf: v[2].first!...v[2].last!, pearl: v[4].first!...v[4].last!)
    }()

    /// Metres of moulding per texture tile along u.
    static func frameTile(_ s: FrameStyle) -> Float {
        switch s {
        case .wood: 0.25
        case .gold: goldTile
        case .white: 0.25
        case .black: 0.08
        }
    }
    static let goldTile: Float = 0.05

    /// Heights of the layers inside a frame (metres from the wall), for the renderer's picture swap.
    struct FrameLayers { var glass: Float; var matTop: Float; var picture: Float }

    static func frameLayers(_ g: FrameGeometry) -> FrameLayers {
        let d = Float(g.d)
        let glass = 0.30 * d
        let matTop = glass - 0.0006
        let picture = g.mat > 0 ? matTop - matThickness - 0.0002 : glass - 0.0006
        return FrameLayers(glass: glass, matTop: matTop, picture: picture)
    }
    static let matThickness: Float = 0.0015

    /// A picture frame: four mitred moulding sides swept along the style's profile, the glass, the mat with its
    /// bevelled window (with `mat`), the picture (slot `.picture`, uvs 0...1 over the opening, a little more under
    /// the lip or mat), and the backing board.
    static func frame(_ size: DecorSize, style: FrameStyle, mat: Bool, aspect: Double) -> DecorModel {
        let g = Decor.frameGeometry(size, aspect: aspect, mat: mat)
        let W = Float(g.w), H = Float(g.h), D = Float(g.d), m = Float(g.moulding)
        let ow = Float(g.openingW), oh = Float(g.openingH)
        var model = DecorModel()
        var moulding = DecorPart()
        let prof = frameProfile(style)
        let pv = profileV(prof)
        let tile = frameTile(style)
        let sides: [(e: SIMD2<Float>, nIn: SIMD2<Float>, L: Float)] = [
            ([0, H / 2], [0, -1], W / 2), ([W / 2, 0], [-1, 0], H / 2), ([0, -H / 2], [0, 1], W / 2), ([-W / 2, 0], [1, 0], H / 2),
        ]
        for (k, sd) in sides.enumerated() {
            let a = SIMD2<Float>(-sd.nIn.y, sd.nIn.x)
            let nIn3 = SIMD3<Float>(sd.nIn, 0)
            // Each side is its own piece of moulding: the grain starts somewhere else along the stick.
            let uOff = Float(k) * 0.37 + 0.11
            for (pi, pl) in prof.enumerated() {
                let base = UInt32(moulding.positions.count)
                for (i, p) in pl.enumerated() {
                    let dp = (pl[min(pl.count - 1, i + 1)] - pl[max(0, i - 1)]) * SIMD2<Float>(m, D)
                    let n2 = simd_normalize(SIMD2<Float>(-dp.y, dp.x))
                    let n = simd_normalize(nIn3 * n2.x + SIMD3<Float>(0, 0, n2.y))
                    let t = p.x * m, z = p.y * D
                    for s in [Float(-1), 1] {
                        let along = s * (sd.L - t)
                        let xy = sd.e + sd.nIn * t + a * along
                        moulding.vertex(SIMD3<Float>(xy, z), n, SIMD2<Float>(along / tile + uOff, pv[pi][i]))
                    }
                }
                for i in 0..<UInt32(pl.count - 1) {
                    let A = base + 2 * i, B = A + 1, C = A + 3, Dd = A + 2
                    moulding.tri(A, Dd, C); moulding.tri(A, C, B)
                }
            }
        }
        model.add(.moulding, moulding)

        let L = frameLayers(g)
        let ix = W / 2 - m, iy = H / 2 - m // inside of the moulding
        // Glass: one pane under the lip.
        var glass = DecorPart()
        glass.flat([[-ix, -iy, L.glass], [ix, -iy, L.glass], [ix, iy, L.glass], [-ix, iy, L.glass]], normal: [0, 0, 1],
                   uv: [[0, 0], [1, 0], [1, 1], [0, 1]])
        model.add(.glass, glass)

        if g.mat > 0 {
            var top = DecorPart(), bevel = DecorPart()
            let t = matThickness
            let ox = ix + 0.002, oy = iy + 0.002 // under the lip
            let wx = ow / 2 + t, wy = oh / 2 + t // the window at the top of the bevel
            let zt = L.matTop, zb = L.matTop - t
            let outer: [SIMD2<Float>] = [[-ox, -oy], [ox, -oy], [ox, oy], [-ox, oy]]
            let win: [SIMD2<Float>] = [[-wx, -wy], [wx, -wy], [wx, wy], [-wx, wy]]
            let low: [SIMD2<Float>] = [[-ow / 2, -oh / 2], [ow / 2, -oh / 2], [ow / 2, oh / 2], [-ow / 2, oh / 2]]
            for i in 0..<4 {
                let j = (i + 1) % 4
                top.flat([SIMD3(outer[i], zt), SIMD3(outer[j], zt), SIMD3(win[j], zt), SIMD3(win[i], zt)], normal: [0, 0, 1], tile: 0.2)
                // The bevel slopes down into the window at 45°, showing the white core.
                let edgeDir = simd_normalize(low[j] - low[i])
                let nIn = SIMD2<Float>(-edgeDir.y, edgeDir.x) // toward the opening's centre
                let n = simd_normalize(SIMD3<Float>(nIn, 1))
                bevel.quad([SIMD3(win[i], zt), SIMD3(win[j], zt), SIMD3(low[j], zb), SIMD3(low[i], zb)], [n, n, n, n],
                           [[0, 1], [1, 1], [1, 0], [0, 0]], facing: n)
            }
            model.add(.mat, top)
            model.add(.matCore, bevel)
        }

        // The picture: the opening, plus a margin hidden under the lip or the mat (the sampler clamps there).
        var pic = DecorPart()
        let e: Float = g.mat > 0 ? 0.004 : min(0.004, m * 0.25)
        let px = ow / 2 + e, py = oh / 2 + e
        func puv(_ x: Float, _ y: Float) -> SIMD2<Float> { [(x + ow / 2) / ow, (y + oh / 2) / oh] }
        pic.flat([[-px, -py, L.picture], [px, -py, L.picture], [px, py, L.picture], [-px, py, L.picture]], normal: [0, 0, 1],
                 uv: [puv(-px, -py), puv(px, -py), puv(px, py), puv(-px, py)])
        model.add(.picture, pic)

        // Backing board: a thin slab behind the picture.
        var back = DecorPart()
        let bz = L.picture - 0.0003, bx = ix + 0.002, by = iy + 0.002
        back.flat([[-bx, -by, bz], [bx, -by, bz], [bx, by, bz], [-bx, by, bz]], normal: [0, 0, 1], tile: 0.3)
        model.add(.backing, back)

        model.finish(depth: D)
        return model
    }

    // MARK: evergreen sprays (wreath)

    /// Needle atlas columns (DecorTextures.needles).
    enum Needle: Int, CaseIterable { case dark = 0, mid, blue, cedar }

    /// Flat needle sprays along a stem, V-folded slightly (4 triangles a segment) with an underside quad.
    static func spray(_ part: inout DecorPart, _ pts: [SIMD3<Float>], up: SIMD3<Float>, width: Float, col: Needle, rng: inout DecorRandom) {
        guard pts.count > 1 else { return }
        let tileLen = width * 2
        var total: Float = 0
        for i in 1..<pts.count { total += simd_distance(pts[i], pts[i - 1]) }
        var along = rng.f(0, 1) * tileLen
        var done: Float = 0
        func uvx(_ c: Needle, _ x: Float) -> Float { (Float(c.rawValue) + 0.02 + 0.96 * x) / 4 }
        for i in 1..<pts.count {
            let a = pts[i - 1], b = pts[i]
            let len = simd_distance(a, b)
            guard len > 1e-5 else { continue }
            let d = (b - a) / len
            var s = simd_cross(d, up)
            if simd_length(s) < 1e-4 { s = simd_cross(d, [1, 0, 0]) }
            s = simd_normalize(s)
            let cu = simd_cross(s, d)
            func w(_ at: Float) -> Float { width * (0.4 + 0.6 * min(1, (total - at) / (width * 0.9))) }
            let wa = w(done), wb = w(done + len)
            done += len
            let fold: Float = 0.3
            let nf = simd_normalize(cu + up * 0.3)
            let nb = -nf
            let va = along / tileLen, vb = (along + len) / tileLen
            along += len
            let aL = part.vertex(a - s * wa / 2 + cu * (wa / 2 * fold), nf, [uvx(col, 0), va])
            let aC = part.vertex(a, nf, [uvx(col, 0.5), va])
            let aR = part.vertex(a + s * wa / 2 + cu * (wa / 2 * fold), nf, [uvx(col, 1), va])
            let bL = part.vertex(b - s * wb / 2 + cu * (wb / 2 * fold), nf, [uvx(col, 0), vb])
            let bC = part.vertex(b, nf, [uvx(col, 0.5), vb])
            let bR = part.vertex(b + s * wb / 2 + cu * (wb / 2 * fold), nf, [uvx(col, 1), vb])
            // Wound to face +cu.
            if simd_dot(simd_cross(aR.position(part) - aC.position(part), bR.position(part) - aC.position(part)), cu) >= 0 {
                part.tri(aC, aR, bR); part.tri(aC, bR, bC); part.tri(aC, bC, bL); part.tri(aC, bL, aL)
            } else {
                part.tri(aC, bR, aR); part.tri(aC, bC, bR); part.tri(aC, bL, bC); part.tri(aC, aL, bL)
            }
            let off = -cu * 0.0012
            part.quad([a - s * wa / 2 + off, a + s * wa / 2 + off, b + s * wb / 2 + off, b - s * wb / 2 + off], [nb, nb, nb, nb],
                      [[uvx(.dark, 0), va], [uvx(.dark, 1), va], [uvx(.dark, 1), vb], [uvx(.dark, 0), vb]], facing: nb)
        }
    }

    // MARK: wreath

    /// A wreath of outer diameter w: a dark core ring covered in overlapping evergreen sprigs all laid the same way
    /// round, clusters of red berries, pine cones, a few small baubles, and a red satin bow at the bottom.
    static func wreath(_ size: DecorSize) -> DecorModel {
        let dims = Decor.table(.wreath, size)
        let w = Float(dims.w), d = Float(dims.d)
        var rng = DecorRandom(seed: 0x57_7265_6174 &+ UInt64(size.hashValueStable))
        var model = DecorModel()
        let R = 0.345 * w            // ring centre line
        let ac = 0.085 * w           // core half-width in the wall plane
        let zc = 0.30 * d, rz = 0.24 * d
        let rMax = 0.478 * w, rMin = 0.20 * w

        // Core: a squashed torus.
        var core = DecorPart()
        core.surface(64, 12, { u, v in
            let th = u * 2 * .pi, ph = v * 2 * .pi
            let rd = SIMD3<Float>(cos(th), sin(th), 0)
            return rd * (R + ac * cos(ph)) + SIMD3<Float>(0, 0, max(0.001, zc + rz * sin(ph)))
        }, uv: { u, v in [u * 8, v] })
        model.add(.wreathCore, core)

        // Clamp a point into the ring band and the box depth.
        func clampRing(_ p: SIMD3<Float>, _ zTop: Float) -> SIMD3<Float> {
            let r = simd_length(SIMD2(p.x, p.y))
            let rc = min(rMax, max(rMin, r))
            let k = r > 1e-6 ? rc / r : 1
            return SIMD3<Float>(p.x * k, p.y * k, min(zTop, max(0.003, p.z)))
        }

        // Sprigs: three rows across the ring (outer, top, inner), each laid clockwise and lifting off the core.
        var needles = DecorPart()
        let perRing = size == .small ? 38 : size == .medium ? 52 : 66
        let sprigL = 0.13 * w, sprayW = 0.05 * w
        for row in 0..<5 {
            let psi0: Float = [-72, -36, 0, 36, 72][row] * .pi / 180
            for i in 0..<perRing {
                let th = (Float(i) + rng.f(0, 0.8) + Float(row) * 0.29) / Float(perRing) * 2 * .pi
                let psi = psi0 + rng.f(-0.25, 0.25)
                let rd = SIMD3<Float>(cos(th), sin(th), 0)
                let tangent = SIMD3<Float>(sin(th), -cos(th), 0) // clockwise
                let base = rd * (R + ac * sin(psi)) + SIMD3<Float>(0, 0, zc + rz * cos(psi))
                let n = simd_normalize(rd * (sin(psi) / ac) + SIMD3<Float>(0, 0, cos(psi) / rz))
                let dir = simd_normalize(tangent + rd * (0.55 * sin(psi) + rng.f(-0.15, 0.15)) + n * rng.f(0.18, 0.4))
                let L = sprigL * rng.f(0.8, 1.15)
                let droop = rng.f(0.18, 0.32)
                let pts = (0...5).map { k -> SIMD3<Float> in
                    let s = Float(k) / 5
                    return clampRing(base + dir * (L * s) - n * (droop * L * s * s), d * 0.84)
                }
                let colr: Needle = rng.chance(0.32) ? .dark : rng.chance(0.5) ? .mid : rng.chance(0.6) ? .blue : .cedar
                spray(&needles, pts, up: n, width: sprayW * rng.f(0.85, 1.1), col: colr, rng: &rng)
                // Side twigs.
                for (s0, sg) in [(Float(0.35), Float(1)), (0.6, -1), (0.5, 1)] where rng.chance(0.85) {
                    let k = Int(s0 * 5)
                    let p0 = pts[k]
                    let td = simd_normalize(simd_quatf(angle: sg * rng.f(0.7, 1.0), axis: n).act(dir) + n * 0.15)
                    let l2 = L * rng.f(0.35, 0.5)
                    let tw = (0...3).map { j -> SIMD3<Float> in
                        let s = Float(j) / 3
                        return clampRing(p0 + td * (l2 * s) - n * (0.2 * l2 * s * s), d * 0.86)
                    }
                    spray(&needles, tw, up: n, width: sprayW * 0.8, col: colr, rng: &rng)
                }
            }
        }
        model.add(.needles, needles)

        // Bow at the bottom; decorations avoid it.
        let bowAngle: Float = -.pi / 2
        func nearBow(_ th: Float) -> Bool {
            var a = (th - bowAngle).truncatingRemainder(dividingBy: 2 * .pi)
            if a > .pi { a -= 2 * .pi }
            if a < -.pi { a += 2 * .pi }
            return abs(a) < 0.55
        }

        // Berries in clusters on top of the greenery.
        var berries = DecorPart()
        let clusters = size == .small ? 6 : size == .medium ? 8 : 10
        let br = 0.012 * w
        for c in 0..<clusters {
            var th = (Float(c) + 0.5) / Float(clusters) * 2 * .pi + rng.f(-0.15, 0.15)
            if nearBow(th) { th += 0.7 }
            let rd = SIMD3<Float>(cos(th), sin(th), 0), tg = SIMD3<Float>(-sin(th), cos(th), 0)
            let off = rng.f(-0.5, 0.5) * ac
            let centre = rd * (R + off) + SIMD3<Float>(0, 0, zc + rz + 0.012 * w)
            let count = 3 + Int(rng.f(0, 2.99))
            for b in 0..<count {
                let a = Float(b) / Float(count) * 2 * .pi + rng.f(-0.3, 0.3)
                let r = br * rng.f(0.85, 1.15)
                let p = centre + (rd * cos(a) + tg * sin(a)) * (br * 1.3) + SIMD3<Float>(0, 0, rng.f(-0.002, 0.003))
                berries.sphere(SIMD3(p.x, p.y, min(p.z, d * 0.9 - r)), radius: r, sides: 10, rings: 7)
            }
        }
        model.add(.berry, berries)

        // Pine cones lying along the ring.
        var scales = DecorPart(), coneBody = DecorPart()
        let coneAngles: [Float] = size == .small ? [0.45, 2.6] : [0.45, 1.9, 2.75]
        for th in coneAngles.map({ $0 * 1.0 }) {
            let Lc = 0.115 * w, rc = 0.036 * w
            let (sc, body) = pineCone(length: Lc, radius: rc, rng: &rng)
            let rd = SIMD3<Float>(cos(th), sin(th), 0)
            let tangent = SIMD3<Float>(-sin(th), cos(th), 0)
            let at = rd * (R + rng.f(-0.2, 0.2) * ac) - tangent * (Lc * 0.45) + SIMD3<Float>(0, 0, min(d * 0.9 - rc, zc + rz + rc * 0.45))
            let m = place(at: at, y: tangent + SIMD3<Float>(0, 0, 0.12), x: rd)
            scales.append(sc, m)
            coneBody.append(body, m)
        }
        model.add(.cone, scales)
        model.add(.coneBody, coneBody)

        // Small baubles nestled in.
        var gold = DecorPart(), red = DecorPart(), caps = DecorPart()
        let bAngles: [Float] = size == .small ? [1.2, 3.6] : [1.2, 3.55, 0.05, 2.25]
        for (k, th) in bAngles.enumerated() {
            let r = 0.032 * w
            let rd = SIMD3<Float>(cos(th), sin(th), 0)
            let c = rd * (R + (k % 2 == 0 ? 0.35 : -0.3) * ac) + SIMD3<Float>(0, 0, min(d * 0.92 - r, zc + rz * 0.6 + r * 0.7))
            var ball = DecorPart()
            ball.sphere(c, radius: r, sides: 22, rings: 14)
            if k % 2 == 0 { gold.append(ball) } else { red.append(ball) }
            // Cap pointing out of the ring (as if hung on a pick).
            var cap = DecorPart()
            cap.lathe([[[r * 0.26, 0], [r * 0.30, r * 0.18], [r * 0.24, r * 0.30], [r * 0.06, r * 0.34], [0, r * 0.34]]], sides: 12)
            caps.append(cap, place(at: c + rd * (r * 0.9), y: rd, x: [0, 0, 1]))
        }
        model.add(.baubleGold, gold)
        model.add(.baubleRed, red)
        model.add(.baubleCap, caps)

        model.add(.ribbon, bow(width: 0.40 * w, ribbon: 0.095 * w, at: SIMD3<Float>(0, -R - 0.01 * w, 0), zRange: (0.5 * d)...(0.97 * d),
                               tail: 0.15 * w, rng: &rng))
        model.finish(depth: d)
        return model
    }

    /// A pine cone along +y (base at the origin): Fibonacci-spiral scales (slot `.cone`) on a dark body.
    static func pineCone(length Lc: Float, radius rc: Float, rng: inout DecorRandom) -> (DecorPart, DecorPart) {
        var body = DecorPart(), sc = DecorPart()
        func rb(_ t: Float) -> Float { rc * 0.62 * pow(max(0, sin(.pi * (0.06 + 0.92 * t))), 0.7) * (1 - 0.35 * t) }
        body.lathe([(0...10).map { i in let t = Float(i) / 10; return [max(0.0005, rb(t)), t * Lc] }], sides: 12)
        let n = 52
        for i in 0..<n {
            let t = (Float(i) + 0.5) / Float(n)
            let y = Lc * (0.06 + 0.88 * t)
            let r0 = rb(t)
            let phi = Float(i) * 2.39996
            let radial = SIMD3<Float>(cos(phi), 0, sin(phi))
            let tg = SIMD3<Float>(-sin(phi), 0, cos(phi))
            let open = 0.55 + 0.3 * sin(.pi * t)
            let dirS = simd_normalize(radial * open + SIMD3<Float>(0, 1, 0) * (1 - open * 0.6))
            let len = rc * (0.62 - 0.35 * abs(t - 0.42)) * rng.f(0.9, 1.1)
            let ws = len * 0.95
            let pb = radial * (r0 * 0.85) + SIMD3<Float>(0, y, 0)
            let nS = simd_normalize(simd_cross(tg, dirS)) // outward face
            let cup = nS * (len * 0.12)
            let p0 = pb - tg * ws * 0.3, p1 = pb + tg * ws * 0.3
            let p2 = pb + dirS * len * 0.62 + tg * ws * 0.5 + cup, p3 = pb + dirS * len + cup * 0.4
            let p4 = pb + dirS * len * 0.62 - tg * ws * 0.5 + cup
            for (face, sgn) in [(nS, Float(1)), (-nS, -1)] {
                let off = face * (sgn > 0 ? 0.0002 : 0)
                let corners: [(SIMD3<Float>, SIMD2<Float>)] = [(p0, [0.2, 0]), (p1, [0.8, 0]), (p2, [1, 0.62]), (p3, [0.5, 1]), (p4, [0, 0.62])]
                let ids = corners.map { sc.vertex($0.0 + off, face, $0.1) }
                let ccw = simd_dot(simd_cross(p1 - p0, p2 - p0), face) >= 0
                for (a, b, c) in [(0, 1, 2), (0, 2, 3), (0, 3, 4)] {
                    if ccw { sc.tri(ids[a], ids[b], ids[c]) } else { sc.tri(ids[a], ids[c], ids[b]) }
                }
            }
        }
        return (sc, body)
    }

    /// A satin bow centred at `at` (x-y), its loops and knot within `zRange`, two tails with V-cut ends hanging down
    /// and out. `width` tip to tip of the loops, `ribbon` the ribbon's width.
    static func bow(width bw: Float, ribbon rw: Float, at c: SIMD3<Float>, zRange: ClosedRange<Float>, tail: Float, rng: inout DecorRandom) -> DecorPart {
        var p = DecorPart()
        let zb = (zRange.lowerBound + zRange.upperBound) / 2
        let ld = (zRange.upperBound - zRange.lowerBound) * 0.9
        let th: Float = 0.0007
        let vpm: Float = 20 // tile 5 cm
        for side in [Float(-1), 1] {
            let tilt: Float = 0.28
            var pts: [SIMD3<Float>] = [], half: [SIMD3<Float>] = []
            let n = 36
            for i in 0...n {
                let t = Float(i) / Float(n)
                let xn = (1 - cos(2 * .pi * t)) / 2
                let x = side * (bw / 2) * xn
                let z = zb + (ld / 2) * sin(2 * .pi * t) * pow(xn, 0.25)
                // The loop's plane leans back 40° so its opening shows: the front layer rides up, the back one down.
                let zr = z - zb
                let lean: Float = 0.7
                let y = abs(x) * tilt + 0.004 * sin(.pi * t) + zr * sin(lean) * 1.3
                pts.append(c + SIMD3<Float>(x, y, zb + zr * cos(lean)))
                let wdt = rw * (0.3 + 0.95 * pow(xn, 0.45))
                // Width mostly vertical, leaning with the loop's tilt.
                half.append(simd_normalize(SIMD3<Float>(-side * tilt, cos(lean), -sin(lean))) * (wdt / 2))
            }
            p.ribbon(pts, half: half, thickness: th, vPerMetre: vpm)
            // Tail.
            var tp: [SIMD3<Float>] = [], th2: [SIMD3<Float>] = []
            let m = 14
            let endX = side * tail * 0.62, endY = -tail * 0.78
            for i in 0...m {
                let t = Float(i) / Float(m)
                let x = endX * t + side * 0.008 * sin(t * .pi * 2)
                let y = endY * t - 0.004
                let z = zb - ld * 0.25 * t + 0.004 * sin(t * .pi * 3)
                tp.append(c + SIMD3<Float>(x, y, z))
                let dir = simd_normalize(SIMD3<Float>(endX, endY, 0))
                var hw = simd_normalize(simd_cross([0, 0, 1], dir))
                hw = simd_quatf(angle: side * 0.55 * sin(.pi * t), axis: dir).act(hw)
                th2.append(hw * (rw * (0.85 + 0.1 * t) / 2))
            }
            p.ribbon(tp, half: th2, thickness: th, vPerMetre: vpm, notch: rw * 0.55)
        }
        // Knot: a short wrap round the middle.
        var kp: [SIMD3<Float>] = [], kh: [SIMD3<Float>] = []
        let kw = rw * 0.75, kd = ld * 0.55
        for i in 0...20 {
            let a = Float(i) / 20 * 2 * .pi
            kp.append(c + SIMD3<Float>(kw / 2 * cos(a), 0.002, zb + kd / 2 * sin(a)))
            kh.append(SIMD3<Float>(0, rw * 0.85 / 2, 0))
        }
        p.ribbon(kp, half: kh, thickness: th, vPerMetre: vpm)
        _ = rng.f(0, 1)
        return p
    }

    // MARK: clock

    struct ClockParts: Sendable { var body: DecorModel; var hour: DecorModel; var minute: DecorModel; var second: DecorModel }

    /// Dial radius (the minute track's outer edge sits just inside it) as a fraction of w/2.
    static let clockDialFraction: Float = 0.83

    /// A round wall clock: a satin black case with a rounded lip, a brass bezel ring, the dial, a domed glass, and
    /// three hands built pointing up (+y) round the centre (the renderer turns them clockwise about +z).
    static func clock(_ size: DecorSize) -> ClockParts {
        let dims = Decor.table(.clock, size)
        let w = Float(dims.w), d = Float(dims.d)
        let R = w / 2
        var body = DecorModel()
        var cs = DecorPart()
        cs.lathe([
            [[0.94 * R, 0], [R * 0.995, 0.06 * d]],
            [[R * 0.995, 0.06 * d], [R, 0.3 * d], [R * 0.996, 0.62 * d]],
            [[R * 0.996, 0.62 * d], [R * 0.99, 0.76 * d], [R * 0.97, 0.9 * d], [R * 0.94, 0.98 * d], [R * 0.905, 1.0 * d], [R * 0.875, 0.97 * d]],
            [[R * 0.872, 0.95 * d], [R * 0.868, 0.36 * d]],
        ], sides: 72)
        body.add(.clockCase, cs, yToZ)
        var bezel = DecorPart()
        bezel.lathe([[[R * 0.868, 0.37 * d], [R * 0.866, 0.41 * d], [R * 0.85, 0.425 * d], [R * 0.835, 0.41 * d], [R * 0.83, 0.37 * d]]], sides: 72)
        body.add(.clockBezel, bezel, yToZ)
        // Dial: a flat disc with planar uvs, the texture's disc mapped to the bezel's inner edge.
        var dial = DecorPart()
        let rd = R * 0.868, zd = 0.36 * d, rt = R * clockDialFraction
        let ci = dial.vertex([0, 0, zd], [0, 0, 1], [0.5, 0.5])
        let ringN = 72
        for ring in 1...2 {
            let r = ring == 1 ? rd * 0.5 : rd
            for j in 0..<ringN {
                let a = Float(j) / Float(ringN) * 2 * .pi
                let q = SIMD2<Float>(cos(a), sin(a)) * r
                dial.vertex(SIMD3(q, zd), [0, 0, 1], q / (2 * rt) + 0.5)
            }
        }
        for j in 0..<UInt32(ringN) {
            let k = (j + 1) % UInt32(ringN)
            dial.tri(ci, ci + 1 + j, ci + 1 + k)
            let a = ci + 1 + j, b = ci + 1 + k, a2 = a + UInt32(ringN), b2 = b + UInt32(ringN)
            dial.tri(a, a2, b2); dial.tri(a, b2, b)
        }
        body.add(.dial, dial)
        // Domed glass.
        var glass = DecorPart()
        let gR = R * 0.875, g0 = 0.86 * d, g1 = 0.975 * d
        glass.lathe([(0...10).map { i in
            let r = gR * (1 - Float(i) / 10)
            return [max(0, r), g0 + (g1 - g0) * (1 - (r / gR) * (r / gR))]
        }], sides: 72)
        // Planar uvs for the sheen.
        glass.uvs = glass.positions.map { SIMD2<Float>($0.x / (2 * gR) + 0.5, -$0.z / (2 * gR) + 0.5) }
        body.add(.clockGlass, glass, yToZ)
        body.finish(depth: d)

        let Rd = rt
        func hand(_ poly: [SIMD2<Float>], z: Float, slot: DecorSlot, extra: ((inout DecorPart) -> Void)? = nil) -> DecorModel {
            var p = DecorPart()
            p.extrude(poly.map { $0 * Rd }, z0: z - 0.0008, z1: z)
            extra?(&p)
            var m = DecorModel()
            m.add(slot, p)
            return m
        }
        let hour = hand([[-0.03, -0.14], [0.03, -0.14], [0.034, 0.30], [0, 0.52], [-0.034, 0.30]], z: 0.47 * d, slot: .handBlack)
        let minute = hand([[-0.024, -0.17], [0.024, -0.17], [0.026, 0.66], [0, 0.80], [-0.026, 0.66]], z: 0.53 * d, slot: .handBlack)
        let second = hand([[-0.007, -0.24], [0.007, -0.24], [0.0045, 0.88], [-0.0045, 0.88]], z: 0.59 * d, slot: .handRed) { p in
            // Counterweight disc and the centre cap.
            var disc: [SIMD2<Float>] = []
            for i in 0..<20 { let a = Float(i) / 20 * 2 * .pi; disc.append(SIMD2(cos(a), sin(a)) * 0.045 * Rd + SIMD2(0, -0.17 * Rd)) }
            p.extrude(disc, z0: 0.59 * d - 0.0008, z1: 0.59 * d)
            var cap = DecorPart()
            let cr = 0.045 * Rd
            cap.lathe([[[cr, 0], [cr, 0.0015], [cr * 0.7, 0.0028], [0, 0.0033]]], sides: 20)
            p.append(cap, translation([0, 0, 0.59 * d - 0.0008]) * yToZ)
        }
        return ClockParts(body: body, hour: hour, minute: minute, second: second)
    }

    // MARK: Chinese knot

    /// A red Chinese knot: a hanging loop and a button knot on top, the woven pan-chang diamond with scalloped
    /// edges and ear loops at its left, right and bottom corners, a jade bead, and a tassel (gold-banded head,
    /// alpha-tested thread skirts and loose strands) filling the lower half.
    static func knot(_ size: DecorSize) -> DecorModel {
        let dims = Decor.table(.knot, size)
        let w = Float(dims.w), h = Float(dims.h), d = Float(dims.d)
        var rng = DecorRandom(seed: 0x6B6E_6F74 &+ UInt64(size.hashValueStable))
        var model = DecorModel()
        var cords = DecorPart()
        let top = h / 2
        let D = min(0.64 * w, 0.215 * h)       // diamond diagonal
        let S = D / 2.0.squareRoot().f          // side of the woven square
        let n = 6
        let sp = S / Float(n)
        let rc = 0.31 * sp                      // cord radius
        let zc = d * 0.5
        let amp = min(rc * 0.65, zc - rc - 0.0006)
        let vpm: Float = 100                    // cord texture tile 1 cm
        let loopH = 0.085 * h
        let btnR = 0.05 * w
        let btnY = top - loopH - btnR * 0.6
        let cy = btnY - btnR - 0.004 - D / 2     // diamond centre
        func toWall(_ p: Float, _ q: Float) -> SIMD2<Float> { SIMD2((p - q) / 2.0.squareRoot().f, cy + (p + q) / 2.0.squareRoot().f) }
        func tube(_ pts: [SIMD3<Float>], _ r: Float = rc, sides: Int = 8) {
            cords.tube(pts, radii: Array(repeating: r, count: pts.count), sides: sides, vPerMetre: vpm)
        }
        func pos(_ i: Int) -> Float { -S / 2 + (Float(i) + 0.5) * sp }
        // Woven cords: along p at q_i and along q at p_j, over and under at each crossing.
        let samples = n * 6
        for i in 0..<n {
            var hp: [SIMD3<Float>] = [], vp: [SIMD3<Float>] = []
            for k in 0...samples {
                let s = -S / 2 + Float(k) / Float(samples) * S
                let ph = (s - pos(0)) / sp * .pi
                hp.append(SIMD3(toWall(s, pos(i)), zc + amp * cos(ph + Float(i) * .pi)))
                vp.append(SIMD3(toWall(pos(i), s), zc - amp * cos(ph + Float(i) * .pi)))
            }
            tube(hp); tube(vp)
        }
        // Scallops: half-loops joining neighbouring cords outside each edge.
        func scallop(_ c: SIMD2<Float>, _ out: SIMD2<Float>, _ along: SIMD2<Float>) {
            var pts: [SIMD3<Float>] = []
            for k in 0...12 {
                let a = -0.3 + Float(k) / 12 * (.pi + 0.6) // overlaps into the cords it joins
                let p = c + along * (-cos(a) * sp / 2) + out * (sin(a) * sp * 0.55)
                pts.append(SIMD3(p, zc))
            }
            tube(pts)
        }
        let e = S / 2
        for i in 0..<(n - 1) {
            let mid = (pos(i) + pos(i + 1)) / 2
            // p edges (cords along p end at p = ±e): pairs alternate between the two ends.
            let pEnd: Float = i % 2 == 0 ? e : -e
            let qEnd: Float = i % 2 == 0 ? -e : e
            let c1 = toWall(pEnd, mid), c2 = toWall(mid, qEnd)
            let pDir = simd_normalize(toWall(1, 0) - toWall(0, 0)), qDir = simd_normalize(toWall(0, 1) - toWall(0, 0))
            scallop(c1, pDir * (pEnd > 0 ? 1 : -1), qDir)
            scallop(c2, qDir * (qEnd > 0 ? 1 : -1), pDir)
        }
        // Ear loops at the left, right and bottom corners: two nested teardrops each.
        let earL = 0.16 * w
        let corners: [(SIMD2<Float>, SIMD2<Float>)] = [
            (toWall(-e, e), [-1, 0]), (toWall(e, -e), [1, 0]), (toWall(-e, -e), [0, -1]),
        ]
        for (cp, dir) in corners {
            let perp = SIMD2<Float>(-dir.y, dir.x)
            for (scale, zoff) in [(Float(1), Float(0)), (0.68, 0.0015)] {
                var pts: [SIMD3<Float>] = []
                let L = earL * scale * (dir.y < 0 ? 0.85 : 1)
                for k in 0...24 {
                    let t = Float(k) / 24
                    let a = 2 * .pi * t
                    let xn = (1 - cos(a)) / 2
                    let p = cp + dir * (L * xn) + perp * (L * 0.42 * sin(a) * pow(xn, 0.4))
                    pts.append(SIMD3(p, zc + zoff))
                }
                tube(pts)
            }
        }
        // Up from the top corner: two cords to the button knot, then the hanging loop.
        let topC = toWall(e, e)
        for sx in [Float(-1), 1] {
            tube([SIMD3(topC + SIMD2(sx * rc * 0.9, 0), zc), SIMD3(SIMD2(sx * rc * 0.9, btnY - btnR * 0.5), zc)])
        }
        var loop: [SIMD3<Float>] = []
        let loopW = 0.16 * w
        for k in 0...24 {
            let t = Float(k) / 24
            let a = 2 * .pi * t
            let yn = (1 - cos(a)) / 2
            let x = (loopW / 2) * sin(a) * pow(yn, 0.5)
            loop.append(SIMD3(x, btnY + btnR * 0.5 + (top - rc - btnY - btnR * 0.5) * yn, zc))
        }
        tube(loop, rc * 0.85)
        // Button knot: a cord-covered ball.
        cords.sphere(SIMD3(0, btnY, zc), radius: btnR, sides: 16, rings: 10, scale: [1, 1, min(1, (d / 2 - 0.0005) / btnR)])
        model.add(.cord, cords)

        // Below: cords down to a jade bead, then the tassel.
        let botC = toWall(-e, -e)
        let beadR = 0.075 * w
        let beadY = botC.y - earL * 0.85 - beadR * 0.6
        var c2 = DecorPart()
        for sx in [Float(-1), 1] {
            c2.tube([SIMD3(botC + SIMD2(sx * rc, 0), zc), SIMD3(sx * rc, beadY + beadR * 0.4, zc)], radii: [rc, rc], sides: 8, vPerMetre: vpm)
        }
        model.add(.cord, c2)
        var bead = DecorPart()
        let zs = min(1, (d / 2 - 0.0004) / beadR)
        bead.sphere(SIMD3(0, beadY, zc), radius: beadR, sides: 24, rings: 14, scale: [1, 1.08, zs])
        model.add(.bead, bead)

        // Tassel head: a short dome-topped cylinder wrapped in cord, two gold bands.
        let headTop = beadY - beadR * 1.08 - 0.003
        let headH = 0.07 * h, headR = 0.085 * w
        let zsq = min(1, (d / 2 - 0.0006) / headR)
        var head = DecorPart()
        head.lathe([[[headR * 0.98, 0], [headR, headH * 0.7], [headR * 0.8, headH * 0.92], [headR * 0.3, headH], [0, headH]]], sides: 24, vScale: headH * vpm)
        let headM = translation([0, headTop - headH, zc]) * simd_float4x4(diagonal: [1, 1, zsq, 1])
        model.add(.cord, head, headM)
        var bands = DecorPart()
        for f in [Float(0.18), 0.62] {
            var b = DecorPart()
            b.tube((0...24).map { k in let a = Float(k) / 24 * 2 * .pi; return [headR * 1.02 * cos(a), headH * f, headR * 1.02 * sin(a)] },
                   radii: Array(repeating: 0.0022, count: 25), sides: 6, vPerMetre: vpm)
            bands.append(b)
        }
        model.add(.cordGold, bands, headM)

        // Threads: three nested skirts (alpha-tested), flaring slightly, to the bottom of the box.
        let skTop = headTop - headH + 0.002, bottom = -h / 2
        var skirt = DecorPart()
        for (k, rk) in [Float(0.98), 0.86, 0.72].enumerated() {
            var s = DecorPart()
            s.lathe([[[headR * rk * 1.25, bottom], [headR * rk * 1.08, (bottom + skTop) / 2], [headR * rk, skTop]]], sides: 28,
                    uScale: 1 + Float(k) * 0.37)
            skirt.append(s, translation([0, 0, zc]) * simd_float4x4(diagonal: [1, 1, zsq, 1]))
        }
        model.add(.tassel, skirt)
        // Loose strands in front, swinging a little.
        var strands = DecorPart()
        let count = size == .small ? 26 : size == .medium ? 36 : 46
        for _ in 0..<count {
            let a = rng.f(-1.35, 1.35)
            let x0 = sin(a) * headR * 0.95
            let z0 = zc + cos(a) * headR * zsq * 0.95
            let sway = rng.f(-0.012, 0.012) * w / 0.2
            let end = bottom + rng.f(0, 0.025) * h / 0.6
            let pts = (0...8).map { k -> SIMD3<Float> in
                let t = Float(k) / 8
                return [x0 * (1 + 0.25 * t) + sway * t * t, skTop + (end - skTop) * t, min(d - 0.0006, z0 + 0.0003)]
            }
            strands.tube(pts, radii: Array(repeating: 0.0006, count: 9), sides: 3, vPerMetre: vpm)
        }
        model.add(.cord, strands)
        model.finish(depth: d)
        return model
    }

    // MARK: 福

    /// The 福 diamond: red paper (one sheet, its uvs the w × h box so the glyph is upright), curling up a little at the
    /// corners off the wall, with a thin paper edge.
    static func fu(_ size: DecorSize) -> DecorModel {
        let dims = Decor.table(.fu, size)
        let w = Float(dims.w), h = Float(dims.h), d = Float(dims.d)
        var model = DecorModel()
        let corners: [SIMD2<Float>] = [[0, -h / 2], [w / 2, 0], [0, h / 2], [-w / 2, 0]] // bottom, right, top, left
        func at(_ a: Float, _ b: Float) -> SIMD3<Float> {
            // Bilinear over the diamond: a from bottom→right edge, b from bottom→left edge.
            let p = corners[0] * (1 - a) * (1 - b) + corners[1] * a * (1 - b) + corners[2] * a * b + corners[3] * (1 - a) * b
            var lift: Float = 0
            for c in corners {
                let q = 1 - simd_length(p - c) / (w * 0.3)
                if q > 0 { lift = max(lift, q * q * q) }
            }
            // Always at least 0.7 mm off the wall, in front of the shadow quad (0.2 mm).
            let z = 0.0009 + (d - 0.001) * lift + 0.0001 * (1 + sin(p.x * 31) * cos(p.y * 23))
            return SIMD3(p, z)
        }
        var paper = DecorPart()
        paper.surface(18, 18, at, uv: { a, b in let p = at(a, b); return [p.x / w + 0.5, p.y / h + 0.5] })
        // Edge: a thin strip down toward the wall all round.
        let edgeSteps = 18
        for k in 0..<4 {
            for i in 0..<edgeSteps {
                func edge(_ t: Float) -> SIMD3<Float> {
                    switch k {
                    case 0: return at(t, 0)
                    case 1: return at(1, t)
                    case 2: return at(1 - t, 1)
                    default: return at(0, 1 - t)
                    }
                }
                let p0 = edge(Float(i) / Float(edgeSteps)), p1 = edge(Float(i + 1) / Float(edgeSteps))
                let out = simd_normalize(SIMD3((p0 + p1).x / 2, (p0 + p1).y / 2, 0))
                let drop: Float = 0.0003
                paper.quad([p0, p1, p1 - [0, 0, drop], p0 - [0, 0, drop]], [out, out, out, out],
                           [[p0.x / w + 0.5, p0.y / h + 0.5], [p1.x / w + 0.5, p1.y / h + 0.5], [p1.x / w + 0.5, p1.y / h + 0.5], [p0.x / w + 0.5, p0.y / h + 0.5]],
                           facing: out)
            }
        }
        model.add(.fuPaper, paper)
        model.finish(depth: 0.004)
        return model
    }

    // MARK: stocking

    struct StockingLayout { var heelU: Float; var toeU: Float }

    /// Where the heel and the toe fall along the stocking's length (for its felt texture).
    static func stockingLayout(_ size: DecorSize) -> StockingLayout {
        let c = stockingCentreline(size)
        return StockingLayout(heelU: c.heelS / c.length, toeU: c.toeS / c.length)
    }

    struct Centreline {
        var points: [SIMD2<Float>]
        var s: [Float]
        var length: Float
        var heelS: Float
        var toeS: Float
        var legHalf: Float
        var footHalf: Float
    }

    /// The stocking's centre line: down the leg, round the heel, along the foot to the toe (toe to the right).
    static func stockingCentreline(_ size: DecorSize) -> Centreline {
        let dims = Decor.table(.stocking, size)
        let w = Float(dims.w), h = Float(dims.h)
        let legHalf = 0.33 * w, footHalf = 0.118 * h
        let xLeg = -0.11 * w
        let yTop = h / 2 - 0.12 * h
        let yFoot = -h / 2 + footHalf
        let rb = legHalf * 1.05
        let xToe = w / 2 - 0.02 * w - footHalf * 0.15
        var pts: [SIMD2<Float>] = []
        // Leg (straight), bend (quarter circle, centre to the right), foot.
        let legEnd = yFoot + rb
        for i in 0..<12 { pts.append([xLeg, yTop + (legEnd - yTop) * Float(i) / 12]) }
        let heelStart = pts.count
        for i in 0...10 {
            let a = Float.pi + Float(i) / 10 * (.pi / 2) // from the left of the centre, down to below it
            pts.append(SIMD2(xLeg + rb, legEnd) + SIMD2(cos(a), sin(a)) * rb)
        }
        let heelEnd = pts.count - 1
        let footStart = pts.last!
        for i in 1...16 {
            let t = Float(i) / 16
            pts.append([footStart.x + (xToe - footStart.x) * t, footStart.y + 0.03 * h * t * t])
        }
        var s: [Float] = [0]
        for i in 1..<pts.count { s.append(s[i - 1] + simd_distance(pts[i], pts[i - 1])) }
        let heelS = (s[heelStart] + s[heelEnd]) / 2
        let length = s.last!
        return Centreline(points: pts, s: s, length: length, heelS: heelS, toeS: length - footHalf * 1.4, legHalf: legHalf, footHalf: footHalf)
    }

    /// A felt Christmas stocking: a puffy body swept along the centre line (heel bulge, rounded toe, felt with heel
    /// and toe patches in its texture), a fur cuff across the top (a base and three alpha-tested fur shells), and a
    /// cord hanging loop at the cuff's top-left.
    static func stocking(_ size: DecorSize) -> DecorModel {
        let dims = Decor.table(.stocking, size)
        let w = Float(dims.w), h = Float(dims.h), d = Float(dims.d)
        var model = DecorModel()
        let c = stockingCentreline(size)
        let bodyDepth = d * 0.62
        func sample(_ s: Float) -> (p: SIMD2<Float>, t: SIMD2<Float>) {
            var i = 0
            while i < c.s.count - 2 && c.s[i + 1] < s { i += 1 }
            let k = (s - c.s[i]) / max(1e-6, c.s[i + 1] - c.s[i])
            let p = c.points[i] + (c.points[i + 1] - c.points[i]) * min(1, max(0, k))
            return (p, simd_normalize(c.points[i + 1] - c.points[i]))
        }
        func halfWidth(_ s: Float) -> Float {
            let legToFoot = smooth01((s - (c.heelS - c.legHalf)) / (c.legHalf * 2))
            var a = c.legHalf + (c.footHalf - c.legHalf) * legToFoot
            a *= 1 + 0.10 * exp(-pow((s - c.heelS) / (c.legHalf * 0.6), 2)) // heel bulge
            let toeStart = c.length - c.footHalf * 1.15
            if s > toeStart { a *= sqrt(max(0, 1 - pow((s - toeStart) / (c.length - toeStart), 2))) }
            return max(a, 0.0008)
        }
        var body = DecorPart()
        body.surface(64, 16, { u, v in
            let s = u * c.length
            let (p, t) = sample(s)
            let nOut = SIMD2<Float>(t.y, -t.x) // the heel / sole side
            let a = halfWidth(s)
            let phi = v * .pi
            let depthK = min(1, a / (c.footHalf * 0.9))
            let z = 0.002 + bodyDepth * sin(phi) * (0.55 + 0.45 * depthK)
            let q = p + nOut * (a * cos(phi))
            return SIMD3(min(w / 2 - 0.0005, max(-w / 2 + 0.0005, q.x)), max(-h / 2 + 0.0005, q.y), z)
        }, uv: { u, v in [u, v] })
        model.add(.felt, body)

        // Fur cuff.
        let cuffH = 0.21 * h, cuffTop = h / 2 - 0.075 * h
        let furLen = 0.0045 * w / 0.25
        let bz = d - 0.0015 - furLen
        func cuff(_ u: Float, _ v: Float, out: Float) -> SIMD3<Float> {
            let x = (u - 0.5) * (w - 0.004)
            let e = pow(abs(2 * x / w), 4)
            let taper = sqrt(max(0, 1 - e))
            let phi = v * .pi
            let yc = cuffTop - cuffH / 2
            let hh = cuffH / 2 * (0.86 + 0.14 * taper)
            let base = SIMD3<Float>(x, yc - hh * cos(phi), 0.003 + (bz - 0.003) * sin(phi) * (0.25 + 0.75 * taper))
            return base
        }
        var furBase = DecorPart()
        let fuv: (Float, Float) -> SIMD2<Float> = { u, v in [u * w / 0.04, v * (cuffH * 1.6) / 0.04] }
        furBase.surface(40, 12, { u, v in cuff(u, v, out: 0) }, uv: fuv)
        model.add(.furBase, furBase)
        for (k, slot) in [DecorSlot.furShell1, .furShell2, .furShell3].enumerated() {
            var shell = DecorPart()
            let off = furLen * Float(k + 1) / 3
            shell.surface(40, 12, { u, v in
                let p = cuff(u, v, out: 0)
                let du = cuff(min(1, u + 0.01), v, out: 0) - cuff(max(0, u - 0.01), v, out: 0)
                let dv = cuff(u, min(1, v + 0.01), out: 0) - cuff(u, max(0, v - 0.01), out: 0)
                var n = simd_cross(du, dv)
                n = simd_length(n) > 1e-12 ? simd_normalize(n) : [0, 0, 1]
                return p + n * off + SIMD3<Float>(0, -off * 0.35, 0) // fur lies down a little
            }, uv: { u, v in fuv(u, v) + SIMD2<Float>(Float(k) * 0.013, 0) })
            model.add(slot, shell)
        }

        // Hanging loop: a cord from the cuff's top-left corner up to the top of the box.
        var loop: [SIMD3<Float>] = []
        let lx = -w / 2 + 0.12 * w, lw = 0.11 * w
        for k in 0...20 {
            let t = Float(k) / 20
            let a = 2 * .pi * t
            let yn = (1 - cos(a)) / 2
            loop.append([lx + lw / 2 * sin(a) * pow(yn, 0.5), cuffTop - 0.01 + (h / 2 - 0.004 - cuffTop + 0.01) * yn, 0.006])
        }
        var cord = DecorPart()
        cord.tube(loop, radii: Array(repeating: 0.0028, count: loop.count), sides: 8, vPerMetre: 100)
        model.add(.cord, cord)
        model.finish(depth: d)
        return model
    }

    // MARK: bunting

    /// Bunting: a jute cord sagging between the box's top corners and the cotton flags exactly where Decor.swift puts
    /// them (slots flag0…flag4 by colour), each a slightly billowing triangle, two-faced, with a hem folded over the cord.
    static func bunting(_ size: DecorSize) -> DecorModel {
        let dims = Decor.table(.bunting, size)
        let d = Float(dims.d)
        // A canonical item on a big back wall: its local x is room x − u, y is room y − y, z is how far out.
        let room = RoomSize(width: 20, height: 4, depth: 6)
        let item = DecorState(id: "b", name: "Bunting 1", kind: .bunting, wall: .back, u: 10, y: 2, size: size)
        func local(_ p: Vec3) -> SIMD3<Float> {
            let c = Decor.coords(.back, p, room)
            return [Float(c.u - item.u), Float(c.y - item.y), Float(c.out)]
        }
        var model = DecorModel()
        let cordR: Float = 0.0016, cz: Float = 0.0055
        let cordPts = Decor.buntingCord(item, room, out: Double(cz)).map(local)
        var cord = DecorPart()
        cord.tube(cordPts, radii: Array(repeating: cordR, count: cordPts.count), sides: 8, vPerMetre: 100)
        for end in [cordPts.first!, cordPts.last!] { cord.sphere(end, radius: cordR * 2.2, sides: 10, rings: 6, scale: [1, 1, 0.8]) }
        model.add(.twine, cord)

        let flags = Decor.buntingFlags(item, room, out: Double(cz))
        let slots: [DecorSlot] = [.flag0, .flag1, .flag2, .flag3, .flag4]
        let rh = cordR + 0.0007
        var rng = DecorRandom(seed: 0x6275_6E74 &+ UInt64(size.hashValueStable))
        for (i, f) in flags.enumerated() {
            let tl = local(f.topLeft), tr = local(f.topRight), tip = local(f.tip)
            let ci = Decor.buntingColors.firstIndex(of: f.color) ?? (i % slots.count)
            let billow = rng.f(0.0012, 0.0026), twist = rng.f(-0.0012, 0.0012)
            var part = DecorPart()
            for face in [Float(1), -1] {
                part.surface(6, 8, flip: face < 0, { a, b in
                    let top = tl + (tr - tl) * a
                    let p = top + (tip - top) * b
                    let cloth = billow * sin(.pi * a) * sqrt(1 - b) * (0.6 + 0.4 * b) + twist * (a - 0.5) * b
                    return [p.x, p.y, cz + face * rh * (1 - b) + cloth + face * 0.00025]
                }, uv: { a, b in [a + (0.5 - a) * b, 1 - b] })
            }
            // Hem over the cord.
            part.surface(6, 6, { a, v in
                let top = tl + (tr - tl) * a
                let phi = v * .pi
                return [top.x, top.y + rh * sin(phi), cz + rh * cos(phi)]
            }, uv: { a, _ in [a, 1] })
            model.add(slots[ci], part)
        }
        model.finish(depth: max(d, 0.012))
        return model
    }

    static func smooth01(_ x: Float) -> Float { let t = max(0, min(1, x)); return t * t * (3 - 2 * t) }
}

private extension UInt32 {
    func position(_ p: DecorPart) -> SIMD3<Float> { p.positions[Int(self)] }
}

private extension Double {
    var f: Float { Float(self) }
}

extension DecorSize {
    /// A seed that does not change between runs (hashValue does).
    var hashValueStable: Int {
        switch self {
        case .small: 1
        case .medium: 2
        case .large: 3
        }
    }
}
