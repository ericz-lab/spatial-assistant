// The AI's look: a soft violet glowing ball with two eyes, floating at the cursor.
// Hierarchy (all under roomRoot, room-local coords (x, y, -z)):
//   cursor (owned by RoomRenderer; centre = state.cursor; carries the bubble)
//     └─ body (bobs up and down, turns its face; face = local +z)
//          ├─ translucent unlit sphere with painted soft shading + radial glow quad turned toward the head
//          ├─ eyes
//          └─ trail (particle emitter; particles stay where they were born)
//   Nothing is drawn under the ball: no line to the floor, no floor spot, no GroundingShadowComponent.

import RealityKit
import RoomCore
import UIKit

@MainActor
final class SpriteRenderer {
    static let radius: Float = 0.06
    static let bobAmplitude: Float = 0.008
    static let bobPeriod: Float = 3

    let body = Entity()
    private let glowPivot = Entity()
    private let trail = Entity()
    private var trailOn = false
    private var faceTarget = SpriteFacing.localOrientation(facing: SpriteFacing.initial)
    private var lastPos: SIMD3<Float>?
    private var time: Float = 0

    init() {
        let r = Self.radius

        // Body: a sphere whose texture is projected from the front (+z, the face side), painted with
        // soft volume shading: a lighter heart, deeper violet toward the silhouette, light from the
        // top left and a broad soft sheen, no hard highlight. Unlit and slightly translucent, so it
        // reads as a ball of light. The face points at the viewer when idle, so the painted shading
        // matches what a lit glowing ball would show.
        var bodyMat = UnlitMaterial()
        if let tex = Self.bodyTexture() { bodyMat.color = .init(tint: .white, texture: .init(tex)) }
        bodyMat.blending = .transparent(opacity: 0.88)
        let sphere = ModelEntity(mesh: Self.frontProjectedSphere(radius: r), materials: [bodyMat])
        body.addChild(sphere)

        // Glow: a smooth radial gradient on a quad that faces the viewer, centred in the ball,
        // so the edge dissolves into a soft violet halo.
        let glowTex = Self.radialTexture()
        var glowMat = UnlitMaterial()
        if let glowTex { glowMat.color = .init(tint: .white, texture: .init(glowTex)) }
        glowMat.blending = .transparent(opacity: 0.95)
        let glowSize = r * 5
        let glowQuad = ModelEntity(mesh: .generatePlane(width: glowSize, height: glowSize), materials: [glowMat])
        // The quad's front is +z; tick() turns its pivot to face the head (a hand-made billboard:
        // BillboardComponent left the quad undrawn in the visionOS simulator).
        glowPivot.addChild(glowQuad)
        body.addChild(glowPivot)

        // Eyes: dark, softly satin flattened ellipsoids on the front (+z) surface, a little above centre.
        var eyeMat = PhysicallyBasedMaterial()
        eyeMat.baseColor = .init(tint: UIColor(red: 0.10, green: 0.04, blue: 0.18, alpha: 1))
        eyeMat.roughness = 0.5
        eyeMat.metallic = 0.0
        eyeMat.specular = 0.3
        let shineMat = Shapes.unlitColor(UIColor(red: 0.95, green: 0.93, blue: 1.0, alpha: 1), opacity: 0.8)
        let unitSphere = MeshResource.generateSphere(radius: 1)
        for side: Float in [-1, 1] {
            let yaw = side * 17 * .pi / 180, pitch: Float = 8 * .pi / 180
            let n = SIMD3<Float>(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
            let eye = Entity()
            eye.position = n * (r * 0.99)
            eye.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: -pitch, axis: [1, 0, 0])
            let ball = ModelEntity(mesh: unitSphere, materials: [eyeMat])
            ball.scale = SIMD3<Float>(0.0062, 0.0095, 0.0032) // 12 x 19 mm, thin along the normal
            eye.addChild(ball)
            let shine = ModelEntity(mesh: .generateSphere(radius: 0.0017), materials: [shineMat])
            shine.position = SIMD3<Float>(0.0018, 0.0042, 0.0028)
            eye.addChild(shine)
            body.addChild(eye)
        }

        // Trail: small violet sparks, emitted only while moving; they stay put and fade.
        var p = ParticleEmitterComponent()
        p.emitterShape = .sphere
        p.emitterShapeSize = SIMD3<Float>(repeating: r * 0.5)
        p.birthLocation = .volume
        p.speed = 0.004
        p.speedVariation = 0.003
        p.particlesInheritTransform = false
        p.mainEmitter.birthRate = 0
        p.mainEmitter.lifeSpan = 1.1
        p.mainEmitter.lifeSpanVariation = 0.3
        p.mainEmitter.size = 0.005
        p.mainEmitter.sizeVariation = 0.002
        p.mainEmitter.sizeMultiplierAtEndOfLifespan = 0.3
        p.mainEmitter.opacityCurve = .linearFadeOut
        p.mainEmitter.blendMode = .additive
        p.mainEmitter.isLightingEnabled = false
        p.mainEmitter.color = .evolving(start: .single(UIColor(red: 0.88, green: 0.80, blue: 1.0, alpha: 0.9)),
                                        end: .single(UIColor(red: 0.62, green: 0.45, blue: 1.0, alpha: 0)))
        trail.components.set(p)
        body.addChild(trail)
    }

    /// Call each frame after the cursor entity has moved. `center` is the cursor's roomRoot-local position.
    func tick(_ dt: Float, center: SIMD3<Float>, head: Vec3?) {
        time += dt
        body.position = SIMD3<Float>(0, Self.bobAmplitude * sin(2 * .pi * time / Self.bobPeriod), 0)

        // Velocity from the smoothed motion, in room coordinates.
        var v = Vec3.zero
        if let last = lastPos, dt > 1e-4 { v = RoomFrame.localToRoom((center - last) / dt) }
        lastPos = center
        if let d = SpriteFacing.direction(position: RoomFrame.localToRoom(center), velocity: v, head: head) {
            faceTarget = SpriteFacing.localOrientation(facing: d)
        }
        body.orientation = body.orientation.nlerp(to: faceTarget, t: 1 - exp(-dt * 6))
        if let h = head { // keep the glow quad square-on to the viewer
            let p = RoomFrame.localToRoom(center)
            let toHead = SpriteFacing.localOrientation(facing: Vec3(h.x - p.x, h.y - p.y, h.z - p.z))
            glowPivot.orientation = body.orientation.inverse * toHead
        }

        let speed = Float((v.x * v.x + v.y * v.y + v.z * v.z).squareRoot())
        setTrail(speed > 0.03)
    }

    /// UV sphere whose texture coordinates are the front orthographic projection: u = 0.5 + x/2r
    /// (body +x = viewer's right when the face looks at them), v = 0.5 + y/2r. The back half reuses
    /// the same picture, mirrored through the face plane.
    static func frontProjectedSphere(radius r: Float, rings: Int = 32, segments: Int = 48) -> MeshResource {
        var pos: [SIMD3<Float>] = [], nrm: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = []
        for i in 0...rings {
            let lat = Float.pi * (0.5 - Float(i) / Float(rings)) // +pi/2 (top) to -pi/2
            for j in 0...segments {
                let lon = 2 * Float.pi * Float(j) / Float(segments)
                let n = SIMD3<Float>(cos(lat) * sin(lon), sin(lat), cos(lat) * cos(lon))
                pos.append(n * r); nrm.append(n)
                uv.append(SIMD2<Float>(0.5 + 0.5 * n.x, 0.5 + 0.5 * n.y))
            }
        }
        var idx: [UInt32] = []
        let w = UInt32(segments + 1)
        for i in 0..<UInt32(rings) {
            for j in 0..<UInt32(segments) {
                let a = i * w + j, b = a + w
                idx += [a, b, a + 1, a + 1, b, b + 1] // counter-clockwise seen from outside
            }
        }
        var d = MeshDescriptor(name: "spriteBody")
        d.positions = MeshBuffers.Positions(pos)
        d.normals = MeshBuffers.Normals(nrm)
        d.textureCoordinates = MeshBuffers.TextureCoordinates(uv)
        d.primitives = .triangles(idx)
        return (try? MeshResource.generate(from: [d])) ?? .generateSphere(radius: r)
    }

    /// The body's painted shading, seen from the front (row 0 = top of the ball).
    static func bodyTexture(size n: Int = 256) -> TextureResource? {
        let heart = SIMD3<Float>(0.90, 0.85, 1.0), rim = SIMD3<Float>(0.58, 0.44, 0.95)
        let light = simd_normalize(SIMD2<Float>(-0.5, 0.7)) // from the top left
        return texture(size: n) { x, y in
            let rho = min(1, (x * x + y * y).squareRoot())
            let t = pow(simd_smoothstep(0.15, 1.0, rho), 1.4)
            var c = heart * (1 - t) + rim * t
            c *= 0.92 + 0.12 * simd_dot(SIMD2<Float>(x, y), light) // gentle light-to-dark across the ball
            let hx = x + 0.30, hy = y - 0.50
            c += SIMD3<Float>(repeating: 0.16 * exp(-(hx * hx + hy * hy) / (0.22 * 0.22))) // broad soft sheen
            return (simd_min(c, SIMD3<Float>(repeating: 1)), 1)
        }
    }

    /// Builds a premultiplied RGBA texture from f(x, y) with x, y in -1...1 (y up).
    private static func texture(size n: Int, _ f: (Float, Float) -> (SIMD3<Float>, Float)) -> TextureResource? {
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let c = Float(n - 1) / 2
        for row in 0..<n {
            for col in 0..<n {
                let (rgb, a) = f((Float(col) - c) / c, (c - Float(row)) / c)
                let i = (row * n + col) * 4
                px[i] = UInt8(rgb.x * a * 255); px[i + 1] = UInt8(rgb.y * a * 255)
                px[i + 2] = UInt8(rgb.z * a * 255); px[i + 3] = UInt8(a * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData),
              let img = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return try? TextureResource(image: img, options: .init(semantic: .color))
    }

    /// A smooth radial gradient: bright violet-white centre fading to fully transparent at the edge
    /// (premultiplied RGBA, no steps). Used for the ball's glow.
    static func radialTexture(size n: Int = 256) -> TextureResource? {
        texture(size: n) { x, y in
            let d = min(1, (x * x + y * y).squareRoot())
            let a = exp(-(d / 0.45) * (d / 0.45)) * (1 - d * d)
            let t = min(1, d / 0.4) // white-violet heart to a saturated violet halo, so it tints light walls too
            return (SIMD3<Float>(0.96, 0.92, 1.0) * (1 - t) + SIMD3<Float>(0.60, 0.42, 1.0) * t, a)
        }
    }

    private func setTrail(_ on: Bool) {
        guard on != trailOn, var p = trail.components[ParticleEmitterComponent.self] else { return }
        trailOn = on
        p.mainEmitter.birthRate = on ? 24 : 0
        trail.components.set(p)
    }
}
