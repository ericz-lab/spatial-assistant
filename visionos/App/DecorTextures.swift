// Painted textures for the wall decorations (DecorRenderer): wood grain, satin lacquer, worn gilding, paint, mat
// board and backing paper, the glass sheen, evergreen needles, pine-cone scales, satin ribbon with gold edges, the
// clock dial, silk cord, tassel threads, the red 福 paper with its gold glyph, felt with heel and toe patches, fur,
// bunting cotton, jute twine, and soft contact shadows. No asset files: everything is drawn here with Core Graphics
// and Core Text or computed per pixel, and only uses Foundation / CoreGraphics / CoreText so the same code runs in a
// Mac test harness.
//
// Conventions: images are drawn y-up, so a CG point (u·W, v·H) is the texture coordinate (u, v) (v = 1 at the top
// row, the RealityKit / USD convention). Normal maps are tangent-space, +x along u, +y along v. Everything is seeded,
// so the same call always paints the same picture.

import CoreGraphics
import CoreText
import Foundation
import simd

/// Base colour, roughness, metallic and normal maps of one material (nil where a constant does).
struct DecorMaps: Sendable {
    var color: CGImage?
    var roughness: CGImage?
    var metallic: CGImage?
    var normal: CGImage?
}

/// A float RGBA buffer painted per pixel in texture space (y = 0 is the bottom row).
struct DecorPixels {
    let w: Int
    let h: Int
    var px: [SIMD4<Float>]

    init(_ w: Int, _ h: Int, fill: SIMD4<Float> = [0, 0, 0, 1]) {
        self.w = w; self.h = h
        px = Array(repeating: fill, count: w * h)
    }

    subscript(x: Int, y: Int) -> SIMD4<Float> {
        get { px[y * w + x] }
        set { px[y * w + x] = newValue }
    }

    /// Fill every pixel from its coordinates (x, y in pixels, y up).
    mutating func paint(_ f: (Int, Int) -> SIMD4<Float>) {
        for y in 0..<h { for x in 0..<w { px[y * w + x] = f(x, y) } }
    }

    /// 8-bit image; `alpha` false drops the alpha channel. Colours are straight (premultiplied here).
    func image(alpha: Bool = true) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            let row = h - 1 - y // CG memory starts at the top row
            for x in 0..<w {
                let p = simd_clamp(px[y * w + x], SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 1))
                let a: Float = alpha ? p.w : 1
                let i = (row * w + x) * 4
                bytes[i] = UInt8(p.x * a * 255 + 0.5)
                bytes[i + 1] = UInt8(p.y * a * 255 + 0.5)
                bytes[i + 2] = UInt8(p.z * a * 255 + 0.5)
                bytes[i + 3] = UInt8(a * 255 + 0.5)
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Seeded, tileable value noise.
enum DecorNoise {
    static func hash(_ x: Int, _ y: Int, _ seed: UInt32) -> Float {
        var h = UInt32(truncatingIfNeeded: x) &* 0x8DA6_B343
        h ^= UInt32(truncatingIfNeeded: y) &* 0xD816_3841
        h ^= seed &* 0xCB1A_B31F
        h ^= h >> 13; h &*= 0x5BD1_E995; h ^= h >> 15
        return Float(h & 0xFFFFFF) / Float(0xFFFFFF)
    }

    /// Smooth value noise in 0...1 at (x, y) cells, repeating every px × py cells.
    static func value(_ x: Float, _ y: Float, _ px: Int, _ py: Int, _ seed: UInt32) -> Float {
        let fx = floor(x), fy = floor(y)
        let xi = Int(fx), yi = Int(fy)
        var tx = x - fx, ty = y - fy
        tx = tx * tx * (3 - 2 * tx); ty = ty * ty * (3 - 2 * ty)
        func m(_ a: Int, _ n: Int) -> Int { ((a % n) + n) % n }
        let x0 = m(xi, px), x1 = m(xi + 1, px), y0 = m(yi, py), y1 = m(yi + 1, py)
        let a = hash(x0, y0, seed), b = hash(x1, y0, seed), c = hash(x0, y1, seed), d = hash(x1, y1, seed)
        return (a + (b - a) * tx) + ((c + (d - c) * tx) - (a + (b - a) * tx)) * ty
    }

    /// Fractal sum in about 0...1; each octave doubles the frequency and the period.
    static func fbm(_ x: Float, _ y: Float, _ px: Int, _ py: Int, octaves: Int, _ seed: UInt32) -> Float {
        var sum: Float = 0, amp: Float = 0.5, norm: Float = 0, f: Float = 1
        for o in 0..<octaves {
            sum += amp * value(x * f, y * f, px * Int(f), py * Int(f), seed &+ UInt32(o) &* 101)
            norm += amp; amp *= 0.5; f *= 2
        }
        return sum / norm
    }
}

enum DecorTextures {
    // MARK: helpers

    static func rgb(_ r: Float, _ g: Float, _ b: Float, _ a: Float = 1) -> SIMD4<Float> { [r, g, b, a] }

    static func mix(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ t: Float) -> SIMD4<Float> { a + (b - a) * max(0, min(1, t)) }

    static func smooth(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - e0) / (e1 - e0)))
        return t * t * (3 - 2 * t)
    }

    /// Tangent-space normal map from a height field (heights in pixels of relief per unit `strength`).
    static func normalMap(_ hgt: [Float], _ w: Int, _ h: Int, strength: Float, wrapX: Bool = true, wrapY: Bool = true) -> CGImage? {
        var out = DecorPixels(w, h)
        func at(_ x: Int, _ y: Int) -> Float {
            let xx = wrapX ? ((x % w) + w) % w : max(0, min(w - 1, x))
            let yy = wrapY ? ((y % h) + h) % h : max(0, min(h - 1, y))
            return hgt[yy * w + xx]
        }
        out.paint { x, y in
            let dx = (at(x + 1, y) - at(x - 1, y)) * 0.5 * strength
            let dy = (at(x, y + 1) - at(x, y - 1)) * 0.5 * strength
            let n = simd_normalize(SIMD3<Float>(-dx, -dy, 1))
            return SIMD4<Float>(n * 0.5 + 0.5, 1)
        }
        return out.image(alpha: false)
    }

    static func gray(_ v: [Float], _ w: Int, _ h: Int) -> CGImage? {
        var p = DecorPixels(w, h)
        p.paint { x, y in let g = v[y * w + x]; return SIMD4<Float>(g, g, g, 1) }
        return p.image(alpha: false)
    }

    /// A y-up 8-bit drawing context (RGBA premultiplied, or one gray channel).
    static func context(_ w: Int, _ h: Int, gray: Bool = false) -> CGContext? {
        if gray {
            return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        }
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// The gray context's pixels as 0...1 floats, y = 0 the bottom row.
    static func grayValues(_ g: CGContext) -> [Float] {
        let w = g.width, h = g.height
        guard let data = g.data else { return Array(repeating: 0, count: w * h) }
        let p = data.bindMemory(to: UInt8.self, capacity: g.bytesPerRow * h)
        var v = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = h - 1 - y
            for x in 0..<w { v[y * w + x] = Float(p[row * g.bytesPerRow + x]) / 255 }
        }
        return v
    }

    /// Separable box blur, `passes` times (≈ gaussian), clamped at the edges.
    static func blur(_ v: [Float], _ w: Int, _ h: Int, radius r: Int, passes: Int = 3) -> [Float] {
        guard r > 0 else { return v }
        var a = v, b = v
        let n = Float(2 * r + 1)
        for _ in 0..<passes {
            for y in 0..<h {
                var s: Float = 0
                for k in -r...r { s += a[y * w + max(0, min(w - 1, k))] }
                for x in 0..<w {
                    b[y * w + x] = s / n
                    s += a[y * w + min(w - 1, x + r + 1)] - a[y * w + max(0, x - r)]
                }
            }
            for x in 0..<w {
                var s: Float = 0
                for k in -r...r { s += b[max(0, min(h - 1, k)) * w + x] }
                for y in 0..<h {
                    a[y * w + x] = s / n
                    s += b[min(h - 1, y + r + 1) * w + x] - b[max(0, y - r) * w + x]
                }
            }
        }
        return a
    }

    static func cg(_ c: SIMD4<Float>) -> CGColor {
        CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [CGFloat(c.x), CGFloat(c.y), CGFloat(c.z), CGFloat(c.w)])!
    }

    /// Draws a single line of text centred at `center` (y-up), returning nothing; `font` falls back through CoreText.
    static func drawText(_ g: CGContext, _ s: String, font: CTFont, color: CGColor, center: CGPoint, kern: CGFloat = 0) {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTKernAttributeName as String): kern,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        g.textMatrix = .identity
        g.textPosition = .zero
        let b = CTLineGetImageBounds(line, g)
        g.textPosition = CGPoint(x: center.x - b.midX, y: center.y - b.midY)
        CTLineDraw(line, g)
    }

    /// The first of these fonts that exists (CoreText substitutes a fallback for missing names; check the name).
    static func font(_ names: [String], size: CGFloat) -> CTFont {
        for n in names {
            let f = CTFontCreateWithName(n as CFString, size, nil)
            let got = CTFontCopyPostScriptName(f) as String
            if got.lowercased() == n.lowercased() { return f }
        }
        return CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    // MARK: frame mouldings

    /// Oiled oak-walnut: growth rings and streaks running along u (the length of each side), pores, waxed sheen.
    /// One tile is 0.25 m along the grain and the full profile across.
    static func wood() -> DecorMaps {
        let w = 1024, h = 256
        var col = DecorPixels(w, h)
        var rough = [Float](repeating: 0, count: w * h), hgt = rough
        let light = rgb(0.50, 0.32, 0.18), dark = rgb(0.29, 0.165, 0.08)
        for y in 0..<h {
            for x in 0..<w {
                let fx = Float(x) / Float(w), fy = Float(y) / Float(h)
                // Fine, nearly straight rings that drift slowly along the stick, a cathedral arch now and then.
                let drift = DecorNoise.fbm(fx * 3, fy * 2, 3, 2, octaves: 3, 11) * 0.9 + 0.25 * sin(fx * 2 * .pi)
                let g = fy * 16 + drift * 1.4 + 0.6 * DecorNoise.fbm(fx * 12, fy * 6, 12, 6, octaves: 2, 13)
                let ring = g - floor(g)
                let late = smooth(0.62, 0.86, ring) * (1 - smooth(0.88, 1, ring))
                let streak = DecorNoise.fbm(fx * 6, fy * 96, 6, 96, octaves: 3, 23)
                let tone = DecorNoise.fbm(fx * 2, fy * 1, 2, 1, octaves: 2, 37)
                // Pores: short, thin dashes along the grain.
                let pn = DecorNoise.value(fx * 180, fy * 160, 180, 160, 41)
                let pore = smooth(0.86, 0.95, pn) * (0.4 + 0.6 * late)
                var c = mix(light, dark, late * 0.45 + (streak - 0.5) * 0.5 + 0.15)
                c *= 0.9 + 0.2 * tone
                c = mix(c, dark * 0.75, pore * 0.45)
                c.w = 1
                col[x, y] = c
                rough[y * w + x] = 0.40 + 0.12 * late + 0.25 * pore
                hgt[y * w + x] = -late * 0.5 - pore * 1.2 + streak * 0.5
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: gray(rough, w, h), metallic: nil,
                         normal: normalMap(hgt, w, h, strength: 1.0, wrapY: false))
    }

    /// Satin black lacquer: a faint orange-peel ripple and a few fine polishing marks.
    static func lacquer() -> DecorMaps {
        let w = 256, h = 256
        var hgt = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let fx = Float(x) / Float(w), fy = Float(y) / Float(h)
                hgt[y * w + x] = DecorNoise.fbm(fx * 16, fy * 16, 16, 16, octaves: 3, 5) * 1.0
                    + 0.25 * DecorNoise.value(fx * 200, fy * 6, 200, 6, 9)
            }
        }
        return DecorMaps(color: nil, roughness: nil, metallic: nil, normal: normalMap(hgt, w, h, strength: 0.6))
    }

    /// Painted white moulding: brush marks along u and a slightly uneven satin sheen.
    static func paint() -> DecorMaps {
        let w = 512, h = 128
        var col = DecorPixels(w, h)
        var hgt = [Float](repeating: 0, count: w * h), rough = hgt
        for y in 0..<h {
            for x in 0..<w {
                let fx = Float(x) / Float(w), fy = Float(y) / Float(h)
                let brush = DecorNoise.fbm(fx * 3, fy * 60, 3, 60, octaves: 3, 71)
                let blot = DecorNoise.fbm(fx * 6, fy * 3, 6, 3, octaves: 2, 73)
                let v = 0.915 + 0.03 * (blot - 0.5) + 0.012 * (brush - 0.5)
                col[x, y] = rgb(v, v * 0.992, v * 0.965)
                hgt[y * w + x] = brush * 1.4
                rough[y * w + x] = 0.38 + 0.12 * blot
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: gray(rough, w, h), metallic: nil,
                         normal: normalMap(hgt, w, h, strength: 0.9, wrapY: false))
    }

    /// Gilded composition moulding, slightly worn: a rope twist on the outer bead, a run of acanthus leaves on the
    /// big torus, a row of pearls, and gesso stipple elsewhere. Recesses hold dark grime; on the high points the
    /// gold is rubbed through to the red bole underneath. `bands` are the v ranges of the gold profile.
    /// One tile is `DecorMesh.goldTile` metres along u.
    static func gold(bands: DecorMesh.GoldBands) -> DecorMaps {
        let w = 512, h = 256
        var hgt = [Float](repeating: 0, count: w * h)
        func band(_ r: ClosedRange<Float>, _ fy: Float) -> Float? {
            guard r.contains(fy) else { return nil }
            return (fy - r.lowerBound) / (r.upperBound - r.lowerBound)
        }
        let leaves = 8, pearls = 26, twists = 34 // per tile
        for y in 0..<h {
            for x in 0..<w {
                let fx = Float(x) / Float(w), fy = (Float(y) + 0.5) / Float(h)
                var z = DecorNoise.fbm(fx * 64, fy * 32, 64, 32, octaves: 2, 13) * 0.25
                if let t = band(bands.rope, fy) {
                    // Diagonal twisted ridges.
                    let s = sin((fx * Float(twists) + t * 0.9) * 2 * .pi)
                    z += 0.9 * (0.5 + 0.5 * s) * sin(t * .pi)
                } else if let t = band(bands.leaf, fy) {
                    // Acanthus: a pointed leaf per cell with a central vein and lobes, darts between.
                    let cx = fx * Float(leaves)
                    let lx = (cx - floor(cx)) - 0.5 // -0.5...0.5 across the cell
                    let ly = t - 0.5
                    let width = 0.42 * (1 - pow(abs(ly * 2), 2.2)) * (0.85 + 0.15 * cos(ly * 18))
                    let inLeaf = max(0, 1 - pow(abs(lx) / max(width, 0.01), 2))
                    let vein = smooth(0.06, 0.0, abs(lx)) * 0.35
                    let lobe = 0.15 * cos(lx * 30) * inLeaf
                    let dart = smooth(0.08, 0.0, abs(abs(lx) - 0.5)) * smooth(0.1, 0.3, t) * 0.7
                    z += inLeaf * 1.1 + lobe - vein * inLeaf + dart
                } else if let t = band(bands.pearl, fy) {
                    let cx = fx * Float(pearls)
                    let lx = (cx - floor(cx)) - 0.5, ly = (t - 0.5) * 0.9
                    let r2 = (lx * lx + ly * ly) / 0.16
                    z += r2 < 1 ? sqrt(1 - r2) * 1.0 : 0
                }
                hgt[y * w + x] = z
            }
        }
        // Wear from the relief: recesses dark, the highest points rubbed through to bole in patches.
        var col = DecorPixels(w, h)
        var rough = [Float](repeating: 0, count: w * h), metal = rough
        let hb = blur(hgt, w, h, radius: 3, passes: 2)
        let goldC = rgb(1.0, 0.77, 0.40), deep = rgb(0.42, 0.28, 0.12), bole = rgb(0.52, 0.22, 0.12)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let fx = Float(x) / Float(w), fy = Float(y) / Float(h)
                let cavity = max(0, hb[i] - hgt[i]) * 2.2 // below the local average
                let peak = max(0, hgt[i] - hb[i]) * 2.0
                let wearN = DecorNoise.fbm(fx * 24, fy * 12, 24, 12, octaves: 3, 17)
                let rub = smooth(0.70, 0.78, wearN + peak * 0.35) * 0.8
                var c = mix(goldC, deep, cavity * 0.9 + 0.08)
                c *= 0.92 + 0.12 * DecorNoise.fbm(fx * 8, fy * 4, 8, 4, octaves: 2, 19)
                c = mix(c, bole, rub)
                c.w = 1
                col[x, y] = c
                metal[i] = 1 - rub * 0.9
                rough[i] = 0.22 + cavity * 0.4 + rub * 0.45
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: gray(rough, w, h), metallic: gray(metal, w, h),
                         normal: normalMap(hgt, w, h, strength: 2.2, wrapY: false))
    }

    // MARK: paper and glass

    /// Off-white museum mat board: fine fibres and faint mottling. Tile 0.2 m.
    static func matBoard() -> DecorMaps {
        let w = 512, h = 512
        var col = DecorPixels(w, h)
        var hgt = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let fx = Float(x) / Float(w), fy = Float(y) / Float(h)
                let fib = DecorNoise.fbm(fx * 64, fy * 64, 64, 64, octaves: 3, 29)
                let mot = DecorNoise.fbm(fx * 6, fy * 6, 6, 6, octaves: 3, 31)
                let v = 0.935 + 0.02 * (mot - 0.5) + 0.018 * (fib - 0.5)
                col[x, y] = rgb(v, v * 0.985, v * 0.94)
                hgt[y * w + x] = fib
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: nil, metallic: nil, normal: normalMap(hgt, w, h, strength: 0.35))
    }

    /// The cream backing paper behind an empty frame (uvs 0...1 over the opening): an uncoated, slightly aged rag
    /// paper at about 0.5 linear albedo (sRGB ≈ 0.76 / 0.72 / 0.60, like real cream paper, never near white): cloudy
    /// pulp mottling, short fibres, faint laid lines, a few dark flecks and coloured fibres, and a soft darkening toward
    /// the edges where the moulding's lip shades it, with a matching rough, matte roughness map and a fibrous normal map.
    static func backingPaper() -> DecorMaps {
        let w = 512, h = 512
        var col = DecorPixels(w, h)
        var hgt = [Float](repeating: 0, count: w * h)
        var rough = [Float](repeating: 0, count: w * h)
        let cream = SIMD3<Float>(0.765, 0.720, 0.600)
        for y in 0..<h {
            for x in 0..<w {
                let fx = Float(x) / Float(w), fy = Float(y) / Float(h)
                // Short fibres: noise stretched along u, a second set along v.
                let fibU = DecorNoise.fbm(fx * 48, fy * 192, 48, 192, octaves: 2, 43)
                let fibV = DecorNoise.fbm(fx * 192, fy * 48, 192, 48, octaves: 2, 59)
                let fib = 0.5 * (fibU + fibV)
                let grain = DecorNoise.value(fx * 256, fy * 256, 256, 256, 61)
                let mot = DecorNoise.fbm(fx * 4, fy * 4, 4, 4, octaves: 5, 47)
                let laid = 0.5 + 0.5 * sin(fy * 2 * .pi * 96)
                let fleck = smooth(0.968, 0.99, DecorNoise.value(fx * 90, fy * 90, 90, 90, 53))
                let tint = smooth(0.955, 0.985, DecorNoise.value(fx * 70, fy * 140, 70, 140, 67))
                // Shade near the edges (the lip and the rebate), strongest in the corners.
                let ex = min(fx, 1 - fx), ey = min(fy, 1 - fy)
                let lip = 1 - 0.10 * (1 - smooth(0, 0.06, ex)) - 0.10 * (1 - smooth(0, 0.06, ey))
                let v = (1 + 0.07 * (mot - 0.5) + 0.06 * (fib - 0.5) + 0.03 * (grain - 0.5) + 0.012 * (laid - 0.5)) * lip
                var c = cream * v
                c = c * (1 - 0.22 * fleck) + SIMD3<Float>(0.36, 0.28, 0.18) * 0.22 * fleck
                c = c * (1 - 0.25 * tint) + SIMD3<Float>(0.55, 0.40, 0.42) * 0.25 * tint
                // Faint foxing: warmer, darker clouds where the mottling is lowest.
                let fox = smooth(0.30, 0.18, mot) * 0.06
                c = c * (1 - fox) + SIMD3<Float>(0.62, 0.48, 0.32) * fox
                col[x, y] = rgb(c.x, c.y, c.z)
                hgt[y * w + x] = fib * 1.4 + grain * 0.5 + laid * 0.25 + mot * 1.5
                rough[y * w + x] = 0.86 + 0.08 * (fib - 0.5) + 0.04 * (mot - 0.5)
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: gray(rough, w, h), metallic: nil,
                         normal: normalMap(hgt, w, h, strength: 1.3))
    }

    // MARK: wreath

    /// Four 128×256 columns of an evergreen sprig seen from above (stem along v, tiling along v): dark fir, mid fir,
    /// blue-green noble fir, yellow-green cedar. Transparent between the needles (alpha tested).
    static func needles() -> CGImage? {
        let cw = 128, ht = 256
        guard let g = context(cw * 4, ht) else { return nil }
        g.setLineCap(.round)
        var rng = DecorRandom(seed: 0x57_7265_6174_68) // "Wreath"
        let palettes: [(SIMD3<Float>, SIMD3<Float>)] = [
            ([0.04, 0.16, 0.07], [0.11, 0.29, 0.14]),
            ([0.07, 0.25, 0.10], [0.17, 0.40, 0.19]),
            ([0.10, 0.25, 0.20], [0.30, 0.45, 0.40]),
            ([0.17, 0.32, 0.09], [0.36, 0.52, 0.18]),
        ]
        for (ci, pal) in palettes.enumerated() {
            let cx = CGFloat(ci * cw + cw / 2)
            let perSide = ci == 3 ? 30 : 40
            for side in [-1.0, 1.0] {
                for i in 0..<perSide {
                    let y0 = CGFloat(i) * CGFloat(ht) / CGFloat(perSide) + CGFloat(rng.f(-2, 2))
                    let len = CGFloat(ci == 3 ? rng.f(30, 40) : rng.f(44, 58))
                    let ang = CGFloat(rng.f(50, 74)) * .pi / 180
                    let k = rng.f(0.8, 1.15)
                    for dy in [-CGFloat(ht), 0, CGFloat(ht)] {
                        let start = CGPoint(x: cx + side * 2, y: y0 + dy)
                        // Needles point toward the tip (+v).
                        let end = CGPoint(x: cx + side * len * sin(ang), y: y0 + dy + len * cos(ang))
                        let ctrl = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 4)
                        let path = CGMutablePath()
                        path.move(to: start); path.addQuadCurve(to: end, control: ctrl)
                        let b = pal.0 * k
                        g.setStrokeColor(cg(SIMD4<Float>(b, 1)))
                        g.setLineWidth(ci == 3 ? 8 : 6.5)
                        g.addPath(path); g.strokePath()
                        let hc = pal.1 * k
                        g.setStrokeColor(cg(SIMD4<Float>(hc, 0.6)))
                        g.setLineWidth(1.4)
                        g.addPath(path); g.strokePath()
                    }
                }
            }
            g.setStrokeColor(cg(rgb(0.30, 0.25, 0.12)))
            g.setLineWidth(4)
            g.move(to: CGPoint(x: cx, y: 0)); g.addLine(to: CGPoint(x: cx, y: CGFloat(ht))); g.strokePath()
        }
        return g.makeImage()
    }

    /// One pine-cone scale (u across, v from its base to its tip): dark brown at the base, a lighter woody lip
    /// with a dark umbo at the tip.
    static func coneScale() -> DecorMaps {
        let w = 64, h = 64
        var col = DecorPixels(w, h)
        var hgt = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let fu = Float(x) / Float(w - 1), fv = Float(y) / Float(h - 1)
                let streak = DecorNoise.fbm(fu * 16, fv * 3, 16, 3, octaves: 2, 61)
                var c = mix(rgb(0.16, 0.09, 0.05), rgb(0.55, 0.38, 0.22), smooth(0.1, 0.8, fv))
                c *= 0.85 + 0.3 * streak
                let umbo = exp(-(pow((fu - 0.5) / 0.12, 2) + pow((fv - 0.86) / 0.07, 2)))
                c = mix(c, rgb(0.20, 0.13, 0.08), umbo)
                let lip = smooth(0.92, 1.0, fv)
                c = mix(c, rgb(0.38, 0.26, 0.15), lip)
                c.w = 1
                col[x, y] = c
                hgt[y * w + x] = streak + umbo * 2
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: nil, metallic: nil,
                         normal: normalMap(hgt, w, h, strength: 1.5, wrapX: false, wrapY: false))
    }

    /// Red satin ribbon with wired gold edges: u across the ribbon, v along it (tile 5 cm).
    static func ribbon() -> DecorMaps {
        let w = 64, h = 256
        var col = DecorPixels(w, h)
        var hgt = [Float](repeating: 0, count: w * h), rough = hgt, metal = hgt
        for y in 0..<h {
            for x in 0..<w {
                let fu = (Float(x) + 0.5) / Float(w), fv = Float(y) / Float(h)
                let edge = min(fu, 1 - fu)
                let goldEdge = edge < 0.075 && edge > 0.012
                let rib = 0.5 + 0.5 * sin(Float(x) * .pi * 0.9)
                let grain = DecorNoise.fbm(fu * 8, fv * 64, 8, 64, octaves: 2, 67)
                if goldEdge {
                    col[x, y] = rgb(0.95, 0.74, 0.36) * (0.85 + 0.25 * grain)
                    col[x, y].w = 1
                    metal[y * w + x] = 1; rough[y * w + x] = 0.3
                    hgt[y * w + x] = 1 + 0.4 * sin(fv * 2 * .pi * 64)
                } else {
                    col[x, y] = rgb(0.62, 0.025, 0.04) * (0.9 + 0.15 * grain)
                    col[x, y].w = 1
                    metal[y * w + x] = 0; rough[y * w + x] = 0.32 + 0.1 * grain
                    hgt[y * w + x] = rib * 0.15 + grain * 0.2
                }
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: gray(rough, w, h), metallic: gray(metal, w, h),
                         normal: normalMap(hgt, w, h, strength: 1.0, wrapX: false))
    }

    // MARK: clock

    /// A white enamel dial (the disc spans the image): minute track, hour bars, numerals, a printed "QUARTZ".
    static func clockDial() -> CGImage? {
        let n = 1024
        guard let g = context(n, n) else { return nil }
        let c = CGFloat(n) / 2
        // Enamel with a faint vignette toward the rim.
        let space = CGColorSpaceCreateDeviceRGB()
        if let grad = CGGradient(colorsSpace: space, colors: [cg(rgb(0.975, 0.970, 0.950)), cg(rgb(0.93, 0.925, 0.90))] as CFArray,
                                 locations: [0.55, 1]) {
            g.drawRadialGradient(grad, startCenter: CGPoint(x: c, y: c), startRadius: 0, endCenter: CGPoint(x: c, y: c),
                                 endRadius: c, options: [.drawsAfterEndLocation])
        }
        let ink = cg(rgb(0.07, 0.07, 0.08))
        g.setFillColor(ink)
        g.setStrokeColor(ink)
        let rOut = c * 0.955
        // Minute track: 60 thin ticks between two fine circles, thicker bars at the hours.
        g.setLineWidth(2)
        g.strokeEllipse(in: CGRect(x: c - rOut, y: c - rOut, width: 2 * rOut, height: 2 * rOut))
        let rIn = c * 0.885
        g.setLineWidth(1.5)
        g.strokeEllipse(in: CGRect(x: c - rIn, y: c - rIn, width: 2 * rIn, height: 2 * rIn))
        for i in 0..<60 {
            let a = CGFloat(i) / 60 * 2 * .pi
            let hour = i % 5 == 0
            let r0 = hour ? c * 0.80 : rIn, r1 = rOut - 4
            g.saveGState()
            g.translateBy(x: c, y: c)
            g.rotate(by: -a)
            let wdt: CGFloat = hour ? 18 : 6
            g.fill(CGRect(x: -wdt / 2, y: r0, width: wdt, height: r1 - r0))
            g.restoreGState()
        }
        // Numerals, upright.
        let f = font(["HelveticaNeue-Medium", "Helvetica-Bold", "AvenirNext-DemiBold"], size: 96)
        for i in 1...12 {
            let a = CGFloat(i) / 12 * 2 * .pi
            let r = c * 0.64
            drawText(g, "\(i)", font: f, color: ink, center: CGPoint(x: c + r * sin(a), y: c + r * cos(a)))
        }
        let small = font(["HelveticaNeue", "Helvetica"], size: 30)
        drawText(g, "QUARTZ", font: small, color: cg(rgb(0.25, 0.25, 0.27)), center: CGPoint(x: c, y: c - c * 0.34), kern: 6)
        let tiny = font(["HelveticaNeue-Light", "Helvetica"], size: 24)
        drawText(g, "MADE FOR THIS ROOM", font: tiny, color: cg(rgb(0.45, 0.45, 0.47)), center: CGPoint(x: c, y: c + c * 0.30), kern: 3)
        return g.makeImage()
    }

    // MARK: Chinese knot

    /// Three-ply silk cord: u around, v along (tile 1 cm). Red, or gold for the tassel bands.
    static func cord(gold: Bool) -> DecorMaps {
        let w = 64, h = 128
        var col = DecorPixels(w, h)
        var hgt = [Float](repeating: 0, count: w * h)
        let base = gold ? rgb(0.92, 0.70, 0.32) : rgb(0.72, 0.035, 0.035)
        for y in 0..<h {
            for x in 0..<w {
                let fu = Float(x) / Float(w), fv = Float(y) / Float(h)
                let ply = fu * 4 + fv * 5 // four strands, tightly twisted
                let s = ply - floor(ply)
                let bump = sqrt(max(0, sin(s * .pi))) // round ply cross-section, narrow grooves
                let fib = DecorNoise.fbm(fu * 16, fv * 64, 16, 64, octaves: 2, gold ? 83 : 79)
                var c = base * (0.62 + 0.38 * bump + 0.1 * (fib - 0.5))
                c.w = 1
                col[x, y] = c
                hgt[y * w + x] = bump * 2 + fib * 0.4
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: nil, metallic: nil, normal: normalMap(hgt, w, h, strength: 1.4))
    }

    /// The tassel's threads: u around the skirt, v from the bottom (0) to the head (1). Individual strands with
    /// gaps between them, a little uneven in colour, ending raggedly at the bottom (alpha tested).
    static func tassel() -> CGImage? {
        let w = 512, h = 512
        var p = DecorPixels(w, h, fill: [0, 0, 0, 0])
        var rng = DecorRandom(seed: 0x7461_7373_656C)
        let strands = 170
        for s in 0..<strands {
            let x0 = (Float(s) + rng.f(-0.25, 0.25)) / Float(strands) * Float(w)
            let width = rng.f(1.3, 2.2)
            let end = rng.f(0.0, 0.07) // where this strand stops above the bottom
            let k = rng.f(0.78, 1.12)
            let sway = rng.f(-3, 3)
            for y in 0..<h {
                let fv = Float(y) / Float(h)
                guard fv > end else { continue }
                let cx = x0 + sway * (1 - fv) * (1 - fv)
                let lo = Int(floor(cx - width)), hi = Int(ceil(cx + width))
                for xi in lo...hi {
                    let x = ((xi % w) + w) % w
                    let d = abs(Float(xi) - cx) / width
                    guard d < 1 else { continue }
                    let shade = (0.62 + 0.38 * sqrt(1 - d * d)) * k
                    let c = SIMD4<Float>(0.74 * shade, 0.04 * shade, 0.04 * shade, 1)
                    if p[x, y].w < 0.5 || d < 0.5 { p[x, y] = c }
                }
            }
        }
        return p.image()
    }

    // MARK: 福

    /// The 福 diamond: red paper square turned 45° (the image is the w × h bounding box), a double gold border, gold
    /// corner dots, and an upright gold 福 in foil. Returns colour, roughness, metallic and normal maps.
    static func fu() -> DecorMaps {
        let n = 768
        let N = CGFloat(n)
        // Masks: the diamond, the borders, the glyph (gray contexts, y-up).
        func diamond(_ g: CGContext, inset: CGFloat) {
            let c = N / 2, r = N / 2 - inset
            g.move(to: CGPoint(x: c, y: c + r)); g.addLine(to: CGPoint(x: c + r, y: c))
            g.addLine(to: CGPoint(x: c, y: c - r)); g.addLine(to: CGPoint(x: c - r, y: c)); g.closePath()
        }
        guard let gd = context(n, n, gray: true), let gb = context(n, n, gray: true), let gg = context(n, n, gray: true) else { return DecorMaps() }
        for g in [gd, gb, gg] { g.setFillColor(gray: 0, alpha: 1); g.fill(CGRect(x: 0, y: 0, width: N, height: N)) }
        gd.setFillColor(gray: 1, alpha: 1); diamond(gd, inset: 1); gd.fillPath()
        gb.setStrokeColor(gray: 1, alpha: 1)
        gb.setLineWidth(N * 0.012); diamond(gb, inset: N * 0.055); gb.strokePath()
        gb.setLineWidth(N * 0.004); diamond(gb, inset: N * 0.078); gb.strokePath()
        gb.setFillColor(gray: 1, alpha: 1)
        for (dx, dy) in [(0.0, 1.0), (1.0, 0.0), (0.0, -1.0), (-1.0, 0.0)] {
            let r = N / 2 - N * 0.14
            let p = CGPoint(x: N / 2 + CGFloat(dx) * r, y: N / 2 + CGFloat(dy) * r)
            gb.fillEllipse(in: CGRect(x: p.x - N * 0.012, y: p.y - N * 0.012, width: N * 0.024, height: N * 0.024))
        }
        let f = font(["STKaiti", "KaitiSC-Bold", "STKaitiSC-Bold", "Kaiti SC", "STXingkai", "PingFangSC-Semibold"], size: N * 0.50)
        gg.setFillColor(gray: 1, alpha: 1)
        drawText(gg, "福", font: f, color: CGColor(gray: 1, alpha: 1), center: CGPoint(x: N / 2, y: N / 2))
        let md = grayValues(gd), mb = grayValues(gb), mg = grayValues(gg)
        let glyphSoft = blur(mg, n, n, radius: 2, passes: 2)
        var col = DecorPixels(n, n)
        var rough = [Float](repeating: 0, count: n * n), metal = rough, hgt = rough
        let red = rgb(0.74, 0.045, 0.04), goldC = rgb(1.0, 0.78, 0.38)
        for y in 0..<n {
            for x in 0..<n {
                let i = y * n + x
                let fx = Float(x) / Float(n), fy = Float(y) / Float(n)
                let fib = DecorNoise.fbm(fx * 192, fy * 192, 192, 192, octaves: 2, 89)
                let mot = DecorNoise.fbm(fx * 7, fy * 7, 7, 7, octaves: 3, 97)
                let gm = max(mb[i], mg[i])
                var paper = red * (0.9 + 0.14 * mot + 0.06 * (fib - 0.5))
                paper.w = 1
                // Foil: a slight crackle and sparkle.
                let crackle = DecorNoise.value(fx * 300, fy * 300, 300, 300, 101)
                var foil = goldC * (0.86 + 0.2 * crackle)
                foil.w = 1
                col[x, y] = mix(paper, foil, gm)
                col[x, y].w = md[i]
                metal[i] = gm
                rough[i] = 0.82 * (1 - gm) + (0.26 + 0.12 * crackle) * gm
                hgt[i] = fib * 0.6 + glyphSoft[i] * 2.5 + mb[i] * 1.2
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: gray(rough, n, n), metallic: gray(metal, n, n),
                         normal: normalMap(hgt, n, n, strength: 1.3, wrapX: false, wrapY: false))
    }

    // MARK: stocking

    /// Red felt unwrapped over the stocking (u from the cuff down to the toe, v across), with green felt heel and toe
    /// patches sewn on with a cream running stitch. `heelU` is where the bend is.
    static func stocking(heelU: Float, toeU: Float) -> DecorMaps {
        let w = 512, h = 256
        var col = DecorPixels(w, h)
        var hgt = [Float](repeating: 0, count: w * h)
        let red = rgb(0.66, 0.04, 0.05), green = rgb(0.06, 0.30, 0.15), cream = rgb(0.95, 0.92, 0.82)
        for y in 0..<h {
            for x in 0..<w {
                let fu = Float(x) / Float(w), fv = Float(y) / Float(h)
                let fib = DecorNoise.fbm(fu * 96, fv * 48, 96, 48, octaves: 3, 107)
                let mot = DecorNoise.fbm(fu * 8, fv * 4, 8, 4, octaves: 2, 109)
                // Heel: an oval on the back edge (v near 0) around the bend; toe: everything past toeU.
                let hd = pow((fu - heelU) / 0.13, 2) + pow(fv / 0.5, 2)
                let td = toeU - fu + 0.04 * sin(fv * .pi) // scalloped toe edge
                let inHeel = hd < 1, inToe = td < 0
                let dEdge = inHeel ? (1 - hd) * 0.13 : inToe ? -td : min(abs(1 - hd) * 0.13, abs(td))
                var c = (inHeel || inToe ? green : red) * (0.88 + 0.16 * mot + 0.12 * (fib - 0.5))
                var z = fib * 0.8 + ((inHeel || inToe) ? 0.6 : 0)
                // Running stitch 1 cm inside the patch edge: dashes along the edge.
                if (inHeel || inToe), dEdge > 0.008, dEdge < 0.016 {
                    let along = inToe ? fv * 30 : atan2(fv / 0.5, (fu - heelU) / 0.13) * 9
                    if along - floor(along) < 0.55 { c = cream * (0.9 + 0.1 * fib); z += 0.9 }
                }
                c.w = 1
                col[x, y] = c
                hgt[y * w + x] = z
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: nil, metallic: nil,
                         normal: normalMap(hgt, w, h, strength: 1.6, wrapX: false, wrapY: false))
    }

    /// Faux fur: cream with grey-beige depth (colour) and tufts in alpha for the fur shells. Tile 4 cm.
    static func fur() -> DecorMaps {
        let w = 256, h = 256
        var col = DecorPixels(w, h)
        var hgt = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let fx = Float(x) / Float(w), fy = Float(y) / Float(h)
                let tuft = DecorNoise.fbm(fx * 14, fy * 14, 14, 14, octaves: 2, 113)
                let hair = DecorNoise.value(fx * 110, fy * 110, 110, 110, 127)
                let a = tuft * 0.55 + hair * 0.45
                let v = 0.84 + 0.14 * a
                col[x, y] = rgb(v, v * 0.985, v * 0.95, a)
                hgt[y * w + x] = a * 2
            }
        }
        return DecorMaps(color: col.image(), roughness: nil, metallic: nil, normal: normalMap(hgt, w, h, strength: 2.0))
    }

    // MARK: bunting

    /// Cotton flag (white, tinted per flag): u across the top edge, v from the tip (0) to the top edge (1). A plain
    /// weave in the normal map and a stitched hem line 1.2 cm under the top edge.
    static func flag() -> DecorMaps {
        let w = 256, h = 320
        var col = DecorPixels(w, h)
        var hgt = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let fu = Float(x) / Float(w), fv = Float(y) / Float(h)
                let weave = (x / 2 + y / 2) % 2 == 0 ? 1 : 0
                let slub = DecorNoise.fbm(fu * 32, fv * 40, 32, 40, octaves: 2, 131)
                var v: Float = 0.9 + 0.08 * (slub - 0.5)
                var z = Float(weave) * 0.5 + slub * 0.6
                let hemY: Float = 1 - 0.012 / 0.18
                if abs(fv - hemY) < 0.006, (Int(fu * 40) % 2 == 0) { v *= 0.78; z += 1 }
                if fv > hemY + 0.01 { z += 0.4 } // folded double layer
                col[x, y] = rgb(v, v, v)
                hgt[y * w + x] = z
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: nil, metallic: nil,
                         normal: normalMap(hgt, w, h, strength: 1.0, wrapX: false, wrapY: false))
    }

    /// Jute twine: two plies with loose fibres (u around, v along; tile 1 cm).
    static func twine() -> DecorMaps {
        let w = 64, h = 128
        var col = DecorPixels(w, h)
        var hgt = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let fu = Float(x) / Float(w), fv = Float(y) / Float(h)
                let ply = fu * 2 + fv * 3
                let bump = sin((ply - floor(ply)) * .pi)
                let fib = DecorNoise.fbm(fu * 16, fv * 64, 16, 64, octaves: 3, 137)
                var c = rgb(0.62, 0.50, 0.33) * (0.6 + 0.45 * bump + 0.25 * (fib - 0.5))
                c.w = 1
                col[x, y] = c
                hgt[y * w + x] = bump * 2 + fib
            }
        }
        return DecorMaps(color: col.image(alpha: false), roughness: nil, metallic: nil, normal: normalMap(hgt, w, h, strength: 1.4))
    }

    // MARK: contact shadow

    /// A soft shadow mask from the item's silhouette (triangles in metres, x right, y up): a tight contact
    /// shadow plus a wider, fainter one, offset down a little as if lit from above. Covers `rect` (metres).
    static func shadow(triangles: [(SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)], rect: CGRect, depth: Float, maxPixels: Int = 256) -> CGImage? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        let scale = CGFloat(maxPixels) / max(rect.width, rect.height)
        let w = max(8, Int((rect.width * scale).rounded())), h = max(8, Int((rect.height * scale).rounded()))
        guard let g = context(w, h, gray: true) else { return nil }
        g.setFillColor(gray: 0, alpha: 1); g.fill(CGRect(x: 0, y: 0, width: w, height: h))
        g.setFillColor(gray: 1, alpha: 1)
        g.setShouldAntialias(true)
        let off = CGFloat(depth) * 0.25 // down
        func pt(_ p: SIMD2<Float>) -> CGPoint {
            CGPoint(x: (CGFloat(p.x) - rect.minX) * scale, y: (CGFloat(p.y) - off - rect.minY) * scale)
        }
        for (a, b, c) in triangles {
            g.move(to: pt(a)); g.addLine(to: pt(b)); g.addLine(to: pt(c)); g.closePath()
        }
        g.fillPath()
        let m = grayValues(g)
        let pxPerM = Float(scale)
        let tight = blur(m, w, h, radius: max(1, Int(depth * 0.12 * pxPerM)), passes: 3)
        let wide = blur(m, w, h, radius: max(2, Int(depth * 0.45 * pxPerM)), passes: 3)
        var p = DecorPixels(w, h)
        p.paint { x, y in
            let i = y * w + x
            return SIMD4<Float>(1, 1, 1, min(1, tight[i] * 0.55 + wide[i] * 0.35))
        }
        return p.image()
    }
}
