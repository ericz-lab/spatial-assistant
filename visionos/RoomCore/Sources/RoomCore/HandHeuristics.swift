// Hand-pose heuristics on plain joint positions (any consistent frame, metres),
// so they can be unit-tested without ARKit.

import Foundation
import simd

public struct FingerJoints: Sendable {
    public var knuckle: SIMD3<Float>
    public var tip: SIMD3<Float>
    public init(knuckle: SIMD3<Float>, tip: SIMD3<Float>) { self.knuckle = knuckle; self.tip = tip }
}

public struct HandJoints: Sendable {
    public var wrist: SIMD3<Float>
    public var thumbTip: SIMD3<Float>
    public var index: FingerJoints
    public var middle: FingerJoints
    public var ring: FingerJoints
    public var little: FingerJoints
    /// Middle-finger metacarpal joint (palm centre-ish).
    public var middleMetacarpal: SIMD3<Float>

    public init(wrist: SIMD3<Float>, thumbTip: SIMD3<Float>, index: FingerJoints, middle: FingerJoints,
                ring: FingerJoints, little: FingerJoints, middleMetacarpal: SIMD3<Float>) {
        self.wrist = wrist; self.thumbTip = thumbTip; self.index = index; self.middle = middle
        self.ring = ring; self.little = little; self.middleMetacarpal = middleMetacarpal
    }
}

public enum HandHeuristics {
    /// Ratio |wrist->tip| / |wrist->knuckle|. About 1.8-2.0 for a straight finger, below ~1.2 when curled.
    public static func extension_(_ f: FingerJoints, wrist: SIMD3<Float>) -> Float {
        let k = simd_distance(wrist, f.knuckle)
        guard k > 1e-4 else { return 0 }
        return simd_distance(wrist, f.tip) / k
    }

    public static let extendedRatio: Float = 1.5
    public static let curledRatio: Float = 1.3

    /// Index extended while at least two of middle/ring/little are curled.
    public static func isPointingGesture(_ h: HandJoints) -> Bool {
        guard extension_(h.index, wrist: h.wrist) > extendedRatio else { return false }
        let curled = [h.middle, h.ring, h.little].filter { extension_($0, wrist: h.wrist) < curledRatio }.count
        return curled >= 2
    }

    /// Ray along the index finger, knuckle -> tip, starting at the tip.
    public static func indexRay(_ h: HandJoints) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        let d = h.index.tip - h.index.knuckle
        guard simd_length(d) > 1e-4 else { return nil }
        return (h.index.tip, simd_normalize(d))
    }

    public static func palmCentre(_ h: HandJoints) -> SIMD3<Float> {
        (h.middleMetacarpal + h.middle.knuckle) / 2
    }

    public static func pinchPoint(_ h: HandJoints) -> SIMD3<Float> {
        (h.thumbTip + h.index.tip) / 2
    }
}

/// Edge-triggered thumb-index pinch with hysteresis.
public struct PinchDetector: Sendable {
    public var startDistance: Float = 0.015
    public var releaseDistance: Float = 0.035
    public private(set) var isPinching = false

    public init() {}

    /// Feed one sample; returns true exactly once when a pinch begins.
    public mutating func update(thumbTip: SIMD3<Float>?, indexTip: SIMD3<Float>?) -> Bool {
        guard let t = thumbTip, let i = indexTip else { isPinching = false; return false }
        let d = simd_distance(t, i)
        if isPinching {
            if d > releaseDistance { isPinching = false }
            return false
        }
        if d < startDistance { isPinching = true; return true }
        return false
    }
}
