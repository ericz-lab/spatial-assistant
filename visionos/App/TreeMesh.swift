// Procedural Nordmann fir for the headset: trunk, whorls of branches with flat sprays of needles,
// a pot, and the meshes of the decorations (ball with cap and thread, mini bulb on a socket, a
// faceted star, a wire tube). No asset files: the needle and bark textures are painted here with
// Core Graphics, and the geometry is built with MeshDescriptor and merged into a few big meshes.
//
// Tree-local frame: y up, the origin at the centre of the bottom of the trunk (the tree's `base`),
// local +z = toward the front of the room (room −z). The shape follows the ornament cone of
// shared/tree.ts / RoomCore Tree.swift: branch tips reach about the cone surface, so balls and bulbs
// placed on the cone sit at the tips. Seeded random, so the same height always gives the same tree.

import RealityKit
import RoomCore
import UIKit

/// Small deterministic random generator (SplitMix64).
struct TreeRandom {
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

/// One mesh part being built: positions, normals, uvs, triangles.
struct MeshPart {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var uvs: [SIMD2<Float>] = []
    var indices: [UInt32] = []

    var triangles: Int { indices.count / 3 }

    mutating func vertex(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ uv: SIMD2<Float>) -> UInt32 {
        positions.append(p); normals.append(n); uvs.append(uv)
        return UInt32(positions.count - 1)
    }

    mutating func tri(_ a: UInt32, _ b: UInt32, _ c: UInt32) { indices += [a, b, c] }

    func descriptor(_ name: String, material: UInt32 = 0) -> MeshDescriptor {
        var d = MeshDescriptor(name: name)
        d.positions = MeshBuffers.Positions(positions)
        d.normals = MeshBuffers.Normals(normals)
        d.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        d.primitives = .triangles(indices)
        d.materials = .allFaces(material)
        return d
    }

    /// A surface of revolution about +y: `profile` is (radius, y) from bottom to top; `uScale` wraps the texture.
    mutating func lathe(_ profile: [SIMD2<Float>], sides: Int, at o: SIMD3<Float> = .zero,
                        axis: simd_quatf = simd_quatf(angle: 0, axis: [0, 1, 0]), vScale: Float = 1) {
        let base = UInt32(positions.count)
        // Profile normals from the neighbouring points.
        var pn: [SIMD2<Float>] = []
        for i in profile.indices {
            let a = profile[max(0, i - 1)], b = profile[min(profile.count - 1, i + 1)]
            let d = b - a
            var n = SIMD2<Float>(d.y, -d.x)
            if simd_length(n) < 1e-9 { n = SIMD2<Float>(0, 1) }
            pn.append(simd_normalize(n))
        }
        for j in 0...sides {
            let a = Float(j) / Float(sides) * 2 * .pi
            let c = cos(a), s = sin(a)
            for (i, p) in profile.enumerated() {
                let pos = SIMD3<Float>(p.x * c, p.y, p.x * s)
                let n = SIMD3<Float>(pn[i].x * c, pn[i].y, pn[i].x * s)
                _ = vertex(o + axis.act(pos), axis.act(n), SIMD2<Float>(Float(j) / Float(sides), Float(i) / Float(max(1, profile.count - 1)) * vScale))
            }
        }
        let m = UInt32(profile.count)
        for j in 0..<UInt32(sides) {
            for i in 0..<(m - 1) {
                let a = base + j * m + i, b = base + (j + 1) * m + i
                tri(a, a + 1, b + 1)
                tri(a, b + 1, b)
            }
        }
    }

    /// A tapered tube along a polyline (radius per point), `sides` around; v runs along the length.
    mutating func tube(_ pts: [SIMD3<Float>], radii: [Float], sides: Int, vPerMetre: Float) {
        guard pts.count > 1 else { return }
        let base = UInt32(positions.count)
        var v: Float = 0
        var ref = SIMD3<Float>(0, 1, 0)
        for i in pts.indices {
            let d = simd_normalize(pts[min(i + 1, pts.count - 1)] - pts[max(i - 1, 0)])
            if abs(simd_dot(ref, d)) > 0.95 { ref = SIMD3<Float>(1, 0, 0) }
            let s = simd_normalize(simd_cross(d, ref)), u = simd_cross(s, d)
            if i > 0 { v += simd_distance(pts[i], pts[i - 1]) * vPerMetre }
            for j in 0...sides {
                let a = Float(j) / Float(sides) * 2 * .pi
                let n = s * cos(a) + u * sin(a)
                _ = vertex(pts[i] + n * radii[i], n, SIMD2<Float>(Float(j) / Float(sides), v))
            }
        }
        let m = UInt32(sides + 1)
        for i in 0..<UInt32(pts.count - 1) {
            for j in 0..<UInt32(sides) {
                let a = base + i * m + j, b = base + (i + 1) * m + j
                tri(a, b, b + 1)
                tri(a, b + 1, a + 1)
            }
        }
    }
}

@MainActor
enum TreeMesh {
    // MARK: the fir

    struct Fir {
        let foliage: MeshResource
        let wood: MeshResource
        let pot: MeshResource
        let core: MeshResource
        let triangles: Int
        let branches: Int
        let sprays: Int
    }

    private static var firCache: [Int: Fir] = [:]

    /// The fir for a tree of height `h` (cached per millimetre of height).
    static func fir(height h: Double) -> Fir {
        let key = Int((h * 1000).rounded())
        if let f = firCache[key] { return f }
        let f = buildFir(Float(h))
        firCache[key] = f
        return f
    }

    /// Needle spray texture atlas columns.
    private enum Col: Int { case dark = 0, mid, light, under }

    private static let atlasColumns: Float = 4

    private static func buildFir(_ h: Float) -> Fir {
        var rng = TreeRandom(seed: 0x4E6F_7264_6D61_6E6E) // "Nordmann"
        var foliage = MeshPart(), wood = MeshPart()
        let y0 = Float(Tree.trunkHeight) * h
        let span = h - y0
        let r0 = Float(Tree.foliageRadius) * h
        /// Ornament cone radius at height y (local), clamped below the foliage bottom.
        func envelope(_ y: Float) -> Float { r0 * max(0, min(1, 1 - (y - y0) / span)) }
        // Needles and twigs are a real size on a 1.5 m tree (needles about 2.4 cm) and scale down with
        // a smaller tree, a little less than in proportion (0.6 m: half size), so it stays dense.
        let sz: Float = h >= 1.5 ? min(1.25, h / 1.5) : h >= 0.6 ? 0.5 + (h - 0.6) / 0.9 * 0.5 : h / 1.2
        let needle: Float = 0.024 * sz
        let sprayW = needle * 2
        let tileLen = sprayW * 2 // the texture column is twice as tall as wide
        var branches = 0, sprays = 0

        // Flat needle sprays along a polyline (a twig or a branch), V-folded slightly upward like a fir.
        func spray(_ pts: [SIMD3<Float>], up: SIMD3<Float>, width: Float, tipNarrow: Bool = true) {
            guard pts.count > 1 else { return }
            var total: Float = 0
            for i in 1..<pts.count { total += simd_distance(pts[i], pts[i - 1]) }
            var along: Float = rng.f(0, 1) * tileLen
            var done: Float = 0
            for i in 1..<pts.count {
                let a = pts[i - 1], b = pts[i]
                let len = simd_distance(a, b)
                guard len > 1e-5 else { continue }
                let d = (b - a) / len
                var s = simd_cross(d, up)
                if simd_length(s) < 1e-4 { s = simd_cross(d, SIMD3<Float>(1, 0, 0)) }
                s = simd_normalize(s)
                let cu = simd_cross(s, d)
                func w(_ at: Float) -> Float {
                    guard tipNarrow else { return width }
                    let left = total - at
                    return width * (0.45 + 0.55 * min(1, left / (width * 0.9)))
                }
                let wa = w(done), wb = w(done + len)
                done += len
                let fold: Float = 0.28 // tan of the V's upward angle
                // Colour from how far out the segment is: dark inside, light new growth at the tips.
                let mid = (a + b) / 2
                let rad = simd_length(SIMD2<Float>(mid.x, mid.z))
                let frac = rad / max(envelope(mid.y), 1e-3)
                var col: Col = frac < 0.55 ? .dark : frac > 0.86 ? .light : .mid
                if rng.chance(0.22) { col = col == .dark ? .mid : col == .light ? .mid : (rng.chance(0.5) ? .dark : .light) }
                let outward = rad > 1e-4 ? SIMD3<Float>(mid.x / rad, 0, mid.z / rad) : d
                let nf = simd_normalize(cu * 0.6 + outward * 0.5 + SIMD3<Float>(0, 0.25, 0))
                let nb = simd_normalize(-cu * 0.35 + outward * 0.7 - SIMD3<Float>(0, 0.05, 0))
                let va = along / tileLen, vb = (along + len) / tileLen
                along += len
                func uv(_ c: Col, _ x: Float) -> Float { (Float(c.rawValue) + 0.02 + 0.96 * x) / atlasColumns }
                // Top: a shallow V (4 triangles). Underside: one flat quad just below, facing down.
                let aL = foliage.vertex(a - s * wa / 2 + cu * (wa / 2 * fold), nf, [uv(col, 0), va])
                let aC = foliage.vertex(a, nf, [uv(col, 0.5), va])
                let aR = foliage.vertex(a + s * wa / 2 + cu * (wa / 2 * fold), nf, [uv(col, 1), va])
                let bL = foliage.vertex(b - s * wb / 2 + cu * (wb / 2 * fold), nf, [uv(col, 0), vb])
                let bC = foliage.vertex(b, nf, [uv(col, 0.5), vb])
                let bR = foliage.vertex(b + s * wb / 2 + cu * (wb / 2 * fold), nf, [uv(col, 1), vb])
                foliage.tri(aC, aR, bR); foliage.tri(aC, bR, bC)
                foliage.tri(aC, bC, bL); foliage.tri(aC, bL, aL)
                let off = cu * (wa / 4 * fold - 0.0015)
                let uL = foliage.vertex(a - s * wa / 2 + off, nb, [uv(.under, 0), va])
                let uR = foliage.vertex(a + s * wa / 2 + off, nb, [uv(.under, 1), va])
                let vL = foliage.vertex(b - s * wb / 2 + off, nb, [uv(.under, 0), vb])
                let vR = foliage.vertex(b + s * wb / 2 + off, nb, [uv(.under, 1), vb])
                foliage.tri(uL, vR, uR); foliage.tri(uL, vL, vR)
                sprays += 1
            }
        }

        /// Resample a curve into pieces about `step` long.
        func sample(_ f: (Float) -> SIMD3<Float>, length: Float, step: Float) -> [SIMD3<Float>] {
            let n = max(2, Int((length / step).rounded(.up)))
            return (0...n).map { f(Float($0) / Float(n)) }
        }

        /// One branch from the trunk at height yb, azimuth az (radians, local), its tip on (or just inside) the cone.
        func branch(yb: Float, az: Float, reach: Float, tWhorl: Float, thick: Float) {
            branches += 1
            // Droop: the lowest branches hang down a little, the top ones turn up.
            let droop = (-0.035 + 0.075 * tWhorl) * h + rng.f(-0.01, 0.01) * h
            var yTip = max(y0 - 0.02 * h, yb + droop)
            var rTip = envelope(yTip) * reach
            if yTip < y0 { rTip = r0 * reach }
            if rTip < 0.02 * h { rTip = 0.02 * h; yTip = yb + 0.02 * h }
            let bend = rng.f(-0.18, 0.18)
            let dir = { (s: Float) -> SIMD3<Float> in
                let a = az + bend * s * s
                return SIMD3<Float>(sin(a), 0, cos(a))
            }
            let arch = 0.10 * rTip * (1 - tWhorl * 0.5)
            let point = { (s: Float) -> SIMD3<Float> in
                let y = yb + (yTip - yb) * pow(s, 1.5) + arch * s * (1 - s)
                return dir(s) * (rTip * s) + SIMD3<Float>(0, y, 0)
            }
            let length = rTip * 1.05
            let step = sprayW * 1.25
            // Wood: a thin tapered tube (visible inside the tree and where the sprays leave gaps).
            let wpts = sample(point, length: length, step: length / 6)
            wood.tube(wpts, radii: wpts.indices.map { thick * (1 - 0.8 * Float($0) / Float(wpts.count - 1)) }, sides: 5, vPerMetre: 4)
            // The branch's own spray, from a little way out.
            let up = simd_normalize(SIMD3<Float>(0, 1, 0) + dir(0.5) * 0.15)
            let bpts = sample({ point(0.12 + 0.88 * $0) }, length: length * 0.88, step: step)
            spray(bpts, up: up, width: sprayW * 1.05)
            // Side twigs, in pairs, getting shorter toward the tip; the longer ones carry their own small twigs.
            let spacing = 0.024 * sz
            var s: Float = 0.16 + rng.f(0, 0.05)
            var side: Float = rng.chance(0.5) ? 1 : -1
            while s < 0.94 {
                let p = point(s)
                let tangent = simd_normalize(point(min(1, s + 0.02)) - point(max(0, s - 0.02)))
                for k in 0..<2 {
                    let sgn = k == 0 ? side : -side
                    if k == 1 && rng.chance(0.1) { continue }
                    let ang = (rng.f(45, 68) * .pi / 180) * sgn
                    let q = simd_quatf(angle: ang, axis: up)
                    var td = q.act(tangent)
                    td.y += rng.f(-0.3, 0.4)
                    td = simd_normalize(td)
                    var len = (0.30 * rTip * pow(1 - s, 0.6) + 0.035 * sz + 0.03 * sz * tWhorl) * rng.f(0.75, 1.1)
                    len = min(len, 0.15 * sz)
                    // Keep the twig end inside the cone.
                    for _ in 0..<6 {
                        let e = p + td * len
                        if simd_length(SIMD2<Float>(e.x, e.z)) <= envelope(e.y) * 1.02 || len < 0.02 * sz { break }
                        len *= 0.8
                    }
                    let droopT = rng.f(0.08, 0.2) * len
                    let tw = sample({ u in p + td * (len * u) - SIMD3<Float>(0, droopT * u * u, 0) }, length: len, step: step)
                    let tup = simd_normalize(up - td * simd_dot(up, td))
                    spray(tw, up: tup, width: sprayW * rng.f(0.85, 1.0))
                    // Tertiary twigs on the longer twigs.
                    if len > 0.06 * sz {
                        var u: Float = 0.25
                        while u < 0.85 {
                            let q0 = p + td * (len * u) - SIMD3<Float>(0, droopT * u * u, 0)
                            for sg: Float in [-1, 1] where rng.chance(0.5) {
                                var d2 = simd_quatf(angle: sg * rng.f(40, 60) * .pi / 180, axis: tup).act(td)
                                d2.y += rng.f(-0.25, 0.3)
                                d2 = simd_normalize(d2)
                                let l2 = len * (1 - u) * rng.f(0.35, 0.55) + 0.012 * sz
                                spray([q0, q0 + d2 * (l2 * 0.5), q0 + d2 * l2 - SIMD3<Float>(0, l2 * 0.12, 0)], up: tup, width: sprayW * 0.85)
                            }
                            u += (0.032 * sz) / len
                        }
                    }
                }
                side = -side
                s += (spacing / max(length, 0.05)) * rng.f(0.8, 1.25)
            }
        }

        // Trunk: from inside the pot to just under the tip, tapering.
        let tpts = (0...12).map { i -> SIMD3<Float> in
            let u = Float(i) / 12
            return SIMD3<Float>(rng.f(-0.002, 0.002) * h * u, u * h * 0.985, rng.f(-0.002, 0.002) * h * u)
        }
        let trunkR = Float(Tree.trunkRadius) * h
        wood.tube(tpts, radii: tpts.map { trunkR * 0.85 * pow(1 - $0.y / h, 1.5) + 0.0015 * h }, sides: 9, vPerMetre: 3)

        // Whorls: one per ~15 cm of height (at least 5), bottom to near the top, plus smaller
        // branches between them.
        let whorls = max(9, min(20, Int((h / 0.11).rounded())))
        let tTop: Float = 0.86
        for k in 0..<whorls {
            let u = Float(k) / Float(whorls - 1)
            let tw = 0.015 + pow(u, 0.92) * (tTop - 0.015) + rng.f(-0.012, 0.012)
            let yb = y0 + tw * span + 0.015 * h
            let n = Int((9 - 1.5 * u).rounded()) + (rng.chance(0.4) ? 1 : 0)
            let a0 = rng.f(0, 2 * .pi)
            let thick = (0.009 - 0.005 * u) * h
            for i in 0..<n {
                if rng.chance(0.06) { continue }
                let az = a0 + Float(i) / Float(n) * 2 * .pi + rng.f(-0.28, 0.28)
                branch(yb: yb, az: az, reach: rng.f(0.93, 1.03), tWhorl: tw, thick: thick)
            }
            // Between this whorl and the next: shorter branches that fill the inside.
            if k < whorls - 1 {
                let between = 5
                for _ in 0..<between {
                    let tb = tw + (tTop / Float(whorls - 1)) * rng.f(0.3, 0.7)
                    let ybb = y0 + tb * span + 0.01 * h
                    branch(yb: ybb, az: rng.f(0, 2 * .pi), reach: rng.f(0.72, 0.95), tWhorl: tb, thick: thick * 0.6)
                }
            }
        }
        // The top: a straight leader with sprays around it and a few small upturned shoots.
        let leaderBase = y0 + 0.84 * span
        for i in 0..<3 {
            let a = Float(i) / 3 * 2 * .pi + 0.4
            let up = SIMD3<Float>(cos(a), 0, sin(a))
            let pts = (0...6).map { SIMD3<Float>(0, leaderBase + (h - leaderBase) * Float($0) / 6, 0) }
            spray(pts, up: up, width: sprayW * 0.8)
        }
        for i in 0..<5 {
            let a = Float(i) / 5 * 2 * .pi + rng.f(-0.3, 0.3)
            let tb = 0.9 + rng.f(-0.02, 0.03)
            let yb = y0 + tb * span
            let d = simd_normalize(SIMD3<Float>(sin(a), 1.1, cos(a)))
            let len = max(0.03 * sz, envelope(yb) * 1.6)
            let pts = (0...4).map { SIMD3<Float>(0, yb, 0) + d * (len * Float($0) / 4) }
            spray(pts, up: simd_normalize(SIMD3<Float>(-sin(a), 0.6, -cos(a))), width: sprayW * 0.8)
        }

        // A dark inner core (60% of the cone) so the gaps between branches look deep, not see-through.
        var core = MeshPart()
        core.lathe([[r0 * 0.28, y0 + 0.02 * h], [r0 * 0.32, y0 + 0.08 * span], [r0 * 0.12, y0 + 0.3 * span], [0.001, y0 + 0.38 * span]], sides: 20)
        // Pot: a tapered matte ceramic pot with a rim, soil inside (part 0 pot, part 1 soil).
        var pot = MeshPart(), soil = MeshPart()
        let pr = 0.085 * h, ph = 0.075 * h
        pot.lathe([[pr * 0.72, 0], [pr * 0.78, 0.004 * h], [pr * 0.96, ph * 0.86], [pr * 1.04, ph * 0.88], [pr * 1.05, ph],
                   [pr * 0.95, ph], [pr * 0.93, ph * 0.9]], sides: 40)
        soil.lathe([[pr * 0.93, ph * 0.88], [pr * 0.5, ph * 0.9], [0, ph * 0.92]], sides: 24)

        let foliageMesh = (try? MeshResource.generate(from: [foliage.descriptor("firNeedles")])) ?? .generateCone(height: span, radius: r0)
        let woodMesh = (try? MeshResource.generate(from: [wood.descriptor("firWood")])) ?? .generateCylinder(height: h, radius: trunkR)
        let potMesh = (try? MeshResource.generate(from: [pot.descriptor("firPot", material: 0), soil.descriptor("firSoil", material: 1)]))
            ?? .generateCylinder(height: ph, radius: pr)
        let coreMesh = (try? MeshResource.generate(from: [core.descriptor("firCore")])) ?? .generateCone(height: span, radius: r0 * 0.5)
        let tris = foliage.triangles + wood.triangles + pot.triangles + soil.triangles + core.triangles
        return Fir(foliage: foliageMesh, wood: woodMesh, pot: potMesh, core: coreMesh, triangles: tris, branches: branches, sprays: sprays)
    }

    // MARK: materials

    static let foliageMaterial: RealityKit.Material = {
        var m = PhysicallyBasedMaterial()
        if let tex = needleTexture() {
            let sd = MTLSamplerDescriptor()
            sd.sAddressMode = .clampToEdge
            sd.tAddressMode = .repeat
            sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
            m.baseColor = .init(tint: .white, texture: .init(tex, sampler: .init(sd)))
        } else {
            m.baseColor = .init(tint: UIColor(red: 0.08, green: 0.28, blue: 0.12, alpha: 1))
        }
        m.opacityThreshold = 0.45
        m.roughness = 0.62
        m.metallic = 0.0
        m.specular = 0.25
        return m
    }()

    static let coreMaterial: RealityKit.Material = {
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: UIColor(red: 0.05, green: 0.13, blue: 0.065, alpha: 1))
        m.roughness = 1.0
        m.specular = 0.0
        return m
    }()

    static let woodMaterial: RealityKit.Material = {
        var m = PhysicallyBasedMaterial()
        if let tex = barkTexture() {
            m.baseColor = .init(tint: .white, texture: .init(tex))
        } else {
            m.baseColor = .init(tint: UIColor(red: 0.30, green: 0.22, blue: 0.16, alpha: 1))
        }
        m.roughness = 0.95
        m.specular = 0.1
        return m
    }()

    static let potMaterials: [RealityKit.Material] = {
        var pot = PhysicallyBasedMaterial()
        pot.baseColor = .init(tint: UIColor(red: 0.86, green: 0.83, blue: 0.77, alpha: 1))
        pot.roughness = 0.55
        pot.specular = 0.35
        var soil = PhysicallyBasedMaterial()
        soil.baseColor = .init(tint: UIColor(red: 0.16, green: 0.11, blue: 0.08, alpha: 1))
        soil.roughness = 1.0
        soil.specular = 0.05
        return [pot, soil]
    }()

    // MARK: textures (painted once)

    /// Four 128×256 columns of a needle spray seen from above (stem along v, tiling along v): dark
    /// inner growth, mid, light new growth, and the silvery underside.
    static func needleTexture() -> TextureResource? {
        let cw = 128, ht = 256
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let img = UIGraphicsImageRenderer(size: CGSize(width: cw * 4, height: ht), format: format).image { ctx in
            let g = ctx.cgContext
            g.setLineCap(.round)
            var rng = TreeRandom(seed: 77)
            let palettes: [(base: SIMD3<Float>, hi: SIMD3<Float>)] = [
                ([0.035, 0.15, 0.065], [0.10, 0.27, 0.13]),  // dark inside
                ([0.055, 0.22, 0.090], [0.15, 0.36, 0.17]),  // mid
                ([0.11, 0.33, 0.12], [0.26, 0.50, 0.22]),    // light new growth
                ([0.13, 0.24, 0.17], [0.42, 0.52, 0.46]),    // underside, two pale stomata bands
            ]
            for (ci, pal) in palettes.enumerated() {
                let cx = CGFloat(ci * cw + cw / 2)
                let perSide = 38
                for side in [-1.0, 1.0] {
                    for i in 0..<perSide {
                        let y0 = CGFloat(i) * CGFloat(ht) / CGFloat(perSide) + CGFloat(rng.f(-2, 2))
                        let len = CGFloat(rng.f(48, 58))
                        let ang = CGFloat(rng.f(52, 72)) * .pi / 180 // from the stem
                        let k = rng.f(0.82, 1.12)
                        for dy in [-CGFloat(ht), 0, CGFloat(ht)] {
                            let start = CGPoint(x: cx + side * 2, y: y0 + dy)
                            let end = CGPoint(x: cx + side * len * sin(ang), y: y0 + dy - len * cos(ang))
                            let ctrl = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 + 4)
                            let p = CGMutablePath()
                            p.move(to: start)
                            p.addQuadCurve(to: end, control: ctrl)
                            let b = pal.base * k
                            g.setStrokeColor(UIColor(red: CGFloat(b.x), green: CGFloat(b.y), blue: CGFloat(b.z), alpha: 1).cgColor)
                            g.setLineWidth(6.5)
                            g.addPath(p); g.strokePath()
                            // A glossy groove (top) or the pale stomata bands (underside).
                            let hcol = pal.hi * k
                            g.setStrokeColor(UIColor(red: CGFloat(hcol.x), green: CGFloat(hcol.y), blue: CGFloat(hcol.z),
                                                     alpha: ci == 3 ? 0.9 : 0.55).cgColor)
                            g.setLineWidth(ci == 3 ? 1.6 : 1.3)
                            if ci == 3 {
                                for o in [-1.4, 1.4] {
                                    let q = CGMutablePath()
                                    q.move(to: CGPoint(x: start.x, y: start.y + o))
                                    q.addQuadCurve(to: CGPoint(x: end.x, y: end.y + o), control: CGPoint(x: ctrl.x, y: ctrl.y + o))
                                    g.addPath(q); g.strokePath()
                                }
                            } else {
                                g.addPath(p); g.strokePath()
                            }
                        }
                    }
                }
                // The twig: a thin brown-green stem down the middle.
                g.setStrokeColor(UIColor(red: 0.30, green: 0.28, blue: 0.14, alpha: 1).cgColor)
                g.setLineWidth(4)
                g.move(to: CGPoint(x: cx, y: 0)); g.addLine(to: CGPoint(x: cx, y: CGFloat(ht))); g.strokePath()
            }
        }
        guard let cg = img.cgImage else { return nil }
        return try? TextureResource(image: cg, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
    }

    /// Grey-brown bark with vertical streaks and flecks (tiles both ways).
    static func barkTexture() -> TextureResource? {
        let w = 64, ht = 256
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let img = UIGraphicsImageRenderer(size: CGSize(width: w, height: ht), format: format).image { ctx in
            let g = ctx.cgContext
            UIColor(red: 0.27, green: 0.21, blue: 0.17, alpha: 1).setFill()
            g.fill(CGRect(x: 0, y: 0, width: w, height: ht))
            var rng = TreeRandom(seed: 5)
            for _ in 0..<70 {
                let x = CGFloat(rng.f(0, Float(w))), y = CGFloat(rng.f(0, Float(ht)))
                let l = CGFloat(rng.f(10, 50)), k = CGFloat(rng.f(0.55, 1.25))
                g.setStrokeColor(UIColor(red: 0.27 * k, green: 0.21 * k, blue: 0.17 * k, alpha: 0.8).cgColor)
                g.setLineWidth(CGFloat(rng.f(1, 3.5)))
                for dx in [-CGFloat(w), 0, CGFloat(w)] {
                    for dy in [-CGFloat(ht), 0, CGFloat(ht)] {
                        g.move(to: CGPoint(x: x + dx, y: y + dy)); g.addLine(to: CGPoint(x: x + dx + CGFloat(rng.f(-2, 2)), y: y + dy + l))
                    }
                }
                g.strokePath()
            }
        }
        guard let cg = img.cgImage else { return nil }
        return try? TextureResource(image: cg, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
    }

    /// A soft round glow: white heart fading to transparent (premultiplied), tinted by the material.
    static let glowTexture: TextureResource? = {
        let n = 128
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let c = Float(n - 1) / 2
        for row in 0..<n {
            for col in 0..<n {
                let x = (Float(col) - c) / c, y = (Float(row) - c) / c
                let d = min(1, (x * x + y * y).squareRoot())
                let a = (exp(-d * d / 0.06) * 0.85 + exp(-d * d / 0.35) * 0.35) * (1 - d * d)
                let v = UInt8(max(0, min(1, a)) * 255)
                let i = (row * n + col) * 4
                px[i] = v; px[i + 1] = v; px[i + 2] = v; px[i + 3] = v
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData),
              let img = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return try? TextureResource(image: img, options: .init(semantic: .color))
    }()

    // MARK: decorations

    /// A ball of radius r hanging from its origin: a short thread, a metal cap, then the ball
    /// (part 0 ball, part 1 cap and thread). Returns the mesh and the ball centre (local).
    static func ball(radius r: Float) -> (MeshResource, SIMD3<Float>) {
        let key = Int((r * 100_000).rounded())
        if let c = ballCache[key] { return c }
        let thread = 0.35 * r + 0.004
        let capH = 0.22 * r
        let center = SIMD3<Float>(0, -(thread + capH * 0.7 + r * 0.97), 0)
        var ball = MeshPart(), cap = MeshPart()
        let prof: [SIMD2<Float>] = (0...16).map { i in
            let a = Float(i) / 16 * .pi - .pi / 2
            return [r * cos(a), r * sin(a)]
        }
        ball.lathe(prof, sides: 28, at: center)
        let capTop = -thread
        cap.lathe([[0, capTop - capH], [r * 0.27, capTop - capH], [r * 0.29, capTop - capH * 0.5], [r * 0.26, capTop], [r * 0.05, capTop + 0.001],
                   [0, capTop + 0.001]], sides: 14)
        cap.tube([SIMD3<Float>(0, capTop, 0), SIMD3<Float>(0, 0, 0)], radii: [0.0005, 0.0005], sides: 4, vPerMetre: 1)
        let mesh = (try? MeshResource.generate(from: [ball.descriptor("ball", material: 0), cap.descriptor("ballCap", material: 1)]))
            ?? .generateSphere(radius: r)
        ballCache[key] = (mesh, center)
        return (mesh, center)
    }
    private static var ballCache: [Int: (MeshResource, SIMD3<Float>)] = [:]

    /// A mini bulb on a socket, its base at the origin and its tip along +y (part 0 glass, part 1 socket).
    /// `b` is the bulb's widest radius. Returns the mesh and the centre of the glass.
    static func bulb(radius b: Float) -> (MeshResource, SIMD3<Float>) {
        let key = Int((b * 100_000).rounded())
        if let c = bulbCache[key] { return c }
        var glass = MeshPart(), socket = MeshPart()
        socket.lathe([[0, 0], [b * 0.62, 0], [b * 0.66, b * 0.5], [b * 0.6, b * 1.05], [b * 0.48, b * 1.1]], sides: 12)
        let gy = b * 1.05
        glass.lathe([[b * 0.48, gy], [b * 0.78, gy + b * 0.35], [b * 0.98, gy + b * 0.9], [b, gy + b * 1.35], [b * 0.88, gy + b * 1.85],
                     [b * 0.6, gy + b * 2.25], [b * 0.25, gy + b * 2.5], [0, gy + b * 2.56]], sides: 16)
        let mesh = (try? MeshResource.generate(from: [glass.descriptor("bulbGlass", material: 0), socket.descriptor("bulbSocket", material: 1)]))
            ?? .generateSphere(radius: b)
        let c = (mesh, SIMD3<Float>(0, gy + b * 1.3, 0))
        bulbCache[key] = c
        return c
    }
    private static var bulbCache: [Int: (MeshResource, SIMD3<Float>)] = [:]

    /// A faceted five-pointed star in the x-y plane (front +z), `depth` thick at the centre, flat-shaded
    /// (cached per size, so trees of the same height share one).
    static func star(outer: Float, inner: Float, depth: Float) -> MeshResource {
        let key = "\(Int((outer * 100_000).rounded()))/\(Int((inner * 100_000).rounded()))/\(Int((depth * 100_000).rounded()))"
        if let c = starCache[key] { return c }
        let mesh = buildStar(outer: outer, inner: inner, depth: depth)
        starCache[key] = mesh
        return mesh
    }
    private static var starCache: [String: MeshResource] = [:]

    private static func buildStar(outer: Float, inner: Float, depth: Float) -> MeshResource {
        var m = MeshPart()
        let front = SIMD3<Float>(0, 0, depth / 2), back = SIMD3<Float>(0, 0, -depth / 2)
        var rim: [SIMD3<Float>] = []
        for i in 0..<10 {
            let a = Float(i) * .pi / 5 + .pi / 2
            let r = i % 2 == 0 ? outer : inner
            rim.append(SIMD3<Float>(cos(a) * r, sin(a) * r, 0))
        }
        for i in 0..<10 {
            let p = rim[i], q = rim[(i + 1) % 10]
            for (apex, flip) in [(front, false), (back, true)] {
                let (b, c) = flip ? (q, p) : (p, q)
                let n = simd_normalize(simd_cross(b - apex, c - apex))
                let ia = m.vertex(apex, n, [0.5, 0.5]), ib = m.vertex(b, n, [0, 0]), ic = m.vertex(c, n, [1, 0])
                m.tri(ia, ib, ic)
            }
        }
        return (try? MeshResource.generate(from: [m.descriptor("star")])) ?? .generateSphere(radius: outer * 0.6)
    }

    /// The star's spike for a tree of this height (cached per millimetre of height).
    static func starSpike(height h: Double, length: Float, radius: Float) -> MeshResource {
        let key = Int((h * 1000).rounded())
        if let c = spikeCache[key] { return c }
        let m = MeshResource.generateCone(height: length, radius: radius)
        spikeCache[key] = m
        return m
    }
    private static var spikeCache: [Int: MeshResource] = [:]

    /// A square plane facing +z (glow quads), cached per tenth of a millimetre of size.
    static func plane(size: Float) -> MeshResource {
        let key = Int((size * 10_000).rounded())
        if let c = planeCache[key] { return c }
        let m = MeshResource.generatePlane(width: size, height: size)
        planeCache[key] = m
        return m
    }
    private static var planeCache: [Int: MeshResource] = [:]

    /// The pinch target for a tree of this height: the convex hull of its ornament cone, relative to the
    /// base (cached per millimetre of height).
    static func foliageHull(height h: Double) -> ShapeResource {
        let key = Int((h * 1000).rounded())
        if let c = hullCache[key] { return c }
        let y0 = Float(Tree.trunkHeight * h), top = Float(h), r = Float(Tree.foliageRadius * h)
        var hull: [SIMD3<Float>] = [SIMD3<Float>(0, top, 0)]
        for i in 0..<16 {
            let a = Float(i) / 16 * 2 * .pi
            hull.append(SIMD3<Float>(cos(a) * r, y0, sin(a) * r))
        }
        let shape = ShapeResource.generateConvex(from: hull)
        hullCache[key] = shape
        return shape
    }
    private static var hullCache: [Int: ShapeResource] = [:]

    /// Tubes along every wire (all in one mesh), radius `r`.
    static func wires(_ paths: [[SIMD3<Float>]], radius r: Float) -> MeshResource? {
        var m = MeshPart()
        for p in paths where p.count > 1 {
            m.tube(p, radii: Array(repeating: r, count: p.count), sides: 5, vPerMetre: 1)
        }
        guard m.triangles > 0 else { return nil }
        return try? MeshResource.generate(from: [m.descriptor("treeWire")])
    }
}
