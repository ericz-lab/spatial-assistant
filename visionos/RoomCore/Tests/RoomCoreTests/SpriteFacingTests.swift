import Foundation
import simd
import Testing
@testable import RoomCore

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-6) -> Bool { abs(a - b) < eps }
private func near(_ a: Vec3, _ b: Vec3, _ eps: Double = 1e-6) -> Bool { near(a.x, b.x, eps) && near(a.y, b.y, eps) && near(a.z, b.z, eps) }
private func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ eps: Float = 1e-5) -> Bool { simd_length(a - b) < eps }

@Suite struct SpriteFacingTests {
    let p = Vec3(1, 1.2, 2)

    @Test func facesTravelWhenMoving() {
        let d = SpriteFacing.direction(position: p, velocity: Vec3(0.3, 0, 0), head: Vec3(1, 1.6, -0.5))
        #expect(d.map { near($0, Vec3(1, 0, 0)) } == true)
    }

    @Test func travelPitchIsLimited() {
        let d = SpriteFacing.direction(position: p, velocity: Vec3(0, 1, 0.1), head: nil)!
        let pitch = asin(d.y) * 180 / .pi
        #expect(near(pitch, SpriteFacing.maxPitchDeg))
        #expect(d.z > 0 && near(d.x, 0))
    }

    @Test func facesHeadWhenStill() {
        // Head straight in front (room -z) at the same height.
        let d = SpriteFacing.direction(position: p, velocity: Vec3(0.01, 0, 0), head: Vec3(1, 1.2, -0.5))
        #expect(d.map { near($0, Vec3(0, 0, -1)) } == true)
        // Head above and in front: tilt up, but not past the limit.
        let up = SpriteFacing.direction(position: p, velocity: .zero, head: Vec3(1, 1.7, 1.5))!
        #expect(near(asin(up.y) * 180 / .pi, 30))
    }

    @Test func verticalMotionFallsBackToHead() {
        let d = SpriteFacing.direction(position: p, velocity: Vec3(0, 0.5, 0), head: Vec3(2, 1.2, 2))
        #expect(d.map { near($0, Vec3(1, 0, 0)) } == true)
    }

    @Test func keepsFacingWithoutCue() {
        #expect(SpriteFacing.direction(position: p, velocity: .zero, head: nil) == nil)
        #expect(SpriteFacing.direction(position: p, velocity: .zero, head: Vec3(1, 2, 2)) == nil) // directly above
    }

    @Test func localOrientationPointsFaceAxis() {
        // The body's face is local +z. Initial facing (room -z) is local +z: no rotation.
        let q0 = SpriteFacing.localOrientation(facing: SpriteFacing.initial)
        #expect(near(q0.act(SIMD3<Float>(0, 0, 1)), SIMD3<Float>(0, 0, 1)))
        // Any direction: the rotated face axis equals roomToLocal(direction), up stays up-ish (no roll).
        for d in [Vec3(1, 0, 0), Vec3(-1, 0, 0), Vec3(0, 0, 1), Vec3(0.6, 0.3, -0.7), Vec3(-0.2, -0.4, 0.8)] {
            let n = (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
            let u = Vec3(d.x / n, d.y / n, d.z / n)
            let q = SpriteFacing.localOrientation(facing: u)
            #expect(near(q.act(SIMD3<Float>(0, 0, 1)), RoomFrame.roomToLocal(u)))
            #expect(abs(q.act(SIMD3<Float>(1, 0, 0)).y) < 1e-5) // the eyes stay level
        }
        // Room +x (to the right) is local +x.
        #expect(near(SpriteFacing.localOrientation(facing: Vec3(1, 0, 0)).act(SIMD3<Float>(0, 0, 1)), SIMD3<Float>(1, 0, 0)))
    }
}
