// RealityKit side of the props' looks: PropGeo → MeshResource, the painted textures (PropTextures) generated
// once in the background and cached, the physically based materials, and the entity of each prop (a ball, a
// balloon's body and knot, a die, the dice cup, the tray, a shadow blob). PropRenderer places and moves them;
// the Mac preview harness renders the same entities offscreen. Meshes and materials are cached per variant.

import CoreGraphics
import Foundation
import ImageIO
import RealityKit
import RoomCore
#if canImport(UIKit)
import UIKit
typealias PropColor = UIColor
#else
import AppKit
typealias PropColor = NSColor
#endif

extension PropGeo {
    func descriptor(_ name: String, material: UInt32 = 0) -> MeshDescriptor {
        var d = MeshDescriptor(name: name)
        d.positions = MeshBuffers.Positions(positions)
        d.normals = MeshBuffers.Normals(normals)
        d.tangents = MeshBuffers.Tangents(tangents)
        d.bitangents = MeshBuffers.Tangents(bitangents)
        d.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        d.primitives = .triangles(indices)
        d.materials = .allFaces(material)
        return d
    }
}

/// The painted textures, generated off the main thread the first time they are needed, then kept.
@MainActor
enum PropArt {
    enum Key: String, CaseIterable, Sendable {
        case soccer, basketball, beach, tennis, bouncy, latex, foil, die, leather, felt, wood
    }

    private static var images: [Key: PropImages] = [:]
    private static var started = false
    /// Called on the main actor each time a texture set becomes ready.
    static var onReady: [() -> Void] = []

    static func image(_ k: Key) -> PropImages? { images[k] }

    /// Start generating everything (the small things first). Safe to call more than once.
    static func preload() {
        guard !started else { return }
        started = true
        let order: [Key] = [.die, .latex, .felt, .wood, .leather, .bouncy, .tennis, .beach, .foil, .soccer, .basketball]
        Task.detached(priority: .userInitiated) {
            for k in order {
                let img = cachedOrGenerate(k)
                await MainActor.run {
                    images[k] = img
                    PropLook.invalidate()
                    for f in onReady { f() }
                }
            }
        }
    }

    /// Synchronous, for the preview harness.
    static func loadNow() {
        for k in Key.allCases where images[k] == nil { images[k] = generate(k) }
        started = true
        PropLook.invalidate()
    }

    /// Painting the big ball maps takes several seconds in a Debug build, so they are kept on disk (Caches) and
    /// read back on later launches. Bump the version when a painter changes.
    nonisolated static let cacheVersion = 1

    nonisolated static func cachedOrGenerate(_ k: Key) -> PropImages {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return generate(k) }
        let dir = caches.appendingPathComponent("PropArt-v\(cacheVersion)", isDirectory: true)
        let names = ["base", "normal", "roughness"].map { dir.appendingPathComponent("\(k.rawValue).\($0).png") }
        func load(_ u: URL) -> CGImage? {
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        if fm.fileExists(atPath: names[0].path) {
            let img = PropImages(base: load(names[0]), normal: load(names[1]), roughness: load(names[2]))
            if img.base != nil { return img }
        }
        let img = generate(k)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for (cg, u) in zip([img.base, img.normal, img.roughness], names) {
            guard let cg, let d = CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(d, cg, nil)
            CGImageDestinationFinalize(d)
        }
        return img
    }

    nonisolated static func generate(_ k: Key) -> PropImages {
        switch k {
        case .soccer: PropTextures.soccer()
        case .basketball: PropTextures.basketball()
        case .beach: PropTextures.beach()
        case .tennis: PropTextures.tennis()
        case .bouncy: PropTextures.bouncy()
        case .latex: PropTextures.latex()
        case .foil: PropTextures.foil()
        case .die: PropTextures.dieAtlas()
        case .leather: PropTextures.cupLeather()
        case .felt: PropTextures.felt()
        case .wood: PropTextures.trayWood()
        }
    }

    private static var textures: [String: TextureResource] = [:]

    static func texture(_ k: Key, _ which: KeyPath<PropImages, CGImage?>, semantic: TextureResource.Semantic) -> TextureResource? {
        let name = "\(k.rawValue).\(semantic)"
        if let t = textures[name] { return t }
        guard let cg = images[k]?[keyPath: which] else { return nil }
        guard let t = try? TextureResource(image: cg, options: .init(semantic: semantic, mipmapsMode: .allocateAndGenerateAll)) else { return nil }
        textures[name] = t
        return t
    }
}

/// Meshes, materials and entities of the props.
@MainActor
enum PropLook {
    // MARK: colours

    static func color(hex: String) -> PropColor {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt32(s, radix: 16) ?? 0x888888
        return PropColor(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> PropColor { PropColor(red: r, green: g, blue: b, alpha: 1) }

    // MARK: caches

    private static var meshes: [String: MeshResource] = [:]
    private static var materials: [String: [RealityKit.Material]] = [:]

    /// Materials are rebuilt when a texture arrives.
    static func invalidate() { materials = [:] }

    static func mesh(_ key: String, _ parts: @autoclosure () -> [(PropGeo, UInt32)]) -> MeshResource? {
        if let m = meshes[key] { return m }
        let ds = parts().enumerated().map { i, p in p.0.descriptor("\(key).\(i)", material: p.1) }
        guard let m = try? MeshResource.generate(from: ds) else { return nil }
        meshes[key] = m
        return m
    }

    private static func cached(_ key: String, _ make: () -> [RealityKit.Material]) -> [RealityKit.Material] {
        if let m = materials[key] { return m }
        let m = make()
        materials[key] = m
        return m
    }

    /// A physically based material with an optional painted texture set.
    static func pbr(_ art: PropArt.Key?, tint: PropColor = .white, roughness: Float = 0.5, metallic: Float = 0,
                    clearcoat: Float = 0, clearcoatRoughness: Float = 0.1, specular: Float = 0.5,
                    useRoughnessMap: Bool = true, useNormalMap: Bool = true, opacity: Float = 1,
                    sheen: PropColor? = nil, repeatTexture: Bool = true) -> PhysicallyBasedMaterial {
        var m = PhysicallyBasedMaterial()
        let sd = MTLSamplerDescriptor()
        sd.sAddressMode = repeatTexture ? .repeat : .clampToEdge
        sd.tAddressMode = repeatTexture ? .repeat : .clampToEdge
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.maxAnisotropy = 8
        let sampler = MaterialParameters.Texture.Sampler(sd)
        if let art, let t = PropArt.texture(art, \.base, semantic: .color) {
            m.baseColor = .init(tint: tint, texture: .init(t, sampler: sampler))
        } else {
            m.baseColor = .init(tint: tint)
        }
        if let art, useNormalMap, let t = PropArt.texture(art, \.normal, semantic: .normal) {
            m.normal = .init(texture: .init(t, sampler: sampler))
        }
        if let art, useRoughnessMap, let t = PropArt.texture(art, \.roughness, semantic: .scalar) {
            m.roughness = .init(scale: 1, texture: .init(t, sampler: sampler))
        } else {
            m.roughness = .init(floatLiteral: roughness)
        }
        m.metallic = .init(floatLiteral: metallic)
        m.specular = .init(floatLiteral: specular)
        if clearcoat > 0 {
            m.clearcoat = .init(floatLiteral: clearcoat)
            m.clearcoatRoughness = .init(floatLiteral: clearcoatRoughness)
        }
        if let sheen { m.sheen = .init(tint: sheen) }
        if opacity < 1 { m.blending = .transparent(opacity: .init(floatLiteral: opacity)) }
        return m
    }

    static let goldTint = rgb(0.86, 0.66, 0.30)

    static func gold() -> RealityKit.Material {
        cached("gold") { [pbr(nil, tint: goldTint, roughness: 0.24, metallic: 1, clearcoat: 0.3, clearcoatRoughness: 0.08)] }[0]
    }

    // MARK: balls

    static func ballMaterial(_ v: BallVariant) -> RealityKit.Material {
        cached("ball.\(v.rawValue)") {
            switch v {
            case .soccer:
                return [pbr(.soccer, roughness: 0.38, clearcoat: 0.35, clearcoatRoughness: 0.25, specular: 0.5)]
            case .basketball:
                return [pbr(.basketball, roughness: 0.62, specular: 0.35)]
            case .beach:
                return [pbr(.beach, roughness: 0.22, clearcoat: 1, clearcoatRoughness: 0.04, specular: 0.6, opacity: 0.94)]
            case .tennis:
                return [pbr(.tennis, roughness: 0.95, specular: 0.2)]
            case .bouncy:
                return [pbr(.bouncy, roughness: 0.14, clearcoat: 1, clearcoatRoughness: 0.03, specular: 0.7)]
            }
        }[0]
    }

    static func ballMesh(_ v: BallVariant) -> MeshResource? {
        let r = Float(Props.ball(v).radius)
        let seg = v == .soccer || v == .basketball || v == .beach ? 96 : 48
        return mesh("ball.\(v.rawValue)", [(PropGeo.sphere(radius: r, segments: seg, rings: seg / 2), 0)])
    }

    /// A ball: the sphere (local frame = the server's ball frame), plus the beach ball's valve.
    static func ball(_ v: BallVariant) -> Entity {
        let root = Entity()
        let body = ModelEntity()
        body.name = "body"
        if let m = ballMesh(v) { body.model = ModelComponent(mesh: m, materials: [ballMaterial(v)]) }
        root.addChild(body)
        if v == .beach, let vm = mesh("valve", [(PropGeo.valve(), 0)]) {
            let valve = ModelEntity(mesh: vm, materials: [cached("valve") { [pbr(nil, tint: rgb(0.97, 0.97, 0.95), roughness: 0.3, clearcoat: 0.6, opacity: 0.97)] }[0]])
            valve.name = "valve"
            let d = PropTextures.beachValveDir
            let dir = SIMD3<Float>(Float(d.x), Float(d.y), Float(d.z))
            valve.position = dir * Float(Props.ball(.beach).radius)
            valve.orientation = simd_quatf(from: [0, 1, 0], to: dir)
            root.addChild(valve)
        }
        return root
    }

    /// Refresh the materials after textures arrived.
    static func restyle(ball e: Entity, _ v: BallVariant) {
        if let body = e.findEntity(named: "body") as? ModelEntity { body.model?.materials = [ballMaterial(v)] }
    }

    // MARK: balloons

    static func balloonMaterials(_ c: BalloonColor, _ shape: BalloonShape) -> [RealityKit.Material] {
        cached("balloon.\(c.rawValue).\(shape.rawValue)") {
            let tint = color(hex: c.hex)
            let gold = c == .gold
            let body: RealityKit.Material
            if shape == .heart {
                // Foil: metal under a coloured lacquer, crinkled near the seam.
                body = pbr(.foil, tint: gold ? goldTint : tint, roughness: 0.17, metallic: gold ? 1 : 0.8,
                           clearcoat: 1, clearcoatRoughness: 0.05, specular: 0.8, repeatTexture: false)
            } else if gold {
                body = pbr(.latex, tint: goldTint, roughness: 0.2, metallic: 0.95, clearcoat: 1, clearcoatRoughness: 0.05)
            } else {
                body = pbr(.latex, tint: tint, roughness: 0.34, clearcoat: 1, clearcoatRoughness: 0.06, specular: 0.55, opacity: 0.9)
            }
            let knot = pbr(.latex, tint: gold ? goldTint : tint, roughness: 0.4, metallic: gold ? 0.8 : 0, clearcoat: 0.6, specular: 0.5)
            return [body, knot]
        }
    }

    static let heartSize = (w: Float(Props.balloonHeart.width), h: Float(Props.balloonHeart.height), t: Float(Props.balloonHeart.thickness))

    /// A balloon's body and knot (centre at the server's balloon centre, knot down local −y). The string is drawn
    /// apart (it hangs in the room, not in the balloon's frame).
    static func balloon(_ c: BalloonColor, _ shape: BalloonShape) -> Entity {
        let root = Entity()
        let key = "balloon.\(shape.rawValue)"
        let parts: (PropGeo, PropGeo) = {
            if shape == .heart {
                let h = PropGeo.heartBalloon(w: heartSize.w, h: heartSize.h, th: heartSize.t)
                return (h.body, h.knot)
            }
            let r = PropGeo.roundBalloon(radius: Float(Props.balloonRadius))
            return (r.body, r.knot)
        }()
        let mats = balloonMaterials(c, shape)
        if let m = mesh(key, [(parts.0, 0), (parts.1, 1)]) {
            let e = ModelEntity(mesh: m, materials: mats)
            e.name = "body"
            root.addChild(e)
        }
        return root
    }

    static func restyle(balloon e: Entity, _ c: BalloonColor, _ shape: BalloonShape) {
        if let body = e.findEntity(named: "body") as? ModelEntity { body.model?.materials = balloonMaterials(c, shape) }
    }

    /// A curling ribbon: satin white.
    static func stringMaterial() -> RealityKit.Material {
        cached("string") { [pbr(nil, tint: rgb(0.93, 0.92, 0.9), roughness: 0.42, specular: 0.45, sheen: rgb(1, 1, 1))] }[0]
    }

    static func stringMesh() -> MeshResource? { mesh("string", [(PropGeo.stringSegment(), 0)]) }

    // MARK: dice

    static func dieMaterial() -> RealityKit.Material {
        cached("die") { [pbr(.die, roughness: 0.14, clearcoat: 0.9, clearcoatRoughness: 0.04, specular: 0.6, repeatTexture: false)] }[0]
    }

    static func die() -> ModelEntity {
        let e = ModelEntity()
        if let m = mesh("die", [(PropGeo.die(), 0)]) { e.model = ModelComponent(mesh: m, materials: [dieMaterial()]) }
        return e
    }

    static func cupMaterials() -> [RealityKit.Material] {
        cached("cup") {
            [pbr(.leather, tint: color(hex: DiceSpec.cupColor), roughness: 0.32, clearcoat: 0.9, clearcoatRoughness: 0.12, specular: 0.5),
             pbr(.felt, tint: rgb(0.26, 0.05, 0.06), roughness: 1, specular: 0.05, sheen: rgb(0.55, 0.2, 0.2)),
             gold()]
        }
    }

    /// The cup, its rim at the local origin, axis +y.
    static func cup() -> ModelEntity {
        let e = ModelEntity()
        let parts = PropGeo.diceCup()
        if let m = mesh("cup", [(parts.body, 0), (parts.lining, 1), (parts.gold, 2)]) {
            e.model = ModelComponent(mesh: m, materials: cupMaterials())
        }
        return e
    }

    static func trayMaterials() -> [RealityKit.Material] {
        cached("tray") {
            [pbr(.wood, tint: color(hex: DiceSpec.trayColor), roughness: 0.25, clearcoat: 1, clearcoatRoughness: 0.06, specular: 0.5),
             pbr(.felt, tint: color(hex: DiceSpec.trayFeltColor), roughness: 1, specular: 0.05, sheen: rgb(0.3, 0.6, 0.4)),
             gold()]
        }
    }

    /// The tray, its bottom centre at the local origin.
    static func tray() -> ModelEntity {
        let e = ModelEntity()
        let parts = PropGeo.diceTray()
        if let m = mesh("tray", [(parts.wood, 0), (parts.felt, 1), (parts.gold, 2)]) {
            e.model = ModelComponent(mesh: m, materials: trayMaterials())
        }
        return e
    }

    // MARK: shadow

    private static var shadowTexture: TextureResource?

    static func shadowMaterial() -> RealityKit.Material {
        cached("shadow") {
            var m = UnlitMaterial()
            if shadowTexture == nil, let cg = PropTextures.shadowBlob() {
                shadowTexture = try? TextureResource(image: cg, options: .init(semantic: .color))
            }
            if let t = shadowTexture { m.color = .init(tint: .black, texture: .init(t)) } else { m.color = .init(tint: .black) }
            m.blending = .transparent(opacity: .init(floatLiteral: 0.55))
            return [m]
        }[0]
    }

    /// A 1 × 1 soft dark disc lying flat (scale it to the prop's size).
    static func shadow() -> ModelEntity {
        let e = ModelEntity()
        if let m = mesh("shadow", [(PropGeo.blob(), 0)]) { e.model = ModelComponent(mesh: m, materials: [shadowMaterial()]) }
        return e
    }

    // MARK: highlight

    /// The look a prop gets while a hand could grab it: its materials with a faint warm glow.
    static func glowing(_ ms: [RealityKit.Material]) -> [RealityKit.Material] {
        ms.map { m in
            guard var p = m as? PhysicallyBasedMaterial else { return m }
            p.emissiveColor = .init(color: rgb(1, 0.82, 0.5))
            p.emissiveIntensity = 0.22
            return p
        }
    }
}
