// The one place where room coordinates meet RealityKit/ARKit world coordinates.
//
// Room coordinates (docs/protocol.md) are LEFT-handed: origin at the box's
// front-left-floor corner, x right, y up, z = depth away from the front, metres.
// RealityKit is right-handed with -z forward. We keep a right-handed "room-local"
// frame whose origin is the room origin and whose axes are (x, y, -z_room), so
//   room (x, y, z)        -> local (x, y, -z)
//   room quat (x, y, z, w) -> local quat (-x, -y, z, w)
// and the room-local frame sits in the world by a rigid transform (an upright
// yaw rotation plus a translation). Everything else in the app calls into here.

import Foundation
import simd

public struct RoomFrame: Codable, Hashable, Sendable {
    /// World position of the room origin (front-left-floor corner).
    public var origin: SIMD3<Float>
    /// Rotation of the room-local frame about world +y (right-handed, radians).
    public var yaw: Float
    /// Room size as measured at calibration time.
    public var size: RoomSize

    public init(origin: SIMD3<Float>, yaw: Float, size: RoomSize) {
        self.origin = origin; self.yaw = yaw; self.size = size
    }

    public var rotation: simd_quatf { simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)) }

    /// World-from-room-local transform (for the root entity of all room content).
    public var transform: simd_float4x4 {
        var m = simd_float4x4(rotation)
        m.columns.3 = SIMD4<Float>(origin, 1)
        return m
    }

    /// World direction of room +x (right).
    public var rightAxis: SIMD3<Float> { rotation.act(SIMD3<Float>(1, 0, 0)) }
    /// World direction of room +z (depth, into the room).
    public var depthAxis: SIMD3<Float> { rotation.act(SIMD3<Float>(0, 0, -1)) }

    // MARK: room <-> local (handedness flip only)

    public static func roomToLocal(_ p: Vec3) -> SIMD3<Float> {
        SIMD3<Float>(Float(p.x), Float(p.y), Float(-p.z))
    }

    public static func localToRoom(_ p: SIMD3<Float>) -> Vec3 {
        Vec3(Double(p.x), Double(p.y), Double(-p.z))
    }

    public static func roomQuatToLocal(_ q: Quat) -> simd_quatf {
        let r = simd_quatf(ix: Float(-q.x), iy: Float(-q.y), iz: Float(q.z), r: Float(q.w))
        let l = simd_length(r.vector)
        return l > 1e-6 ? simd_quatf(vector: r.vector / l) : simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0))
    }

    public static func localQuatToRoom(_ q: simd_quatf) -> Quat {
        Quat(x: Double(-q.imag.x), y: Double(-q.imag.y), z: Double(q.imag.z), w: Double(q.real))
    }

    // MARK: room <-> world

    public func roomToWorld(_ p: Vec3) -> SIMD3<Float> {
        origin + rotation.act(Self.roomToLocal(p))
    }

    public func worldToRoom(_ w: SIMD3<Float>) -> Vec3 {
        Self.localToRoom(rotation.inverse.act(w - origin))
    }

    public func roomDirectionToWorld(_ d: Vec3) -> SIMD3<Float> {
        rotation.act(Self.roomToLocal(d))
    }

    public func worldDirectionToRoom(_ d: SIMD3<Float>) -> Vec3 {
        Self.localToRoom(rotation.inverse.act(d))
    }

    public func roomQuatToWorld(_ q: Quat) -> simd_quatf {
        rotation * Self.roomQuatToLocal(q)
    }

    // MARK: construction

    /// Rebuild a frame from a world transform (e.g. a WorldAnchor's), keeping only its
    /// translation and its yaw about +y.
    public init?(transform m: simd_float4x4, size: RoomSize) {
        let depth = -SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        guard let yaw = Self.yaw(facing: depth) else { return nil }
        self.init(origin: SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z), yaw: yaw, size: size)
    }

    /// Yaw that makes room +z (depth) point along `forward` projected on the floor.
    /// Returns nil when `forward` is (nearly) vertical.
    public static func yaw(facing forward: SIMD3<Float>) -> Float? {
        let flat = SIMD2<Float>(forward.x, forward.z)
        guard simd_length(flat) > 0.1 else { return nil }
        // rotation.act((0,0,-1)) = (-sin yaw, 0, -cos yaw) must equal the flat forward.
        return atan2(-flat.x, -flat.y)
    }

    /// The uncalibrated default: a 4 x 2.5 x 4 m room with the user (at `userPosition`,
    /// looking along `forward`) standing at the middle of its front edge, on the floor y = userPosition.y.
    public static func defaultFrame(userPosition: SIMD3<Float> = .zero,
                                    forward: SIMD3<Float> = SIMD3<Float>(0, 0, -1),
                                    size: RoomSize = .default) -> RoomFrame {
        let yaw = Self.yaw(facing: forward) ?? 0
        let rot = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        let right = rot.act(SIMD3<Float>(1, 0, 0))
        let origin = userPosition - right * Float(size.width / 2)
        return RoomFrame(origin: origin, yaw: yaw, size: size)
    }
}

// MARK: - Calibration

public enum CalibrationError: Error, Equatable, Sendable, CustomStringConvertible {
    case headLooksVertical
    case tooSmall(RoomSize)

    public var description: String {
        switch self {
        case .headLooksVertical:
            return "Look straight into the room (not up or down) when you pinch the first corner."
        case .tooSmall(let s):
            return String(format: "Room too small (%.2f x %.2f x %.2f m). Every side must be at least 0.3 m: pinch the back-right-TOP corner, further away, to the right and above the first one.",
                          s.width, s.height, s.depth)
        }
    }
}

public enum Calibration {
    public static let minimumSide = 0.3

    /// - Parameters:
    ///   - frontLeftFloor: world position of the first pinch.
    ///   - backRightTop: world position of the second pinch.
    ///   - headForward: head forward direction (world) at the first pinch.
    public static func frame(frontLeftFloor a: SIMD3<Float>, backRightTop b: SIMD3<Float>,
                             headForward: SIMD3<Float>) -> Result<RoomFrame, CalibrationError> {
        guard let yaw = RoomFrame.yaw(facing: headForward) else { return .failure(.headLooksVertical) }
        let size = measure(frontLeftFloor: a, backRightTop: b, yaw: yaw)
        guard size.width >= minimumSide, size.height >= minimumSide, size.depth >= minimumSide else {
            return .failure(.tooSmall(size))
        }
        return .success(RoomFrame(origin: a, yaw: yaw, size: size))
    }

    /// The diagonal a->b expressed in the frame yawed by `yaw` (may be negative / small).
    public static func measure(frontLeftFloor a: SIMD3<Float>, backRightTop b: SIMD3<Float>, yaw: Float) -> RoomSize {
        let probe = RoomFrame(origin: a, yaw: yaw, size: .default)
        let d = probe.worldToRoom(b)
        return RoomSize(width: d.x, height: d.y, depth: d.z)
    }
}

// MARK: - Room box geometry (mirrors shared/coords.ts)

public enum RoomGeometry {
    public static func clamp(_ p: Vec3, to room: RoomSize) -> Vec3 {
        Vec3(min(max(p.x, 0), room.width), min(max(p.y, 0), room.height), min(max(p.z, 0), room.depth))
    }

    public static func isInside(_ p: Vec3, _ room: RoomSize) -> Bool {
        p.x >= 0 && p.x <= room.width && p.y >= 0 && p.y <= room.height && p.z >= 0 && p.z <= room.depth
    }

    /// Port of `rayBoxHit`: inside -> where the ray leaves the box; outside -> where it enters; nil on a miss.
    public static func rayBoxHit(origin: Vec3, direction: Vec3, room: RoomSize) -> Vec3? {
        let len = (direction.x * direction.x + direction.y * direction.y + direction.z * direction.z).squareRoot()
        let d = len > 0 ? Vec3(direction.x / len, direction.y / len, direction.z / len) : Vec3(0, 0, 1)
        let o = [origin.x, origin.y, origin.z]
        let v = [d.x, d.y, d.z]
        let hi = [room.width, room.height, room.depth]
        var tNear = -Double.infinity
        var tFar = Double.infinity
        for i in 0..<3 {
            if abs(v[i]) < 1e-12 {
                if o[i] < 0 || o[i] > hi[i] { return nil }
                continue
            }
            var t1 = (0 - o[i]) / v[i]
            var t2 = (hi[i] - o[i]) / v[i]
            if t1 > t2 { swap(&t1, &t2) }
            tNear = max(tNear, t1)
            tFar = min(tFar, t2)
            if tNear > tFar { return nil }
        }
        if tFar < 0 { return nil }
        let t = tNear >= 0 ? tNear : tFar
        return clamp(Vec3(origin.x + d.x * t, origin.y + d.y * t, origin.z + d.z * t), to: room)
    }
}

public extension Vec3 {
    var simd: SIMD3<Double> { SIMD3(x, y, z) }
    init(_ s: SIMD3<Double>) { self.init(s.x, s.y, s.z) }
    func distance(to o: Vec3) -> Double { simd_distance(simd, o.simd) }
}
