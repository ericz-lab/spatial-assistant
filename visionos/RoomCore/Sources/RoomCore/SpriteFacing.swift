// Which way the AI sprite's face points. Room coordinates (x right, y up, z into the room).
//
// - Moving faster than `minTravelSpeed` (horizontally): face the direction of travel.
// - Otherwise, with a known head position: face the head.
// - Otherwise: nil, keep the current facing.
//
// Directions are unit vectors with the pitch limited to ±maxPitchDeg so the face never
// points straight up or down. The renderer's body entity has its face on local +z;
// `localOrientation` turns a room direction into the rotation for that body under roomRoot
// (whose children use room-local coords (x, y, -z), see RoomFrame.roomToLocal).

import Foundation
import simd

public enum SpriteFacing {
    /// Horizontal speed (m/s) above which the sprite faces where it is going.
    public static let minTravelSpeed = 0.05
    /// The face tilts up or down at most this much.
    public static let maxPitchDeg = 30.0
    /// The facing the sprite starts with: toward the room's front (room -z, the user's side).
    public static let initial = Vec3(0, 0, -1)

    /// Direction to face, or nil to keep the current one.
    public static func direction(position p: Vec3, velocity v: Vec3, head: Vec3?) -> Vec3? {
        let speed = (v.x * v.x + v.z * v.z).squareRoot()
        if speed > minTravelSpeed {
            // Travel: stay level-ish, follow the horizontal heading plus a limited tilt.
            return limitPitch(v)
        }
        guard let h = head else { return nil }
        let d = Vec3(h.x - p.x, h.y - p.y, h.z - p.z)
        let horiz = (d.x * d.x + d.z * d.z).squareRoot()
        guard horiz > 0.01 else { return nil } // head right above or below: no clear heading
        return limitPitch(d)
    }

    /// Unit vector with the same heading as d and the pitch clamped. nil if d has no horizontal part.
    static func limitPitch(_ d: Vec3) -> Vec3? {
        let horiz = (d.x * d.x + d.z * d.z).squareRoot()
        guard horiz > 1e-9 else { return nil }
        let maxPitch = maxPitchDeg * .pi / 180
        let pitch = RoomMath.clamp(atan2(d.y, horiz), -maxPitch, maxPitch)
        let c = cos(pitch)
        return Vec3(d.x / horiz * c, sin(pitch), d.z / horiz * c)
    }

    /// Rotation (roomRoot-local) that turns the body's face axis, local +z, toward room direction d.
    /// Built from yaw then pitch, so the face never rolls.
    public static func localOrientation(facing d: Vec3) -> simd_quatf {
        let l = RoomFrame.roomToLocal(d)
        let horiz = (l.x * l.x + l.z * l.z).squareRoot()
        let yaw = atan2(l.x, l.z)
        let pitch = -atan2(l.y, horiz) // rotating +z about +x by a positive angle tips it down
        return simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3<Float>(1, 0, 0))
    }
}
