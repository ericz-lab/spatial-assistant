// Builds the `headset.pose` payload from world-space tracking data.
// Semantics follow docs/protocol.md: `target` is where the finger ray lands — the nearest
// table or seat box it enters (`targetLandmark` names it), else where it hits the room box
// (leaving it if the tip is inside, entering it if outside) — and `pointing` is true only
// while the pointing gesture is held AND the ray hits the box.

import Foundation
import simd

public enum PoseBuilder {
    public static func head(frame: RoomFrame, deviceTransform m: simd_float4x4) -> HeadPose {
        let pos = SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z)
        let fwdWorld = -SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        var f = frame.worldDirectionToRoom(simd_length(fwdWorld) > 0 ? simd_normalize(fwdWorld) : SIMD3(0, 0, -1))
        let l = (f.x * f.x + f.y * f.y + f.z * f.z).squareRoot()
        if l > 0 { f = Vec3(f.x / l, f.y / l, f.z / l) }
        return HeadPose(pos: frame.worldToRoom(pos), forward: f)
    }

    /// `joints` in world space; nil = hand not tracked.
    /// `landmarks`: the state's landmarks; the ray stops at the first table or seat it enters.
    public static func hand(frame: RoomFrame, room: RoomSize, landmarks: [Landmark] = [], joints: HandJoints?) -> HandState {
        guard let h = joints else { return .untracked }
        let tip = frame.worldToRoom(h.index.tip)
        let palm = frame.worldToRoom(HandHeuristics.palmCentre(h))
        var hit: (target: Vec3, landmark: Landmark?)?
        if HandHeuristics.isPointingGesture(h), let ray = HandHeuristics.indexRay(h) {
            hit = RoomMath.pointingHit(origin: frame.worldToRoom(ray.origin),
                                       direction: frame.worldDirectionToRoom(ray.direction), room, landmarks)
        }
        return HandState(indexTip: round(tip), pointing: hit != nil, target: hit.map { round($0.target) },
                         palm: round(palm), targetLandmark: hit?.landmark?.id)
    }

    /// Millimetre rounding keeps the JSON small and lets identical poses dedupe.
    public static func round(_ v: Vec3) -> Vec3 {
        Vec3((v.x * 1000).rounded() / 1000, (v.y * 1000).rounded() / 1000, (v.z * 1000).rounded() / 1000)
    }

    public static func round(_ h: HeadPose) -> HeadPose {
        HeadPose(pos: round(h.pos), forward: round(h.forward))
    }
}
