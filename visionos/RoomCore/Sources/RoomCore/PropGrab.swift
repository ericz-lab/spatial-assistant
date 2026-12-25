// When the headset sends `prop.grab` / `prop.release` (docs/protocol.md "props", "dice"): direct hand
// interaction, no look-and-pinch. A pinch (thumb tip on index tip) that starts within reach of a prop's surface
// grabs the nearest one; letting go of the pinch releases it (the server throws it with the hand's speed). Big
// balls and balloons can also be held with a grasp: the palm on the ball with the fingers curled round it,
// released by opening the hand. A pinch that starts away from every prop belongs to the other gestures (tree,
// tower, chess, calibration) and never turns into a grab, even if the pinched hand then moves onto a prop.
// Room frame, metres. Pure logic, tested in PropGrabTests.

import Foundation
import simd

/// What one tracked hand looks like this tick, in the room frame.
public struct PropHand: Sendable, Equatable {
    /// Thumb tip to index tip.
    public var pinchGap: Double
    /// Halfway between the thumb tip and the index tip.
    public var pinch: SIMD3<Double>
    public var indexTip: SIMD3<Double>
    public var palm: SIMD3<Double>
    /// Tips of the middle, ring and little fingers.
    public var otherTips: [SIMD3<Double>]
    /// Mean extension ratio (|wrist→tip| / |wrist→knuckle|, HandHeuristics.extension_) of the index, middle, ring
    /// and little fingers: about 1.9 for a flat hand, below ~1.6 when the fingers curl round a ball.
    public var curl: Double

    public init(pinchGap: Double, pinch: SIMD3<Double>, indexTip: SIMD3<Double>, palm: SIMD3<Double>,
                otherTips: [SIMD3<Double>], curl: Double) {
        self.pinchGap = pinchGap; self.pinch = pinch; self.indexTip = indexTip; self.palm = palm
        self.otherTips = otherTips; self.curl = curl
    }

    /// From tracked joints (any frame) and the conversion to the room frame.
    public init(_ h: HandJoints, toRoom: (SIMD3<Float>) -> Vec3) {
        func r(_ p: SIMD3<Float>) -> SIMD3<Double> { toRoom(p).simd }
        pinchGap = Double(simd_distance(h.thumbTip, h.index.tip))
        pinch = r(HandHeuristics.pinchPoint(h))
        indexTip = r(h.index.tip)
        palm = r(HandHeuristics.palmCentre(h))
        otherTips = [r(h.middle.tip), r(h.ring.tip), r(h.little.tip)]
        let fingers = [h.index, h.middle, h.ring, h.little]
        curl = Double(fingers.map { HandHeuristics.extension_($0, wrist: h.wrist) }.reduce(0, +) / 4)
    }
}

/// Something a hand could take hold of now.
public struct GrabCandidate: Sendable, Equatable {
    /// The id for `prop.grab` (`prop-…`, `<set>`, `<set>.cup` or a die's id).
    public var id: String
    /// The prop or dice set it belongs to (for drawing the highlight).
    public var owner: String
    /// Distance from the probe point to its surface (≤ 0 inside).
    public var distance: Double
    /// Centre and radius, for big round things that can be grasped (nil otherwise).
    public var ball: (c: SIMD3<Double>, r: Double)?

    public static func == (a: GrabCandidate, b: GrabCandidate) -> Bool {
        a.id == b.id && a.owner == b.owner && a.distance == b.distance && a.ball?.c == b.ball?.c && a.ball?.r == b.ball?.r
    }
}

public enum PropGrabRules {
    /// The server refuses a grab when the index tip is further than this from the surface (server/props.ts GRAB_REACH).
    public static let serverReach = 0.12
    /// A pinch counts as "on" a prop when the pinch point is this close to its surface (fingers can sink into a
    /// ball a little: the server's hand spheres push it, the tracking is noisy).
    public static let pinchReach = 0.045
    /// Dice and the cup are small: a bit tighter, so the nearest part wins clearly.
    public static let smallReach = 0.03
    /// Pinch hysteresis (same as PinchDetector): starts below, ends above.
    public static let pinchStart = 0.015
    public static let pinchEnd = 0.035
    /// Grasp: only round things at least this big (soccer ball, basketball, beach ball, balloons).
    public static let graspMinRadius = 0.09
    /// The palm centre within this of the surface …
    public static let graspPalm = 0.05
    /// … at least two fingertips within this of the surface …
    public static let graspTip = 0.035
    /// … and the fingers curled (mean extension ratio below this). The hand opens past `graspOpen`.
    public static let graspCurl = 1.68
    public static let graspOpen = 1.8
    /// After a release (or a refused grab) the hand must wait this long before a new grasp.
    public static let cooldown = 0.45
    /// A grab the server has not confirmed within this time counts as refused.
    public static let confirmTimeout = 0.7

    /// Distance from p to a closed dice set (tray plus cup, a capsule up the tray's axis; shared/props.ts distanceToSet).
    public static func distanceToSet(_ base: DicePose, _ p: Vec3) -> Double {
        let axis = DiceSpec.rotate(base.q, Vec3(0, 1, 0))
        return DiceSet.distanceToSegment(p, base.position, axis, DiceSpec.trayThickness + DiceSpec.knobCenter) - DiceSpec.trayRadius
    }

    /// Everything within `reach` of the probe point p (plus `smallReach` for dice parts), nearest first.
    public static func candidates(at p: SIMD3<Double>, state: RoomState, reach: Double = pinchReach) -> [GrabCandidate] {
        let v = Vec3(p)
        var out: [GrabCandidate] = []
        for prop in state.props {
            let r = Props.radius(prop)
            let d = simd_distance(p, prop.position.simd) - r
            guard d <= reach else { continue }
            out.append(GrabCandidate(id: prop.id, owner: prop.id, distance: d,
                                     ball: r >= graspMinRadius ? (prop.position.simd, r) : nil))
        }
        for set in state.dice where set.isIdle {
            if set.covered {
                let d = distanceToSet(set.base, v)
                guard d <= smallReach else { continue }
                out.append(GrabCandidate(id: set.grabID(at: v), owner: set.id, distance: d, ball: nil))
            } else {
                let dc = DiceSet.distanceToCup(set.cup.pose, v)
                if dc <= smallReach { out.append(GrabCandidate(id: set.cup.id, owner: set.id, distance: dc, ball: nil)) }
                for die in set.dice {
                    guard let dp = die.pose else { continue }
                    let dd = simd_distance(p, dp.position.simd) - DiceSpec.dieSize / 2
                    if dd <= smallReach { out.append(GrabCandidate(id: die.id, owner: set.id, distance: dd, ball: nil)) }
                }
            }
        }
        return out.sorted { $0.distance < $1.distance }
    }

    /// The hand holding the thing with this grab id, from the snapshot.
    public static func holder(of id: String, in state: RoomState) -> String? {
        if let p = state.prop(id: id) { return p.held }
        for s in state.dice {
            if id == s.id { return s.held }
            if id == s.cup.id { return s.cup.held }
            if let d = s.dice.first(where: { $0.id == id }) { return d.held }
        }
        return nil
    }

    /// Whether the thing with this grab id still exists.
    public static func exists(_ id: String, in state: RoomState) -> Bool {
        if state.prop(id: id) != nil { return true }
        return state.dice.contains { id == $0.id || id == $0.cup.id || $0.dice.contains { $0.id == id } }
    }

    /// A grasp of this candidate by the hand: palm on the surface, two fingertips on it, fingers curled.
    public static func isGrasping(_ h: PropHand, _ c: GrabCandidate, curlLimit: Double = graspCurl) -> Bool {
        guard let b = c.ball else { return false }
        guard simd_distance(h.palm, b.c) - b.r <= graspPalm, h.curl < curlLimit else { return false }
        let tips = ([h.indexTip] + h.otherTips).filter { simd_distance($0, b.c) - b.r <= graspTip }
        return tips.count >= 2
    }
}

/// Per-hand state machine deciding the grab and release messages.
public struct PropGrabber: Sendable {
    public enum Mode: Sendable, Equatable { case pinch, grasp }
    public enum Phase: Sendable, Equatable {
        /// Hand open, nothing held.
        case idle
        /// A pinch that did not start on a prop (another gesture's): ignored until it ends.
        case otherPinch
        /// We sent `prop.grab` for this id at time `since`; `confirmed` once a snapshot showed it in this hand.
        case holding(id: String, mode: Mode, since: Double, confirmed: Bool)
        /// The grab ended (refused, taken by the other hand, auto-released): wait for the pinch to open.
        case spent
    }
    public enum Action: Sendable, Equatable { case grab(String), release }

    public let side: String
    public private(set) var phase: Phase = .idle
    private var pinching = false
    private var cooldownUntil = -Double.infinity

    public init(side: String) { self.side = side }

    public var heldID: String? { if case .holding(let id, _, _, _) = phase { return id } else { return nil } }

    /// What this hand would take if it pinched (or grasped) now, for the highlight.
    public func hover(_ h: PropHand?, state: RoomState) -> GrabCandidate? {
        guard let h, phase == .idle else { return nil }
        if let c = PropGrabRules.candidates(at: h.pinch, state: state).first { return c }
        return PropGrabRules.candidates(at: h.palm, state: state, reach: PropGrabRules.graspPalm).first { $0.ball != nil }
    }

    /// Feed one tick. `h` nil: the hand is not tracked. `enabled` false (calibrating): nothing new starts.
    public mutating func update(_ h: PropHand?, state: RoomState, now: Double, enabled: Bool = true) -> [Action] {
        guard let h else {
            // The server lets go by itself when the hand is lost.
            if case .holding = phase { cooldownUntil = now + PropGrabRules.cooldown }
            phase = .idle; pinching = false
            return []
        }
        let wasPinching = pinching
        pinching = wasPinching ? h.pinchGap <= PropGrabRules.pinchEnd : h.pinchGap < PropGrabRules.pinchStart
        let pinchBegan = pinching && !wasPinching

        switch phase {
        case .holding(let id, let mode, let since, var confirmed):
            let holder = PropGrabRules.holder(of: id, in: state)
            if holder == side && !confirmed { confirmed = true; phase = .holding(id: id, mode: mode, since: since, confirmed: true) }
            let lost = !PropGrabRules.exists(id, in: state) || (confirmed && holder != side)
                || (!confirmed && now - since > PropGrabRules.confirmTimeout)
            if lost {
                cooldownUntil = now + PropGrabRules.cooldown
                phase = mode == .pinch && pinching ? .spent : .idle
                return []
            }
            let letGo = mode == .pinch ? !pinching : h.curl > PropGrabRules.graspOpen
            if letGo {
                cooldownUntil = now + PropGrabRules.cooldown
                phase = .idle
                return [.release]
            }
            return []
        case .otherPinch, .spent:
            if !pinching { phase = .idle }
            return []
        case .idle:
            guard enabled else {
                if pinchBegan { phase = .otherPinch }
                return []
            }
            if pinchBegan {
                // Not something the other hand already holds tight: taking over from the other hand is allowed.
                if let c = PropGrabRules.candidates(at: h.pinch, state: state).first {
                    phase = .holding(id: c.id, mode: .pinch, since: now, confirmed: false)
                    return [.grab(c.id)]
                }
                phase = .otherPinch
                return []
            }
            guard !pinching, now >= cooldownUntil else { return [] }
            for c in PropGrabRules.candidates(at: h.palm, state: state, reach: PropGrabRules.graspPalm) where c.ball != nil {
                guard PropGrabRules.holder(of: c.id, in: state) == nil, PropGrabRules.isGrasping(h, c) else { continue }
                phase = .holding(id: c.id, mode: .grasp, since: now, confirmed: false)
                return [.grab(c.id)]
            }
            return []
        }
    }
}
