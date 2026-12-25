// Wall decorations and picture frames (`state.decor`): each item hangs flat on its wall at its real size, its back on
// the wall plane and its front `d` out into the room, positioned from RoomCore Decor.swift (centre, inward normal,
// "right"). The models are procedural (DecorMesh.swift, textures in DecorTextures.swift), shared per kind and size
// (DecorMaterials.swift), with a soft contact shadow painted from each model's silhouette just off the wall. Frames
// show their picture from the server (PictureStore.swift), keeping the old one until the new one is in; clocks show
// this device's local time. Not interactive: no collision or input components.
//
// One DecorView per item id. A snapshot only touches the items that changed: the same DecorState (and room) as last
// time is skipped, a move only sets the transform, a new shape swaps the shared mesh. Draw cost per item: one entity
// (all its parts and the shadow in one mesh), clocks three more for the hands.

import RealityKit
import RoomCore
import UIKit

@MainActor
final class DecorRenderer {
    let root = Entity()
    /// The server's WebSocket URL (pictures come from the same host and port).
    var serverURL: () -> URL? = { nil }

    private var views: [String: DecorView] = [:]
    private let library = DecorLibrary()
    private let pictures = PictureStore()
    private var room: RoomSize?
    private var lastRetryCheck: TimeInterval = 0

    init() {
        root.name = "decor"
        library.onReady = { [weak self] in self?.modelsReady() }
        pictures.onReady = { [weak self] id in self?.pictureReady(id) }
    }

    func update(_ items: [DecorState], room: RoomSize) {
        let roomChanged = room != self.room
        self.room = room
        var seen = Set<String>()
        for d in items {
            seen.insert(d.id)
            let v = views[d.id] ?? {
                let v = DecorView(id: d.id)
                root.addChild(v.root)
                views[d.id] = v
                return v
            }()
            if roomChanged || v.item != d { v.update(d, room: room, library: library, pictures: pictures, server: serverURL()) }
        }
        for (id, v) in views where !seen.contains(id) {
            v.root.removeFromParent()
            views[id] = nil
        }
        pictures.keep(Set(items.compactMap { $0.kind == .frame ? $0.image : nil }))
    }

    func tick(_ dt: Float) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastRetryCheck > 0.5 {
            lastRetryCheck = now
            pictures.tick(now)
        }
        for v in views.values { v.tick(dt) }
    }

    private func modelsReady() {
        guard let room else { return }
        for v in views.values where v.waitingForModel { v.refresh(room: room, library: library, pictures: pictures, server: serverURL()) }
    }

    private func pictureReady(_ id: String) {
        for v in views.values where v.item?.image == id { v.setPicture(pictures: pictures, library: library, server: serverURL()) }
    }
}

/// One wall decoration.
@MainActor
final class DecorView {
    let id: String
    let root = Entity()
    private let body = ModelEntity()
    private var hands: [ModelEntity] = []
    private(set) var item: DecorState?
    private var builtKey: DecorModelKey?
    private var slots: [DecorSlot] = []
    private var pictureIndex: Int?
    /// The picture material showing (kept across reshapes until the new picture is in) and which image it is.
    private var pictureMaterial: RealityKit.Material?
    private var shownImage: String?
    private var target: (pos: SIMD3<Float>, rot: simd_quatf, wall: DecorWall)?
    private(set) var waitingForModel = false

    // Clock: the second shown, and the second hand's ease from the last tick.
    private var clockSecond = -1
    private var secondFrom: Float = 0
    private var secondTo: Float = 0
    private var secondEase: Float = 1

    init(id: String) {
        self.id = id
        root.name = "decor:\(id)"
        root.addChild(body)
    }

    func update(_ d: DecorState, room: RoomSize, library: DecorLibrary, pictures: PictureStore, server: URL?) {
        let old = item
        item = d
        place(d, room: room, snap: old == nil || old?.wall != d.wall)
        if DecorModelKey(d) != builtKey || waitingForModel {
            refresh(room: room, library: library, pictures: pictures, server: server)
        } else if d.kind == .frame, old?.image != d.image {
            setPicture(pictures: pictures, library: library, server: server)
        }
    }

    /// Show the model for the current item (it may still be building: then wait for DecorLibrary.onReady).
    func refresh(room: RoomSize, library: DecorLibrary, pictures: PictureStore, server: URL?) {
        guard let d = item else { return }
        let key = DecorModelKey(d)
        guard let b = library.model(d) else {
            waitingForModel = true
            return
        }
        waitingForModel = false
        guard key != builtKey else { return }
        builtKey = key
        slots = b.slots
        pictureIndex = b.slots.firstIndex(of: .picture)
        var mats = b.materials
        // Keep the picture that was showing while the frame changes shape.
        if let i = pictureIndex, let pm = pictureMaterial { mats[i] = pm }
        body.model = ModelComponent(mesh: b.mesh, materials: mats)
        for h in hands { h.removeFromParent() }
        hands = b.hands.map { ModelEntity(mesh: $0.mesh, materials: $0.materials) }
        for h in hands { root.addChild(h) }
        clockSecond = -1
        if d.kind == .frame { setPicture(pictures: pictures, library: library, server: server, force: true) }
    }

    /// The frame's picture: the new one once it is loaded (until then the old one stays), or the empty backing.
    func setPicture(pictures: PictureStore, library: DecorLibrary, server: URL?, force: Bool = false) {
        guard let d = item, d.kind == .frame, let i = pictureIndex, var mats = body.model?.materials, i < mats.count else { return }
        if !force, pictureMaterial != nil, shownImage == d.image { return }
        let m: RealityKit.Material
        if let img = d.image {
            guard let pm = pictures.material(img, server: server) else { return } // PictureStore calls back when it is in
            m = pm
        } else {
            guard let em = library.emptyPicture else { return }
            m = em
        }
        mats[i] = m
        body.model?.materials = mats
        pictureMaterial = m
        shownImage = d.image
    }

    /// Centre on the wall, local +x to the viewer's right, +z out of the wall (room z is negated in RealityKit).
    private func place(_ d: DecorState, room: RoomSize, snap: Bool) {
        let c = RoomFrame.roomToLocal(d.center(room))
        let r = Decor.right(d.wall), n = Decor.normal(d.wall)
        let xr = SIMD3<Float>(Float(r.x), Float(r.y), Float(-r.z)), zn = SIMD3<Float>(Float(n.x), Float(n.y), Float(-n.z))
        let rot = simd_quatf(simd_float3x3(xr, SIMD3<Float>(0, 1, 0), zn))
        target = (c, rot, d.wall)
        if snap {
            root.position = c
            root.orientation = rot
        }
    }

    func tick(_ dt: Float) {
        if let t = target {
            let dp = simd_distance(root.position, t.pos)
            if dp > 1e-5 {
                let k = 1 - exp(-dt * 14)
                root.position = dp < 0.0005 ? t.pos : simd_mix(root.position, t.pos, SIMD3<Float>(repeating: k))
                root.orientation = root.orientation.nlerp(to: t.rot, t: k)
            }
        }
        if item?.kind == .clock, hands.count == 3 { tickClock(dt) }
    }

    /// Hands at the local time: hour and minute move once a second, the second hand steps with a short ease.
    private func tickClock(_ dt: Float) {
        let now = Date()
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: now)
        let h = Float(c.hour ?? 0), m = Float(c.minute ?? 0), s = Float(c.second ?? 0)
        let sec = Int(h * 3600 + m * 60 + s)
        if sec != clockSecond {
            let first = clockSecond < 0
            clockSecond = sec
            let hourA = -2 * Float.pi * (h.truncatingRemainder(dividingBy: 12) + m / 60 + s / 3600) / 12
            let minA = -2 * Float.pi * (m + s / 60) / 60
            hands[0].orientation = simd_quatf(angle: hourA, axis: [0, 0, 1])
            hands[1].orientation = simd_quatf(angle: minA, axis: [0, 0, 1])
            let secA = -2 * Float.pi * s / 60
            secondFrom = first ? secA : secondTo
            var to = secA // keep turning clockwise through 59 → 0
            while to > secondFrom + .pi { to -= 2 * .pi }
            while to < secondFrom - .pi { to += 2 * .pi }
            secondTo = to
            secondEase = first ? 1 : 0
            if first { hands[2].orientation = simd_quatf(angle: secA, axis: [0, 0, 1]) }
        }
        guard secondEase < 1 else { return }
        secondEase = min(1, secondEase + dt / 0.18)
        // Ease out with a little overshoot, like a quartz movement's step.
        let t = secondEase
        let k = 1 + 2.2 * pow(t - 1, 3) + 1.2 * pow(t - 1, 2)
        hands[2].orientation = simd_quatf(angle: secondFrom + (secondTo - secondFrom) * k, axis: [0, 0, 1])
    }
}
