import Foundation
import simd
import Testing
@testable import RoomCore

@Suite struct PropMotionTests {
    @Test func interpolatesAboutOneSnapshotBehind() {
        var t = PoseTrack()
        for i in 0..<10 { t.push(PoseSample(t: Double(i) / 30, p: SIMD3(Double(i) * 0.1, 1, 0), q: .identity)) }
        let now = 9.0 / 30
        let s = t.sample(at: now)!
        // Drawn behind the newest (x = 0.9) but not further than ~3 snapshots.
        #expect(s.p.x < 0.9 && s.p.x > 0.6)
        // Moves smoothly between two snapshots.
        let a = t.sample(at: now + 0.005)!.p.x, b = t.sample(at: now + 0.01)!.p.x
        #expect(b > a)
    }

    @Test func burstyArrivalsStillInterpolate() {
        var t = PoseTrack()
        var time = 0.0
        for i in 0..<20 {
            time += i % 3 == 0 ? 0.08 : 0.005 // two quick, one late
            t.push(PoseSample(t: time, p: SIMD3(Double(i) * 0.05, 0, 0), q: .identity))
        }
        var last = -1.0
        for k in 0..<20 {
            let x = t.sample(at: time + Double(k) * 0.005)!.p.x
            #expect(x >= last - 1e-12)
            last = x
        }
    }

    @Test func teleportsSnap() {
        var t = PoseTrack()
        t.push(PoseSample(t: 0, p: SIMD3(0, 0, 0), q: .identity))
        t.push(PoseSample(t: 0.033, p: SIMD3(0.05, 0, 0), q: .identity))
        let r1 = t.push(PoseSample(t: 0.066, p: SIMD3(2, 0, 0), q: .identity))
        #expect(r1)
        #expect(t.sample(at: 0.07)!.p.x == 2)
        // A fast real throw (8 m/s) does not snap.
        let fast = t.push(PoseSample(t: 0.1, p: SIMD3(2.27, 0, 0), q: .identity))
        #expect(!fast)
    }

    @Test func motionAfterRestStartsAtOnce() {
        var t = PoseTrack()
        t.push(PoseSample(t: 0, p: SIMD3(0, 0, 0), q: .identity))
        t.push(PoseSample(t: 5, p: SIMD3(0.1, 0, 0), q: .identity))
        // Not creeping from x = 0 over five seconds.
        #expect(t.sample(at: 5 + t.delay)!.p.x > 0.09)
    }

    @Test func slerpGoesTheShortWay() {
        let a = Quat.identity
        let b = Quat(x: 0, y: -sin(0.25), z: 0, w: -cos(0.25)) // same as +0.5 rad about y, other sign
        let m = PropMath.slerp(a, b, 0.5)
        #expect(abs(m.y - sin(0.125)) < 1e-9)
    }

    @Test func impactsAreTheBouncesNotTheFall() {
        var d = ImpactDetector()
        var y = 1.5, vy = 0.0, hits: [Double] = []
        let dt = 1.0 / 30
        for i in 0..<120 {
            vy -= 9.81 * dt
            y += vy * dt
            if y < 0.11 { y = 0.11; vy = -vy * 0.8 }
            if let h = d.push(t: Double(i) * dt, p: SIMD3(0, y, 0)) { hits.append(h) }
        }
        #expect(hits.count >= 3)
        #expect(hits[0] > 4) // ~5 m/s hit from 1.4 m
        #expect(hits.sorted(by: >) == hits) // each bounce softer
    }

    @Test func rollingAndRestingMakeNoSound() {
        var d = ImpactDetector()
        for i in 0..<60 {
            let r2 = d.push(t: Double(i) / 30, p: SIMD3(Double(i) * 0.03, 0.11, 0))
            #expect(r2 == nil)
        }
        var r = ImpactDetector()
        for i in 0..<60 { let h = r.push(t: Double(i) / 30, p: SIMD3(1, 0.11, 1)); #expect(h == nil) }
    }

    @Test func ropeHangsStraightAtRestAndKeepsItsLength() {
        var r = BalloonRope(knot: SIMD3(1, 2, 1), length: 1.2)
        // Swing it: move the knot sideways, then hold still.
        for i in 0..<30 { r.step(knot: SIMD3(1 + Double(i) * 0.01, 2, 1), dt: 1.0 / 60) }
        for _ in 0..<1200 { r.step(knot: SIMD3(1.3, 2, 1), dt: 1.0 / 60) }
        let end = r.points.last!
        #expect(abs(end.x - 1.3) < 0.01 && abs(end.z - 1) < 0.01)
        #expect(abs(end.y - (2 - 1.2)) < 0.02)
        #expect(r.isSettled)
    }

    @Test func ropeTrailsAMovingBalloon() {
        var r = BalloonRope(knot: SIMD3(1, 2, 1), length: 1.2)
        for i in 0..<20 { r.step(knot: SIMD3(1 + Double(i) * 0.02, 2, 1), dt: 1.0 / 60) }
        // The bottom lags behind the knot moving +x.
        #expect(r.points.last!.x < r.points[0].x - 0.05)
    }

    @Test func ropeLiesOnTheFloorAndTables() {
        var r = BalloonRope(knot: SIMD3(1, 0.4, 1), length: 1.2)
        for _ in 0..<600 { r.step(knot: SIMD3(1, 0.4, 1), dt: 1.0 / 60) }
        #expect(r.points.allSatisfy { $0.y >= 0 })
        // A balloon sinking onto a table: its string piles up on the top.
        var t = BalloonRope(knot: SIMD3(1, 2.2, 1), length: 1.2)
        let table = (c: SIMD3<Double>(1, 0.375, 1), half: SIMD3<Double>(0.5, 0.375, 0.5))
        for i in 0..<600 { t.step(knot: SIMD3(1, max(1.2, 2.2 - Double(i) * 0.01), 1), dt: 1.0 / 60, boxes: [table]) }
        #expect(t.points.allSatisfy { $0.y >= 0.749 })
    }

    @Test func knotIsUnderTheBalloon() {
        let k = PropMath.balloonKnot(center: SIMD3(1, 2, 1), q: .identity, shape: .round)
        #expect(k.y < 2 - Props.balloonRadius && abs(k.x - 1) < 1e-9)
    }
}
