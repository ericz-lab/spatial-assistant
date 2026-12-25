// Small entity builders.

import RealityKit
import UIKit

@MainActor
enum Shapes {
    static func unlitColor(_ c: UIColor, opacity: Float = 1) -> UnlitMaterial {
        var m = UnlitMaterial(color: c)
        if opacity < 1 { m.blending = .transparent(opacity: .init(floatLiteral: opacity)) }
        return m
    }

    /// A thin bar between two points (in the parent's space).
    static func bar(from a: SIMD3<Float>, to b: SIMD3<Float>, thickness: Float, material: RealityKit.Material) -> ModelEntity {
        let d = b - a
        let len = simd_length(d)
        let e = ModelEntity(mesh: .generateBox(size: SIMD3<Float>(thickness, thickness, max(len, 1e-4))), materials: [material])
        e.position = (a + b) / 2
        if len > 1e-5 {
            e.orientation = simd_quatf(from: SIMD3<Float>(0, 0, 1), to: d / len)
        }
        return e
    }

    /// Wireframe box spanning `min`..`max` (parent space).
    static func wireBox(min lo: SIMD3<Float>, max hi: SIMD3<Float>, thickness: Float, material: RealityKit.Material) -> Entity {
        let root = Entity()
        let c = [
            SIMD3(lo.x, lo.y, lo.z), SIMD3(hi.x, lo.y, lo.z), SIMD3(hi.x, lo.y, hi.z), SIMD3(lo.x, lo.y, hi.z),
            SIMD3(lo.x, hi.y, lo.z), SIMD3(hi.x, hi.y, lo.z), SIMD3(hi.x, hi.y, hi.z), SIMD3(lo.x, hi.y, hi.z),
        ]
        let edges = [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4), (0, 4), (1, 5), (2, 6), (3, 7)]
        for (i, j) in edges { root.addChild(bar(from: c[i], to: c[j], thickness: thickness, material: material)) }
        return root
    }

    /// Outline of a rectangle in the local x-y plane, centred at the origin.
    static func rectOutline(width w: Float, height h: Float, thickness: Float, material: RealityKit.Material) -> Entity {
        let root = Entity()
        let a = SIMD3<Float>(-w / 2, -h / 2, 0), b = SIMD3<Float>(w / 2, -h / 2, 0)
        let c = SIMD3<Float>(w / 2, h / 2, 0), d = SIMD3<Float>(-w / 2, h / 2, 0)
        for (p, q) in [(a, b), (b, c), (c, d), (d, a)] { root.addChild(bar(from: p, to: q, thickness: thickness, material: material)) }
        return root
    }

    static func removeChildren(_ e: Entity) {
        for c in Array(e.children) { c.removeFromParent() }
    }
}

extension simd_quatf {
    /// Normalised lerp, good enough for per-frame smoothing.
    func nlerp(to b: simd_quatf, t: Float) -> simd_quatf {
        var bv = b.vector
        if simd_dot(vector, bv) < 0 { bv = -bv }
        let v = simd_mix(vector, bv, SIMD4<Float>(repeating: t))
        let l = simd_length(v)
        return l > 1e-6 ? simd_quatf(vector: v / l) : b
    }
}
