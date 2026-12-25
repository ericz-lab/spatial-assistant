import Foundation
import Testing
@testable import RoomCore

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) < eps }
private func deg(_ d: Double) -> Double { d * .pi / 180 }

@Suite struct TreeSideTests {
    // The live session: the user stood behind (large z) and left of the tree.
    let live = TreeState(id: "tree-1", name: "Tree 1", base: Vec3(3.08, 0, 7.66), height: 1.5)
    let head = Vec3(2.26, 1.6, 9.29)

    func state(head: Vec3?, trees: [TreeState], hands: (left: HandState, right: HandState)? = nil) -> RoomState {
        var s = RoomState(room: RoomSize(width: 6, height: 2.6, depth: 10))
        s.trees = trees
        s.headset = HeadsetState(connected: head != nil, head: head.map { HeadPose(pos: $0, forward: Vec3(0.4, 0, -0.9)) },
                                 hands: hands.map { Hands(left: $0.left, right: $0.right) }, count: head == nil ? 0 : 1)
        return s
    }

    @Test func bearingOfTheLiveCaseIsBackLeft() throws {
        let b = try #require(live.bearing(to: head))
        #expect(Tree.sideWord(b) == "back-left")
        #expect(near(b, Tree.normalizeAngle(atan2(2.26 - 3.08, -(9.29 - 7.66)))))
        let s = state(head: head, trees: [live])
        #expect(live.sideViewTitle(bearing: b, in: s) == "Tree 1, seen from where I stand (I am 1.8 m away, to its back-left)")
    }

    /// The bug: a click on the user's left in this view must land on the user's left and on the near side.
    @Test func clickOnMyLeftLandsOnMyLeftAndNearSide() throws {
        let b = try #require(live.bearing(to: head))
        let tMid = 0.5
        let y = live.y(at: tMid)
        let u = -0.6 * live.radius(at: tMid)  // left of the trunk in the picture
        let spot = try #require(live.spot(sideU: u, y: y, bearing: b))
        #expect(near(spot.t, tMid, 1e-9))
        let p = live.conePoint(angle: spot.angle, t: spot.t)
        // Independently of the view math: the user's forward (head → trunk, flat) and right = (f.z, 0, −f.x).
        let fx = live.base.x - head.x, fz = live.base.z - head.z
        let fl = (fx * fx + fz * fz).squareRoot()
        let f = (x: fx / fl, z: fz / fl)
        let right = (x: f.z, z: -f.x)
        let rel = (x: p.x - head.x, z: p.z - head.z)
        #expect(rel.x * right.x + rel.z * right.z < 0, "on the user's left")
        let axis = Vec3(live.base.x, y, live.base.z)
        #expect(p.distance(to: head) < axis.distance(to: head), "on the near side")
        #expect(Tree.facesViewer(spot.angle, bearing: b))
        // The old Front view mapping put it on the far side for this user.
        let front = try #require(live.spot(frontX: live.base.x - 0.6 * live.radius(at: tMid), y: y))
        #expect(!Tree.facesViewer(front.angle, bearing: b))
        // Round trip: the spot is drawn where it was clicked.
        let v = live.sideView(spot, bearing: b)
        #expect(near(v.u, u, 1e-9) && near(v.y, y, 1e-9) && v.near)
        #expect(Tree.spotWords(spot, bearing: b) == "middle left, my side")
    }

    @Test func oppositeSidesSeeMirroredPictures() throws {
        let t = TreeState(base: Vec3(2, 0, 2), height: 1.5)
        let spot = TreeSpot(angle: deg(30), t: 0.4)
        let fromFront = t.sideView(spot, bearing: 0)
        let fromBack = t.sideView(spot, bearing: .pi)
        #expect(fromFront.near && !fromBack.near)
        #expect(near(fromFront.u, -fromBack.u, 1e-12))
        #expect(fromFront.u > 0)
        // Bearing 0 is the Front view's mapping.
        let a = try #require(t.spot(sideU: 0.2, y: 0.8, bearing: 0))
        let b = try #require(t.spot(frontX: 2.2, y: 0.8))
        #expect(near(a.angle, b.angle) && near(a.t, b.t))
        #expect(t.spot(sideU: 0.6, y: 0.8, bearing: 1) == nil)
        // Points: the trunk's front point seen from the front is near, from the back far.
        let p = t.conePoint(angle: 0, t: 0.2)
        #expect(t.sideView(point: p, bearing: 0).near && !t.sideView(point: p, bearing: .pi).near)
    }

    @Test func hysteresisKeepsThePictureStill() {
        let first = Tree.stableBearing(current: nil, raw: deg(93))!
        #expect(near(first, deg(95), 1e-12))
        #expect(Tree.stableBearing(current: first, raw: deg(103)) == first)
        #expect(Tree.stableBearing(current: first, raw: deg(86)) == first)
        #expect(near(Tree.stableBearing(current: first, raw: deg(107))!, deg(105), 1e-12))
        // Across 0 / 360.
        #expect(Tree.stableBearing(current: deg(355), raw: deg(3)) == deg(355))
        #expect(Tree.stableBearing(current: deg(355), raw: nil) == nil)
    }

    @Test func textsWithAndWithoutHeadset() {
        var t = live
        t.ornaments = [
            TreeOrnament(id: "a", color: .red, angle: deg(200), t: 0.3),
            TreeOrnament(id: "b", light: .warm, angle: deg(220), t: 0.5),
            TreeOrnament(id: "c", light: .red, angle: deg(10), t: 0.5),
        ]
        let b = t.bearing(to: head)!
        #expect(t.sidesText(bearing: b) == "My side: 1 ball, 1 light · far side: 0 balls, 1 light (zoom to Tree 1 to see my side)")
        #expect(t.sidesText(bearing: nil) == t.sidesText)
        #expect(Tree.sideSuffix(deg(200), bearing: b) == " (my side)")
        #expect(Tree.sideSuffix(deg(10), bearing: b) == " (far side from me)")
        #expect(Tree.sideSuffix(deg(10), bearing: nil) == "")
        let off = state(head: nil, trees: [t])
        #expect(t.sideViewTitle(bearing: nil, in: off) == "Tree 1: Headset not connected: showing the side facing the front of the room")
        #expect(Tree.spotWords(TreeSpot(angle: deg(10), t: 0.9), bearing: nil) == "upper, front side")
    }

    @Test func pointingTextNamesTheTreeAndMySide() {
        let pointing = HandState(indexTip: Vec3(2.4, 1.2, 9.0), pointing: true, target: live.conePoint(angle: deg(175), t: 0.8),
                                 targetTree: TreePointing(tree: "tree-1", angle: deg(175), t: 0.8))
        let s = state(head: head, trees: [live], hands: (.untracked, pointing))
        #expect(RoomMath.pointingSpot(pointing, s) == "Tree 1, upper left, my side")
        #expect(RoomMath.pointingHand(s)?.spot == "Tree 1, upper left, my side")
        // A tree that is gone: no tree text.
        let gone = state(head: head, trees: [], hands: (.untracked, pointing))
        #expect(RoomMath.pointingSpot(pointing, gone) == nil)
    }
}
