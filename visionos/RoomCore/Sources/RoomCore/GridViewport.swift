// The Mac app's 2D grid: which part of the room plane is on screen, and the
// mapping between screen points and room metres.
//
// Both views use a plane with a horizontal axis `a` and a vertical axis `b`
// that grows upward on screen:
//   Front view (one depth layer, seen from the front): a = x, b = y.
//   Top view (seen from above, far wall at the top):   a = x, b = z.
// Screen points have their origin at the top-left, y down (SwiftUI / flipped NSView).

import Foundation

public enum GridMode: String, CaseIterable, Sendable, Codable {
    case front = "Front"
    case top = "Top"
}

public struct PlanePoint: Hashable, Sendable {
    public var a: Double
    public var b: Double
    public init(_ a: Double, _ b: Double) { self.a = a; self.b = b }
}

public struct PlaneRect: Hashable, Sendable {
    public var minA: Double, minB: Double, maxA: Double, maxB: Double
    public init(minA: Double, minB: Double, maxA: Double, maxB: Double) {
        self.minA = min(minA, maxA); self.maxA = max(minA, maxA)
        self.minB = min(minB, maxB); self.maxB = max(minB, maxB)
    }
    public var width: Double { maxA - minA }
    public var height: Double { maxB - minB }
    public var center: PlanePoint { PlanePoint((minA + maxA) / 2, (minB + maxB) / 2) }

    /// Grown by `margin` metres on every side, and to at least `minSize` on each axis.
    public func padded(_ margin: Double, minSize: Double = 0) -> PlaneRect {
        let c = center
        let w = max(width + 2 * margin, minSize), h = max(height + 2 * margin, minSize)
        return PlaneRect(minA: c.a - w / 2, minB: c.b - h / 2, maxA: c.a + w / 2, maxB: c.b + h / 2)
    }

    public func contains(_ p: PlanePoint) -> Bool { p.a >= minA && p.a <= maxA && p.b >= minB && p.b <= maxB }
}

public extension GridMode {
    /// The whole room as a plane rectangle in this view.
    func roomRect(_ room: RoomSize) -> PlaneRect {
        switch self {
        case .front: PlaneRect(minA: 0, minB: 0, maxA: room.width, maxB: room.height)
        case .top: PlaneRect(minA: 0, minB: 0, maxA: room.width, maxB: room.depth)
        }
    }

    func plane(_ p: Vec3) -> PlanePoint {
        switch self {
        case .front: PlanePoint(p.x, p.y)
        case .top: PlanePoint(p.x, p.z)
        }
    }

    /// The room point a click at `p` means. Front: z is the current layer's centre.
    /// Top: y is kept from `keep` (the cursor's height). Clamped into the room.
    func roomPoint(_ p: PlanePoint, layerZ: Double, keepY: Double, _ room: RoomSize) -> Vec3 {
        switch self {
        case .front: RoomMath.clampToRoom(Vec3(p.a, p.b, layerZ), room)
        case .top: RoomMath.clampToRoom(Vec3(p.a, keepY, p.b), room)
        }
    }

    /// A landmark's rectangle in this view (Front: its x-y face, Top: its x-z footprint).
    func rect(of lm: Landmark) -> PlaneRect {
        switch self {
        case .front: PlaneRect(minA: lm.x - lm.w / 2, minB: lm.y - lm.h / 2, maxA: lm.x + lm.w / 2, maxB: lm.y + lm.h / 2)
        case .top: PlaneRect(minA: lm.x - lm.w / 2, minB: lm.z - lm.d / 2, maxA: lm.x + lm.w / 2, maxB: lm.z + lm.d / 2)
        }
    }
}

public struct GridViewport: Hashable, Sendable {
    /// Screen size in points.
    public var width: Double
    public var height: Double
    /// The plane rectangle that is fitted (aspect kept, centred) into the screen.
    public var visible: PlaneRect

    public init(width: Double, height: Double, visible: PlaneRect) {
        self.width = max(width, 1); self.height = max(height, 1); self.visible = visible
    }

    /// Points per metre.
    public var scale: Double {
        min(width / max(visible.width, 1e-6), height / max(visible.height, 1e-6))
    }

    private var offset: (x: Double, y: Double) {
        let k = scale
        return ((width - visible.width * k) / 2, (height - visible.height * k) / 2)
    }

    public func toScreen(_ p: PlanePoint) -> (x: Double, y: Double) {
        let k = scale, o = offset
        return (o.x + (p.a - visible.minA) * k, o.y + (visible.maxB - p.b) * k)
    }

    public func toPlane(x: Double, y: Double) -> PlanePoint {
        let k = scale, o = offset
        return PlanePoint(visible.minA + (x - o.x) / k, visible.maxB - (y - o.y) / k)
    }

    /// Zoom by `factor` (> 1 zooms in) keeping the plane point under (x, y) fixed.
    public func zoomed(by factor: Double, aboutX x: Double, y: Double, minSize: Double = 0.1, maxSize: Double = 200) -> PlaneRect {
        let f = max(factor, 1e-3)
        let p = toPlane(x: x, y: y)
        var w = visible.width / f, h = visible.height / f
        let s = min(max(max(w, h), minSize), maxSize) / max(w, h)
        w *= s; h *= s
        let ta = (p.a - visible.minA) / visible.width, tb = (p.b - visible.minB) / visible.height
        let minA = p.a - ta * w, minB = p.b - tb * h
        return PlaneRect(minA: minA, minB: minB, maxA: minA + w, maxB: minB + h)
    }

    /// Move the view by a screen drag of (dx, dy) points (content follows the pointer).
    public func panned(dx: Double, dy: Double) -> PlaneRect {
        let k = scale
        let da = -dx / k, db = dy / k
        return PlaneRect(minA: visible.minA + da, minB: visible.minB + db, maxA: visible.maxA + da, maxB: visible.maxB + db)
    }
}
