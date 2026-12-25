import Foundation
import Testing
@testable import RoomCore

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) < eps }
private let room = RoomSize.default

@Suite struct CursorPushTests {
    @Test func radiusIsOutsideTheDrawnHalo() {
        #expect(CursorPush.radius >= 0.05)
    }

    @Test func tipOutsideDoesNothing() {
        let c = Vec3(2, 1, 1)
        #expect(CursorPush.push(cursor: c, tip: Vec3(2, 1, 1 - 0.07), room: room) == nil)
        #expect(CursorPush.push(cursor: c, tips: [Vec3(2.1, 1, 1), Vec3(1.9, 1, 1)], room: room) == nil)
    }

    @Test func pushesAlongTipToCentreToExactlyRadius() throws {
        // Finger 2 cm in front of the cursor (smaller z) pushes it deeper.
        let c = Vec3(2, 1, 1)
        let tip = Vec3(2, 1, 0.98)
        let p = try #require(CursorPush.push(cursor: c, tip: tip, room: room))
        #expect(near(p.x, 2) && near(p.y, 1))
        #expect(near(p.z, 0.98 + CursorPush.radius))
        #expect(near(p.distance(to: tip), CursorPush.radius))
    }

    @Test func obliquePushKeepsDirection() throws {
        let c = Vec3(2, 1, 1)
        let tip = Vec3(2 - 0.02, 1 - 0.02, 1)
        let p = try #require(CursorPush.push(cursor: c, tip: tip, room: room))
        #expect(near(p.distance(to: tip), CursorPush.radius))
        #expect(near(p.x - tip.x, p.y - tip.y)) // still along the diagonal
        #expect(near(p.z, 1))
    }

    @Test func movingFingerCarriesTheCursor() {
        // Simulate a finger moving +x at 1 cm per tick, starting just inside the sphere.
        var c = Vec3(2, 1, 1)
        var tip = Vec3(2 - 0.05, 1, 1)
        for _ in 0..<50 {
            if let p = CursorPush.push(cursor: c, tip: tip, room: room) { c = p }
            tip = Vec3(tip.x + 0.01, tip.y, tip.z)
        }
        #expect(c.x > 2.4)
        #expect(near(c.y, 1) && near(c.z, 1))
    }

    @Test func clampedToRoom() throws {
        let c = Vec3(3.99, 1, 1)
        let p = try #require(CursorPush.push(cursor: c, tip: Vec3(3.97, 1, 1), room: room))
        #expect(p.x == 4)
    }

    @Test func tipOnCentreUsesHandMotionOrLeavesIt() throws {
        let c = Vec3(2, 1, 1)
        #expect(CursorPush.push(cursor: c, tip: c, room: room) == nil)
        #expect(CursorPush.push(cursor: c, tip: c, previousTip: c, room: room) == nil)
        let p = try #require(CursorPush.push(cursor: c, tip: c, previousTip: Vec3(2, 1.01, 1), room: room))
        #expect(near(p.y, 1 - CursorPush.radius)) // the hand moved down
    }

    @Test func bothHandsPush() throws {
        let c = Vec3(2, 1, 1)
        let p = try #require(CursorPush.push(cursor: c, tips: [Vec3(3, 1, 1), Vec3(2, 1, 0.97)], room: room))
        #expect(near(p.z, 0.97 + CursorPush.radius))
    }
}

@Suite struct CursorPredictionTests {
    @Test func usesSentPositionWithinWindow() {
        var pr = CursorPrediction()
        let server = Vec3(1, 1, 1)
        #expect(pr.cursor(server: server, now: 10) == server)
        pr.sent(Vec3(2, 2, 2), at: 10)
        #expect(pr.cursor(server: server, now: 10.2) == Vec3(2, 2, 2))
        #expect(pr.cursor(server: server, now: 10.5) == Vec3(2, 2, 2))
        #expect(pr.cursor(server: server, now: 10.51) == server)
        pr.reset()
        #expect(pr.cursor(server: server, now: 10.1) == server)
    }
}
