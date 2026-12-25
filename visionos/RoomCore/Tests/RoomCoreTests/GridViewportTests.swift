import Foundation
import Testing
@testable import RoomCore

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) < eps }

@Suite struct GridViewportTests {
    let room = RoomSize.default

    @Test func fitsWholeRoomKeepingAspect() {
        // 4 x 2.5 m room in an 800 x 800 view: 200 pt/m, letterboxed vertically.
        let vp = GridViewport(width: 800, height: 800, visible: GridMode.front.roomRect(room))
        #expect(near(vp.scale, 200))
        let tl = vp.toScreen(PlanePoint(0, 2.5))
        #expect(near(tl.x, 0) && near(tl.y, 150))
        let br = vp.toScreen(PlanePoint(4, 0))
        #expect(near(br.x, 800) && near(br.y, 650))
        let p = vp.toPlane(x: 400, y: 400)
        #expect(near(p.a, 2) && near(p.b, 1.25))
    }

    @Test func topViewHasFarWallAtTop() {
        let vp = GridViewport(width: 400, height: 400, visible: GridMode.top.roomRect(room))
        #expect(near(vp.toScreen(PlanePoint(0, 4)).y, 0))
        #expect(near(vp.toScreen(PlanePoint(0, 0)).y, 400))
        let click = vp.toPlane(x: 100, y: 300)
        let p = GridMode.top.roomPoint(click, layerZ: 0, keepY: 0.92, room)
        #expect(near(p.x, 1) && near(p.z, 1) && near(p.y, 0.92))
    }

    @Test func frontClickUsesLayerDepth() {
        let p = GridMode.front.roomPoint(PlanePoint(1, 9), layerZ: 1.0625, keepY: 0, room)
        #expect(p == Vec3(1, 2.5, 1.0625))
    }

    @Test func zoomKeepsPointUnderPointer() {
        let vp = GridViewport(width: 800, height: 500, visible: GridMode.front.roomRect(room))
        let before = vp.toPlane(x: 200, y: 100)
        let z = GridViewport(width: 800, height: 500, visible: vp.zoomed(by: 2, aboutX: 200, y: 100))
        let after = z.toPlane(x: 200, y: 100)
        #expect(near(before.a, after.a, 1e-6) && near(before.b, after.b, 1e-6))
        #expect(near(z.scale, vp.scale * 2, 1e-6))
    }

    @Test func panFollowsPointer() {
        let vp = GridViewport(width: 800, height: 500, visible: GridMode.front.roomRect(room))
        let moved = GridViewport(width: 800, height: 500, visible: vp.panned(dx: 200, dy: 0))
        // What was under x = 0 is now under x = 200.
        #expect(near(moved.toScreen(vp.toPlane(x: 0, y: 250)).x, 200, 1e-6))
    }

    @Test func landmarkRects() {
        let lm = Landmark(id: "a", name: "Island", x: 1.6, y: 0.45, z: 2.5625, w: 1.2, h: 0.9, d: 0.8)
        #expect(GridMode.front.rect(of: lm) == PlaneRect(minA: 1.0, minB: 0, maxA: 2.2, maxB: 0.9))
        let top = GridMode.top.rect(of: lm)
        #expect(near(top.minB, 2.1625) && near(top.maxB, 2.9625))
        let padded = PlaneRect(minA: 0, minB: 0, maxA: 0.1, maxB: 0.1).padded(0.05, minSize: 0.5)
        #expect(near(padded.width, 0.5) && near(padded.center.a, 0.05))
    }
}
