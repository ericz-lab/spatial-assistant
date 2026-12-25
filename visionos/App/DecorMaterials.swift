// The decorations' shared meshes and materials (DecorRenderer). Every model is cached per kind and size (frames also
// per style, mat and aspect), every material per slot (the moulding per style, the felt per size), so 60 items of a
// few kinds cost a handful of meshes and textures. Building is slow in places (a wreath has ~31k triangles, the 福
// texture is painted per pixel), so it runs off the main thread, one model at a time: `model(_:)` returns nil until
// the model is ready and calls `onReady` when it is. Only the RealityKit resources are made on the main actor.

import CoreGraphics
import Foundation
import Metal
import RealityKit
import RoomCore
import UIKit

/// What a model is made from: the same key, the same mesh.
struct DecorModelKey: Hashable, Sendable {
    var kind: DecorKind
    var size: DecorSize
    var style: FrameStyle?
    var mat: Bool
    /// Frame aspect in thousandths (frames only).
    var aspect: Int

    init(_ d: DecorState) {
        kind = d.kind; size = d.size
        style = d.kind == .frame ? d.style : nil
        mat = d.kind == .frame && d.mat
        aspect = d.kind == .frame ? Int((Decor.clampFrameAspect(d.aspect) * 1000).rounded()) : 0
    }
}

/// Which material a slot uses (the moulding depends on the frame style, the felt on the stocking size).
enum DecorMatKey: Hashable, Sendable {
    case slot(DecorSlot)
    case moulding(FrameStyle)
    case felt(DecorSize)
}

/// A part ready for MeshDescriptor (tangents computed off the main thread).
struct DecorPreparedPart: Sendable {
    var slot: DecorSlot
    var positions: [SIMD3<Float>]
    var normals: [SIMD3<Float>]
    var uvs: [SIMD2<Float>]
    var tangents: [SIMD3<Float>]
    var bitangents: [SIMD3<Float>]
    var indices: [UInt32]

    init(_ slot: DecorSlot, _ p: DecorPart) {
        self.slot = slot
        positions = p.positions; normals = p.normals; uvs = p.uvs; indices = p.indices
        (tangents, bitangents) = p.tangentFrames()
    }
}

struct DecorPreparedModel: Sendable {
    var parts: [DecorPreparedPart]
    var triangles: Int
    var shadow: CGImage?
}

/// Everything the off-main build produces for one key.
struct DecorBuild: Sendable {
    var body: DecorPreparedModel
    /// Clock hands: hour, minute, second.
    var hands: [DecorPreparedModel]
    var maps: [DecorMatKey: DecorMaps]
}

/// A model ready to show: the body mesh with its slots (in material order) and the clock hands.
struct DecorBuilt {
    var mesh: MeshResource
    var slots: [DecorSlot]
    var materials: [RealityKit.Material]
    var hands: [(mesh: MeshResource, materials: [RealityKit.Material])]
    var triangles: Int
}

@MainActor
final class DecorLibrary {
    /// A model finished building (look at `model(_:)` again).
    var onReady: () -> Void = {}

    private var built: [DecorModelKey: DecorBuilt] = [:]
    private var queue: [DecorModelKey] = []
    private var queued = Set<DecorModelKey>()
    private var running = false
    private var materials: [DecorMatKey: RealityKit.Material] = [:]

    /// The model for this item, or nil while it is being built (it is queued then).
    func model(_ d: DecorState) -> DecorBuilt? {
        let key = DecorModelKey(d)
        if let b = built[key] { return b }
        if !queued.contains(key) {
            queued.insert(key)
            queue.append(key)
            pump()
        }
        return nil
    }

    /// The material behind an empty frame (also shown while a picture loads the first time).
    var emptyPicture: RealityKit.Material? { materials[.slot(.picture)] }

    private func pump() {
        guard !running, !queue.isEmpty else { return }
        running = true
        let key = queue.removeFirst()
        let have = Set(materials.keys)
        Task { @MainActor in
            let b = await Task.detached(priority: .userInitiated) { Self.build(key, have: have) }.value
            self.install(key, b)
            self.running = false
            self.onReady()
            self.pump()
        }
    }

    private func install(_ key: DecorModelKey, _ b: DecorBuild) {
        for (k, maps) in b.maps where materials[k] == nil { materials[k] = Self.material(k, maps) }
        func make(_ m: DecorPreparedModel) -> (MeshResource, [DecorSlot], [RealityKit.Material])? {
            var descs: [MeshDescriptor] = []
            var slots: [DecorSlot] = []
            var mats: [RealityKit.Material] = []
            for (i, p) in m.parts.enumerated() {
                var d = MeshDescriptor(name: "decor-\(p.slot)")
                d.positions = MeshBuffers.Positions(p.positions)
                d.normals = MeshBuffers.Normals(p.normals)
                d.textureCoordinates = MeshBuffers.TextureCoordinates(p.uvs)
                d.tangents = MeshBuffers.Tangents(p.tangents)
                d.bitangents = MeshBuffers.Tangents(p.bitangents)
                d.primitives = .triangles(p.indices)
                d.materials = .allFaces(UInt32(i))
                descs.append(d)
                slots.append(p.slot)
                if p.slot == .shadow {
                    mats.append(Self.shadowMaterial(m.shadow))
                } else {
                    mats.append(materials[Self.matKey(p.slot, key)] ?? SimpleMaterial(color: .gray, isMetallic: false))
                }
            }
            guard let mesh = try? MeshResource.generate(from: descs) else { return nil }
            return (mesh, slots, mats)
        }
        guard let body = make(b.body) else { return }
        let hands = b.hands.compactMap { make($0) }.map { (mesh: $0.0, materials: $0.2) }
        built[key] = DecorBuilt(mesh: body.0, slots: body.1, materials: body.2, hands: hands,
                                triangles: b.body.triangles + b.hands.reduce(0) { $0 + $1.triangles })
        let name = key.kind == .frame ? "\(key.kind) \(key.size) \(key.style?.rawValue ?? "") mat \(key.mat) aspect \(key.aspect)" : "\(key.kind) \(key.size)"
        print("DecorRenderer: \(name): \(built[key]!.triangles) triangles (shared by every item like it)")
    }

    // MARK: off the main thread

    nonisolated static func matKey(_ slot: DecorSlot, _ key: DecorModelKey) -> DecorMatKey {
        switch slot {
        case .moulding: .moulding(key.style ?? .wood)
        case .felt: .felt(key.size)
        default: .slot(slot)
        }
    }

    nonisolated static func build(_ key: DecorModelKey, have: Set<DecorMatKey>) -> DecorBuild {
        var hands: [DecorModel] = []
        let model: DecorModel
        switch key.kind {
        case .frame: model = DecorMesh.frame(key.size, style: key.style ?? .wood, mat: key.mat, aspect: Double(key.aspect) / 1000)
        case .wreath: model = DecorMesh.wreath(key.size)
        case .clock:
            let c = DecorMesh.clock(key.size)
            model = c.body
            hands = [c.hour, c.minute, c.second]
        case .knot: model = DecorMesh.knot(key.size)
        case .fu: model = DecorMesh.fu(key.size)
        case .stocking: model = DecorMesh.stocking(key.size)
        case .bunting: model = DecorMesh.bunting(key.size)
        }
        func prepare(_ m: DecorModel, shadow: Bool) -> DecorPreparedModel {
            let img = shadow ? DecorTextures.shadow(triangles: m.silhouette(), rect: m.shadowRect, depth: m.shadowDepth,
                                                    maxPixels: m.shadowRect.width > 1 ? 512 : 256) : nil
            return DecorPreparedModel(parts: m.parts.map { DecorPreparedPart($0.slot, $0.part) }, triangles: m.triangles, shadow: img)
        }
        var maps: [DecorMatKey: DecorMaps] = [:]
        var memo: [String: DecorMaps] = [:]
        func once(_ name: String, _ f: () -> DecorMaps) -> DecorMaps {
            if let m = memo[name] { return m }
            let m = f()
            memo[name] = m
            return m
        }
        let slots = Set(model.parts.map(\.slot) + hands.flatMap { $0.parts.map(\.slot) })
        // An empty frame shows the backing paper: frames always need it.
        for slot in slots.union(key.kind == .frame ? [.picture] : []) where slot != .shadow {
            let k = matKey(slot, key)
            guard !have.contains(k), maps[k] == nil else { continue }
            maps[k] = textures(k, once: once)
        }
        return DecorBuild(body: prepare(model, shadow: true), hands: hands.map { prepare($0, shadow: false) }, maps: maps)
    }

    /// The painted maps a material needs (empty where constants do).
    nonisolated static func textures(_ k: DecorMatKey, once: (String, () -> DecorMaps) -> DecorMaps) -> DecorMaps {
        switch k {
        case .moulding(let s):
            switch s {
            case .wood: return DecorTextures.wood()
            case .gold: return DecorTextures.gold(bands: DecorMesh.goldBands)
            case .black: return once("lacquer") { DecorTextures.lacquer() }
            case .white: return DecorTextures.paint()
            }
        case .felt(let size):
            let l = DecorMesh.stockingLayout(size)
            return DecorTextures.stocking(heelU: l.heelU, toeU: l.toeU)
        case .slot(let slot):
            switch slot {
            case .mat: return DecorTextures.matBoard()
            case .picture: return DecorTextures.backingPaper()
            case .glass, .clockGlass: return DecorMaps()
            case .needles: return DecorMaps(color: DecorTextures.needles())
            case .cone: return DecorTextures.coneScale()
            case .ribbon: return DecorTextures.ribbon()
            case .clockCase: return once("lacquer") { DecorTextures.lacquer() }
            case .dial: return DecorMaps(color: DecorTextures.clockDial())
            case .cord: return DecorTextures.cord(gold: false)
            case .cordGold: return DecorTextures.cord(gold: true)
            case .tassel: return DecorMaps(color: DecorTextures.tassel())
            case .fuPaper: return DecorTextures.fu()
            case .furBase, .furShell1, .furShell2, .furShell3: return once("fur") { DecorTextures.fur() }
            case .flag0, .flag1, .flag2, .flag3, .flag4: return once("flag") { DecorTextures.flag() }
            case .twine: return DecorTextures.twine()
            default: return DecorMaps()
            }
        }
    }

    // MARK: materials

    private static func texture(_ img: CGImage?, _ semantic: TextureResource.Semantic) -> TextureResource? {
        guard let img else { return nil }
        return try? TextureResource(image: img, options: .init(semantic: semantic, mipmapsMode: .allocateAndGenerateAll))
    }

    private static func sampler(clamp: Bool) -> MaterialParameters.Texture.Sampler {
        let sd = MTLSamplerDescriptor()
        sd.sAddressMode = clamp ? .clampToEdge : .repeat
        sd.tAddressMode = clamp ? .clampToEdge : .repeat
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.maxAnisotropy = 8
        return .init(sd)
    }

    static func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UIColor { UIColor(red: r, green: g, blue: b, alpha: 1) }

    /// A physically based material from painted maps (missing maps: the constants given).
    static func pbr(_ maps: DecorMaps, tint: UIColor = .white, roughness: Float, metallic: Float = 0, clamp: Bool = false,
                    clearcoat: Float = 0, clearcoatRoughness: Float = 0.1, sheen: UIColor? = nil, specular: Float? = nil) -> PhysicallyBasedMaterial {
        var m = PhysicallyBasedMaterial()
        let s = sampler(clamp: clamp)
        if let t = texture(maps.color, .color) {
            m.baseColor = .init(tint: tint, texture: .init(t, sampler: s))
        } else {
            m.baseColor = .init(tint: tint)
        }
        if let t = texture(maps.roughness, .raw) {
            m.roughness = .init(scale: 1, texture: .init(t, sampler: s))
        } else {
            m.roughness = .init(floatLiteral: roughness)
        }
        if let t = texture(maps.metallic, .raw) {
            m.metallic = .init(scale: 1, texture: .init(t, sampler: s))
        } else {
            m.metallic = .init(floatLiteral: metallic)
        }
        if let t = texture(maps.normal, .normal) { m.normal = .init(texture: .init(t, sampler: s)) }
        if clearcoat > 0 {
            m.clearcoat = .init(floatLiteral: clearcoat)
            m.clearcoatRoughness = .init(floatLiteral: clearcoatRoughness)
        }
        if let sheen { m.sheen = .init(tint: sheen) }
        if let specular { m.specular = .init(floatLiteral: specular) }
        return m
    }

    /// Clear glass: barely there (6 % white), smooth and fully specular, so it shows the room's reflections without
    /// hiding the picture. (An opacity map here rendered the pane opaque, so the opacity is a constant.)
    private static func glass(_ maps: DecorMaps) -> RealityKit.Material {
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: .white)
        m.roughness = 0.03
        m.metallic = 0.0
        m.specular = 1.0
        m.blending = .transparent(opacity: 0.06)
        return m
    }

    private static func alphaTested(_ maps: DecorMaps, tint: UIColor = .white, threshold: Float, roughness: Float, doubleSided: Bool,
                                    clamp: Bool = false, sheen: UIColor? = nil) -> RealityKit.Material {
        var m = pbr(maps, tint: tint, roughness: roughness, clamp: clamp, sheen: sheen, specular: 0.3)
        m.opacityThreshold = threshold
        if doubleSided { m.faceCulling = .none }
        return m
    }

    static func shadowMaterial(_ img: CGImage?) -> RealityKit.Material {
        var m = UnlitMaterial()
        if let t = texture(img, .color) {
            m.color = .init(tint: .black, texture: .init(t, sampler: sampler(clamp: true)))
            m.blending = .transparent(opacity: 1.0)
        } else {
            m.color = .init(tint: .black)
            m.blending = .transparent(opacity: 0.0)
        }
        return m
    }

    static func material(_ k: DecorMatKey, _ maps: DecorMaps) -> RealityKit.Material {
        switch k {
        case .moulding(let s):
            switch s {
            case .wood: return pbr(maps, roughness: 0.5, clearcoat: 0.25, clearcoatRoughness: 0.35)
            case .gold: return pbr(maps, roughness: 0.3, metallic: 1)
            case .black: return pbr(maps, tint: color(0.028, 0.028, 0.03), roughness: 0.32, clearcoat: 0.7, clearcoatRoughness: 0.12)
            case .white: return pbr(maps, roughness: 0.45)
            }
        case .felt: return pbr(maps, roughness: 0.92, clamp: true, sheen: color(0.55, 0.25, 0.25), specular: 0.25)
        case .slot(let slot):
            switch slot {
            case .moulding, .felt: return pbr(maps, roughness: 0.5)
            case .backing: return pbr(maps, tint: color(0.55, 0.48, 0.38), roughness: 0.9)
            case .mat: return pbr(maps, roughness: 0.9, specular: 0.3)
            case .matCore: return pbr(maps, tint: color(0.98, 0.97, 0.95), roughness: 0.85, specular: 0.3)
            case .picture: return pbr(maps, roughness: 0.9, specular: 0.25)
            case .glass, .clockGlass: return glass(maps)
            case .needles: return alphaTested(maps, threshold: 0.4, roughness: 0.6, doubleSided: false, sheen: nil)
            case .wreathCore: return pbr(maps, tint: color(0.05, 0.11, 0.06), roughness: 1, specular: 0.1)
            case .berry: return pbr(maps, tint: color(0.60, 0.02, 0.03), roughness: 0.18, clearcoat: 1, clearcoatRoughness: 0.05)
            case .cone: return pbr(maps, roughness: 0.8, clamp: true)
            case .coneBody: return pbr(maps, tint: color(0.18, 0.10, 0.06), roughness: 0.9)
            case .baubleGold: return pbr(maps, tint: color(1.0, 0.78, 0.40), roughness: 0.15, metallic: 1)
            case .baubleRed: return pbr(maps, tint: color(0.60, 0.03, 0.05), roughness: 0.15, metallic: 0.35, clearcoat: 1, clearcoatRoughness: 0.04)
            case .baubleCap: return pbr(maps, tint: color(0.82, 0.70, 0.42), roughness: 0.35, metallic: 1)
            case .ribbon: return pbr(maps, roughness: 0.35, clamp: false, sheen: color(0.9, 0.45, 0.45))
            case .clockCase: return pbr(maps, tint: color(0.03, 0.03, 0.032), roughness: 0.38, clearcoat: 0.5, clearcoatRoughness: 0.15)
            case .clockBezel: return pbr(maps, tint: color(0.85, 0.68, 0.40), roughness: 0.25, metallic: 1)
            case .dial: return pbr(maps, roughness: 0.35, clamp: true, specular: 0.5)
            case .handBlack: return pbr(maps, tint: color(0.03, 0.03, 0.035), roughness: 0.35, metallic: 0.6)
            case .handRed: return pbr(maps, tint: color(0.75, 0.05, 0.03), roughness: 0.35, clearcoat: 0.6)
            case .cord: return pbr(maps, roughness: 0.42, sheen: color(0.9, 0.4, 0.4))
            case .cordGold: return pbr(maps, roughness: 0.3, metallic: 1)
            case .bead: return pbr(maps, tint: color(0.12, 0.42, 0.28), roughness: 0.12, clearcoat: 1, clearcoatRoughness: 0.03, specular: 0.8)
            case .tassel: return alphaTested(maps, threshold: 0.5, roughness: 0.45, doubleSided: true, sheen: color(0.9, 0.4, 0.4))
            case .fuPaper: return pbr(maps, roughness: 0.8, clamp: true)
            case .furBase: return pbr(DecorMaps(normal: maps.normal), tint: color(0.84, 0.83, 0.80), roughness: 0.95, specular: 0.2)
            case .furShell1: return alphaTested(maps, threshold: 0.45, roughness: 0.95, doubleSided: false)
            case .furShell2: return alphaTested(maps, threshold: 0.58, roughness: 0.95, doubleSided: false)
            case .furShell3: return alphaTested(maps, threshold: 0.70, roughness: 0.95, doubleSided: false)
            case .flag0, .flag1, .flag2, .flag3, .flag4:
                let hex = Decor.buntingColors[slot.rawValue - DecorSlot.flag0.rawValue]
                return pbr(maps, tint: Drawing.color(hex: hex), roughness: 0.85, clamp: true, specular: 0.3)
            case .twine: return pbr(maps, roughness: 0.9)
            case .shadow: return shadowMaterial(nil)
            }
        }
    }

    /// A picture in a frame: satin photo paper (behind the glass), the sampler clamping the margin under the lip.
    static func pictureMaterial(_ t: TextureResource) -> RealityKit.Material {
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: .white, texture: .init(t, sampler: sampler(clamp: true)))
        m.roughness = 0.55
        m.specular = 0.35
        return m
    }
}
