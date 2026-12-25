// Client-side motion helpers for the props (balls, balloons, dice): smoothing the server's bursty ≤ 30 Hz
// snapshots by drawing about one snapshot behind and interpolating, detecting impacts for sounds, and the
// hanging string of a balloon (a light verlet rope). Room frame, metres, seconds. No rendering here.

import Foundation
import simd

// MARK: - Snapshot interpolation

/// One received pose of a prop (arrival time on the client's clock).
public struct PoseSample: Sendable, Equatable {
    public var t: Double
    public var p: SIMD3<Double>
    public var q: Quat
    public init(t: Double, p: SIMD3<Double>, q: Quat) { self.t = t; self.p = p; self.q = q }
}

/// Buffers the last few snapshots of one moving thing and gives the pose to draw now: about one snapshot
/// interval behind the newest, interpolated (position linearly, rotation by slerp). Jumps that no real throw
/// makes (a teleport, a reset) snap instead of sliding.
public struct PoseTrack: Sendable {
    public private(set) var samples: [PoseSample] = []
    /// Running estimate of the time between snapshots while the thing moves.
    public private(set) var interval: Double = 1.0 / 30
    /// A jump of more than this far …
    public static let teleportDistance = 0.6
    /// … at more than this speed snaps.
    public static let teleportSpeed = 14.0
    /// Snapshots further apart than this were at rest in between: the older one is moved up to one nominal interval
    /// before the new one, so the motion starts at once instead of creeping over the gap.
    public static let restGap = 0.25
    public static let nominal = 1.0 / 30

    public init() {}

    /// How far behind the newest snapshot it draws.
    public var delay: Double { min(0.09, max(0.02, interval * 1.3)) }

    /// Adds a snapshot; returns true when it was a teleport (the track now holds only it).
    @discardableResult
    public mutating func push(_ s: PoseSample) -> Bool {
        guard let last = samples.last else { samples = [s]; return false }
        if s.p == last.p && s.q == last.q { return false } // unchanged (another part of the state moved)
        let dt = s.t - last.t
        let d = simd_distance(s.p, last.p)
        if d > Self.teleportDistance && d / max(dt, Self.nominal) > Self.teleportSpeed {
            samples = [s]
            return true
        }
        if dt > Self.restGap {
            // At rest until now: start the motion one interval ago.
            var prev = last
            prev.t = s.t - Self.nominal
            samples = [prev, s]
            return false
        }
        if dt > 0.004 { interval += (min(0.12, max(1.0 / 90, dt)) - interval) * 0.15 }
        samples.append(s)
        if samples.count > 6 { samples.removeFirst(samples.count - 6) }
        return false
    }

    /// Forget everything and start from this pose.
    public mutating func reset(_ s: PoseSample) { samples = [s] }

    /// The pose to draw at time `now`.
    public func sample(at now: Double) -> (p: SIMD3<Double>, q: Quat)? {
        guard let last = samples.last else { return nil }
        let rt = now - delay
        if rt >= last.t || samples.count == 1 { return (last.p, last.q) }
        guard let first = samples.first, rt > first.t else { return (samples[0].p, samples[0].q) }
        for i in stride(from: samples.count - 1, to: 0, by: -1) {
            let a = samples[i - 1], b = samples[i]
            if rt >= a.t {
                let span = b.t - a.t
                let k = span > 1e-6 ? (rt - a.t) / span : 1
                return (a.p + (b.p - a.p) * k, PropMath.slerp(a.q, b.q, k))
            }
        }
        return (samples[0].p, samples[0].q)
    }
}

// MARK: - Impacts (for sounds)

/// Finds bounces in a stream of snapshot positions: a sudden change of velocity that neither free flight (gravity)
/// nor resting / rolling on something explains. A bounce usually falls between two snapshots, so the change is
/// measured across two intervals and reported one snapshot late, at its peak (about when the drawing, one
/// snapshot behind, shows the hit). Feed every snapshot of one thing; returns the impact speed (m/s).
public struct ImpactDetector: Sendable {
    /// Smallest velocity change counted as a hit.
    public var threshold: Double
    /// Gravity of its free flight (balloons: 0, they float).
    public var gravity: Double
    /// No two hits closer than this.
    public var minGap: Double
    private var last: (t: Double, p: SIMD3<Double>)?
    private var velocities: [(v: SIMD3<Double>, dt: Double)] = []
    private var pending: Double?
    private var lastHit = -Double.infinity

    public init(threshold: Double = 0.6, gravity: Double = 9.81, minGap: Double = 0.08) {
        self.threshold = threshold; self.gravity = gravity; self.minGap = minGap
    }

    public mutating func reset() { last = nil; velocities = []; pending = nil }

    public mutating func push(t: Double, p: SIMD3<Double>) -> Double? {
        defer { last = (t, p) }
        guard let l = last else { return nil }
        let raw = t - l.t
        if raw > PoseTrack.restGap {
            // It was at rest (no snapshots): the first move starts from zero speed.
            velocities = [(.zero, PoseTrack.nominal)]
            pending = nil
            return nil
        }
        // Snapshots come ~30 Hz but arrive in bursts: never trust a gap shorter than the server's step.
        let dt = max(raw, PoseTrack.nominal)
        velocities.append(((p - l.p) / dt, dt))
        if velocities.count > 3 { velocities.removeFirst() }
        guard velocities.count == 3 else { return nil }
        let v0 = velocities[0].v, v = velocities[2].v
        let span = velocities[1].dt + velocities[2].dt
        let change = v - v0
        let dv = min(simd_length(change - SIMD3<Double>(0, -gravity * span, 0)), simd_length(change))
        if let peak = pending, dv < peak {
            pending = nil
            guard t - lastHit >= minGap else { return nil }
            lastHit = t
            return peak
        }
        if dv >= threshold && simd_length(v0) > threshold * 0.5 { pending = dv } else { pending = nil }
        return nil
    }
}

// MARK: - Balloon string

/// The string hanging from a balloon's knot: a few verlet particles with fixed segment lengths, gravity and air
/// damping, the top pinned to the knot. It trails behind when the balloon moves and hangs straight at rest. It
/// stays above the floor and out of table tops.
public struct BalloonRope: Sendable {
    public private(set) var points: [SIMD3<Double>]
    private var previous: [SIMD3<Double>]
    public let segment: Double
    /// Seconds without noticeable motion; the caller can skip updates once it is settled.
    public private(set) var stillFor: Double = 0

    public init(knot: SIMD3<Double>, length: Double, segments: Int = 10) {
        let n = max(2, segments)
        segment = length / Double(n)
        points = (0...n).map { knot - SIMD3<Double>(0, Double($0) * length / Double(n), 0) }
        previous = points
    }

    public var length: Double { segment * Double(points.count - 1) }
    public var isSettled: Bool { stillFor > 0.6 }

    /// Advance by dt with the knot now at `knot`. `floorY` and `boxes` (room-frame boxes: centre and half size)
    /// keep the string out of the floor and furniture.
    public mutating func step(knot: SIMD3<Double>, dt: Double, floorY: Double = 0,
                              boxes: [(c: SIMD3<Double>, half: SIMD3<Double>)] = []) {
        let h = min(max(dt, 0), 1.0 / 30)
        guard h > 0 else { return }
        let g = SIMD3<Double>(0, -9.81, 0)
        let damping = 0.035
        var moved = simd_distance(points[0], knot)
        points[0] = knot
        previous[0] = knot
        for i in 1..<points.count {
            let p = points[i]
            let v = (p - previous[i]) * (1 - damping)
            previous[i] = p
            points[i] = p + v + g * h * h
        }
        for _ in 0..<12 {
            points[0] = knot
            for i in 0..<(points.count - 1) {
                let a = points[i], b = points[i + 1]
                let d = b - a
                let l = simd_length(d)
                guard l > 1e-9 else { continue }
                let corr = d * ((l - segment) / l)
                if i == 0 { points[i + 1] -= corr } else { points[i] += corr * 0.5; points[i + 1] -= corr * 0.5 }
            }
            for i in 1..<points.count { points[i] = Self.collide(points[i], floorY: floorY, boxes: boxes) }
        }
        for i in 1..<points.count { moved = max(moved, simd_distance(points[i], previous[i])) }
        stillFor = moved < 0.0004 ? stillFor + h : 0
    }

    static func collide(_ p: SIMD3<Double>, floorY: Double, boxes: [(c: SIMD3<Double>, half: SIMD3<Double>)]) -> SIMD3<Double> {
        var q = p
        let skin = 0.002
        if q.y < floorY + skin { q.y = floorY + skin }
        for b in boxes {
            let d = q - b.c
            let lim = b.half + SIMD3<Double>(repeating: skin)
            guard abs(d.x) < lim.x, abs(d.y) < lim.y, abs(d.z) < lim.z else { continue }
            // Out by the nearest of the top and the sides (a string never ends up under furniture).
            let top = lim.y - d.y
            let px = lim.x - abs(d.x), pz = lim.z - abs(d.z)
            if top <= px && top <= pz { q.y = b.c.y + lim.y }
            else if px <= pz { q.x = b.c.x + (d.x >= 0 ? lim.x : -lim.x) }
            else { q.z = b.c.z + (d.z >= 0 ? lim.z : -lim.z) }
        }
        return q
    }
}

// MARK: - Small maths

public enum PropMath {
    public static func slerp(_ a: Quat, _ b0: Quat, _ t: Double) -> Quat {
        var b = b0
        var d = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
        if d < 0 { b = Quat(x: -b.x, y: -b.y, z: -b.z, w: -b.w); d = -d }
        let k0: Double, k1: Double
        if d > 0.9995 {
            k0 = 1 - t; k1 = t
        } else {
            let th = acos(min(1, d))
            let s = sin(th)
            k0 = sin((1 - t) * th) / s; k1 = sin(t * th) / s
        }
        let r = Quat(x: a.x * k0 + b.x * k1, y: a.y * k0 + b.y * k1, z: a.z * k0 + b.z * k1, w: a.w * k0 + b.w * k1)
        let l = (r.x * r.x + r.y * r.y + r.z * r.z + r.w * r.w).squareRoot()
        return l > 1e-9 ? Quat(x: r.x / l, y: r.y / l, z: r.z / l, w: r.w / l) : .identity
    }

    /// How far below a balloon's centre its string starts (the bottom of the knot as drawn).
    public static func stringDrop(_ shape: BalloonShape) -> Double {
        shape == .heart ? Props.balloonHeart.height / 2 + 0.016 : Props.balloonRadius * 1.12 + 0.014
    }

    /// The knot of a balloon (bottom, local −y) in the room frame.
    public static func balloonKnot(center: SIMD3<Double>, q: Quat, shape: BalloonShape) -> SIMD3<Double> {
        let down = stringDrop(shape)
        let v = DiceSpec.rotate(q, Vec3(0, -down, 0))
        return center + SIMD3<Double>(v.x, v.y, v.z)
    }
}
