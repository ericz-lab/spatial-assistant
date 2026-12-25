import Foundation
import simd
import Testing
@testable import RoomCore

@Suite struct PropShapesTests {
    private func randomQuat(_ g: inout SystemRandomNumberGenerator) -> Quat {
        var v = SIMD4<Double>(Double.random(in: -1...1, using: &g), Double.random(in: -1...1, using: &g),
                              Double.random(in: -1...1, using: &g), Double.random(in: -1...1, using: &g))
        v /= simd_length(v)
        return Quat(x: v.x, y: v.y, z: v.z, w: v.w)
    }

    /// The face the server reports as up (DiceSpec.value of the room quaternion) is the face drawn up: its pips,
    /// built in the die's frame, mirrored to RealityKit local and turned by the converted quaternion, are the
    /// highest, and there are `value` of them.
    @Test func faceReportedUpIsDrawnUp() {
        var g = SystemRandomNumberGenerator()
        var checked = 0
        for i in 0..<4000 {
            var q = randomQuat(&g)
            if i < 24 { // also the exact resting poses, each value at four yaws
                let base: [Quat] = [.identity, Quat(x: sqrt(0.5), y: 0, z: 0, w: sqrt(0.5)), Quat(x: 0, y: 0, z: sqrt(0.5), w: sqrt(0.5)),
                                    Quat(x: 0, y: 0, z: -sqrt(0.5), w: sqrt(0.5)), Quat(x: -sqrt(0.5), y: 0, z: 0, w: sqrt(0.5)), Quat(x: 1, y: 0, z: 0, w: 0)]
                let b = base[i % 6], yaw = Double(i / 6) * 0.7
                let y = Quat(x: 0, y: sin(yaw / 2), z: 0, w: cos(yaw / 2))
                q = Quat(x: y.w * b.x + y.x * b.w + y.y * b.z - y.z * b.y, y: y.w * b.y - y.x * b.z + y.y * b.w + y.z * b.x,
                         z: y.w * b.z + y.x * b.y - y.y * b.x + y.z * b.w, w: y.w * b.w - y.x * b.x - y.y * b.y - y.z * b.z)
            }
            guard let value = DiceSpec.value(q) else { continue }
            if i < 24 { #expect(value == [1, 2, 3, 4, 5, 6][i % 6]) }
            let lq = RoomFrame.roomQuatToLocal(q)
            func drawnY(_ p: SIMD3<Double>) -> Float { lq.act(PropMirror.local(p)).y }
            let top = DieLayout.pipCenters(value)
            #expect(top.count == value)
            // The pips' centre (the face centre) is the highest of the six faces'.
            func meanY(_ v: Int) -> Float { let ps = DieLayout.pipCenters(v); return ps.map(drawnY).reduce(0, +) / Float(ps.count) }
            for other in 1...6 where other != value { #expect(meanY(other) < meanY(value)) }
            // The face's normal, drawn, points up.
            #expect(lq.act(PropMirror.local(DieLayout.face(value).normal.simd)).y > 0.96)
            checked += 1
        }
        #expect(checked > 100)
    }

    @Test func oppositeFacesSumToSevenAndPipsMapIntoTheirCell() {
        for f in DiceSpec.faces {
            let o = DiceSpec.faces.first { simd_dot($0.normal.simd, f.normal.simd) < -0.9 }!
            #expect(f.value + o.value == 7)
            // Room conventions are left-handed, so v × u is the outward normal on every face (u right, v up seen
            // from outside); mirrored to RealityKit it becomes u × v, so no face's texture is drawn mirrored.
            #expect(simd_distance(simd_cross(f.v.simd, f.u.simd), f.normal.simd) < 1e-9)
            let n = PropMirror.local(f.normal.simd), u = PropMirror.local(f.u.simd), v = PropMirror.local(f.v.simd)
            #expect(simd_distance(simd_cross(u, v), n) < 1e-6)
            let col = Double(f.value - 1)
            for (c, st) in zip(DieLayout.pipCenters(f.value), DieLayout.pipST(f.value)) {
                #expect(simd_distance(DieLayout.faceST(f.value, c), st) < 1e-9)
                let uv = DieLayout.atlasUV(f.value, st)
                #expect(uv.x > col / 6 && uv.x < (col + 1) / 6)
                #expect(uv.y > 0 && uv.y < 1)
            }
        }
    }
}
