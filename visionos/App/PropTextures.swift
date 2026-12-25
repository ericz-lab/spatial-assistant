// Painted textures of the props, all generated here with plain arithmetic and Core Graphics (no asset files):
// base colour, tangent-space normal map (from a height field, OpenGL convention: green = +v) and roughness for
// each ball (on the sphere's longitude / latitude map, see PropGeo.sphere), the balloons' latex and foil, the
// die's pip atlas (DieLayout), the cup's lacquered leather, the tray's wood and felt, and the soft shadow blob.
// Every pixel is computed from its point on the real surface, so patterns do not stretch at the poles.
// Pure Core Graphics + simd: the Mac preview harness runs the same code.

import CoreGraphics
import Foundation
import RoomCore
import simd

/// One painted material: base colour (sRGB), normal map and roughness (both linear), any of them optional.
struct PropImages: @unchecked Sendable {
    var base: CGImage?
    var normal: CGImage?
    var roughness: CGImage?
}

enum PropTextures {
    // MARK: - Output buffers

    /// What a painter says about one point of the surface.
    struct Texel {
        var color: SIMD3<Double>
        /// Height above the nominal surface, metres.
        var height: Double = 0
        var roughness: Double = 0.5
    }

    /// Paints a w × h image by calling `shade(x, y)` for each pixel (rows in parallel), then derives the normal map
    /// from the heights. `metresPerPixel(x, y)` gives the pixel's size on the surface (horizontal, vertical).
    static func paint(_ w: Int, _ h: Int, wrapX: Bool, wrapY: Bool = false,
                      metresPerPixel: @Sendable (Int, Int) -> SIMD2<Double>,
                      shade: @Sendable (Int, Int) -> Texel, wantNormal: Bool = true, wantRoughness: Bool = true) -> PropImages {
        let n = w * h
        let color = UnsafeMutablePointer<SIMD3<Double>>.allocate(capacity: n)
        let height = UnsafeMutablePointer<Double>.allocate(capacity: n)
        let rough = UnsafeMutablePointer<Double>.allocate(capacity: n)
        defer { color.deallocate(); height.deallocate(); rough.deallocate() }
        let bufs = Bufs(color: color, height: height, rough: rough)
        DispatchQueue.concurrentPerform(iterations: h) { y in
            for x in 0..<w {
                let t = shade(x, y)
                bufs.color[y * w + x] = t.color
                bufs.height[y * w + x] = t.height
                bufs.rough[y * w + x] = t.roughness
            }
        }
        var out = PropImages()
        var rgba = [UInt8](repeating: 255, count: n * 4)
        for i in 0..<n {
            let c = simd_clamp(color[i], .zero, SIMD3(repeating: 1))
            rgba[i * 4] = UInt8(c.x * 255 + 0.5); rgba[i * 4 + 1] = UInt8(c.y * 255 + 0.5); rgba[i * 4 + 2] = UInt8(c.z * 255 + 0.5)
        }
        out.base = image(rgba, w, h, srgb: true)
        if wantNormal {
            var nm = [UInt8](repeating: 255, count: n * 4)
            for y in 0..<h {
                for x in 0..<w {
                    func hAt(_ xx: Int, _ yy: Int) -> Double {
                        var px = xx, py = yy
                        if wrapX { px = (px + w) % w } else { px = min(w - 1, max(0, px)) }
                        if wrapY { py = (py + h) % h } else { py = min(h - 1, max(0, py)) }
                        return height[py * w + px]
                    }
                    let m = metresPerPixel(x, y)
                    let dx = (hAt(x + 1, y) - hAt(x - 1, y)) / (2 * max(m.x, 1e-7))
                    // Image rows grow downward; +v (the bitangent) is up.
                    let dy = (hAt(x, y - 1) - hAt(x, y + 1)) / (2 * max(m.y, 1e-7))
                    let v = simd_normalize(SIMD3<Double>(-dx, -dy, 1))
                    let i = (y * w + x) * 4
                    nm[i] = UInt8((v.x * 0.5 + 0.5) * 255 + 0.5); nm[i + 1] = UInt8((v.y * 0.5 + 0.5) * 255 + 0.5)
                    nm[i + 2] = UInt8((v.z * 0.5 + 0.5) * 255 + 0.5)
                }
            }
            out.normal = image(nm, w, h, srgb: false)
        }
        if wantRoughness {
            var g = [UInt8](repeating: 0, count: n)
            for i in 0..<n { g[i] = UInt8(min(1, max(0, rough[i])) * 255 + 0.5) }
            out.roughness = gray(g, w, h)
        }
        return out
    }

    private struct Bufs: @unchecked Sendable {
        let color: UnsafeMutablePointer<SIMD3<Double>>
        let height: UnsafeMutablePointer<Double>
        let rough: UnsafeMutablePointer<Double>
    }

    static func image(_ rgba: [UInt8], _ w: Int, _ h: Int, srgb: Bool) -> CGImage? {
        let cs = srgb ? CGColorSpace(name: CGColorSpace.sRGB)! : CGColorSpace(name: CGColorSpace.linearSRGB)!
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func gray(_ g: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(g) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                       space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func rgb(_ hex: UInt32) -> SIMD3<Double> {
        SIMD3(Double((hex >> 16) & 0xff) / 255, Double((hex >> 8) & 0xff) / 255, Double(hex & 0xff) / 255)
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    static func mix(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ t: Double) -> SIMD3<Double> { a + (b - a) * t }

    // MARK: - Noise

    @inline(__always) static func hash(_ x: Int32, _ y: Int32, _ z: Int32, _ seed: UInt32 = 0) -> UInt32 {
        var h = UInt32(bitPattern: x) &* 0x8DA6_B343 ^ UInt32(bitPattern: y) &* 0xD816_3841 ^ UInt32(bitPattern: z) &* 0xCB1A_B31F ^ seed &* 0x9E37_79B9
        h ^= h >> 15; h = h &* 0x2C1B_3C6D; h ^= h >> 12; h = h &* 0x297A_2D39; h ^= h >> 15
        return h
    }

    @inline(__always) static func unit(_ h: UInt32) -> Double { Double(h & 0xFFFFFF) / Double(0xFFFFFF) }

    /// Smooth value noise in −1…1.
    static func noise(_ p: SIMD3<Double>, seed: UInt32 = 0) -> Double {
        let f = SIMD3<Double>(floor(p.x), floor(p.y), floor(p.z))
        let t = p - f
        let s = t * t * (SIMD3(repeating: 3) - 2 * t)
        let x = Int32(f.x), y = Int32(f.y), z = Int32(f.z)
        func c(_ dx: Int32, _ dy: Int32, _ dz: Int32) -> Double { unit(hash(x + dx, y + dy, z + dz, seed)) }
        let a = c(0, 0, 0) + (c(1, 0, 0) - c(0, 0, 0)) * s.x, b = c(0, 1, 0) + (c(1, 1, 0) - c(0, 1, 0)) * s.x
        let d = c(0, 0, 1) + (c(1, 0, 1) - c(0, 0, 1)) * s.x, e = c(0, 1, 1) + (c(1, 1, 1) - c(0, 1, 1)) * s.x
        let lo = a + (b - a) * s.y, hi = d + (e - d) * s.y
        return (lo + (hi - lo) * s.z) * 2 - 1
    }

    static func fbm(_ p: SIMD3<Double>, octaves: Int = 4, seed: UInt32 = 0) -> Double {
        var sum = 0.0, amp = 0.5, q = p
        for o in 0..<octaves {
            sum += amp * noise(q, seed: seed &+ UInt32(o))
            q *= 2.03; amp *= 0.5
        }
        return sum
    }

    /// Distance to the nearest of one jittered point per unit cell (cellular / Worley F1), in cell units.
    static func worley(_ p: SIMD3<Double>, seed: UInt32 = 7) -> Double {
        let f = SIMD3<Double>(floor(p.x), floor(p.y), floor(p.z))
        var best = 9.0
        let x = Int32(f.x), y = Int32(f.y), z = Int32(f.z)
        for dz: Int32 in -1...1 { for dy: Int32 in -1...1 { for dx: Int32 in -1...1 {
            let h = hash(x + dx, y + dy, z + dz, seed)
            let j = SIMD3<Double>(unit(h), unit(h >> 5 | h << 27), unit(h >> 11 | h << 21))
            let c = f + SIMD3(Double(dx), Double(dy), Double(dz)) + j * 0.85 + 0.075
            best = min(best, simd_length_squared(c - p))
        } } }
        return best.squareRoot()
    }

    /// Value noise tiling with period (px, py) in 2D (third coordinate fixed).
    static func noise2(_ x: Double, _ y: Double, period: SIMD2<Int32>, seed: UInt32 = 0) -> Double {
        let fx = floor(x), fy = floor(y)
        let tx = x - fx, ty = y - fy
        let sx = tx * tx * (3 - 2 * tx), sy = ty * ty * (3 - 2 * ty)
        func w(_ v: Int32, _ p: Int32) -> Int32 { ((v % p) + p) % p }
        let ix = Int32(fx), iy = Int32(fy)
        func c(_ dx: Int32, _ dy: Int32) -> Double { unit(hash(w(ix + dx, period.x), w(iy + dy, period.y), 0, seed)) }
        let a = c(0, 0) + (c(1, 0) - c(0, 0)) * sx, b = c(0, 1) + (c(1, 1) - c(0, 1)) * sx
        return (a + (b - a) * sy) * 2 - 1
    }

    static func fbm2(_ x: Double, _ y: Double, period: SIMD2<Int32>, octaves: Int = 4, seed: UInt32 = 0) -> Double {
        var sum = 0.0, amp = 0.5, f = 1.0, p = period
        for o in 0..<octaves {
            sum += amp * noise2(x * f, y * f, period: p, seed: seed &+ UInt32(o))
            f *= 2; p &*= 2; amp *= 0.5
        }
        return sum
    }

    /// Tiling cellular noise in 2D, cell units.
    static func worley2(_ x: Double, _ y: Double, period: SIMD2<Int32>, seed: UInt32 = 3) -> Double {
        let fx = floor(x), fy = floor(y)
        var best = 9.0
        for dy: Int32 in -1...1 { for dx: Int32 in -1...1 {
            let cx = Int32(fx) + dx, cy = Int32(fy) + dy
            let wx = ((cx % period.x) + period.x) % period.x, wy = ((cy % period.y) + period.y) % period.y
            let h = hash(wx, wy, 0, seed)
            let px = Double(cx) + 0.1 + 0.8 * unit(h), py = Double(cy) + 0.1 + 0.8 * unit(h >> 7 | h << 25)
            best = min(best, (px - x) * (px - x) + (py - y) * (py - y))
        } }
        return best.squareRoot()
    }

    // MARK: - Balls

    /// A sphere map w × 2w: shade(dir) per pixel, pixel sizes from the radius.
    static func sphere(width w: Int, radius: Double, _ shade: @escaping @Sendable (SIMD3<Double>) -> Texel) -> PropImages {
        let h = w / 2
        return paint(w, h, wrapX: true, metresPerPixel: { _, y in
            let lat = Double.pi * (0.5 - (Double(y) + 0.5) / Double(h))
            let dy = Double.pi / Double(h) * radius
            return SIMD2(max(2 * Double.pi / Double(w) * radius * cos(lat), dy * 0.35), dy)
        }, shade: { x, y in
            let u = (Double(x) + 0.5) / Double(w), v = 1 - (Double(y) + 0.5) / Double(h)
            return shade(PropGeo.sphereDir(u: u, v: v))
        })
    }

    /// Soccer ball: 12 black pentagons and 20 white hexagons of a truncated icosahedron projected onto the sphere,
    /// stitched seams sunk between slightly domed panels.
    static func soccer(width: Int = 2048) -> PropImages {
        let R = Props.ball(.soccer).radius
        let faces = TruncatedIcosahedron.faces
        return sphere(width: width, radius: R) { p in
            var b1 = -9.0, b2 = -9.0, i1 = 0, i2 = 0
            for (i, f) in faces.enumerated() {
                let s = simd_dot(p, f.n) / f.r
                if s > b1 { b2 = b1; i2 = i1; b1 = s; i1 = i } else if s > b2 { b2 = s; i2 = i }
            }
            let e = (b1 - b2) / 0.7 * R // metres to the seam, roughly
            let n1 = faces[i1].n, n2 = faces[i2].n
            let along = simd_dot(p, simd_normalize(simd_cross(n1, n2))) * R
            var height = 0.0006 * (1 - exp(-e / 0.006))
            height -= 0.0008 * exp(-pow(e / 0.0011, 2))
            // Stitch holes 1.9 mm either side of the seam every 4 mm, the thread between them.
            let ph = along / 0.004 - floor(along / 0.004)
            let side = abs(e - 0.0019)
            if side < 0.00055 && ph < 0.32 { height -= 0.00022 * (1 - side / 0.00055) }
            let black = faces[i1].pentagon
            var c = black ? SIMD3<Double>(0.045, 0.045, 0.05) : SIMD3<Double>(0.93, 0.93, 0.905)
            let grime = 0.5 + 0.5 * fbm(p * 9, octaves: 3, seed: 11)
            c *= 0.965 + 0.05 * grime
            c *= 0.55 + 0.45 * smoothstep(0.0003, 0.0016, e)
            let rough = 0.36 + 0.05 * grime + 0.35 * (1 - smoothstep(0.0004, 0.0015, e))
            return Texel(color: c, height: height, roughness: rough)
        }
    }

    /// Basketball: orange pebbled rubber with recessed black channels — two perpendicular great circles and the
    /// two curved side channels (small circles round ±x crossing the y = 0 circle).
    static func basketball(width: Int = 2048) -> PropImages {
        let R = Props.ball(.basketball).radius
        let half = 0.0034 / R // channel half width, radians
        let side = 55.0 * Double.pi / 180
        let orange = rgb(0xD9641E), black = SIMD3<Double>(0.045, 0.035, 0.03)
        return sphere(width: width, radius: R) { p in
            let dA = abs(asin(max(-1, min(1, p.x))))
            let dB = abs(asin(max(-1, min(1, p.y))))
            let dS = min(abs(acos(max(-1, min(1, p.x))) - side), abs(acos(max(-1, min(1, -p.x))) - side))
            let d = min(dA, dB, dS) * R
            let hw = half * R
            let inChannel = 1 - smoothstep(hw - 0.0004, hw + 0.0004, d)
            let wall = smoothstep(hw - 0.0006, hw + 0.0009, d)
            let cell = 0.0021
            let f = worley(p * (R / cell))
            let pebble = 0.00024 * (1 - smoothstep(0.0, 0.95, f) * smoothstep(0.0, 0.95, f))
            let mott = fbm(p * 6, octaves: 3, seed: 5)
            var c = orange * (0.93 + 0.08 * mott) * (0.9 + 0.12 * (pebble / 0.00024))
            c = mix(c, black, inChannel)
            let height = pebble * wall - 0.0007 * (1 - wall)
            let rough = mix(SIMD3(repeating: 0.66 - 0.12 * pebble / 0.00024), SIMD3(repeating: 0.58), inChannel).x
            return Texel(color: c, height: height, roughness: rough)
        }
    }

    /// Where the beach ball's valve sits (on the first white gore, 35° north).
    static let beachValveDir: SIMD3<Double> = PropGeo.sphereDir(u: 1.5 / 6, v: 0.5 + 35.0 / 180)

    /// Beach ball: six vinyl gores (red, white, blue, white, yellow, white), white caps, welded seams, the valve's
    /// glued patch.
    static func beach(width: Int = 1024) -> PropImages {
        let R = Props.ball(.beach).radius
        let gores: [SIMD3<Double>] = [rgb(0xD62828), rgb(0xF4F3EE), rgb(0x1F5FBF), rgb(0xF4F3EE), rgb(0xF7C21B), rgb(0xF4F3EE)]
        let capLat = 74.0 * Double.pi / 180
        let valve = beachValveDir
        return sphere(width: width, radius: R) { p in
            let lat = asin(max(-1, min(1, p.y)))
            var lon = atan2(-p.z, p.x)
            if lon < 0 { lon += 2 * Double.pi }
            let k = Int(lon / (2 * Double.pi) * 6) % 6
            let g = lon / (2 * Double.pi) * 6
            let toSeam = min(g - floor(g), ceil(g) - g) * (2 * Double.pi / 6) * cos(lat) * R
            let toCap = abs(abs(lat) - capLat) * R
            var c = abs(lat) > capLat ? rgb(0xF4F3EE) : gores[k]
            var height = 0.0
            let seam = abs(lat) > capLat ? toCap : min(toSeam, toCap)
            height += 0.0003 * exp(-pow(seam / 0.0009, 2))
            c *= 1 - 0.12 * exp(-pow(seam / 0.0007, 2))
            let dv = acos(max(-1, min(1, simd_dot(p, valve)))) * R
            if dv < 0.0095 {
                c = mix(c, rgb(0xFAFAF7), 0.6)
                height += 0.00025 * smoothstep(0.0095, 0.0085, dv)
            }
            // Faint creases from folding near the caps.
            height += 0.00008 * fbm(p * 30, octaves: 2, seed: 9) * smoothstep(1.0, 1.25, abs(lat))
            return Texel(color: c, height: height, roughness: 0.2 + 0.25 * exp(-pow(seam / 0.0008, 2)))
        }
    }

    /// Tennis ball: optic-yellow felt with fuzz and one white rubber seam (the classic curve on the sphere).
    static func tennis(width: Int = 1024) -> PropImages {
        let R = Props.ball(.tennis).radius
        let curve = TennisSeam.points
        let felt = rgb(0xDFFF4F)
        return sphere(width: width, radius: R) { p in
            let d = TennisSeam.distance(p, curve) * R
            let hw = 0.0024
            let onSeam = 1 - smoothstep(hw - 0.00025, hw + 0.00025, d)
            let fuzz = fbm(p * 140, octaves: 3, seed: 3)
            let clump = fbm(p * 26, octaves: 3, seed: 4)
            var c = felt * (0.86 + 0.08 * clump + 0.06 * fuzz)
            c = mix(c * (1 - 0.18 * exp(-pow((d - hw) / 0.0005, 2))), SIMD3(0.94, 0.94, 0.9), onSeam)
            let height = 0.00012 * (fuzz + 0.5 * clump) * (1 - onSeam) - 0.0004 * onSeam
            return Texel(color: c, height: height, roughness: 0.97 - 0.5 * onSeam)
        }
    }

    /// Bouncy ball: solid rubber marbled in swirling magenta and cyan bands with pale streaks where they fold
    /// and a few yellow flecks, a faint mould line round the middle.
    static func bouncy(width: Int = 512) -> PropImages {
        let R = Props.ball(.bouncy).radius
        let a = rgb(0xE64980), b = rgb(0x22B8CF)
        return sphere(width: width, radius: R) { p in
            let w1 = SIMD3(fbm(p * 1.3, octaves: 3, seed: 21), fbm(p * 1.3 + 7, octaves: 3, seed: 22), fbm(p * 1.3 + 13, octaves: 3, seed: 23))
            let q = p + w1 * 0.42
            let w2 = fbm(q * 2.0 + 5, octaves: 3, seed: 26)
            // Bands round a tilted axis, pushed about by the warps: long marbled swirls.
            let band = sin((simd_dot(q, simd_normalize(SIMD3(0.3, 1, 0.45))) * 2.6 + w2 * 0.9) * Double.pi)
            var c = mix(a, b, smoothstep(-0.35, 0.35, band))
            c = mix(c, SIMD3(0.97, 0.94, 0.95), 0.75 * exp(-pow(band / 0.07, 2)))
            c = mix(c, rgb(0xFCC419), 0.85 * smoothstep(0.62, 0.7, fbm(p * 7 + 3, octaves: 2, seed: 25)))
            let mould = 0.00008 * exp(-pow(p.y * R / 0.00025, 2))
            return Texel(color: c, height: -mould, roughness: 0.14 + 0.2 * exp(-pow(p.y * R / 0.0003, 2)))
        }
    }

    // MARK: - Balloons

    /// Latex: thicker and deeper at the neck, thinner and lighter where the body is stretched; faint streaks near
    /// the neck. Grey, multiplied by the balloon's colour (u around, v from the neck (0) to the top (1)).
    static func latex() -> PropImages {
        let w = 256, h = 256
        return paint(w, h, wrapX: true, metresPerPixel: { _, _ in SIMD2(0.0035, 0.0018) }, shade: { x, y in
            let u = Double(x) / Double(w), v = 1 - (Double(y) + 0.5) / Double(h)
            let streak = noise2(u * 48, v * 3, period: SIMD2(48, 1000), seed: 2)
            let neck = 1 - smoothstep(0.02, 0.09, v)
            let lower = 1 - smoothstep(0.08, 0.35, v)
            var k = 0.93 + 0.07 * smoothstep(0.1, 0.85, v) - 0.3 * neck
            k += 0.03 * streak * lower
            let height = 0.00003 * streak * lower
            return Texel(color: SIMD3(repeating: k), height: height, roughness: 0.34 + 0.2 * neck)
        })
    }

    /// Foil: crinkles near the seam of a heart (planar map over the heart's width and height), white, multiplied
    /// by the colour.
    static func foil() -> PropImages {
        let w = 512, h = 512
        let W = Props.balloonHeart.width, H = Props.balloonHeart.height
        let outline: [SIMD2<Double>] = (0..<240).map { i in
            let o = PropGeo.heartOutline(2 * .pi * Float(i) / 240, w: Float(W), h: Float(H))
            return SIMD2(Double(o.x) / W + 0.5, Double(o.y) / H + 0.5)
        }
        return paint(w, h, wrapX: false, metresPerPixel: { _, _ in SIMD2(W / Double(w), H / Double(h)) }, shade: { x, y in
            let uv = SIMD2((Double(x) + 0.5) / Double(w), 1 - (Double(y) + 0.5) / Double(h))
            var d = 9.0
            for o in outline { d = min(d, simd_distance_squared(o, uv)) }
            d = d.squareRoot()
            let near = exp(-d / 0.05)
            let ridges = 1 - abs(noise(SIMD3(uv.x * 38, uv.y * 38, 0.5), seed: 31))
            let fine = noise(SIMD3(uv.x * 110, uv.y * 110, 1.5), seed: 32)
            let height = 0.00045 * near * ridges * ridges + 0.00002 * fine
            let k = 0.96 + 0.04 * fine
            return Texel(color: SIMD3(repeating: k), height: height, roughness: 0.16 + 0.1 * near)
        })
    }

    // MARK: - Dice

    /// The die's atlas (DieLayout: six faces side by side): ivory acrylic, a touch deeper in tone towards the
    /// rounded edges, drilled hemispherical pips filled with black paint (red on the 1 and the 4).
    static func dieAtlas(cell: Int = 256) -> PropImages {
        let w = cell * DieLayout.columns, h = cell * DieLayout.rows
        let inner = Double(cell) * (1 - 2 * DieLayout.pad)
        let mpp = DiceSpec.dieSize / inner
        let ivory = rgb(0xF7F3E8), black = rgb(0x1B1B1B), red = rgb(0xC92A2A)
        let pips: [[SIMD2<Double>]] = (1...6).map { DieLayout.pipST($0) }
        return paint(w, h, wrapX: false, metresPerPixel: { _, _ in SIMD2(mpp, mpp) }, shade: { x, y in
            let value = x / cell + 1
            let cx = Double(x % cell) + 0.5, cy = Double(y % cell) + 0.5
            let s = (cx / Double(cell) - DieLayout.pad) / (1 - 2 * DieLayout.pad)
            let t = 1 - (cy / Double(cell) - DieLayout.pad) / (1 - 2 * DieLayout.pad)
            let edge = min(s, 1 - s, t, 1 - t) * DiceSpec.dieSize
            var c = ivory * (0.94 + 0.06 * smoothstep(0, DiceSpec.dieEdgeRadius * 1.5, edge))
            c *= 1 + 0.012 * noise(SIMD3(s * 9, t * 9, Double(value)), seed: 41)
            var height = 0.0, rough = 0.14
            let r = DieLayout.pipRadius(value)
            for pip in pips[value - 1] {
                let d = simd_distance(SIMD2(s, t), pip) * DiceSpec.dieSize
                guard d < r + mpp * 2 else { continue }
                let inside = 1 - smoothstep(r - mpp * 0.7, r + mpp * 0.7, d)
                let k = min(1, d / r)
                height = -DiceSpec.pipDepth * (1 - k * k) * inside
                let paint = DieLayout.isRed(value) ? red : black
                // The paint sits a little low in the cup: a thin bright lip of bare acrylic at the rim.
                let lip = smoothstep(r * 0.82, r * 0.98, d) * inside
                c = mix(c, mix(paint, ivory * 0.85, lip), inside)
                rough = 0.14 + (0.42 - 0.14) * inside * (1 - lip)
            }
            return Texel(color: c, height: height, roughness: rough)
        })
    }

    // MARK: - Cup and tray

    /// Lacquered leather of the cup body (tiles round the cup twice, u; v along the profile): pebbly grain, darker
    /// in the pores, glossy.
    static func cupLeather() -> PropImages {
        let w = 1024, h = 512
        // About 0.14 m round (half the cup's girth), 0.12 m up.
        return paint(w, h, wrapX: true, wrapY: true, metresPerPixel: { _, _ in SIMD2(0.14 / Double(w), 0.12 / Double(h)) }, shade: { x, y in
            let u = Double(x) / Double(w), v = Double(y) / Double(h)
            let cells = SIMD2<Int32>(96, 82)
            let f = worley2(u * Double(cells.x), v * Double(cells.y), period: cells)
            let creases = fbm2(u * 12, v * 10, period: SIMD2(12, 10), octaves: 4, seed: 6)
            let grain = 1 - smoothstep(0.0, 0.9, f)
            let height = 0.00009 * grain - 0.00006 * max(0, -creases)
            let k = 0.84 + 0.12 * grain + 0.05 * creases
            return Texel(color: SIMD3(repeating: k), height: height, roughness: 0.3 + 0.22 * (1 - grain))
        })
    }

    /// Felt (tray top, cup lining): soft fibres, no shine. Grey, multiplied by the material colour.
    static func felt() -> PropImages {
        let w = 256
        return paint(w, w, wrapX: true, wrapY: true, metresPerPixel: { _, _ in SIMD2(0.0004, 0.0004) }, shade: { x, y in
            let u = Double(x) / Double(w), v = Double(y) / Double(w)
            let a = fbm2(u * 32, v * 32, period: SIMD2(32, 32), octaves: 3, seed: 13)
            let b = noise2(u * 128, v * 128, period: SIMD2(128, 128), seed: 14)
            return Texel(color: SIMD3(repeating: 0.86 + 0.1 * a + 0.04 * b), height: 0.00004 * (a + 0.5 * b), roughness: 0.96)
        })
    }

    /// Lacquered rosewood of the tray: rings of grain round the tray (u), fine pores.
    static func trayWood() -> PropImages {
        let w = 1024, h = 128
        return paint(w, h, wrapX: true, metresPerPixel: { _, _ in SIMD2(0.13 / Double(w), 0.08 / Double(h)) }, shade: { x, y in
            let u = Double(x) / Double(w), v = Double(y) / Double(h)
            let warp = fbm2(u * 6, v * 3, period: SIMD2(6, 3), octaves: 3, seed: 17)
            let rings = 0.5 + 0.5 * sin((v * 40 + warp * 3) * 2 * Double.pi)
            let pores = noise2(u * 300, v * 30, period: SIMD2(300, 30), seed: 18)
            let k = 0.78 + 0.16 * rings + 0.04 * pores
            return Texel(color: SIMD3(repeating: k), height: 0.00001 * pores, roughness: 0.22 + 0.08 * (1 - rings))
        }, wantRoughness: true)
    }

    // MARK: - Shadow

    /// A soft round contact shadow: black with a blurred falloff (alpha in the image).
    static func shadowBlob(size: Int = 128) -> CGImage? {
        var rgba = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let dx = (Double(x) + 0.5) / Double(size) * 2 - 1, dy = (Double(y) + 0.5) / Double(size) * 2 - 1
                let r = (dx * dx + dy * dy).squareRoot()
                let a = exp(-pow(r / 0.48, 2) * 2.2) * (1 - smoothstep(0.85, 1, r))
                rgba[(y * size + x) * 4 + 3] = UInt8(min(1, a) * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - Soccer ball faces

enum TruncatedIcosahedron {
    struct Face: Sendable { var n: SIMD3<Double>; var r: Double; var pentagon: Bool }

    /// The 32 faces: 12 pentagons (at the icosahedron's vertices) and 20 hexagons (at its face centres). `r` is the
    /// face's distance from the centre relative to the circumradius, so the face a ray from the centre meets first
    /// is the one with the largest dot(p, n) / r.
    static let faces: [Face] = {
        let phi = (1 + 5.0.squareRoot()) / 2
        var v: [SIMD3<Double>] = []
        for a in [-1.0, 1] { for b in [-phi, phi] {
            v.append(SIMD3(0, a, b)); v.append(SIMD3(a, b, 0)); v.append(SIMD3(b, 0, a))
        } }
        v = v.map { simd_normalize($0) }
        // Edge length 1: circumradius √(58 + 18√5) / 4; a pentagon's circumradius 1 / (2 sin 36°), a hexagon's 1.
        let R = (58 + 18 * 5.0.squareRoot()).squareRoot() / 4
        let rp = (R * R - pow(1 / (2 * sin(Double.pi / 5)), 2)).squareRoot() / R
        let rh = (R * R - 1).squareRoot() / R
        var out = v.map { Face(n: $0, r: rp, pentagon: true) }
        let edge = simd_distance(v[0], v.dropFirst().min { simd_distance($0, v[0]) < simd_distance($1, v[0]) }!)
        for i in 0..<12 { for j in (i + 1)..<12 { for k in (j + 1)..<12 {
            let a = v[i], b = v[j], c = v[k]
            if abs(simd_distance(a, b) - edge) < 1e-6, abs(simd_distance(b, c) - edge) < 1e-6, abs(simd_distance(a, c) - edge) < 1e-6 {
                out.append(Face(n: simd_normalize(a + b + c), r: rh, pentagon: false))
            }
        } } }
        return out
    }()
}

// MARK: - Tennis seam

enum TennisSeam {
    /// The seam: x = a cos t + b cos 3t, y = a sin t − b sin 3t, z = 2√(ab) sin 2t with a + b = 1 (on the unit
    /// sphere), tipped so its lobes sit across the poles of the texture map, sampled densely.
    static let points: [SIMD3<Double>] = {
        let b = 0.28, a = 1 - b
        let c = 2 * (a * b).squareRoot()
        return (0..<1440).map { i in
            let t = 2 * Double.pi * Double(i) / 1440
            let p = SIMD3(a * cos(t) + b * cos(3 * t), a * sin(t) - b * sin(3 * t), c * sin(2 * t))
            // (x, y, z) → (x, z, y): the curve's "equator" plane becomes vertical.
            return simd_normalize(SIMD3(p.x, p.z, p.y))
        }
    }()

    /// Angle (radians) from p to the seam: a coarse pass every 16th point, then the neighbourhood of the best.
    static func distance(_ p: SIMD3<Double>, _ pts: [SIMD3<Double>]) -> Double {
        var best = -2.0, bi = 0
        for i in stride(from: 0, to: pts.count, by: 16) {
            let d = simd_dot(p, pts[i])
            if d > best { best = d; bi = i }
        }
        for k in -24...24 {
            let d = simd_dot(p, pts[(bi + k + pts.count) % pts.count])
            if d > best { best = d }
        }
        return acos(min(1, best))
    }
}
