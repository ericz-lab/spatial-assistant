// Christmas trees: each a procedural Nordmann fir in a pot (TreeMesh.swift), glossy balls on threads, mini
// light bulbs hung one by one and joined by a wire, a glowing five-pointed star, drawn from
// `state.trees` (geometry in RoomCore Tree.swift / shared/tree.ts). A look-and-pinch (tap) on a tree's
// branches hangs the next decoration of the kind picked in the control panel (`hang`) on that tree; a tap on
// a ball or bulb takes it off. The server is the source of truth: nothing changes here until a snapshot says so.
//
// TreeRenderer keeps one TreeView per tree id. A snapshot only touches the trees whose state changed (a
// TreeState that compares equal to the last one is skipped), so decorating one tree never rebuilds another.
// The fir meshes, star meshes, foliage hit shapes, ball and bulb meshes and materials are shared by every
// tree of the same height (TreeMesh caches them per millimetre), so a second 1.5 m tree costs entities and
// GPU triangles but no mesh generation or extra mesh memory.
//
// Lives in the room-local frame (room (x, y, −z)); each tree is built relative to its base. Not
// physical: the collision shapes are only input targets for the pinch (the foliage is one invisible cone).
//
// Draw cost per tree: fir 4 meshes (needles, wood, pot + soil; ~141,600 triangles for a 1.5 m tree), star 2,
// wire 1, each ball 1 entity (2 parts), each bulb 2 entities (bulb + socket, halo). Real lights: up to 3 point
// lights (bulb groups) + 1 for the star per tree, but only on the `litTrees` trees nearest the head (dynamic
// lights cost per pixel); the others keep their glowing bulbs, halos and star, without lighting the needles.

import RealityKit
import RoomCore
import UIKit

struct TreeFoliageTag: Component { var tree: String }
struct TreeBallTag: Component { var tree: String; var id: String }

/// What a pinch on the branches hangs (picked in the control panel).
enum TreeHang: String, CaseIterable, Sendable {
    case balls, warmLights, colourLights
    var title: String {
        switch self {
        case .balls: "Balls"
        case .warmLights: "Warm lights"
        case .colourLights: "Colour lights"
        }
    }
}

/// All the trees: one TreeView per tree id, input routed to the tree under the pinch.
@MainActor
final class TreeRenderer {
    let root = Entity()
    private var views: [String: TreeView] = [:]
    /// The newest tree (for refusals that belong to no tree, e.g. a tree.place that was refused).
    private var newest: String?
    /// The tree the last message was sent for.
    private var lastSentTree: String?
    /// The tree the pinch in progress started on.
    private var gestureTree: String?
    private var time: Float = 0
    private var lastLightPick: Float = -1

    /// How many trees (nearest the head first) get real point lights: 4 lights each at most, 8 in all.
    static let litTrees = 2

    var worldToRoom: (SIMD3<Float>) -> Vec3 = { Vec3(Double($0.x), Double($0.y), Double(-$0.z)) } {
        didSet { for v in views.values { v.worldToRoom = worldToRoom } }
    }
    var headRoom: () -> Vec3? = { nil } {
        didSet { for v in views.values { v.headRoom = headRoom } }
    }
    var language: PromptLanguage = .zh {
        didSet { for v in views.values { v.language = language } }
    }
    var hang: TreeHang = .balls {
        didSet { for v in views.values { v.hang = hang } }
    }

    private let send: (ClientMessage) -> Void

    init(send: @escaping (ClientMessage) -> Void) {
        self.send = send
    }

    func update(_ trees: [TreeState]) {
        var seen = Set<String>()
        for t in trees {
            seen.insert(t.id)
            let v = views[t.id] ?? makeView(t.id)
            v.update(t)
        }
        for (id, v) in views where !seen.contains(id) {
            v.root.removeFromParent()
            views[id] = nil
            if gestureTree == id { gestureTree = nil }
        }
        newest = trees.last?.id
        lastLightPick = -1
    }

    private func makeView(_ id: String) -> TreeView {
        let v = TreeView(id: id) { [weak self] m in
            self?.lastSentTree = id
            self?.send(m)
        }
        v.worldToRoom = worldToRoom
        v.headRoom = headRoom
        v.language = language
        v.hang = hang
        root.addChild(v.root)
        views[id] = v
        return v
    }

    func serverError(_ reason: String, code: String?) {
        let v = lastSentTree.flatMap { views[$0] } ?? newest.flatMap { views[$0] }
        v?.serverError(reason, code: code)
    }

    func sentRecently(_ now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        views.values.contains { $0.sentRecently(now) }
    }

    func tick(_ dt: Float) {
        time += dt
        // Twice a second: the real lights go to the trees nearest the head.
        if time - lastLightPick >= 0.5 {
            lastLightPick = time
            let head = headRoom()
            let order = views.values.sorted { a, b in
                guard let h = head else { return a.id < b.id }
                return a.distance(to: h) < b.distance(to: h)
            }
            for (i, v) in order.enumerated() { v.lit = i < Self.litTrees }
        }
        for v in views.values { v.tick(dt) }
    }

    static func owns(_ entity: Entity) -> Bool {
        entity.components[TreeFoliageTag.self] != nil || entity.components[TreeBallTag.self] != nil
    }

    func dragChanged(entity: Entity, start: SIMD3<Float>, current: SIMD3<Float>) {
        let id = entity.components[TreeFoliageTag.self]?.tree ?? entity.components[TreeBallTag.self]?.tree
        if gestureTree == nil { gestureTree = id }
        guard let g = gestureTree, let v = views[g] else { return }
        v.dragChanged(entity: entity, start: start, current: current)
    }

    func dragEnded() {
        defer { gestureTree = nil }
        guard let g = gestureTree else { return }
        views[g]?.dragEnded()
    }

    func dragFinished() {
        gestureTree = nil
        for v in views.values { v.dragFinished() }
    }
}

/// One Christmas tree.
@MainActor
final class TreeView {
    let id: String
    let root = Entity()
    private let body = Entity()
    private let decoRoot = Entity()
    private let wire = ModelEntity()
    private let star = ModelEntity()
    private let starHalo = ModelEntity()
    private let lightRoot = Entity()
    private var glows: [Entity] = []
    private let status: ModelEntity

    /// World (scene) point → room point; set by RoomRenderer from the current RoomFrame.
    var worldToRoom: (SIMD3<Float>) -> Vec3 = { Vec3(Double($0.x), Double($0.y), Double(-$0.z)) }
    /// Head position in room coordinates (for turning the glow quads to the viewer).
    var headRoom: () -> Vec3? = { nil }
    /// Language of the refusal label (`state.language`).
    var language: PromptLanguage = .zh
    /// What a pinch on the branches hangs.
    var hang: TreeHang = .balls

    private let send: (ClientMessage) -> Void
    private var tree: TreeState?
    private var builtHeight: Double?
    /// Whether this tree's bulb groups and star have real point lights (TreeRenderer.litTrees).
    var lit = true {
        didSet {
            guard lit != oldValue else { return }
            lightRoot.isEnabled = lit
            if let t = tree { setStarLight(t) }
        }
    }
    /// Ball and bulb entities by id, their target positions (smoothed in tick) and look.
    private var decos: [String: ModelEntity] = [:]
    private var decoTargets: [String: SIMD3<Float>] = [:]
    private var decoLooks: [String: String] = [:]
    private var halos: [String: ModelEntity] = [:]
    private var bulbLevel: [String: Int] = [:]
    private var wireKey = ""
    private var lightsKey = ""
    private var baseTarget: SIMD3<Float>?
    private var time: Float = 0
    private var lastBulbUpdate: Float = -1
    private var nextBall = 0
    private var nextLight = 0
    private(set) var lastSentAt: TimeInterval = -.infinity

    /// The pinch in progress on the tree: the entity it started on and the start / latest scene points.
    private var gesture: (entity: Entity, start: SIMD3<Float>, current: SIMD3<Float>)?
    /// Seconds for one turn of the star.
    private static let starTurnSeconds = 7.0
    /// A pinch that moves less than this (metres) is a tap.
    private static let tapDistance: Float = 0.03
    /// Brightness steps of a lit bulb's glass (materials are cached per colour and step).
    private static let levels = 8

    init(id: String, send: @escaping (ClientMessage) -> Void) {
        self.id = id
        self.send = send
        root.name = "tree:\(id)"
        status = Drawing.labelEntity("", lineHeight: 0.03)
        status.isEnabled = false
        root.addChild(body)
        root.addChild(decoRoot)
        root.addChild(wire)
        root.addChild(starHalo)
        root.addChild(star)
        root.addChild(lightRoot)
        root.addChild(status)
    }

    /// Horizontal distance from the trunk to a room point.
    func distance(to p: Vec3) -> Double {
        guard let t = tree else { return .infinity }
        return ((p.x - t.base.x) * (p.x - t.base.x) + (p.z - t.base.z) * (p.z - t.base.z)).squareRoot()
    }

    // MARK: state

    /// Apply this tree's state; nothing happens when it is the same as last time.
    func update(_ new: TreeState) {
        guard new != tree else { return }
        tree = new
        let base = RoomFrame.roomToLocal(new.base)
        if baseTarget == nil { root.position = base }
        baseTarget = base
        if builtHeight != new.height { build(new) }
        updateDecorations(new)
        updateWire(new)
        star.isEnabled = new.star
        starHalo.isEnabled = new.star
        lastBulbUpdate = -1
    }

    func serverError(_ reason: String, code: String?) {
        guard let t = tree else { return }
        Drawing.setLabel(status, text: Prompts.refusal(code: code, reason: reason, language), lineHeight: 0.03,
                         style: .init(fontSize: 40, maxWidth: 800))
        status.position = local(t.starPosition, t) + SIMD3<Float>(0, Float(t.starRadius) + 0.08, 0)
        status.isEnabled = true
        flashUntil = Date().addingTimeInterval(2.5)
    }

    func sentRecently(_ now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool { now - lastSentAt < 1.5 }

    // MARK: per frame

    private var flashUntil: Date?

    func tick(_ dt: Float) {
        time += dt
        if let b = baseTarget { root.position = simd_mix(root.position, b, SIMD3<Float>(repeating: 1 - exp(-dt * 12))) }
        let k = 1 - exp(-dt * 18)
        for (id, e) in decos {
            guard let t = decoTargets[id] else { continue }
            e.position = simd_mix(e.position, t, SIMD3<Float>(repeating: k))
        }
        if let until = flashUntil, Date() > until { flashUntil = nil; status.isEnabled = false }
        // The star turns slowly about its own vertical axis (the halo, a sibling turned to the viewer, does not).
        // The angle comes from a clock shared by every tree, so snapshots and rebuilds never restart or jump it.
        if star.isEnabled {
            let a = Float((ProcessInfo.processInfo.systemUptime / Self.starTurnSeconds).truncatingRemainder(dividingBy: 1)) * 2 * .pi
            star.orientation = simd_quatf(angle: a, axis: SIMD3<Float>(0, 1, 0))
        }
        guard let t = tree else { return }
        // About 20 updates a second is enough for slow fairy-light fades and turning the glows.
        if time - lastBulbUpdate >= 0.05 {
            lastBulbUpdate = time
            updateBulbs(t)
        }
    }

    // MARK: gesture

    func dragChanged(entity: Entity, start: SIMD3<Float>, current: SIMD3<Float>) {
        if gesture == nil { gesture = (entity, start, current) } else { gesture?.current = current }
    }

    /// End of a pinch on the tree: a tap on a ball or bulb removes it, a tap on the branches hangs the
    /// next ball colour (or a light, per `hang`) there.
    func dragEnded() {
        defer { gesture = nil }
        guard let g = gesture, let t = tree, simd_distance(g.start, g.current) < Self.tapDistance else { return }
        if let tag = g.entity.components[TreeBallTag.self] {
            sendTree(.treeOrnamentRemove(tree: id, id: tag.id))
            return
        }
        guard g.entity.components[TreeFoliageTag.self] != nil, let spot = t.coneSpot(worldToRoom(g.start)) else { return }
        func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        let a = r(spot.angle), tt = r(min(spot.t, Tree.maxOrnamentT))
        switch hang {
        case .balls:
            let colors = OrnamentColor.allCases
            sendTree(.treeOrnamentAdd(tree: id, color: colors[nextBall % colors.count], angle: a, t: tt))
            nextBall += 1
        case .warmLights:
            sendTree(.treeLightAdd(tree: id, color: .warm, angle: a, t: tt))
        case .colourLights:
            let colors = LightColor.allCases.filter { $0 != .warm }
            sendTree(.treeLightAdd(tree: id, color: colors[nextLight % colors.count], angle: a, t: tt))
            nextLight += 1
        }
    }

    /// The gesture ended or was cancelled without an end event.
    func dragFinished() { gesture = nil }

    // MARK: building

    private func sendTree(_ m: ClientMessage) {
        lastSentAt = ProcessInfo.processInfo.systemUptime
        send(m)
    }

    /// Room point → position relative to the tree root (which sits at the base).
    private func local(_ p: Vec3, _ t: TreeState) -> SIMD3<Float> {
        RoomFrame.roomToLocal(p) - RoomFrame.roomToLocal(t.base)
    }

    /// Horizontal unit vector from the trunk to a local point (the front of the room if on the axis).
    private static func outward(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let l = simd_length(SIMD2<Float>(p.x, p.z))
        return l > 1e-5 ? SIMD3<Float>(p.x / l, 0, p.z / l) : SIMD3<Float>(0, 0, 1)
    }

    /// How far bulbs and the wire sit inside the ornament cone.
    private static func lightInset(_ t: TreeState) -> Float { 0.007 * Float(t.height) }

    private func build(_ t: TreeState) {
        builtHeight = t.height
        Shapes.removeChildren(body)
        let fir = TreeMesh.fir(height: t.height)
        let needles = ModelEntity(mesh: fir.foliage, materials: [TreeMesh.foliageMaterial])
        needles.components.set(GroundingShadowComponent(castsShadow: true))
        body.addChild(needles)
        let wood = ModelEntity(mesh: fir.wood, materials: [TreeMesh.woodMaterial])
        body.addChild(wood)
        body.addChild(ModelEntity(mesh: fir.core, materials: [TreeMesh.coreMaterial]))
        let pot = ModelEntity(mesh: fir.pot, materials: TreeMesh.potMaterials)
        pot.components.set(GroundingShadowComponent(castsShadow: true))
        body.addChild(pot)
        print("TreeRenderer: \(t.name) fir \(String(format: "%.2f", t.height)) m: \(fir.triangles) triangles, \(fir.branches) branches, \(fir.sprays) spray segments (meshes shared by trees of this height)")

        // One input target for the whole foliage: the convex hull of the ornament cone (shared per height).
        let target = Entity()
        target.name = "treeFoliage:\(id)"
        target.components.set(TreeFoliageTag(tree: id))
        target.components.set(CollisionComponent(shapes: [TreeMesh.foliageHull(height: t.height)]))
        target.components.set(InputTargetComponent())
        body.addChild(target)

        // Star: a faceted gold star on a short spike above the tip, turning slowly (tick),
        // glowing warm, with a soft halo turned to the viewer and a small warm light.
        let sr = Float(t.starRadius)
        star.model = ModelComponent(mesh: TreeMesh.star(outer: sr, inner: sr * 0.42, depth: sr * 0.5), materials: [Self.starGold])
        star.position = local(t.starPosition, t)
        Shapes.removeChildren(star)
        let spike = ModelEntity(mesh: TreeMesh.starSpike(height: t.height, length: Float(t.starPosition.y - t.tipY) + 0.01, radius: sr * 0.08),
                                materials: [Self.starGold])
        spike.position = SIMD3<Float>(0, -Float(t.starPosition.y - t.tipY) / 2, 0)
        star.addChild(spike)
        setStarLight(t)
        starHalo.model = ModelComponent(mesh: TreeMesh.plane(size: sr * 4.2), materials: [Self.starHaloMaterial])
        starHalo.position = star.position

        // Sizes of everything else follow the height: rebuild the decorations.
        for e in decos.values { e.removeFromParent() }
        for e in halos.values { e.removeFromParent() }
        decos = [:]; decoTargets = [:]; decoLooks = [:]; halos = [:]; bulbLevel = [:]
        wireKey = ""
        lightsKey = ""
    }

    /// The star's warm light, only while this tree is `lit`.
    private func setStarLight(_ t: TreeState) {
        if lit {
            var sl = PointLightComponent(color: UIColor(red: 1, green: 0.82, blue: 0.5, alpha: 1), intensity: 900 * Float(t.height),
                                         attenuationRadius: Float(t.height) * 0.45)
            sl.attenuationFalloffExponent = 2
            star.components.set(sl)
        } else {
            star.components.remove(PointLightComponent.self)
        }
    }

    private static let starGold: RealityKit.Material = {
        var gold = PhysicallyBasedMaterial()
        gold.baseColor = .init(tint: UIColor(red: 1.0, green: 0.80, blue: 0.35, alpha: 1))
        gold.metallic = 1.0
        gold.roughness = 0.28
        gold.emissiveColor = .init(color: UIColor(red: 1.0, green: 0.78, blue: 0.38, alpha: 1))
        gold.emissiveIntensity = 1.2
        return gold
    }()

    private static let starHaloMaterial: RealityKit.Material = glowMaterial(UIColor(red: 1, green: 0.85, blue: 0.5, alpha: 1), opacity: 0.55)

    // MARK: balls and bulbs

    /// Shared by every tree (keyed by colour, and for bulbs by brightness step).
    private static var ballMaterials: [OrnamentColor: RealityKit.Material] = [:]
    private static var bulbMaterials: [String: RealityKit.Material] = [:]
    private static var haloMaterials: [String: RealityKit.Material] = [:]

    /// Ball (hanging from a point just outside a branch tip, nestled into the needles) or bulb (its
    /// socket on the cone point, tip pointing out and up) for each decoration; removed ones go.
    private func updateDecorations(_ t: TreeState) {
        var seen = Set<String>()
        let h = Float(t.height)
        let slope = Float(Tree.foliageRadius / (1 - Tree.trunkHeight))
        for o in t.ornaments {
            seen.insert(o.id)
            let p = local(t.position(of: o), t)
            let out = Self.outward(p)
            if let c = o.ballColor {
                let (mesh, center) = TreeMesh.ball(radius: Float(t.ballRadius))
                // Hang it from a point a little outside the cone so the ball nestles against the tips below.
                let attach = p + out * (slope * -center.y * 0.25 + 0.002)
                let look = "ball:" + o.color
                let e = decos[o.id] ?? makeDeco(o.id, at: attach)
                if decoLooks[o.id] != look {
                    e.model = ModelComponent(mesh: mesh, materials: [ballMaterial(c), Self.capMaterial])
                    e.components.set(CollisionComponent(shapes: [ShapeResource.generateSphere(radius: Float(t.ballRadius) + 0.006).offsetBy(translation: center)]))
                    decoLooks[o.id] = look
                }
                decoTargets[o.id] = attach
            } else if o.lightColor != nil {
                let b = Float(Tree.bulbRadius) * h * 0.75
                let (mesh, center) = TreeMesh.bulb(radius: b)
                // Nestled about a centimetre into the needles, like a string wound through the tips.
                let pos = p - out * Self.lightInset(t)
                let look = "light:" + o.color
                let e = decos[o.id] ?? makeDeco(o.id, at: pos)
                if decoLooks[o.id] != look {
                    e.model = ModelComponent(mesh: mesh, materials: [bulbOff(o), Self.socketMaterial])
                    e.components.set(CollisionComponent(shapes: [ShapeResource.generateSphere(radius: max(0.014, b * 2)).offsetBy(translation: center)]))
                    decoLooks[o.id] = look
                    bulbLevel[o.id] = -1
                    halos[o.id]?.removeFromParent()
                    let halo = ModelEntity(mesh: TreeMesh.plane(size: b * 9), materials: [Self.haloMaterial(o)])
                    halo.position = center
                    halo.components.set(OpacityComponent(opacity: 0))
                    e.addChild(halo)
                    halos[o.id] = halo
                }
                // Tip out and up, a little different for each bulb.
                let tilt = Float(Tower.variation(for: o.id)) - 0.5
                let axis = simd_normalize(out * 0.85 + SIMD3<Float>(0, 0.55 + 0.3 * tilt, 0) + simd_cross(out, [0, 1, 0]) * tilt * 0.5)
                e.orientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: axis)
                decoTargets[o.id] = pos
            }
        }
        for id in decos.keys where !seen.contains(id) {
            decos[id]?.removeFromParent()
            decos[id] = nil; decoTargets[id] = nil; decoLooks[id] = nil; halos[id] = nil; bulbLevel[id] = nil
        }
        updateLights(t)
    }

    private func makeDeco(_ id: String, at p: SIMD3<Float>) -> ModelEntity {
        let e = ModelEntity()
        e.name = "treeDeco:\(id)"
        e.position = p
        e.components.set(TreeBallTag(tree: self.id, id: id))
        e.components.set(InputTargetComponent())
        e.components.set(HoverEffectComponent())
        decoRoot.addChild(e)
        decos[id] = e
        return e
    }

    /// Glossy lacquered glass; gold and silver are mirror-like.
    private static func haloMaterial(_ o: TreeOrnament) -> RealityKit.Material {
        if let m = haloMaterials[o.color] { return m }
        let m = glowMaterial(Drawing.color(hex: Tree.hex(o)), opacity: 0.9)
        haloMaterials[o.color] = m
        return m
    }

    private func ballMaterial(_ c: OrnamentColor) -> RealityKit.Material {
        if let m = Self.ballMaterials[c] { return m }
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: Drawing.color(hex: Tree.hex(c)))
        let mirror = c == .silver || c == .gold
        m.metallic = .init(floatLiteral: mirror ? 1 : 0.35)
        m.roughness = .init(floatLiteral: mirror ? 0.12 : 0.18)
        m.clearcoat = .init(floatLiteral: 1)
        m.clearcoatRoughness = .init(floatLiteral: 0.04)
        Self.ballMaterials[c] = m
        return m
    }

    private static let capMaterial: RealityKit.Material = {
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: UIColor(red: 0.82, green: 0.70, blue: 0.42, alpha: 1))
        m.metallic = 1.0
        m.roughness = 0.35
        return m
    }()

    private static let socketMaterial: RealityKit.Material = {
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: UIColor(red: 0.06, green: 0.20, blue: 0.09, alpha: 1))
        m.roughness = 0.45
        m.specular = 0.4
        return m
    }()

    private static let wireMaterial: RealityKit.Material = {
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: UIColor(red: 0.05, green: 0.17, blue: 0.08, alpha: 1))
        m.roughness = 0.4
        m.specular = 0.45
        return m
    }()

    static func glowMaterial(_ c: UIColor, opacity: Float) -> UnlitMaterial {
        var m = UnlitMaterial()
        if let tex = TreeMesh.glowTexture { m.color = .init(tint: c, texture: .init(tex)) } else { m.color = .init(tint: c) }
        m.blending = .transparent(opacity: .init(floatLiteral: opacity))
        return m
    }

    /// An unlit bulb: tinted glass, darker and slightly see-through.
    private func bulbOff(_ o: TreeOrnament) -> RealityKit.Material {
        let key = "off:" + o.color
        if let m = Self.bulbMaterials[key] { return m }
        var m = PhysicallyBasedMaterial()
        let c = Drawing.color(hex: Tree.hex(o))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        m.baseColor = .init(tint: UIColor(red: r * 0.55, green: g * 0.55, blue: b * 0.55, alpha: 1))
        m.roughness = 0.08
        m.specular = 0.9
        m.blending = .transparent(opacity: 0.8)
        Self.bulbMaterials[key] = m
        return m
    }

    /// A lit bulb at brightness step `level` (of `levels`): the colour, its hot centre washed toward white.
    private func bulbLit(_ o: TreeOrnament, level: Int) -> RealityKit.Material {
        let key = "\(o.color):\(level)"
        if let m = Self.bulbMaterials[key] { return m }
        let c = Drawing.color(hex: Tree.hex(o))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        let k = CGFloat(0.35 + 0.65 * Double(level) / Double(Self.levels - 1))
        let w: CGFloat = 0.3 * k
        let m = UnlitMaterial(color: UIColor(red: (r + (1 - r) * w) * k, green: (g + (1 - g) * w) * k, blue: (b + (1 - b) * w) * k, alpha: 1))
        Self.bulbMaterials[key] = m
        return m
    }

    /// Brightness 0…1 of a bulb now: on = full; twinkle = two slow waves at frequencies and phases of its
    /// own, so neighbours fade in and out independently like real fairy lights; off = 0.
    private func brightness(_ id: String, _ mode: TreeLights) -> Float {
        switch mode {
        case .off: return 0
        case .on: return 1
        case .twinkle:
            let v1 = Float(Tower.variation(for: id)), v2 = Float(Tower.variation(for: id + "~"))
            let s = 0.6 * sin(time * (0.7 + 0.9 * v1) + v2 * 6.28) + 0.4 * sin(time * (1.9 + 1.3 * v2) + v1 * 6.28)
            return max(0.12, min(1, 0.62 + 0.45 * s))
        }
    }

    private func updateBulbs(_ t: TreeState) {
        // Turn the glow quads (front +z) toward the viewer; without a head pose, toward the front of the room.
        let toward: SIMD3<Float>
        if let h = headRoom() {
            toward = RoomFrame.roomToLocal(h) - root.position
        } else {
            toward = SIMD3<Float>(0, 0.3, 1)
        }
        let q = simd_quatf(from: SIMD3<Float>(0, 0, 1), to: simd_normalize(toward + SIMD3<Float>(0, -Float(t.height) * 0.5, 0)))
        if t.star { starHalo.orientation = q }
        var groupLevel: [Float] = []
        for o in t.hungLights {
            guard let e = decos[o.id], let halo = halos[o.id] else { continue }
            let b = brightness(o.id, t.lights)
            groupLevel.append(b)
            let level = t.lights == .off ? -1 : Int((b * Float(Self.levels - 1)).rounded())
            if bulbLevel[o.id] != level {
                bulbLevel[o.id] = level
                e.model?.materials = [level < 0 ? bulbOff(o) : bulbLit(o, level: level), Self.socketMaterial]
            }
            halo.components.set(OpacityComponent(opacity: t.lights == .off ? 0 : 0.25 + 0.75 * b))
            // The halo is a child of the bulb: undo the bulb's own turn.
            halo.orientation = e.orientation.inverse * q
        }
        // The bulb lights brighten and dim with the average of their bulbs.
        if !glows.isEmpty, t.lights != .off {
            let avg = groupLevel.isEmpty ? 0 : groupLevel.reduce(0, +) / Float(groupLevel.count)
            for g in glows {
                guard var pl = g.components[PointLightComponent.self], let base = g.components[TreeGlowBase.self] else { continue }
                pl.intensity = base.intensity * (0.4 + 0.6 * avg)
                g.components.set(pl)
            }
        }
    }

    /// Up to 3 point lights in the tree for the lit bulbs (grouped by height), so they light up the
    /// needles around them. Real dynamic lights cost per pixel, so their number stays small.
    private func updateLights(_ t: TreeState) {
        let key = "\(t.lights)|" + t.hungLights.map { "\($0.id)\($0.color)\($0.angle)\($0.t)" }.joined(separator: "|")
        guard key != lightsKey else { return }
        lightsKey = key
        Shapes.removeChildren(lightRoot)
        glows = []
        let ls = t.hungLights
        guard t.lights != .off, !ls.isEmpty else { return }
        let sorted = ls.sorted { $0.t < $1.t }
        let groups = min(3, max(1, sorted.count / 4))
        let per = Int((Double(sorted.count) / Double(groups)).rounded(.up))
        for g in 0..<groups {
            let part = sorted[(g * per)..<min(sorted.count, (g + 1) * per)]
            guard !part.isEmpty else { continue }
            var p = SIMD3<Float>.zero
            var col = SIMD3<Float>.zero
            for o in part {
                p += local(t.position(of: o), t)
                let c = Drawing.color(hex: Tree.hex(o))
                var r: CGFloat = 0, gg: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                c.getRed(&r, green: &gg, blue: &b, alpha: &a)
                col += SIMD3<Float>(Float(r), Float(gg), Float(b))
            }
            p /= Float(part.count)
            col /= Float(part.count)
            // Pull the light in toward the trunk a little so it glows through the branches.
            p = SIMD3<Float>(p.x * 0.75, p.y, p.z * 0.75)
            let e = Entity()
            e.position = p
            let intensity = min(1800, 140 * Float(part.count)) * Float(t.height)
            var pl = PointLightComponent(color: UIColor(red: CGFloat(col.x), green: CGFloat(col.y), blue: CGFloat(col.z), alpha: 1),
                                         intensity: intensity, attenuationRadius: Float(t.height) * 0.5)
            pl.attenuationFalloffExponent = 2
            e.components.set(pl)
            e.components.set(TreeGlowBase(intensity: intensity))
            lightRoot.addChild(e)
            glows.append(e)
        }
    }

    /// The wire: one dark green tube along every path between lights hung one after the other.
    private func updateWire(_ t: TreeState) {
        let key = t.hungLights.map { "\($0.id)\($0.angle)\($0.t)" }.joined(separator: "|")
        guard key != wireKey else { return }
        wireKey = key
        let paths = t.wires.map { path in path.map { p -> SIMD3<Float> in
            let l = local(p, t)
            return l - Self.outward(l) * Self.lightInset(t)
        } }
        if let mesh = TreeMesh.wires(paths, radius: max(0.0009, 0.0011 * Float(t.height))) {
            wire.model = ModelComponent(mesh: mesh, materials: [Self.wireMaterial])
            wire.isEnabled = true
        } else {
            wire.model = nil
            wire.isEnabled = false
        }
    }
}

/// The full intensity of a tree glow light (it is dimmed with its bulbs while twinkling).
struct TreeGlowBase: Component { var intensity: Float }
