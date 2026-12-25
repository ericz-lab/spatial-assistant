// Pushing the cursor with a fingertip, as if it were a small ball.
//
// The cursor is a sphere of `radius` around its centre. A fingertip inside the
// sphere pushes the centre away along tip → centre until it sits exactly
// `radius` from the tip, so a finger moving through the cursor carries it along
// instead of snapping it onto the tip. The result is clamped into the room.
//
// The headset sends the pushed position as `cursor.set`, but the server's echo
// arrives a round trip later. `CursorPrediction` keeps the position last sent
// and uses it for a short while instead of the (stale) `state.cursor`, so a
// moving finger does not slip out of a sphere that is drawn where it used to be.

import Foundation

public enum CursorPush {
    /// The cursor is drawn as a 3 cm core with a 5 cm halo; pushing starts just outside the halo.
    public static let radius = 0.06

    /// Pushes `cursor` out of every fingertip sphere it overlaps, in order.
    /// `previousTips` (same order, may be shorter or hold nils) gives the hand's motion
    /// for the degenerate case of a tip exactly on the centre; without it that tip is skipped.
    /// Returns nil when no tip touches the cursor.
    public static func push(cursor: Vec3, tips: [Vec3], previousTips: [Vec3?] = [], room: RoomSize,
                            radius: Double = radius) -> Vec3? {
        var c = cursor
        var moved = false
        for (i, tip) in tips.enumerated() {
            let prev = i < previousTips.count ? previousTips[i] : nil
            if let next = push(cursor: c, tip: tip, previousTip: prev, room: room, radius: radius) {
                c = next
                moved = true
            }
        }
        return moved ? c : nil
    }

    /// One fingertip. Nil when the tip is outside the sphere (or on the centre with no motion to go by).
    public static func push(cursor: Vec3, tip: Vec3, previousTip: Vec3? = nil, room: RoomSize,
                            radius: Double = radius) -> Vec3? {
        let away = Vec3(cursor.x - tip.x, cursor.y - tip.y, cursor.z - tip.z)
        let d = length(away)
        guard d < radius else { return nil }
        var dir: Vec3
        if d > 1e-9 {
            dir = Vec3(away.x / d, away.y / d, away.z / d)
        } else {
            guard let p = previousTip else { return nil }
            let m = Vec3(tip.x - p.x, tip.y - p.y, tip.z - p.z)
            let ml = length(m)
            guard ml > 1e-9 else { return nil }
            dir = Vec3(m.x / ml, m.y / ml, m.z / ml)
        }
        let out = Vec3(tip.x + dir.x * radius, tip.y + dir.y * radius, tip.z + dir.z * radius)
        return RoomGeometry.clamp(out, to: room)
    }

    static func length(_ v: Vec3) -> Double { (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot() }
}

/// Where the cursor is "now" from the headset's point of view: the position it last
/// sent, while that is recent, otherwise the server's.
public struct CursorPrediction: Sendable {
    /// How long a sent position wins over the server's snapshot.
    public static let window: TimeInterval = 0.5

    public private(set) var lastSent: Vec3?
    public private(set) var lastSentAt: TimeInterval = -.infinity
    public var window: TimeInterval

    public init(window: TimeInterval = CursorPrediction.window) { self.window = window }

    public mutating func sent(_ p: Vec3, at t: TimeInterval) {
        lastSent = p
        lastSentAt = t
    }

    public mutating func reset() {
        lastSent = nil
        lastSentAt = -.infinity
    }

    public func cursor(server: Vec3, now: TimeInterval) -> Vec3 {
        if let p = lastSent, now - lastSentAt <= window, now >= lastSentAt { return p }
        return server
    }
}
