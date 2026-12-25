// Procedural geometry of the props (balls, balloons, dice, the dice cup and tray, strings, shadow blobs) as plain
// arrays: positions, normals, tangents, bitangents, texture coordinates and triangles. No RealityKit here, so the
// same code also runs in the Mac harness that renders previews (see visionos/README.md, "道具"). PropMesh turns a
// PropGeo into a MeshResource.
//
// Frames: everything is built in the RealityKit local frame of the prop (y up, right-handed), except the die,
// which is built in room conventions from DiceSpec.faces and then mirrored (PropGeo.mirroredZ) so its pips sit
// where the server's face table says. Texture coordinates have v = 1 at the top of the image.

import Foundation
import RoomCore
import simd

struct PropGeo {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var tangents: [SIMD3<Float>] = []
    var bitangents: [SIMD3<Float>] = []
    var uvs: [SIMD2<Float>] = []
    var indices: [UInt32] = []

    var triangles: Int { indices.count / 3 }
    var vertexCount: Int { positions.count }

    @discardableResult
    mutating func vertex(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ uv: SIMD2<Float>, tangent t: SIMD3<Float>? = nil) -> UInt32 {
        let nn = simd_length(n) > 1e-9 ? simd_normalize(n) : SIMD3<Float>(0, 1, 0)
        var tt = t ?? Self.anyTangent(nn)
        tt = tt - nn * simd_dot(tt, nn)
        tt = simd_length(tt) > 1e-6 ? simd_normalize(tt) : Self.anyTangent(nn)
        positions.append(p); normals.append(nn); uvs.append(uv); tangents.append(tt)
        bitangents.append(simd_cross(nn, tt))
        return UInt32(positions.count - 1)
    }

    /// A triangle, turned so it faces the way its vertex normals point.
    mutating func tri(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
        let pa = positions[Int(a)], pb = positions[Int(b)], pc = positions[Int(c)]
        let fn = simd_cross(pb - pa, pc - pa)
        let vn = normals[Int(a)] + normals[Int(b)] + normals[Int(c)]
        if simd_dot(fn, vn) >= 0 { indices += [a, b, c] } else { indices += [a, c, b] }
    }

    mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) { tri(a, b, c); tri(a, c, d) }

    mutating func append(_ o: PropGeo) {
        let base = UInt32(positions.count)
        positions += o.positions; normals += o.normals; tangents += o.tangents; bitangents += o.bitangents; uvs += o.uvs
        indices += o.indices.map { $0 + base }
    }

    func transformed(_ m: simd_float4x4) -> PropGeo {
        var g = self
        let r = simd_float3x3(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                              SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                              SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
        let nm = r.inverse.transpose
        g.positions = positions.map { let w = m * SIMD4($0, 1); return SIMD3(w.x, w.y, w.z) }
        g.normals = normals.map { simd_normalize(nm * $0) }
        g.tangents = tangents.map { simd_normalize(r * $0) }
        g.bitangents = bitangents.map { simd_normalize(r * $0) }
        return g
    }

    /// Room conventions → RealityKit local: z negated, triangles turned back the right way out. The bitangent is
    /// mirrored too, so a texture drawn on a face reads the same from outside.
    func mirroredZ() -> PropGeo {
        var g = self
        func m(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y, -v.z) }
        g.positions = positions.map(m); g.normals = normals.map(m); g.tangents = tangents.map(m); g.bitangents = bitangents.map(m)
        g.indices = []
        for i in stride(from: 0, to: indices.count, by: 3) { g.indices += [indices[i], indices[i + 2], indices[i + 1]] }
        return g
    }

    static func anyTangent(_ n: SIMD3<Float>) -> SIMD3<Float> {
        let a: SIMD3<Float> = abs(n.y) < 0.9 ? [0, 1, 0] : [1, 0, 0]
        return simd_normalize(simd_cross(a, n))
    }

    // MARK: - Sphere (balls)

    /// Direction of texture coordinate (u, v) on a sphere: u = longitude / 2π, v = 1 at the north pole (+y).
    /// Seen from outside, u grows to the right (so textures are not mirrored).
    static func sphereDir(u: Double, v: Double) -> SIMD3<Double> {
        let lon = 2 * Double.pi * u, lat = Double.pi * (v - 0.5)
        return SIMD3(cos(lat) * cos(lon), sin(lat), -cos(lat) * sin(lon))
    }

    /// East (direction of growing u) at a direction.
    static func sphereEast(u: Double) -> SIMD3<Double> {
        let lon = 2 * Double.pi * u
        return SIMD3(-sin(lon), 0, -cos(lon))
    }

    static func sphere(radius: Float, segments: Int = 64, rings: Int = 40) -> PropGeo {
        var g = PropGeo()
        for j in 0...rings {
            let v = 1 - Double(j) / Double(rings)
            for i in 0...segments {
                let u = Double(i) / Double(segments)
                let d = sphereDir(u: u, v: v)
                let n = SIMD3<Float>(Float(d.x), Float(d.y), Float(d.z))
                let e = sphereEast(u: u)
                g.vertex(n * radius, n, [Float(u), Float(v)], tangent: SIMD3<Float>(Float(e.x), 0, Float(e.z)))
            }
        }
        let row = UInt32(segments + 1)
        for j in 0..<rings {
            for i in 0..<segments {
                let a = UInt32(j) * row + UInt32(i), b = a + 1, c = a + row + 1, d = a + row
                if j != 0 { g.tri(a, d, b) }
                if j != rings - 1 { g.tri(b, d, c) }
            }
        }
        return g
    }

    // MARK: - Lathe (cup, tray, balloon, knots)

    /// A surface of revolution about +y. `profile` is (radius, y); a section is smooth, sections meet at hard edges.
    /// Normals point to the left of the direction the profile runs in the (r, y) plane: run it up the outside, down
    /// the inside, inward across a top and outward across a bottom. v runs 0 → `vSpan` along the whole profile.
    static func lathe(_ sections: [[SIMD2<Float>]], segments: Int, vSpan: Float = 1, uRepeat: Float = 1) -> PropGeo {
        var g = PropGeo()
        let total = sections.reduce(Float(0)) { acc, s in acc + zip(s, s.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) } }
        var run: Float = 0
        for sec in sections where sec.count >= 2 {
            var rows: [UInt32] = []
            for (k, p) in sec.enumerated() {
                let prev = sec[max(0, k - 1)], next = sec[min(sec.count - 1, k + 1)]
                let t = simd_normalize(next - prev)
                let n2 = SIMD2<Float>(t.y, -t.x) // (radial, y)
                if k > 0 { run += simd_distance(sec[k - 1], p) }
                let v = total > 0 ? run / total * vSpan : 0
                rows.append(UInt32(g.positions.count))
                for i in 0...segments {
                    let u = Float(i) / Float(segments)
                    let a = 2 * Float.pi * u
                    let radial = SIMD3<Float>(cos(a), 0, -sin(a))
                    let east = SIMD3<Float>(-sin(a), 0, -cos(a))
                    let pos = radial * p.x + SIMD3<Float>(0, p.y, 0)
                    var n = radial * n2.x + SIMD3<Float>(0, n2.y, 0)
                    if simd_length(n) < 1e-6 { n = [0, 1, 0] }
                    g.vertex(pos, n, [u * uRepeat, v], tangent: east)
                }
            }
            let row = UInt32(segments + 1)
            for k in 0..<(rows.count - 1) {
                for i in 0..<UInt32(segments) {
                    let a = rows[k] + i, b = a + 1, c = rows[k + 1] + i + 1, d = rows[k + 1] + i
                    _ = row
                    if sec[k].x > 1e-6 || sec[k + 1].x > 1e-6 {
                        if sec[k].x <= 1e-6 { g.tri(a, c, d) } else if sec[k + 1].x <= 1e-6 { g.tri(a, b, d) } else { g.quad(a, b, c, d) }
                    }
                }
            }
        }
        return g
    }

    /// Points of a quarter-ish circle from angle a0 to a1 (radians, in the (r, y) plane) around c.
    static func arc(_ c: SIMD2<Float>, _ r: Float, _ a0: Float, _ a1: Float, _ n: Int) -> [SIMD2<Float>] {
        (0...n).map { i in
            let a = a0 + (a1 - a0) * Float(i) / Float(n)
            return c + SIMD2(cos(a), sin(a)) * r
        }
    }

    // MARK: - Balloons

    /// Round latex balloon: body about the server's sphere (radius r), a teardrop that narrows into the neck below,
    /// the rolled knot at the bottom; the string hangs from y = −PropMath.stringDrop(.round).
    static func roundBalloon(radius r: Float) -> (body: PropGeo, knot: PropGeo) {
        var prof: [SIMD2<Float>] = []
        let neckR: Float = 0.0058
        let steps = 90
        for i in 0...steps {
            let phi = Float.pi * Float(i) / Float(steps) // 0 at the top
            let t = phi / Float.pi
            // A touch flat on top, widest just above the middle, drawn out and narrowing below.
            let rho = r * (0.965 + 0.035 * cos(phi) + 0.16 * pow(t, 2.6))
            let x = rho * sin(phi) * (1 - 0.30 * pow(t, 4))
            if x < neckR * 1.15 && i > steps / 2 { break }
            prof.append([x, rho * cos(phi)])
        }
        prof.reverse() // bottom → top up the outside
        let drop = Float(PropMath.stringDrop(.round))
        let kc = -drop + 0.0045 // centre of the rolled lip
        let neckTop = prof[0].y, neckEnd = kc + 0.003
        var neck: [SIMD2<Float>] = []
        for k in 0...8 {
            let t = Float(k) / 8
            // Pinched in the middle, flaring into the body.
            neck.append([neckR * (0.92 - 0.12 * sin(t * .pi)) + neckR * 0.35 * pow(t, 3), neckEnd + (neckTop - neckEnd) * t])
        }
        let body = lathe([[SIMD2(0, neckEnd - 0.0004)] + neck + prof.dropFirst()], segments: 72)
        // Knot: a fat rolled lip with the tied lump under it, slightly squashed so it is not a perfect ring.
        let ring = arc([0.0052, kc], 0.0040, -.pi / 2, 1.5 * .pi, 18).map { SIMD2(max(0.0004, $0.x), $0.y) }
        var knot = lathe([ring], segments: 28).transformed(simd_float4x4(diagonal: [1.08, 1, 0.9, 1]))
        let lump = lathe([arc([0, kc - 0.0006], 0.0041, -.pi / 2, .pi / 2, 10)], segments: 20)
        knot.append(lump.transformed(Self.translation([0.0008, 0, 0]) * simd_float4x4(diagonal: [1.15, 1, 0.8, 1])))
        return (body, knot)
    }

    /// The classic heart outline (t in 0…2π), scaled to width w and height h, centred on its bounding box.
    static func heartOutline(_ t: Float, w: Float, h: Float) -> SIMD2<Float> {
        let x = 16 * pow(sin(t), 3)
        let y = 13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)
        // Raw bounds: x ±16, y −17…+12 (approximately 11.8).
        return SIMD2(x / 32 * w, (y + 2.6) / 29.6 * h)
    }

    /// A puffed foil heart: width w, height h, thickness th, centred: two sheets sealed round the edge, each
    /// puffed by its distance from the edge (so the lobes round off evenly and the cleft dips), a crimped flange
    /// round the seam, the flat valve neck and its tie at the bottom tip.
    static func heartBalloon(w: Float, h: Float, th: Float) -> (body: PropGeo, knot: PropGeo) {
        var g = PropGeo()
        let around = 144, rings = 26
        let centre = SIMD2<Float>(0, -0.02 * h)
        let outline: [SIMD2<Float>] = (0..<around).map { heartOutline(2 * .pi * Float($0) / Float(around), w: w, h: h) }
        func edgeDistance(_ p: SIMD2<Float>) -> Float {
            var best = Float.greatestFiniteMagnitude
            for j in 0..<around {
                let a = outline[j], b = outline[(j + 1) % around]
                let ab = b - a
                let t = max(0, min(1, simd_dot(p - a, ab) / max(simd_length_squared(ab), 1e-12)))
                best = min(best, simd_distance(p, a + ab * t))
            }
            return best
        }
        let full: Float = 0.085 // inflated to full thickness this far in from the edge
        for side: Float in [1, -1] {
            var idx: [[UInt32]] = []
            for k in 0...rings {
                let s = Float(k) / Float(rings)
                let ease = 1 - pow(1 - s, 1.6) // more rings near the edge
                var row: [UInt32] = []
                for j in 0..<around {
                    let p = centre + (outline[j] - centre) * ease
                    let d = k == rings ? 0 : min(1, edgeDistance(p) / full)
                    let z = th / 2 * pow(1 - (1 - d) * (1 - d), 0.62)
                    let uv = SIMD2<Float>(p.x / w + 0.5, p.y / h + 0.5)
                    row.append(g.vertex([p.x, p.y, z * side], [0, 0, side], uv, tangent: [1, 0, 0]))
                }
                idx.append(row)
            }
            for k in 0..<rings {
                for j in 0..<around {
                    let j1 = (j + 1) % around
                    g.quad(idx[k][j], idx[k][j1], idx[k + 1][j1], idx[k + 1][j])
                }
            }
        }
        g = g.smoothedNormals(keepingNear: [])
        // The crimped flange: a flat band (rounded edge) swept round the seam.
        let section: [SIMD2<Float>] = [[-0.002, 0.0009], [0.0012, 0.0007], [0.0042, 0.00045], [0.0053, 0], [0.0042, -0.00045], [0.0012, -0.0007], [-0.002, -0.0009]]
        var flange = PropGeo()
        var rowsIdx: [[UInt32]] = []
        for j in 0...around {
            let jj = j % around
            let p = outline[jj], prev = outline[(jj + around - 1) % around], next = outline[(jj + 1) % around]
            let t2 = simd_normalize(next - prev)
            let o = SIMD3<Float>(t2.y, -t2.x, 0) // outward (the outline runs clockwise)
            var row: [UInt32] = []
            for (k, c) in section.enumerated() {
                let a = section[max(0, k - 1)], b = section[min(section.count - 1, k + 1)]
                let tt = simd_normalize(b - a)
                let n2 = SIMD2<Float>(-tt.y, tt.x)
                let n = o * n2.x + SIMD3<Float>(0, 0, 1) * n2.y
                let pos = SIMD3<Float>(p.x, p.y, 0) + o * c.x + SIMD3<Float>(0, 0, c.y)
                row.append(flange.vertex(pos, n, [Float(j) / Float(around), 0.01], tangent: SIMD3(t2.x, t2.y, 0)))
            }
            rowsIdx.append(row)
        }
        for j in 0..<around { for k in 0..<(section.count - 1) {
            flange.quad(rowsIdx[j][k], rowsIdx[j + 1][k], rowsIdx[j + 1][k + 1], rowsIdx[j][k + 1])
        } }
        g.append(flange)
        // Neck: a short flat valve strip at the bottom tip, then the tie round it.
        let drop = Float(PropMath.stringDrop(.heart))
        var knot = lathe([[SIMD2(0.0042, 0), SIMD2(0.0052, 0.016)]], segments: 18)
            .transformed(simd_float4x4(diagonal: [1, 1, 0.4, 1]))
            .transformed(Self.translation([0, -drop + 0.002, 0]))
        let tie = lathe([arc([0.0042, 0], 0.0024, -.pi / 2, 1.5 * .pi, 14)], segments: 20)
        knot.append(tie.transformed(Self.translation([0, -drop + 0.0026, 0])))
        return (g, knot)
    }

    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(t, 1)
        return m
    }

    /// Recompute normals by averaging the faces at each vertex (positions welded within 0.05 mm).
    func smoothedNormals(keepingNear _: [Int]) -> PropGeo {
        var g = self
        var acc = [SIMD3<Float>](repeating: .zero, count: positions.count)
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            let fn = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            acc[a] += fn; acc[b] += fn; acc[c] += fn
        }
        // Weld duplicates (the centre ring) by quantized position.
        var groups: [SIMD3<Int32>: SIMD3<Float>] = [:]
        func key(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32((p.x * 20000).rounded()), Int32((p.y * 20000).rounded()), Int32((p.z * 20000).rounded())) }
        for (i, p) in positions.enumerated() { groups[key(p), default: .zero] += acc[i] }
        for (i, p) in positions.enumerated() {
            let n = groups[key(p)]!
            if simd_length(n) > 1e-12 {
                g.normals[i] = simd_normalize(n)
                var t = g.tangents[i] - g.normals[i] * simd_dot(g.tangents[i], g.normals[i])
                if simd_length(t) < 1e-6 { t = Self.anyTangent(g.normals[i]) }
                g.tangents[i] = simd_normalize(t)
                g.bitangents[i] = simd_cross(g.normals[i], g.tangents[i])
            }
        }
        return g
    }

    // MARK: - Die

    /// A rounded cube of edge `size` with edge radius `r`, one grid per face (flat middle, `edgeSteps` rows round
    /// each edge). Built in room conventions from DiceSpec.faces (so DieLayout's atlas puts each value on its face)
    /// and mirrored to the RealityKit frame.
    static func die(edgeSteps: Int = 4) -> PropGeo {
        let size = Float(DiceSpec.dieSize), r = Float(DiceSpec.dieEdgeRadius)
        let h = size / 2, inner = h - r
        // Grid coordinates across a face: the flat part in 2 steps, each rounded strip in edgeSteps.
        var coords: [Float] = []
        for i in 0...edgeSteps {
            // −h … −inner, in equal steps of the rounding's angle (45° at the face's border, 0 where it turns flat).
            let t = Float(i) / Float(edgeSteps)
            coords.append(-(inner + r * tan(Float.pi / 4 * (1 - t))))
        }
        coords.append(0)
        for c in coords.dropLast().reversed() { coords.append(-c) }
        var g = PropGeo()
        for f in DiceSpec.faces {
            let n = SIMD3<Float>(Float(f.normal.x), Float(f.normal.y), Float(f.normal.z))
            let u = SIMD3<Float>(Float(f.u.x), Float(f.u.y), Float(f.u.z))
            let v = SIMD3<Float>(Float(f.v.x), Float(f.v.y), Float(f.v.z))
            var idx: [[UInt32]] = []
            for b in coords {
                var row: [UInt32] = []
                for a in coords {
                    let p = n * h + u * a + v * b
                    let c = simd_clamp(p, SIMD3(repeating: -inner), SIMD3(repeating: inner))
                    let d = p - c
                    let nn = simd_length(d) > 1e-9 ? simd_normalize(d) : n
                    let q = c + nn * r
                    let st = DieLayout.faceST(f.value, SIMD3<Double>(Double(q.x), Double(q.y), Double(q.z)))
                    let uv = DieLayout.atlasUV(f.value, st)
                    row.append(g.vertex(q, nn, [Float(uv.x), Float(uv.y)], tangent: u))
                }
                idx.append(row)
            }
            for j in 0..<(coords.count - 1) {
                for i in 0..<(coords.count - 1) { g.quad(idx[j][i], idx[j][i + 1], idx[j + 1][i + 1], idx[j + 1][i]) }
            }
        }
        // In room conventions the face frame (u, v, n) is left-handed; tangents (u) and bitangents (v) are set as is.
        for i in 0..<g.positions.count {
            g.bitangents[i] = simd_normalize(simd_cross(g.tangents[i], g.normals[i])) // = v on the flat part
        }
        return g.mirroredZ()
    }

    // MARK: - Dice cup and tray

    struct CupParts { var body: PropGeo; var lining: PropGeo; var gold: PropGeo }

    /// The cup with its rim at y = 0 and the knob on top (DiceSpec sizes): a lacquered tapered body with a rounded
    /// shoulder, a rolled rim, a velvet-lined hollow, a gold band at the rim and under the top, a gold rosette and knob.
    static func diceCup(segments: Int = 72) -> CupParts {
        let ro = Float(DiceSpec.cupRimOuterRadius), ri = Float(DiceSpec.cupRimInnerRadius)
        let to = Float(DiceSpec.cupTopOuterRadius), ti = Float(DiceSpec.cupTopInnerRadius)
        let H = Float(DiceSpec.cupHeight), T = Float(DiceSpec.cupTopThickness)
        func outerR(_ y: Float) -> Float { ro + (to - ro) * y / H }
        func innerR(_ y: Float) -> Float { ri + (ti - ri) * y / (H - T) }
        let shoulder: Float = 0.007
        // Outside: from the rim's rounded bottom up the taper, round the shoulder, across the top to the rosette.
        var outside: [SIMD2<Float>] = []
        let lip = (ro - ri) / 2
        outside += arc([ri + lip, lip], lip, -.pi / 2, 0, 6).map { SIMD2($0.x, $0.y) }
        for k in 1...12 {
            let y = lip + (H - shoulder - lip) * Float(k) / 12
            outside.append([outerR(y), y])
        }
        outside += arc([to - shoulder, H - shoulder], shoulder, 0, .pi / 2, 8)
        outside.append([0.017, H])
        let body = lathe([outside], segments: segments, vSpan: 1, uRepeat: 2)
        // Inside: down from the ceiling's edge to the rim's inner edge.
        var inside: [SIMD2<Float>] = [[0, H - T], [innerR(H - T) - 0.004, H - T]]
        inside += arc([innerR(H - T) - 0.004, H - T - 0.004], 0.004, .pi / 2, 0, 4)
        for k in stride(from: 11, through: 0, by: -1) {
            let y = (H - T - 0.004) * Float(k) / 12
            inside.append([innerR(y), y])
        }
        inside.append([ri + lip, 0]) // meets the rolled rim
        // Lathe normals point left of the run: going down the inside points inward (to the axis), as wanted.
        let lining = lathe([inside.map { SIMD2($0.x, $0.y) }], segments: segments, vSpan: 1, uRepeat: 2)
        // Gold: a band just above the rim, a thin one under the shoulder, the rosette, the knob with a collar.
        func band(_ y0: Float, _ y1: Float, _ out: Float) -> [SIMD2<Float>] {
            let a = outerR(y0) + out, b = outerR(y1) + out
            let e: Float = 0.0007
            return arc([a - e, y0 + e], e, -.pi / 2, 0, 3) + arc([b - e, y1 - e], e, 0, .pi / 2, 3)
        }
        var gold = lathe([band(0.0045, 0.0125, 0.0009)], segments: segments)
        gold.append(lathe([band(H - shoulder - 0.0055, H - shoulder - 0.0025, 0.0006)], segments: segments))
        // Rosette: a domed disc under the knob.
        let rosette: [SIMD2<Float>] = [[0.0172, H - 0.0004], [0.0172, H + 0.0012]] + arc([0.0145, H + 0.0012], 0.0027, 0, .pi / 2, 4)
            + [[0.006, H + 0.0042]]
        gold.append(lathe([rosette], segments: 48))
        // Knob: a ball on a short neck with a collar ring.
        // The ball (centre knobCenter above the rim) rises out of the rosette's top.
        let kc = Float(DiceSpec.knobCenter), kr = Float(DiceSpec.knobRadius)
        let rosetteTop = H + 0.0040
        let a0 = asin(max(-1, min(1, (rosetteTop - kc) / kr)))
        gold.append(lathe([arc([0, kc], kr, a0, .pi / 2, 18)], segments: 40))
        let collar = arc([kr * cos(a0), rosetteTop + 0.0003], 0.0011, -.pi / 2, 1.5 * .pi, 8)
        gold.append(lathe([collar], segments: 40))
        return CupParts(body: body, lining: lining, gold: gold)
    }

    struct TrayParts { var wood: PropGeo; var felt: PropGeo; var gold: PropGeo }

    /// The tray with its bottom at y = 0: a lacquered disc with a rounded edge and bevelled foot, a gold inlay ring,
    /// and the felt-lined top, recessed a fraction of a millimetre.
    static func diceTray(segments: Int = 72) -> TrayParts {
        let R = Float(DiceSpec.trayRadius), T = Float(DiceSpec.trayThickness)
        let feltR: Float = R - 0.0075, e: Float = 0.0022
        var wood: [SIMD2<Float>] = [[0, 0], [R - 0.003, 0]]
        wood += arc([R - 0.003, 0.003], 0.003, -.pi / 2, 0, 4).dropFirst()
        wood += [[R, T - e]]
        wood += arc([R - e, T - e], e, 0, .pi / 2, 6).dropFirst()
        wood += [[feltR + 0.0004, T], [feltR, T - 0.0006]]
        let felt: [SIMD2<Float>] = [[feltR, T - 0.0006], [0, T - 0.0006]]
        let ringR: Float = R - 0.0042
        let inlay: [SIMD2<Float>] = [[ringR - 0.0006, T + 0.00005], [ringR + 0.0006, T + 0.00005]]
        return TrayParts(wood: lathe([wood], segments: segments, vSpan: 1, uRepeat: 3),
                         felt: lathe([felt], segments: segments),
                         gold: lathe([inlay.reversed()], segments: segments))
    }

    // MARK: - Small things

    /// A unit cylinder along +y from 0 to 1, radius 1 (scaled per string segment).
    static func stringSegment(sides: Int = 6) -> PropGeo {
        lathe([[SIMD2(1, 0), SIMD2(1, 1)]], segments: sides)
    }

    /// The beach ball's valve: a short plug with a rounded cap, standing on the surface along +y.
    static func valve() -> PropGeo {
        var p: [SIMD2<Float>] = [[0.0075, -0.002], [0.0075, 0.0004]]
        p += arc([0.0062, 0.0004], 0.0013, 0, .pi / 2, 4)
        p += [[0.0042, 0.0017], [0.0042, 0.0036]]
        p += arc([0.0032, 0.0036], 0.001, 0, .pi / 2, 4)
        p += [[0, 0.0046]]
        return lathe([p], segments: 28)
    }

    /// A square on the xz plane (y up), 1 × 1, for the shadow blob.
    static func blob() -> PropGeo {
        var g = PropGeo()
        let a = g.vertex([-0.5, 0, -0.5], [0, 1, 0], [0, 1]), b = g.vertex([0.5, 0, -0.5], [0, 1, 0], [1, 1])
        let c = g.vertex([0.5, 0, 0.5], [0, 1, 0], [1, 0]), d = g.vertex([-0.5, 0, 0.5], [0, 1, 0], [0, 0])
        g.quad(a, b, c, d)
        return g
    }
}
