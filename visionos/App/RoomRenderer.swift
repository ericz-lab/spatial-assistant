// Draws the latest `state` snapshot in the immersive space.
// Hierarchy: root (scene/world space)
//   ├─ roomRoot (transform = RoomFrame.transform; children use room-local coords (x, y, -z))
//   │    ├─ outline (room wireframe + landmarks, toggled by "Show room outline")
//   │    ├─ cursor (+ bubble; the violet sprite body, see SpriteRenderer; nothing drawn under it)
//   │    ├─ cubes, chess, tower, Christmas trees, browser panel (page = SwiftUI attachment)
//   │    ├─ wall decorations and picture frames (DecorRenderer)
//   │    ├─ balls, balloons and dice sets (PropRenderer)
//   └─ calibration preview (world space; also the room scan's proposed box and furniture)

import RealityKit
import RoomCore
import UIKit

struct PieceTag: Component { var id: String }
struct BoardHandleTag: Component {}

@MainActor
final class RoomRenderer {
    let root = Entity()
    private let roomRoot = Entity()
    private let outline = Entity()
    private let roomBox = Entity()
    private let landmarkRoot = Entity()
    private let cubeRoot = Entity()
    private let cursor = Entity()
    private let bubble: ModelEntity
    private let sprite = SpriteRenderer()
    private let calibPreview = Entity()
    private let calibMarker: ModelEntity
    let chess: ChessRenderer
    let tower: TowerRenderer
    let tree: TreeRenderer
    let browser: BrowserRenderer
    let decor = DecorRenderer()
    let props: PropRenderer
    /// Whether the current drag gesture started as a prop grab (then the other gestures ignore it).
    private var propClaim: Bool?

    private(set) var frame: RoomFrame = .defaultFrame()
    private var state: RoomState?
    private var builtRoom: RoomSize?
    private var builtLandmarks: [Landmark] = []
    private var bubbleText = ""

    private var cursorTarget: SIMD3<Float>?
    private var cubes: [String: ModelEntity] = [:]
    private var cubeTargets: [String: (pos: SIMD3<Float>, rot: simd_quatf)] = [:]
    private var cubeLooks: [String: (size: Double, color: String)] = [:]

    var headRoomPosition: Vec3? {
        get { chess.headRoomPosition }
        set { chess.headRoomPosition = newValue }
    }
    var isDragging: Bool { chess.isDragging || tower.isDragging || browser.isDragging }

    private static var registered = false

    init(send: @escaping (ClientMessage) -> Void) {
        if !Self.registered {
            PieceTag.registerComponent()
            BoardHandleTag.registerComponent()
            TowerBlockTag.registerComponent()
            TreeFoliageTag.registerComponent()
            TreeBallTag.registerComponent()
            BrowserHandleTag.registerComponent()
            TreeGlowBase.registerComponent()
            Drawing.LabelSize.registerComponent()
            Self.registered = true
        }
        bubble = Drawing.labelEntity("", lineHeight: 0.04)
        calibMarker = ModelEntity(mesh: .generateSphere(radius: 0.012),
                                  materials: [Shapes.unlitColor(.systemYellow)])
        chess = ChessRenderer(send: send)
        tower = TowerRenderer(send: send)
        tree = TreeRenderer(send: send)
        browser = BrowserRenderer(send: send)
        props = PropRenderer(send: send)

        root.name = "root"
        root.addChild(roomRoot)
        root.addChild(calibPreview)
        root.addChild(calibMarker)
        calibMarker.isEnabled = false
        roomRoot.addChild(outline)
        outline.addChild(roomBox)
        outline.addChild(landmarkRoot)
        roomRoot.addChild(cubeRoot)
        roomRoot.addChild(cursor)
        roomRoot.addChild(chess.root)
        roomRoot.addChild(tower.root)
        roomRoot.addChild(tree.root)
        roomRoot.addChild(browser.root)
        roomRoot.addChild(decor.root)
        roomRoot.addChild(props.root)

        // Cursor: the violet sprite (bobs and turns on its own) plus the bubble, which stays still.
        cursor.addChild(sprite.body)
        cursor.addChild(bubble)
        cursor.isEnabled = false

        chess.worldToRoom = { [weak self] p in self?.frame.worldToRoom(p) ?? Vec3(Double(p.x), Double(p.y), Double(-p.z)) }
        chess.roomToWorld = { [weak self] p in self?.frame.roomToWorld(p) ?? RoomFrame.roomToLocal(p) }
        tree.worldToRoom = { [weak self] p in self?.frame.worldToRoom(p) ?? RoomFrame.localToRoom(p) }
        browser.worldToRoom = { [weak self] p in self?.frame.worldToRoom(p) ?? RoomFrame.localToRoom(p) }
        props.worldToRoom = { [weak self] p in self?.frame.worldToRoom(p) ?? RoomFrame.localToRoom(p) }
        tree.headRoom = { [weak self] in self?.headRoomPosition }
        tower.worldDirectionToRoom = { [weak self] d in self?.frame.worldDirectionToRoom(d) ?? RoomFrame.localToRoom(d) }
    }

    // MARK: inputs

    func update(frame: RoomFrame) {
        self.frame = frame
        roomRoot.transform = Transform(matrix: frame.transform)
    }

    func setOutlineVisible(_ on: Bool) { outline.isEnabled = on }

    func update(state s: RoomState) {
        state = s
        if builtRoom != s.room { buildRoomBox(s.room) }
        if builtLandmarks != s.landmarks { buildLandmarks(s.landmarks) }

        // Cursor + bubble.
        let c = RoomFrame.roomToLocal(s.cursor)
        if cursorTarget == nil { cursor.position = c }
        cursorTarget = c
        cursor.isEnabled = true
        if s.bubble != bubbleText {
            bubbleText = s.bubble
            Drawing.setLabel(bubble, text: s.bubble, lineHeight: 0.04,
                             style: .init(fontSize: 40, text: UIColor(white: 0.1, alpha: 1),
                                          background: UIColor(white: 1, alpha: 0.92), maxWidth: 700))
            let h = bubble.components[Drawing.LabelSize.self]?.height ?? 0
            bubble.position = SIMD3<Float>(0, 0.10 + h / 2, 0)
            bubble.isEnabled = !s.bubble.isEmpty
        }

        // Cubes, diffed by id.
        var seen = Set<String>()
        for o in s.objects {
            seen.insert(o.id)
            let pos = RoomFrame.roomToLocal(o.position)
            let rot = RoomFrame.roomQuatToLocal(o.rotation)
            let e: ModelEntity
            if let existing = cubes[o.id] {
                e = existing
                if let look = cubeLooks[o.id], look.size != o.size || look.color != o.color { styleCube(e, o) }
            } else {
                e = ModelEntity()
                styleCube(e, o)
                e.components.set(GroundingShadowComponent(castsShadow: true))
                e.position = pos
                e.orientation = rot
                cubeRoot.addChild(e)
                cubes[o.id] = e
            }
            cubeTargets[o.id] = (pos, rot)
        }
        for id in cubes.keys where !seen.contains(id) {
            cubes[id]?.removeFromParent()
            cubes[id] = nil
            cubeTargets[id] = nil
            cubeLooks[id] = nil
        }

        chess.language = s.language
        tower.language = s.language
        tree.language = s.language
        browser.language = s.language
        chess.update(s.chess)
        tower.update(s.tower)
        tree.update(s.trees)
        browser.update(s.browser)
        decor.update(s.decor, room: s.room)
        props.language = s.language
        props.update(s)
    }

    /// Errors go to the label of whatever sent something in the last 1.5 s (browser, tree, then tower), else to chess.
    func serverError(_ reason: String, code: String?) {
        if props.sentRecently() && (code.map(PropRenderer.codes.contains) ?? true) { props.serverError(reason, code: code); return }
        if browser.sentRecently() || code == "no_browser" || code == "bad_url" { browser.serverError(reason, code: code); return }
        if (tree.sentRecently() && !tower.sentRecently()) || code == "too_many_trees" || code == "tree_overlap" { tree.serverError(reason, code: code); return }
        if tower.sentRecently() { tower.serverError(reason, code: code) } else { chess.serverError(reason, code: code) }
    }

    // MARK: drag gestures (scene/world points), routed by the entity under the gesture

    func dragChanged(entity: Entity, start: SIMD3<Float>, current: SIMD3<Float>) {
        if propClaim == nil { propClaim = props.claimsPinch() }
        if propClaim == true { return }
        if BrowserRenderer.owns(entity) {
            browser.dragChanged(entity: entity, start: start, current: current)
        } else if TreeRenderer.owns(entity) {
            tree.dragChanged(entity: entity, start: start, current: current)
        } else if TowerRenderer.owns(entity) {
            tower.dragChanged(entity: entity, start: start, current: current)
        } else {
            chess.dragChanged(entity: entity, start: start, current: current)
        }
    }

    func dragEnded(entity: Entity) {
        if propClaim == true { return }
        if BrowserRenderer.owns(entity) { browser.dragEnded() } else if TreeRenderer.owns(entity) { tree.dragEnded() } else if TowerRenderer.owns(entity) { tower.dragEnded() } else { chess.dragEnded() }
    }

    /// The drag gesture is over, ended or cancelled (the tower releases a held block).
    func dragFinished() {
        propClaim = nil
        tower.dragEnded()
        tree.dragFinished()
        browser.dragEnded()
    }

    func setCalibrationPreview(_ f: RoomFrame?, marker: SIMD3<Float>?) {
        Shapes.removeChildren(calibPreview)
        if let f {
            calibPreview.transform = Transform(matrix: f.transform)
            let s = SIMD3<Float>(Float(f.size.width), Float(f.size.height), Float(-f.size.depth))
            let lo = simd_min(.zero, s), hi = simd_max(.zero, s)
            let ok = f.size.width >= Calibration.minimumSide && f.size.height >= Calibration.minimumSide
                && f.size.depth >= Calibration.minimumSide
            calibPreview.addChild(Shapes.wireBox(min: lo, max: hi, thickness: 0.006,
                                                 material: Shapes.unlitColor(ok ? .systemGreen : .systemOrange)))
        }
        if let marker {
            calibMarker.position = marker
            calibMarker.isEnabled = true
        } else {
            calibMarker.isEnabled = false
        }
    }

    /// The room scan's live proposal: the room box (green) plus each furniture box (orange) with its name.
    func setScanPreview(_ r: RoomScanResult?) {
        Shapes.removeChildren(calibPreview)
        calibMarker.isEnabled = false
        guard let r else { return }
        let f = r.frame
        calibPreview.transform = Transform(matrix: f.transform)
        calibPreview.addChild(Shapes.wireBox(min: SIMD3<Float>(0, 0, Float(-f.size.depth)),
                                             max: SIMD3<Float>(Float(f.size.width), Float(f.size.height), 0),
                                             thickness: 0.006, material: Shapes.unlitColor(.systemGreen)))
        let mat = Shapes.unlitColor(.systemOrange)
        for item in r.furniture {
            let e = Entity()
            e.position = RoomFrame.roomToLocal(item.center)
            let half = SIMD3<Float>(Float(item.w), Float(item.h), Float(item.d)) / 2
            e.addChild(Shapes.wireBox(min: -half, max: half, thickness: 0.005, material: mat))
            let label = Drawing.labelEntity(item.name, lineHeight: 0.035)
            let lh = label.components[Drawing.LabelSize.self]?.height ?? 0
            label.position = SIMD3<Float>(0, half.y + 0.02 + lh / 2, 0)
            e.addChild(label)
            calibPreview.addChild(e)
        }
    }

    // MARK: per frame

    func tick(_ dt: Float) {
        let dt = min(dt, 0.1)
        if let t = cursorTarget {
            let k = 1 - exp(-dt * 10)
            cursor.position = simd_mix(cursor.position, t, SIMD3<Float>(repeating: k))
            sprite.tick(dt, center: cursor.position, head: headRoomPosition)
        }
        let kc = 1 - exp(-dt * 18)
        for (id, e) in cubes {
            guard let t = cubeTargets[id] else { continue }
            e.position = simd_mix(e.position, t.pos, SIMD3<Float>(repeating: kc))
            e.orientation = e.orientation.nlerp(to: t.rot, t: kc)
        }
        chess.tick(dt)
        tower.tick(dt)
        tree.tick(dt)
        browser.tick(dt)
        decor.tick(dt)
        props.tick(dt)
    }

    // MARK: building

    private func styleCube(_ e: ModelEntity, _ o: CubeObject) {
        let s = Float(max(o.size, 0.005))
        let mat = SimpleMaterial(color: Drawing.color(hex: o.color), roughness: 0.45, isMetallic: false)
        e.model = ModelComponent(mesh: .generateBox(size: s, cornerRadius: s * 0.04), materials: [mat])
        cubeLooks[o.id] = (o.size, o.color)
    }

    private func buildRoomBox(_ room: RoomSize) {
        builtRoom = room
        Shapes.removeChildren(roomBox)
        let mat = Shapes.unlitColor(UIColor(red: 0.62, green: 0.82, blue: 1, alpha: 1), opacity: 0.8)
        roomBox.addChild(Shapes.wireBox(min: SIMD3<Float>(0, 0, Float(-room.depth)),
                                        max: SIMD3<Float>(Float(room.width), Float(room.height), 0),
                                        thickness: 0.006, material: mat))
    }

    private func buildLandmarks(_ lms: [Landmark]) {
        builtLandmarks = lms
        Shapes.removeChildren(landmarkRoot)
        let mat = Shapes.unlitColor(UIColor(red: 1, green: 0.8, blue: 0.3, alpha: 1), opacity: 0.9)
        for lm in lms {
            let e = Entity()
            e.position = RoomFrame.roomToLocal(Vec3(lm.x, lm.y, lm.z))
            let w = Float(max(lm.w, 0.02)), h = Float(max(lm.h, 0.02))
            if lm.isBox {
                // A box landmark: outlined edges plus a faint translucent body (room z -> local -z is symmetric about the centre).
                let d = Float(lm.d)
                e.addChild(Shapes.wireBox(min: SIMD3<Float>(-w / 2, -h / 2, -d / 2), max: SIMD3<Float>(w / 2, h / 2, d / 2),
                                          thickness: 0.005, material: mat))
                let body = ModelEntity(mesh: .generateBox(size: SIMD3<Float>(w, h, d)),
                                       materials: [Shapes.unlitColor(UIColor(red: 1, green: 0.8, blue: 0.3, alpha: 1), opacity: 0.12)])
                e.addChild(body)
            } else {
                e.addChild(Shapes.rectOutline(width: w, height: h, thickness: 0.005, material: mat))
            }
            let label = Drawing.labelEntity(lm.name, lineHeight: 0.035)
            let lh = label.components[Drawing.LabelSize.self]?.height ?? 0
            label.position = SIMD3<Float>(0, Float(lm.h) / 2 + 0.02 + lh / 2, 0)
            e.addChild(label)
            landmarkRoot.addChild(e)
        }
    }
}
