// Block tower: base plate + blocks drawn from `state.tower`, smoothed between snapshots like cubes,
// a status label above the tower, and look-and-pinch pulling of a block (tower.grab / drag / release).
//
// Lives in the room-local frame (room (x, y, z) → (x, y, −z); room quat (x, y, z, w) → (−x, −y, z, w)).
// The server is the source of truth: a held block is never moved here; it moves when snapshots say so.

import RealityKit
import RoomCore
import UIKit

struct TowerBlockTag: Component { var id: String }

@MainActor
final class TowerRenderer {
    let root = Entity()
    private let plate = ModelEntity()
    private let blockRoot = Entity()
    private let status: ModelEntity

    /// World (scene) direction → room direction; set by RoomRenderer from the current RoomFrame.
    var worldDirectionToRoom: (SIMD3<Float>) -> Vec3 = { Vec3(Double($0.x), Double($0.y), Double(-$0.z)) }

    private let send: (ClientMessage) -> Void
    private var tower: TowerState?
    private var builtIDs: [String] = []
    private var builtSize: TowerBlockSize?
    private var blocks: [String: ModelEntity] = [:]
    private var targets: [String: (pos: SIMD3<Float>, rot: simd_quatf)] = [:]
    private var materials: [String: SimpleMaterial] = [:]
    private var highlighted: String?
    private let highlightMaterial = SimpleMaterial(color: UIColor(red: 1.0, green: 0.80, blue: 0.35, alpha: 1), roughness: 0.4, isMetallic: false)
    private var statusText = ""
    /// Language of the label (`state.language`); set by RoomRenderer before each update.
    var language: PromptLanguage = .zh {
        didSet { if language != oldValue { updateStatus() } }
    }
    private var labelTarget: SIMD3<Float>?

    /// The gesture in progress on a block: either ours (grab sent) or ignored until it ends.
    private enum Gesture {
        case holding(id: String, startWorld: SIMD3<Float>, lastSent: Vec3, lastSentAt: TimeInterval, latest: Vec3)
        case ignored
    }
    private var gesture: Gesture?
    var isDragging: Bool { if case .holding? = gesture { return true } else { return false } }
    /// When we last sent a tower message (to route server errors to this label).
    private(set) var lastSentAt: TimeInterval = -.infinity

    init(send: @escaping (ClientMessage) -> Void) {
        self.send = send
        status = Drawing.labelEntity("", lineHeight: 0.03)
        root.addChild(plate)
        root.addChild(blockRoot)
        root.addChild(status)
        root.isEnabled = false
    }

    // MARK: state

    func update(_ new: TowerState?) {
        guard let new else {
            tower = nil
            root.isEnabled = false
            clearBlocks()
            gesture = nil
            labelTarget = nil
            return
        }
        tower = new
        root.isEnabled = true

        if builtSize != new.size { buildPlate(new.size) }
        let plateCenter = Tower.plateCenter(new.base)
        plate.position = RoomFrame.roomToLocal(plateCenter)
        plate.orientation = simd_quatf(angle: new.base.localRotationAngle, axis: SIMD3<Float>(0, 1, 0))

        // Rebuild when the set of ids (or the block size) changes; otherwise just retarget.
        let ids = new.blocks.map(\.id)
        if ids != builtIDs || builtSize != new.size {
            clearBlocks()
            for b in new.blocks {
                let e = ModelEntity()
                e.name = "towerBlock:\(b.id)"
                e.model = ModelComponent(mesh: .generateBox(size: SIMD3<Float>(Float(new.size.l), Float(new.size.h), Float(new.size.w)),
                                                            cornerRadius: Float(new.size.h) * 0.06),
                                         materials: [woodMaterial(b.id)])
                e.components.set(TowerBlockTag(id: b.id))
                e.components.set(GroundingShadowComponent(castsShadow: true))
                // Slightly larger than the block so it is easy to look at and pinch.
                e.components.set(CollisionComponent(shapes: [.generateBox(size: SIMD3<Float>(
                    Float(new.size.l) + 0.004, Float(new.size.h) + 0.004, Float(new.size.w) + 0.004))]))
                // Look and pinch only: a finger touching a block must not grab it (the server's soft
                // fingertip pushes it instead, see server/physics.ts).
                e.components.set(InputTargetComponent(allowedInputTypes: .indirect))
                e.position = RoomFrame.roomToLocal(b.position)
                e.orientation = RoomFrame.roomQuatToLocal(b.q)
                blockRoot.addChild(e)
                blocks[b.id] = e
            }
            builtIDs = ids
            builtSize = new.size
            highlighted = nil
        }
        for b in new.blocks {
            targets[b.id] = (RoomFrame.roomToLocal(b.position), RoomFrame.roomQuatToLocal(b.q))
        }

        // Active block highlighted.
        if highlighted != new.active {
            if let old = highlighted, let e = blocks[old] { e.model?.materials = [woodMaterial(old)] }
            if let a = new.active, let e = blocks[a] { e.model?.materials = [highlightMaterial] }
            highlighted = new.active.flatMap { blocks[$0] != nil ? $0 : nil }
        }

        updateInteractivity()

        // Label floats above the highest block (or the plate).
        let topY = new.blocks.map { $0.y }.max().map { $0 + new.size.h } ?? new.base.y
        let t = RoomFrame.roomToLocal(Vec3(new.base.x, topY + 0.08, new.base.z))
        if labelTarget == nil { status.position = t }
        labelTarget = t
        updateStatus()
    }

    func serverError(_ reason: String, code: String?) {
        flashStatus(Prompts.refusal(code: code, reason: reason, language))
    }

    func sentRecently(_ now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool { now - lastSentAt < 1.5 }

    // MARK: per frame

    func tick(_ dt: Float) {
        let k = 1 - exp(-dt * 18)
        for (id, e) in blocks {
            guard let t = targets[id] else { continue }
            e.position = simd_mix(e.position, t.pos, SIMD3<Float>(repeating: k))
            e.orientation = e.orientation.nlerp(to: t.rot, t: k)
        }
        if let t = labelTarget {
            status.position = simd_mix(status.position, t, SIMD3<Float>(repeating: 1 - exp(-dt * 6)))
        }
        if let until = flashUntil, Date() > until { flashUntil = nil; updateStatus() }
        // Push the newest displacement once the 30 Hz window opens, even if the hand stopped moving.
        if case .holding(let id, let s0, let lastSent, let lastAt, let latest)? = gesture, latest != lastSent {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastAt >= 1.0 / 30 {
                sendTower(.towerDrag(dx: latest.x, dy: latest.y, dz: latest.z))
                gesture = .holding(id: id, startWorld: s0, lastSent: latest, lastSentAt: now, latest: latest)
            }
        }
    }

    // MARK: gesture (scene/world points)

    /// Whether this entity belongs to the tower (the gesture should be routed here).
    static func owns(_ entity: Entity) -> Bool { entity.components[TowerBlockTag.self] != nil }

    func dragChanged(entity: Entity, start: SIMD3<Float>, current: SIMD3<Float>) {
        let now = ProcessInfo.processInfo.systemUptime
        switch gesture {
        case nil:
            guard let tag = entity.components[TowerBlockTag.self], let t = tower,
                  t.isHumansTurnToMove, t.isRemovable(tag.id) else {
                gesture = .ignored
                return
            }
            sendTower(.towerGrab(id: tag.id))
            gesture = .holding(id: tag.id, startWorld: start, lastSent: .zero, lastSentAt: now, latest: .zero)
            updateInteractivity()
            fallthrough
        case .holding?:
            guard case .holding(let id, let s0, let lastSent, let lastAt, _)? = gesture else { return }
            let d = Self.rounded(worldDirectionToRoom(current - s0))
            if d != lastSent && now - lastAt >= 1.0 / 30 {
                sendTower(.towerDrag(dx: d.x, dy: d.y, dz: d.z))
                gesture = .holding(id: id, startWorld: s0, lastSent: d, lastSentAt: now, latest: d)
            } else {
                gesture = .holding(id: id, startWorld: s0, lastSent: lastSent, lastSentAt: lastAt, latest: d)
            }
        case .ignored?:
            return
        }
    }

    /// Gesture ended or was cancelled (safe to call more than once).
    func dragEnded() {
        defer { gesture = nil; updateInteractivity() }
        guard case .holding(_, _, let lastSent, _, let latest)? = gesture else { return }
        if latest != lastSent { sendTower(.towerDrag(dx: latest.x, dy: latest.y, dz: latest.z)) }
        sendTower(.towerRelease)
    }

    // MARK: helpers

    private func sendTower(_ m: ClientMessage) {
        lastSentAt = ProcessInfo.processInfo.systemUptime
        send(m)
    }

    private static func rounded(_ v: Vec3) -> Vec3 {
        func mm(_ x: Double) -> Double { let r = (x * 1000).rounded() / 1000; return r == 0 ? 0 : r }
        return Vec3(mm(v.x), mm(v.y), mm(v.z))
    }

    /// Only removable blocks take input (with the system hover glow as the hint) while it is the
    /// human's turn and nothing moves; the block being held keeps its input target until the gesture ends.
    private func updateInteractivity() {
        let removable = (tower?.isHumansTurnToMove ?? false) ? (tower?.removableIDs ?? []) : []
        var holdingID: String?
        if case .holding(let id, _, _, _, _)? = gesture { holdingID = id }
        for (id, e) in blocks {
            let on = removable.contains(id) || id == holdingID
            e.components[InputTargetComponent.self]?.isEnabled = on
            if on && removable.contains(id) {
                if e.components[HoverEffectComponent.self] == nil { e.components.set(HoverEffectComponent()) }
            } else {
                e.components.remove(HoverEffectComponent.self)
            }
        }
    }

    private var flashUntil: Date?
    private func flashStatus(_ text: String) {
        flashUntil = Date().addingTimeInterval(2.5)
        setStatus(text)
    }

    private func updateStatus() {
        guard flashUntil == nil, let t = tower else { return }
        setStatus(t.statusText(language))
    }

    private func setStatus(_ text: String) {
        guard text != statusText else { return }
        statusText = text
        Drawing.setLabel(status, text: text, lineHeight: 0.03, style: .init(fontSize: 40, maxWidth: 800))
    }

    private func clearBlocks() {
        for e in blocks.values { e.removeFromParent() }
        blocks = [:]
        targets = [:]
        builtIDs = []
        highlighted = nil
    }

    private func buildPlate(_ size: TowerBlockSize) {
        let s = Tower.plateSize(size)
        plate.model = ModelComponent(
            mesh: .generateBox(size: SIMD3<Float>(Float(s.x), Float(s.y), Float(s.z)), cornerRadius: 0.003),
            materials: [SimpleMaterial(color: UIColor(red: 0.36, green: 0.24, blue: 0.15, alpha: 1), roughness: 0.75, isMetallic: false)])
        plate.components.set(GroundingShadowComponent(castsShadow: true))
    }

    /// Light wood with a small deterministic shade/hue shift per block id.
    private func woodMaterial(_ id: String) -> SimpleMaterial {
        if let m = materials[id] { return m }
        let v = CGFloat(Tower.variation(for: id))
        let shade = 0.86 + 0.14 * v
        let warm = CGFloat(Tower.variation(for: id + "~"))
        let c = UIColor(red: min(1, 0.90 * shade + 0.04 * warm), green: 0.74 * shade, blue: max(0, 0.52 * shade - 0.06 * warm), alpha: 1)
        let m = SimpleMaterial(color: c, roughness: 0.7, isMetallic: false)
        materials[id] = m
        return m
    }
}
