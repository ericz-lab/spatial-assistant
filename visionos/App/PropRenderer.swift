// Balls, balloons and dice sets from `state.props` / `state.dice`, drawn about one snapshot behind the newest and
// interpolated (RoomCore PoseTrack), with soft contact shadows, balloon strings that swing (BalloonRope), a warm
// glow on what a hand could take hold of now, spatial sounds, and the direct-hand grab / release (RoomCore
// PropGrabber): pinch on a prop, or grasp a big ball, to hold it; let go to throw it. The server simulates all
// of it; nothing here moves a prop except to draw a held one at the hand a little ahead of the snapshots.
//
// Lives in the room-local frame (room (x, y, z) → (x, y, −z); room quat (x, y, z, w) → (−x, −y, z, w)).

import RealityKit
import RoomCore
import UIKit

@MainActor
final class PropRenderer {
    let root = Entity()
    private let send: (ClientMessage) -> Void
    private let sound = PropSound()
    private let label: ModelEntity
    private var labelText = ""
    private var flashUntil: TimeInterval = 0

    /// Language of the refusal label (`state.language`); set by RoomRenderer before each update.
    var language: PromptLanguage = .zh
    /// The tracked hands right now (world space), for drawing a held prop at the hand; set by AppModel.
    var handJointsNow: () -> (left: HandJoints?, right: HandJoints?) = { (nil, nil) }
    /// World → room; set by RoomRenderer from the current RoomFrame.
    var worldToRoom: (SIMD3<Float>) -> Vec3 = { RoomFrame.localToRoom($0) }

    private var state: RoomState?
    private var props: [String: PropView] = [:]
    private var sets: [String: DiceView] = [:]
    private var boxes: [(c: SIMD3<Double>, half: SIMD3<Double>)] = []
    private var surfaces: [Landmark] = []
    private var serverTips: (left: Vec3?, right: Vec3?) = (nil, nil)

    private var grabbers = (left: PropGrabber(side: "left"), right: PropGrabber(side: "right"))
    private var lastHands: (left: PropHand?, right: PropHand?) = (nil, nil)
    private var glowing: Set<String> = []
    /// When we last sent a prop message (to route server errors to this label).
    private(set) var lastSentAt: TimeInterval = -.infinity

    init(send: @escaping (ClientMessage) -> Void) {
        self.send = send
        label = Drawing.labelEntity("", lineHeight: 0.03)
        label.isEnabled = false
        root.addChild(label)
        PropArt.onReady.append { [weak self] in self?.restyleAll() }
        PropArt.preload()
    }

    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: - Views

    @MainActor private final class PropView {
        let id: String
        var key: String
        let root = Entity()
        var model: Entity
        let shadow: ModelEntity
        var track = PoseTrack()
        var impact: ImpactDetector
        var radius: Double
        var prop: Prop
        var drawn: SIMD3<Double>
        var drawnQ: Quat = .identity
        var correction = SIMD3<Double>.zero
        var heldOffset: SIMD3<Double>?
        var rope: BalloonRope?
        var ropeSegs: [ModelEntity] = []
        var glow = false
        init(_ p: Prop, model: Entity, shadow: ModelEntity) {
            id = p.id; key = PropRenderer.lookKey(p); self.model = model; self.shadow = shadow; prop = p
            radius = Props.radius(p); drawn = p.position.simd
            impact = p.kind == .balloon ? ImpactDetector(threshold: 0.22, gravity: 0, minGap: 0.25) : ImpactDetector()
        }
    }

    @MainActor private final class DieView {
        let entity = PropLook.die()
        var track = PoseTrack()
        var impact = ImpactDetector(threshold: 0.35, minGap: 0.12)
        var glow = false
    }

    @MainActor private final class DiceView {
        let id: String
        let tray = PropLook.tray()
        let cup = PropLook.cup()
        let trayShadow = PropLook.shadow()
        let cupShadow = PropLook.shadow()
        var trayTrack = PoseTrack()
        var cupTrack = PoseTrack()
        var dice: [String: DieView] = [:]
        var set: DiceSet
        var rattle: AudioPlaybackController?
        var trayGlow = false, cupGlow = false
        var lastClatter: TimeInterval = 0
        init(_ s: DiceSet) { id = s.id; set = s }
    }

    static func lookKey(_ p: Prop) -> String {
        p.kind == .ball ? "ball.\(p.variant?.rawValue ?? "soccer")" : "balloon.\(p.color?.rawValue ?? "red").\(p.shape?.rawValue ?? "round")"
    }

    private func makeModel(_ p: Prop) -> Entity {
        if p.kind == .ball { return PropLook.ball(p.variant ?? .soccer) }
        return PropLook.balloon(p.color ?? .red, p.shape ?? .round)
    }

    // MARK: - State

    func update(_ s: RoomState) {
        state = s
        let now = Self.now()
        surfaces = s.landmarks.filter { RoomMath.isSurface($0) }
        boxes = s.landmarks.filter(\.isBox).map { (SIMD3($0.x, $0.y, $0.z), SIMD3($0.w / 2, $0.h / 2, $0.d / 2)) }
        serverTips = (s.headset?.hands?.left.indexTip, s.headset?.hands?.right.indexTip)

        var seen = Set<String>()
        for p in s.props {
            seen.insert(p.id)
            let v: PropView
            if let old = props[p.id], old.key == Self.lookKey(p) {
                v = old
            } else {
                props[p.id]?.root.removeFromParent()
                props[p.id]?.shadow.removeFromParent()
                for seg in props[p.id]?.ropeSegs ?? [] { seg.removeFromParent() }
                v = PropView(p, model: makeModel(p), shadow: PropLook.shadow())
                v.root.addChild(v.model)
                root.addChild(v.root)
                root.addChild(v.shadow)
                PropSound.prepare(v.root)
                v.track.reset(PoseSample(t: now, p: p.position.simd, q: p.q))
                v.drawn = p.position.simd
                v.drawnQ = p.q
                place(v)
                props[p.id] = v
            }
            let wasHeld = v.prop.held
            v.prop = p
            let teleported = v.track.push(PoseSample(t: now, p: p.position.simd, q: p.q))
            if teleported { v.correction = .zero; v.impact.reset() }
            if p.held != nil {
                v.impact.reset()
                if let tip = p.held == "left" ? serverTips.left : serverTips.right {
                    v.heldOffset = p.position.simd - tip.simd
                }
            } else {
                if wasHeld != nil { v.heldOffset = nil }
                if !teleported, let hit = v.impact.push(t: now, p: p.position.simd) { impact(v, speed: hit) }
            }
            if wasHeld != p.held {
                // Keep the drawing continuous when it switches between the hand and the snapshots.
                v.correction = v.drawn - (v.track.sample(at: now)?.p ?? v.drawn)
            }
        }
        for (id, v) in props where !seen.contains(id) {
            v.root.removeFromParent(); v.shadow.removeFromParent()
            for seg in v.ropeSegs { seg.removeFromParent() }
            props[id] = nil
        }

        var seenSets = Set<String>()
        for set in s.dice {
            seenSets.insert(set.id)
            let v: DiceView
            if let old = sets[set.id] {
                v = old
            } else {
                v = DiceView(set)
                for e in [v.tray, v.cup] as [Entity] { root.addChild(e); PropSound.prepare(e) }
                root.addChild(v.trayShadow); root.addChild(v.cupShadow)
                v.trayTrack.reset(PoseSample(t: now, p: set.base.position.simd, q: set.base.q))
                v.cupTrack.reset(PoseSample(t: now, p: set.cup.pose.position.simd, q: set.cup.pose.q))
                sets[set.id] = v
            }
            let old = v.set
            v.set = set
            v.trayTrack.push(PoseSample(t: now, p: set.base.position.simd, q: set.base.q))
            v.cupTrack.push(PoseSample(t: now, p: set.cup.pose.position.simd, q: set.cup.pose.q))
            // Dice: drawn only while the set is open and the server gives their poses.
            var seenDice = Set<String>()
            for d in set.dice {
                guard !set.covered, let pose = d.pose else { continue }
                seenDice.insert(d.id)
                let dv: DieView
                if let e = v.dice[d.id] {
                    dv = e
                } else {
                    dv = DieView()
                    root.addChild(dv.entity)
                    dv.track.reset(PoseSample(t: now, p: pose.position.simd, q: pose.q))
                    v.dice[d.id] = dv
                }
                let tele = dv.track.push(PoseSample(t: now, p: pose.position.simd, q: pose.q))
                if d.held != nil || tele { dv.impact.reset() } else if let hit = dv.impact.push(t: now, p: pose.position.simd), now - v.lastClatter > 0.15 {
                    v.lastClatter = now
                    sound.play(.clatter, on: v.tray, strength: min(1, hit / 1.5) * 0.7)
                }
            }
            for (id, dv) in v.dice where !seenDice.contains(id) {
                dv.entity.removeFromParent()
                v.dice[id] = nil
            }
            // Sounds of the set.
            if old.covered && !set.covered { sound.play(.lift, on: v.cup, strength: 0.6) }
            if !old.covered && set.covered { sound.play(.knock, on: v.cup, strength: 0.7) }
            if set.shaking && v.rattle == nil { v.rattle = sound.startRattle(on: v.cup) }
            if !set.shaking, let r = v.rattle {
                r.fade(to: -60, duration: 0.15)
                let c = r
                Task { @MainActor in try? await Task.sleep(for: .milliseconds(200)); c.stop() }
                v.rattle = nil
                // The dice settle as the shaking stops.
                sound.play(.clatter, on: v.cup, strength: 0.35)
            }
        }
        for (id, v) in sets where !seenSets.contains(id) {
            v.rattle?.stop()
            for e in [v.tray, v.cup, v.trayShadow, v.cupShadow] as [Entity] { e.removeFromParent() }
            for dv in v.dice.values { dv.entity.removeFromParent() }
            sets[id] = nil
        }
        applyGlow()
    }

    private func impact(_ v: PropView, speed: Double) {
        if v.prop.kind == .balloon {
            sound.play(.bop, on: v.root, strength: min(1, speed / 1.2) * 0.6)
        } else {
            sound.play(.bounce(v.prop.variant ?? .soccer), on: v.root, strength: min(1, speed / 5))
        }
    }

    /// Textures arrived: put the painted materials on everything.
    private func restyleAll() {
        for v in props.values {
            if v.prop.kind == .ball { PropLook.restyle(ball: v.model, v.prop.variant ?? .soccer) }
            else { PropLook.restyle(balloon: v.model, v.prop.color ?? .red, v.prop.shape ?? .round) }
            v.glow = false
        }
        for v in sets.values {
            v.tray.model?.materials = PropLook.trayMaterials()
            v.cup.model?.materials = PropLook.cupMaterials()
            v.trayGlow = false; v.cupGlow = false
            for d in v.dice.values { d.entity.model?.materials = [PropLook.dieMaterial()]; d.glow = false }
        }
        applyGlow()
    }

    // MARK: - Per frame

    func tick(_ dt: Float) {
        let now = Self.now()
        let dtd = Double(dt)
        var liveTips: (left: SIMD3<Double>?, right: SIMD3<Double>?) = (nil, nil)
        if props.values.contains(where: { $0.prop.held != nil }) {
            let j = handJointsNow()
            liveTips = (j.left.map { worldToRoom($0.index.tip).simd }, j.right.map { worldToRoom($0.index.tip).simd })
        }
        let decay = exp(-dtd / 0.12)
        for v in props.values {
            guard let s = v.track.sample(at: now) else { continue }
            var p = s.p
            if let side = v.prop.held, let off = v.heldOffset, let tip = side == "left" ? liveTips.left : liveTips.right {
                // Drawn at the hand now rather than where the snapshots last saw it, unless the server holds it
                // back (a table or a wall in the way).
                let atHand = tip + off
                if simd_distance(atHand, s.p) < 0.15 { p = atHand }
            }
            v.correction *= decay
            v.drawn = p + v.correction
            v.drawnQ = s.q
            place(v)
            if v.prop.kind == .balloon { stepRope(v, dt: dtd) }
        }
        for v in sets.values {
            if let s = v.trayTrack.sample(at: now) {
                v.tray.position = PropMirror.local(s.p)
                v.tray.orientation = RoomFrame.roomQuatToLocal(s.q)
                placeShadow(v.trayShadow, at: s.p, bottom: s.p.y, radius: DiceSpec.trayRadius)
            }
            if let s = v.cupTrack.sample(at: now) {
                v.cup.position = PropMirror.local(s.p)
                v.cup.orientation = RoomFrame.roomQuatToLocal(s.q)
                // Only a lifted cup casts its own shadow (on the tray the tray's covers it).
                let lifted = !v.set.covered && v.set.held == nil
                v.cupShadow.isEnabled = lifted
                if lifted { placeShadow(v.cupShadow, at: s.p, bottom: s.p.y, radius: DiceSpec.cupRimOuterRadius) }
            }
            for d in v.dice.values {
                guard let s = d.track.sample(at: now) else { continue }
                d.entity.position = PropMirror.local(s.p)
                d.entity.orientation = RoomFrame.roomQuatToLocal(s.q)
            }
        }
        if flashUntil > 0, now > flashUntil { flashUntil = 0; label.isEnabled = false }
    }

    private func place(_ v: PropView) {
        v.root.position = PropMirror.local(v.drawn)
        v.root.orientation = RoomFrame.roomQuatToLocal(v.drawnQ)
        let bottom = v.drawn.y - (v.prop.kind == .balloon ? PropMath.stringDrop(v.prop.shape ?? .round) : v.radius)
        placeShadow(v.shadow, at: v.drawn, bottom: bottom, radius: v.radius)
    }

    /// The blob on the floor or the table top under (x, z): darker and tighter the closer the thing is.
    private func placeShadow(_ e: ModelEntity, at p: SIMD3<Double>, bottom: Double, radius: Double) {
        var ground = 0.0
        for lm in surfaces where abs(p.x - lm.x) <= lm.w / 2 && abs(p.z - lm.z) <= lm.d / 2 {
            let top = RoomMath.surfaceTop(lm)
            if top <= bottom + 0.02 { ground = max(ground, top) }
        }
        let h = max(0, bottom - ground)
        let fade = max(0, 1 - h / 0.9)
        e.isEnabled = fade > 0.02
        guard e.isEnabled else { return }
        e.position = PropMirror.local(SIMD3(p.x, ground + 0.0015, p.z))
        let size = Float(radius * 2.3 * (1 + h * 1.4))
        e.scale = SIMD3(size, 1, size)
        e.components.set(OpacityComponent(opacity: Float(fade * fade)))
    }

    private func stepRope(_ v: PropView, dt: Double) {
        let shape = v.prop.shape ?? .round
        let knot = PropMath.balloonKnot(center: v.drawn, q: v.drawnQ, shape: shape)
        let length = Props.stringLength(v.prop.gas ?? .helium)
        if v.rope == nil || abs((v.rope?.length ?? 0) - length) > 1e-6 {
            v.rope = BalloonRope(knot: knot, length: length, segments: length > 0.5 ? 12 : 5)
            for seg in v.ropeSegs { seg.removeFromParent() }
            v.ropeSegs = (0..<(v.rope!.points.count - 1)).map { _ in
                let e = ModelEntity()
                if let m = PropLook.stringMesh() { e.model = ModelComponent(mesh: m, materials: [PropLook.stringMaterial()]) }
                root.addChild(e)
                return e
            }
        }
        guard var rope = v.rope else { return }
        if rope.isSettled && simd_distance(rope.points[0], knot) < 0.0003 { return }
        rope.step(knot: knot, dt: dt, floorY: 0, boxes: boxes)
        v.rope = rope
        let pts = rope.points
        for (i, e) in v.ropeSegs.enumerated() {
            let a = PropMirror.local(pts[i]), b = PropMirror.local(pts[i + 1])
            let d = b - a
            let l = simd_length(d)
            e.position = a
            e.orientation = l > 1e-6 ? simd_quatf(from: [0, 1, 0], to: d / l) : simd_quatf(angle: 0, axis: [0, 1, 0])
            e.scale = SIMD3(0.0011, l * 1.02, 0.0011)
        }
    }

    // MARK: - Hands

    /// One pose tick (20 Hz, after the pose was sent): decide grabs and releases, update the highlight.
    /// `enabled` false while calibrating (calibration pinches must not grab).
    func handsTick(left: HandJoints?, right: HandJoints?, enabled: Bool) {
        guard let s = state else { return }
        let now = Self.now()
        let lh = left.map { PropHand($0, toRoom: worldToRoom) }
        let rh = right.map { PropHand($0, toRoom: worldToRoom) }
        lastHands = (lh, rh)
        guard !s.props.isEmpty || !s.dice.isEmpty || grabbers.left.heldID != nil || grabbers.right.heldID != nil else {
            if !glowing.isEmpty { glowing = []; applyGlow() }
            return
        }
        for (side, h) in [("left", lh), ("right", rh)] {
            let actions = side == "left" ? grabbers.left.update(h, state: s, now: now, enabled: enabled)
                                         : grabbers.right.update(h, state: s, now: now, enabled: enabled)
            for a in actions {
                lastSentAt = now
                switch a {
                case .grab(let id): send(.prop(.grab(id: id, hand: side)))
                case .release: send(.prop(.release(hand: side)))
                }
            }
        }
        var glow = Set<String>()
        if enabled {
            if let c = grabbers.left.hover(lh, state: s) { glow.insert(c.id) }
            if let c = grabbers.right.hover(rh, state: s) { glow.insert(c.id) }
        }
        if glow != glowing { glowing = glow; applyGlow() }
    }

    /// Whether a pinch now is (or is about to become) a prop grab, so the look-and-pinch gestures leave it alone.
    func claimsPinch() -> Bool {
        if grabbers.left.heldID != nil || grabbers.right.heldID != nil { return true }
        guard let s = state else { return false }
        for h in [lastHands.left, lastHands.right] {
            guard let h, h.pinchGap < PropGrabRules.pinchEnd else { continue }
            if !PropGrabRules.candidates(at: h.pinch, state: s).isEmpty { return true }
        }
        return false
    }

    private func applyGlow() {
        for v in props.values {
            let on = glowing.contains(v.id) && v.prop.held == nil
            guard on != v.glow, let body = v.model.findEntity(named: "body") as? ModelEntity else { continue }
            v.glow = on
            let base = v.prop.kind == .ball ? [PropLook.ballMaterial(v.prop.variant ?? .soccer)]
                : PropLook.balloonMaterials(v.prop.color ?? .red, v.prop.shape ?? .round)
            body.model?.materials = on ? PropLook.glowing(base) : base
        }
        for v in sets.values {
            let whole = glowing.contains(v.id)
            let cupOn = whole || glowing.contains(v.set.cup.id)
            if whole != v.trayGlow {
                v.trayGlow = whole
                v.tray.model?.materials = whole ? PropLook.glowing(PropLook.trayMaterials()) : PropLook.trayMaterials()
            }
            if cupOn != v.cupGlow {
                v.cupGlow = cupOn
                v.cup.model?.materials = cupOn ? PropLook.glowing(PropLook.cupMaterials()) : PropLook.cupMaterials()
            }
            for (id, d) in v.dice {
                let on = glowing.contains(id)
                guard on != d.glow else { continue }
                d.glow = on
                d.entity.model?.materials = on ? PropLook.glowing([PropLook.dieMaterial()]) : [PropLook.dieMaterial()]
            }
        }
    }

    // MARK: - Refusals

    static let codes: Set<String> = ["no_prop", "too_many_props", "prop_held", "no_headset", "hand_not_tracked", "too_far",
                                     "no_dice", "too_many_dice", "dice_busy", "dice_covered", "dice_not_covered"]

    func sentRecently(_ now: TimeInterval = PropRenderer.now()) -> Bool { now - lastSentAt < 1.5 }

    /// Show a refused grab next to the hand that tried (or the newest prop).
    func serverError(_ reason: String, code: String?) {
        let text = Prompts.refusal(code: code, reason: reason, language)
        if text != labelText {
            labelText = text
            Drawing.setLabel(label, text: text, lineHeight: 0.03, style: .init(fontSize: 40, maxWidth: 800))
        }
        let near = lastHands.right?.pinch ?? lastHands.left?.pinch ?? props.values.first?.drawn
        if let p = near { label.position = PropMirror.local(p + SIMD3(0, 0.12, 0)) }
        label.isEnabled = near != nil
        flashUntil = Self.now() + 2.5
    }
}
