import Foundation
import simd
import Testing
@testable import RoomCore

@Suite struct Room3DLayoutTests {
    /// A long room, 6.24 × 2.70 × 9.38 m, in SceneKit coordinates (z negated).
    let lo = SIMD3<Double>(0, 0, -9.38)
    let hi = SIMD3<Double>(6.24, 2.7, 0)

    func corners() -> [SIMD3<Double>] {
        (0..<8).map { i in SIMD3(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z) }
    }

    @Test(arguments: [(0.0, 18.0), (28.0, 38.0), (0.0, 89.9), (-40.0, 25.0), (180.0, 30.0)])
    func everyCornerIsInsideTheFrame(_ view: (Double, Double)) {
        for aspect in [0.6, 1.0, 1.6, 2.4] {
            let dir = CameraFit.direction(azimuth: view.0, elevation: view.1)
            let up = view.1 > 89 ? SIMD3<Double>(0, 0, -1) : SIMD3<Double>(0, 1, 0)
            let p = CameraFit.fit(lo: lo, hi: hi, fromTarget: dir, worldUp: up, vfovDegrees: 45, aspect: aspect, margin: 0.08)
            let b = CameraFit.basis(forward: p.target - p.eye, worldUp: up)
            var edge = 0.0
            var lx = 1.0, hx = 0.0, ly = 1.0, hy = 0.0
            for c in corners() {
                let s = CameraFit.project(c, eye: p.eye, basis: b, vfovDegrees: 45, aspect: aspect)
                #expect(s.depth > 0)
                #expect(s.x >= 0.039 && s.x <= 0.961 && s.y >= 0.039 && s.y <= 0.961)
                edge = max(edge, abs(s.x - 0.5), abs(s.y - 0.5))
                lx = min(lx, s.x); hx = max(hx, s.x); ly = min(ly, s.y); hy = max(hy, s.y)
            }
            // Tight: some corner touches the margin (0.5 × 0.92 = 0.46 from the centre)…
            #expect(abs(edge - 0.46) < 1e-3)
            // …and the box's picture is centred (no empty band on one side only).
            #expect(abs((lx + hx) / 2 - 0.5) < 0.01 && abs((ly + hy) / 2 - 0.5) < 0.01, "\(view) \(aspect): \(lx) \(hx) \(ly) \(hy)")
        }
    }

    @Test func fromAboveTheFrontWallIsAtTheBottom() {
        let p = CameraFit.fit(lo: lo, hi: hi, fromTarget: SIMD3(0, 1, 0), worldUp: SIMD3(0, 0, -1), aspect: 1.6)
        let b = CameraFit.basis(forward: p.target - p.eye, worldUp: SIMD3(0, 0, -1))
        let front = CameraFit.project(SIMD3(3.12, 0, 0), eye: p.eye, basis: b, vfovDegrees: 45, aspect: 1.6)
        let back = CameraFit.project(SIMD3(3.12, 0, -9.38), eye: p.eye, basis: b, vfovDegrees: 45, aspect: 1.6)
        #expect(front.y < back.y)
        let left = CameraFit.project(SIMD3(0, 0, -5), eye: p.eye, basis: b, vfovDegrees: 45, aspect: 1.6)
        #expect(left.x < 0.5)
    }

    @Test func overlappingLabelsGoByPriorityThenOrder() {
        let items = [
            LabelLayout.Item(x: 0, y: 0, width: 100, height: 20, priority: 10), // Front: hidden by Sofa
            LabelLayout.Item(x: 50, y: 10, width: 80, height: 20, priority: 50), // Sofa
            LabelLayout.Item(x: 60, y: 15, width: 80, height: 20, priority: 50), // Table: same priority, later: hidden
            LabelLayout.Item(x: 300, y: 0, width: 50, height: 20, priority: 0), // far away: shown
            LabelLayout.Item(x: 200, y: 25, width: 60, height: 20, priority: 100), // Cursor: shown first
        ]
        #expect(LabelLayout.visible(items) == [false, true, false, true, true])
        #expect(LabelLayout.visible(Array(items.prefix(2))) == [false, true])
        #expect(LabelLayout.visible([items[0], items[3]]) == [true, true])
        // Padding: 1 point apart counts as touching with the default 2-point pad.
        let a = LabelLayout.Item(x: 0, y: 0, width: 10, height: 10, priority: 1)
        let b = LabelLayout.Item(x: 11, y: 0, width: 10, height: 10, priority: 0)
        #expect(LabelLayout.visible([a, b]) == [true, false])
        #expect(LabelLayout.visible([a, b], pad: 0) == [true, true])
    }
}
