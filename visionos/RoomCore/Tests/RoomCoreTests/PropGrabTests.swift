import Foundation
import simd
import Testing
@testable import RoomCore

@Suite struct PropGrabTests {
    private func hand(pinch p: SIMD3<Double>, gap: Double, palm: SIMD3<Double>? = nil, tips: [SIMD3<Double>]? = nil, curl: Double = 1.9) -> PropHand {
        PropHand(pinchGap: gap, pinch: p, indexTip: tips?.first ?? p, palm: palm ?? p + SIMD3(0, 0, -0.08),
                 otherTips: Array((tips ?? [p, p, p, p]).dropFirst()), curl: curl)
    }
    private func state(_ props: [Prop] = [], dice: [DiceSet] = []) -> RoomState {
        var s = RoomState()
        s.props = props
        s.dice = dice
        return s
    }
    private let ball = Prop(id: "prop-1", ball: .soccer, at: Vec3(1, 1, 1))

    @Test func pinchOnTheSurfaceGrabsAndLettingGoReleases() {
        var g = PropGrabber(side: "right")
        var s = state([ball])
        let p = SIMD3<Double>(1, 1.13, 1) // 2 cm above the top
        let r1 = g.update(hand(pinch: p, gap: 0.05), state: s, now: 0)
        #expect(r1.isEmpty)
        #expect(g.hover(hand(pinch: p, gap: 0.05), state: s)?.id == "prop-1")
        let r2 = g.update(hand(pinch: p, gap: 0.01), state: s, now: 0.05)
        #expect(r2 == [.grab("prop-1")])
        s.props[0].held = "right"
        let r3 = g.update(hand(pinch: p, gap: 0.02), state: s, now: 0.1)
        #expect(r3.isEmpty) // still pinched (hysteresis)
        let r4 = g.update(hand(pinch: p, gap: 0.05), state: s, now: 0.5)
        #expect(r4 == [.release])
    }

    @Test func pinchAwayFromPropsIsLeftToOtherGestures() {
        var g = PropGrabber(side: "left")
        let s = state([ball])
        let r5 = g.update(hand(pinch: SIMD3(1, 1.3, 1), gap: 0.01), state: s, now: 0)
        #expect(r5.isEmpty)
        #expect(g.phase == .otherPinch)
        // Dragging the pinched hand onto the ball does not grab it.
        let r6 = g.update(hand(pinch: SIMD3(1, 1.12, 1), gap: 0.01), state: s, now: 0.1)
        #expect(r6.isEmpty)
        let r7 = g.update(hand(pinch: SIMD3(1, 1.12, 1), gap: 0.05), state: s, now: 0.2)
        #expect(r7.isEmpty)
        #expect(g.phase == .idle)
    }

    @Test func nearestPropWinsAndCalibrationDisablesGrabs() {
        let tennis = Prop(id: "prop-2", ball: .tennis, at: Vec3(1, 1.17, 1))
        var g = PropGrabber(side: "right")
        let s = state([ball, tennis])
        let p = SIMD3<Double>(1, 1.2, 1) // inside the tennis ball's reach, 9 cm over the soccer ball
        let r8 = g.update(hand(pinch: p, gap: 0.01), state: s, now: 0, enabled: true)
        #expect(r8 == [.grab("prop-2")])
        var c = PropGrabber(side: "right")
        let r9 = c.update(hand(pinch: p, gap: 0.01), state: s, now: 0, enabled: false)
        #expect(r9.isEmpty)
    }

    @Test func refusedOrStolenGrabEndsWithoutRelease() {
        var g = PropGrabber(side: "right")
        var s = state([ball])
        let p = SIMD3<Double>(1, 1.12, 1)
        let r10 = g.update(hand(pinch: p, gap: 0.01), state: s, now: 0)
        #expect(r10 == [.grab("prop-1")])
        // Never shows up in this hand: given up after the timeout, no release sent.
        let r11 = g.update(hand(pinch: p, gap: 0.01), state: s, now: 1)
        #expect(r11.isEmpty)
        #expect(g.phase == .spent)
        let r12 = g.update(hand(pinch: p, gap: 0.05), state: s, now: 1.1)
        #expect(r12.isEmpty)
        // Confirmed, then the other hand takes it.
        let r13 = g.update(hand(pinch: p, gap: 0.01), state: s, now: 2)
        #expect(r13 == [.grab("prop-1")])
        s.props[0].held = "right"
        _ = g.update(hand(pinch: p, gap: 0.01), state: s, now: 2.05)
        s.props[0].held = "left"
        let r14 = g.update(hand(pinch: p, gap: 0.01), state: s, now: 2.1)
        #expect(r14.isEmpty)
        #expect(g.heldID == nil)
    }

    @Test func graspHoldsABigBallAndOpeningTheHandLetsGo() {
        var g = PropGrabber(side: "right")
        var s = state([ball])
        let c = SIMD3<Double>(1, 1, 1)
        let palm = c + SIMD3(0.13, 0, 0)
        let onBall = [c + SIMD3(0.09, 0.07, 0), c + SIMD3(0.08, 0.06, 0.04), c + SIMD3(0.09, 0.05, -0.04), c + SIMD3(0.1, 0.03, 0)]
        // Flat hand on the ball: a push, not a grab.
        let r15 = g.update(hand(pinch: c + SIMD3(0.2, 0.1, 0), gap: 0.06, palm: palm, tips: onBall, curl: 1.9), state: s, now: 0)
        #expect(r15.isEmpty)
        let grip = hand(pinch: c + SIMD3(0.2, 0.1, 0), gap: 0.06, palm: palm, tips: onBall, curl: 1.55)
        let r16 = g.update(grip, state: s, now: 0.05)
        #expect(r16 == [.grab("prop-1")])
        s.props[0].held = "right"
        let r17 = g.update(grip, state: s, now: 0.1)
        #expect(r17.isEmpty)
        let r18 = g.update(hand(pinch: c + SIMD3(0.2, 0.1, 0), gap: 0.06, palm: palm, tips: onBall, curl: 1.85), state: s, now: 0.4)
        #expect(r18 == [.release])
        // A tennis ball is too small to grasp.
        var t = PropGrabber(side: "right")
        let small = state([Prop(id: "prop-3", ball: .tennis, at: Vec3(1, 1, 1))])
        let near = [c + SIMD3(0.03, 0.02, 0), c + SIMD3(0.03, 0, 0.02), c + SIMD3(0.04, 0, 0)]
        let r19 = t.update(hand(pinch: c + SIMD3(0.2, 0, 0), gap: 0.06, palm: c + SIMD3(0.05, 0, 0), tips: near, curl: 1.4), state: small, now: 0)
        #expect(r19.isEmpty)
    }

    @Test func diceIdsFollowTheConvention() {
        let base = DicePose(x: 1, y: 0.75, z: 1)
        let cupY = 0.75 + DiceSpec.trayThickness
        var set = DiceSet(id: "dice-1", base: base, dice: [Die(id: "dice-1.d1"), Die(id: "dice-1.d2")], covered: true)
        // Covered: the knob takes the cup (lift to reveal), the side takes the whole set.
        var g = PropGrabber(side: "right")
        let r20 = g.update(hand(pinch: SIMD3(1, cupY + 0.1, 1), gap: 0.01), state: state(dice: [set]), now: 0)
        #expect(r20 == [.grab("dice-1.cup")])
        var h = PropGrabber(side: "right")
        let r21 = h.update(hand(pinch: SIMD3(1.055, cupY + 0.02, 1), gap: 0.01), state: state(dice: [set]), now: 0)
        #expect(r21 == [.grab("dice-1")])
        // Open: a die by itself, or the cup set aside.
        set.covered = false
        set.cup = DiceCup(id: "dice-1.cup", pose: DicePose(x: 1.2, y: 0.75, z: 1))
        set.dice = [Die(id: "dice-1.d1", pose: DicePose(x: 1, y: 0.75 + 0.012 + 0.008, z: 1), value: 3)]
        var d = PropGrabber(side: "right")
        let r22 = d.update(hand(pinch: SIMD3(1, 0.79, 1), gap: 0.01), state: state(dice: [set]), now: 0)
        #expect(r22 == [.grab("dice-1.d1")])
        var e = PropGrabber(side: "right")
        let r23 = e.update(hand(pinch: SIMD3(1.2, 0.75 + 0.06, 1.05), gap: 0.01), state: state(dice: [set]), now: 0)
        #expect(r23 == [.grab("dice-1.cup")])
        // Busy sets take no grabs.
        set.action = .shake
        var b = PropGrabber(side: "right")
        let r24 = b.update(hand(pinch: SIMD3(1, 0.79, 1), gap: 0.01), state: state(dice: [set]), now: 0)
        #expect(r24.isEmpty)
    }

    @Test func lostTrackingForgetsTheGrab() {
        var g = PropGrabber(side: "right")
        var s = state([ball])
        _ = g.update(hand(pinch: SIMD3(1, 1.12, 1), gap: 0.01), state: s, now: 0)
        s.props[0].held = "right"
        let r25 = g.update(nil, state: s, now: 0.1)
        #expect(r25.isEmpty)
        #expect(g.phase == .idle)
    }
}
