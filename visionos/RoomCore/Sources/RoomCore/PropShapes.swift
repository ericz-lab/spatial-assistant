// Shared layout facts for drawing the props: where a die's pips are on its texture atlas and in its own frame,
// and the room → RealityKit mirror the headset applies to meshes built in room conventions. The headset's die
// mesh and pip texture are built from these, and PropShapesTests checks that the face the server reports as up
// (DiceSpec.value) is the face drawn up.

import Foundation
import simd

public enum DieLayout {
    /// The atlas holds the six faces side by side, value v in column v−1. One row, so a texture drawn upside down
    /// could only turn a face's pattern over, never show the wrong value.
    public static let columns = 6
    public static let rows = 1
    /// Unused border of each cell (fraction of the cell), so mipmaps do not bleed between faces.
    public static let pad = 0.03

    public static func face(_ value: Int) -> DiceSpec.Face { DiceSpec.faces.first { $0.value == value }! }

    /// Face coordinates (s right, t up, seen from outside, 0…1 across the face's flat square) of a point on or near
    /// face `value`, given in the die's own frame (room conventions, centre at the origin).
    public static func faceST(_ value: Int, _ p: SIMD3<Double>) -> SIMD2<Double> {
        let f = face(value)
        let s = simd_dot(p, f.u.simd) / DiceSpec.dieSize + 0.5
        let t = simd_dot(p, f.v.simd) / DiceSpec.dieSize + 0.5
        return SIMD2(min(1, max(0, s)), min(1, max(0, t)))
    }

    /// Texture coordinates (u right, v up, origin at the bottom left of the image) of face point (s, t).
    public static func atlasUV(_ value: Int, _ st: SIMD2<Double>) -> SIMD2<Double> {
        let col = Double((value - 1) % columns), row = Double((value - 1) / columns)
        let s = pad + st.x * (1 - 2 * pad), t = pad + st.y * (1 - 2 * pad)
        return SIMD2((col + s) / Double(columns), 1 - (row + 1 - t) / Double(rows))
    }

    /// Pip centres of face `value` in face coordinates (s, t).
    public static func pipST(_ value: Int) -> [SIMD2<Double>] {
        let k = DiceSpec.pipOffset / DiceSpec.dieSize
        return (DiceSpec.pips[value] ?? []).map { SIMD2(0.5 + $0.0 * k, 0.5 + $0.1 * k) }
    }

    /// Pip centres of face `value` on the die's surface, in its own frame (room conventions).
    public static func pipCenters(_ value: Int) -> [SIMD3<Double>] {
        let f = face(value)
        let h = DiceSpec.dieSize / 2
        return (DiceSpec.pips[value] ?? []).map { a, b in
            f.normal.simd * h + f.u.simd * (a * DiceSpec.pipOffset) + f.v.simd * (b * DiceSpec.pipOffset)
        }
    }

    /// Pip radius of a face value.
    public static func pipRadius(_ value: Int) -> Double { value == 1 ? DiceSpec.pipRadiusOne : DiceSpec.pipRadius }
    /// Chinese dice: red pips on the 1 and the 4.
    public static func isRed(_ value: Int) -> Bool { value == 1 || value == 4 }
}

public enum PropMirror {
    /// A point or direction in room conventions → RealityKit local (z negated). Triangles built in room
    /// conventions must have their winding reversed after this.
    public static func local(_ p: SIMD3<Double>) -> SIMD3<Float> { SIMD3<Float>(Float(p.x), Float(p.y), Float(-p.z)) }
}
