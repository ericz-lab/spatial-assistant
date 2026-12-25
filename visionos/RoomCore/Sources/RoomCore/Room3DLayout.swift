// The console's 3D view, the parts that are only geometry (Preview3DView draws them with SceneKit):
// - CameraFit: where a perspective camera must stand, looking along a given direction, so a box fills the view
//   (every corner inside the frame, with a margin), for any room proportions and window shape.
// - LabelLayout: which name labels to show when they overlap on screen: a fixed order of importance, the more
//   important label wins, deterministic.
// Coordinates here are SceneKit's (right-handed, y up): room (x, y, z) is (x, y, −z).

import Foundation
import simd

public enum CameraFit {
    public struct Placement: Equatable, Sendable {
        public var eye: SIMD3<Double>
        public var target: SIMD3<Double>
        public var up: SIMD3<Double>
    }

    /// Camera orientation for looking along `forward` with `worldUp` as up (falls back when they are parallel).
    public static func basis(forward f: SIMD3<Double>, worldUp: SIMD3<Double>) -> (right: SIMD3<Double>, up: SIMD3<Double>, forward: SIMD3<Double>) {
        let fw = simd_normalize(f)
        var r = simd_cross(fw, worldUp)
        if simd_length(r) < 1e-6 { r = simd_cross(fw, SIMD3(0, 0, -1)) }
        if simd_length(r) < 1e-6 { r = SIMD3(1, 0, 0) }
        r = simd_normalize(r)
        return (r, simd_cross(r, fw), fw)
    }

    /// The camera looking at the box's centre from direction `fromTarget` (target → eye), at the distance where
    /// every corner of the box [lo, hi] is inside the frame: vertical field of view `vfovDegrees`, width / height
    /// `aspect`, and `margin` (0.1 = keep a tenth of the frame's half-size free at the edges).
    public static func fit(lo: SIMD3<Double>, hi: SIMD3<Double>, fromTarget dir: SIMD3<Double>, worldUp: SIMD3<Double> = SIMD3(0, 1, 0),
                           vfovDegrees: Double = 45, aspect: Double, margin: Double = 0.08) -> Placement {
        let b = basis(forward: -dir, worldUp: worldUp)
        let tanV = tan(vfovDegrees * .pi / 360) * (1 - margin)
        let tanH = tan(vfovDegrees * .pi / 360) * max(aspect, 0.1) * (1 - margin)
        let corners = (0..<8).map { i in SIMD3(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z) }
        // Near corners look bigger than far ones, so a box centred on the target is not centred on screen:
        // fit the distance, then slide the target sideways to centre the box's picture, a few times.
        var target = (lo + hi) / 2
        func distance() -> Double {
            var d = 0.1
            for c in corners {
                let rel = c - target
                let x = simd_dot(rel, b.right), y = simd_dot(rel, b.up), z = simd_dot(rel, b.forward)
                // Depth of the corner seen from an eye at target − forward·d is d + z.
                d = max(d, abs(x) / tanH - z, abs(y) / tanV - z, 0.3 - z)
            }
            return d
        }
        for _ in 0..<60 {
            let d = distance()
            var minX = Double.infinity, maxX = -Double.infinity, minY = Double.infinity, maxY = -Double.infinity
            for c in corners {
                let rel = c - (target - b.forward * d)
                let z = simd_dot(rel, b.forward)
                let x = simd_dot(rel, b.right) / z, y = simd_dot(rel, b.up) / z
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
            // Slide by the picture's off-centre amount, measured at the target's depth.
            // (damped: corners at other depths move by other amounts, a full step can overshoot).
            let sx: Double = (minX + maxX) / 2 * d * 0.6, sy: Double = (minY + maxY) / 2 * d * 0.6
            target += b.right * sx + b.up * sy
        }
        let d = distance()
        return Placement(eye: target - b.forward * d, target: target, up: b.up)
    }

    /// Where a point lands on screen for a camera at `eye` with orientation `basis`: (x, y) in 0…1 from the
    /// bottom left, and its depth in front of the camera (≤ 0: behind it).
    public static func project(_ p: SIMD3<Double>, eye: SIMD3<Double>, basis: (right: SIMD3<Double>, up: SIMD3<Double>, forward: SIMD3<Double>),
                               vfovDegrees: Double, aspect: Double) -> (x: Double, y: Double, depth: Double) {
        let rel = p - eye
        let depth = simd_dot(rel, basis.forward)
        guard depth > 1e-9 else { return (0, 0, depth) }
        let t = tan(vfovDegrees * .pi / 360)
        let x = simd_dot(rel, basis.right) / (depth * t * aspect)
        let y = simd_dot(rel, basis.up) / (depth * t)
        return ((x + 1) / 2, (y + 1) / 2, depth)
    }

    /// Direction (target → eye) for a view from `azimuth` degrees to the right of straight in front (room front,
    /// SceneKit +z) and `elevation` degrees above the horizon.
    public static func direction(azimuth: Double, elevation: Double) -> SIMD3<Double> {
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        return SIMD3(sin(a) * cos(e), sin(e), cos(a) * cos(e))
    }
}

public enum LabelLayout {
    /// A label's rectangle on screen (points, any origin) and how important it is.
    public struct Item: Equatable, Sendable {
        public var x: Double, y: Double, width: Double, height: Double
        public var priority: Int
        public init(x: Double, y: Double, width: Double, height: Double, priority: Int) {
            self.x = x; self.y = y; self.width = width; self.height = height; self.priority = priority
        }
        func overlaps(_ o: Item, pad: Double) -> Bool {
            x < o.x + o.width + pad && o.x < x + width + pad && y < o.y + o.height + pad && o.y < y + height + pad
        }
    }

    /// Which labels to show: by priority (higher first; equal ones in the given order), each one shown unless it
    /// overlaps (with `pad` points around it) one already shown. Returns one flag per item, in the given order.
    public static func visible(_ items: [Item], pad: Double = 2) -> [Bool] {
        let order = items.indices.sorted { items[$0].priority != items[$1].priority ? items[$0].priority > items[$1].priority : $0 < $1 }
        var shown: [Item] = []
        var out = [Bool](repeating: false, count: items.count)
        for i in order where !shown.contains(where: { $0.overlaps(items[i], pad: pad) }) {
            out[i] = true
            shown.append(items[i])
        }
        return out
    }
}
