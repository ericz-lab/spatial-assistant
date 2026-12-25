// SceneKit view of the whole room: the room mesh (the real surfaces, when the headset sent one), box wireframe,
// light floor with 1 m lines, cursor, cubes with their rotation, landmark boxes with labels, headset and its
// facing, the board, the tower, the bubble. Used twice: the small `3D preview` in the sidebar and, with `large`,
// the console's main 3D view (a `Cursor` label, wall names, an arrow for the user's facing).
// Drag to orbit (SceneKit camera control); a new `camera` request (its token changes) moves the camera to a
// preset, fitted to the room box for the view's shape (RoomCore's CameraFit). Name labels keep one size on
// screen whatever their distance and are drawn over everything; where they overlap the less important one is
// hidden (RoomCore's LabelLayout), re-done every frame. Room (x, y, z) is drawn at SceneKit (x, y, -z).

import AppKit
import RoomCore
import SceneKit
import SwiftUI

/// Where the camera should be. A new `token` re-applies `preset` (the user may have orbited since).
struct CameraRequest: Equatable {
    enum Preset: Equatable {
        /// The default view of the main 3D view (`Reset view`): from the front right, well above, the whole room.
        case overview
        /// The small preview's view: the same direction as the overview.
        case standard
        /// The whole room from the front, slightly above: front wall nearest, left on screen is -x.
        case front
        /// Straight down, front wall at the bottom (like the Top grid).
        case above
        /// Behind and above the headset, looking the way the user faces (front when no pose).
        case behindUser
    }
    var preset: Preset
    var token: Int = 0
}

/// A name label (Preview3DView.tag): how important it is and the size of its text, for the per-frame layout.
final class TagNode: SCNNode {
    var priority = 0
    var textWidth = 1.0
    var textHeight = 1.0
}

/// An SCNView that says when its size changes (the camera preset is fitted to the view's shape).
final class FittingSCNView: SCNView {
    var onResize: (() -> Void)?
    var lastState: RoomState?
    var placeAgain: ((RoomState) -> SCNVector3)?
    private var lastSize = CGSize.zero

    override func layout() {
        super.layout()
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        onResize?()
    }
}

struct Preview3DView: NSViewRepresentable {
    let state: RoomState?
    let camera: CameraRequest
    /// The main-area view: labels sized for it and a few extra markers.
    var large = false
    /// Frame pictures by image id (PictureStore).
    var pictures: [String: CGImage] = [:]
    /// The room mesh (RoomMeshStore), nil when there is none or it is turned off.
    var mesh: SCNGeometry? = nil
    /// The open `Fit landmarks to mesh` panel's proposals (orange boxes), or nil.
    var fit: FitOverlay? = nil

    final class Coordinator: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
        let scene = SCNScene()
        let content = SCNNode()
        let camera = SCNNode()
        var lastKey: String?
        var lastCamera: CameraRequest?
        var lastRoom: RoomSize?
        /// The camera transform the last preset put there (a resize re-fits only while the user has not orbited).
        var placedTransform: simd_float4x4?
        /// Ball patterns and die faces, drawn once.
        var ballTextures: [BallVariant: NSImage] = [:]
        var dieFaces: [Int: NSImage] = [:]
        /// The name labels and their on-screen height; read by the render thread every frame.
        private let lock = NSLock()
        private var tagList: [TagNode] = []
        private var tagPoints = 13.0
        private var pointsPerPixel = 0.5

        func setTags(_ t: [TagNode], points: Double) {
            lock.lock(); tagList = t; tagPoints = points; lock.unlock()
        }

        func setPointsPerPixel(_ v: Double) {
            lock.lock(); pointsPerPixel = v; lock.unlock()
        }

        /// Every frame: size the labels for the camera and hide the ones that overlap more important ones.
        func renderer(_ renderer: any SCNSceneRenderer, updateAtTime time: TimeInterval) {
            guard let pov = renderer.pointOfView else { return }
            lock.lock()
            let tags = tagList, points = tagPoints, ppp = pointsPerPixel
            lock.unlock()
            let vp = renderer.currentViewport
            Preview3DView.layoutTags(tags, camera: pov, viewport: CGSize(width: vp.width * ppp, height: vp.height * ppp), points: points)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Label height on screen, points.
    var tagPoints: Double { large ? 17 : 12 }

    func makeNSView(context: Context) -> SCNView {
        let v = FittingSCNView()
        let c = context.coordinator
        v.scene = c.scene
        v.delegate = c
        v.onResize = { [weak v] in
            guard let v, let s = v.lastState, let placed = c.placedTransform, c.camera.simdTransform == placed else { return }
            // Not orbited since the last preset: fit it again to the new shape of the view.
            let target = v.placeAgain?(s)
            if let target { v.defaultCameraController.target = target }
        }
        v.backgroundColor = NSColor(white: 0.97, alpha: 1)
        v.allowsCameraControl = true
        v.autoenablesDefaultLighting = true
        v.antialiasingMode = .multisampling4X
        c.camera.camera = SCNCamera()
        c.camera.camera?.fieldOfView = 45
        c.camera.camera?.zNear = 0.05
        c.scene.rootNode.addChildNode(c.camera)
        c.scene.rootNode.addChildNode(c.content)
        v.pointOfView = c.camera
        v.setAccessibilityLabel(large ? "3D view of the room" : "3D preview of the room")
        return v
    }

    func updateNSView(_ v: SCNView, context: Context) {
        let c = context.coordinator
        guard let s = state else { return }
        let aspect = v.bounds.height > 1 ? Double(v.bounds.width / v.bounds.height) : 1.6
        c.setPointsPerPixel(1 / Double(v.window?.backingScaleFactor ?? 2))
        if let fv = v as? FittingSCNView {
            fv.lastState = s
            let preset = camera.preset
            fv.placeAgain = { st in
                let a = fv.bounds.height > 1 ? Double(fv.bounds.width / fv.bounds.height) : 1.6
                let t = self.placeCamera(c, st, preset, aspect: a)
                c.placedTransform = c.camera.simdTransform
                return t
            }
        }
        if c.lastCamera != camera || c.lastRoom != s.room {
            c.lastCamera = camera
            c.lastRoom = s.room
            let target = placeCamera(c, s, camera.preset, aspect: aspect)
            c.placedTransform = c.camera.simdTransform
            v.pointOfView = c.camera
            v.defaultCameraController.target = target
        }
        // Rebuild only when something visible changed (pose updates arrive at ~20 Hz).
        let key = Self.key(s) + "|" + pictures.keys.sorted().joined() + "|" + (mesh.map { "\(ObjectIdentifier($0))" } ?? "-")
            + "|\(camera.preset == .behindUser)" + "|" + (fit?.key ?? "-")
        if key == c.lastKey { return }
        c.lastKey = key
        c.content.childNodes.forEach { $0.removeFromParentNode() }
        build3D(into: c.content, s, c)
        v.setNeedsDisplay(v.bounds) // the delegate lays the new labels out on the next frame
    }

    func build3D(into root: SCNNode, _ s: RoomState, _ c: Coordinator) {
        build(into: root, s)
        addThings(into: root, s, c)
        var tags: [TagNode] = []
        root.enumerateHierarchy { n, _ in if let t = n as? TagNode { tags.append(t) } }
        c.setTags(tags, points: tagPoints)
    }

    // MARK: labels

    /// A name label: one size on screen (`tagPoints` high, set every frame by `layoutTags`), facing the camera,
    /// drawn over everything, standing on `p`. Higher `priority` wins where labels overlap.
    func tag(_ text: String, at p: Vec3, color: NSColor, priority: Int) -> TagNode {
        let t = SCNText(string: text, extrusionDepth: 0)
        t.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        t.flatness = 0.2
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .constant
        m.readsFromDepthBuffer = false
        m.writesToDepthBuffer = false
        t.materials = [m]
        let n = TagNode()
        n.geometry = t
        n.priority = priority
        let (lo, hi) = n.boundingBox
        n.textWidth = Double(hi.x - lo.x)
        // Every label is sized by the font size (10), not by its own outline, so "Right" and "Bed" match.
        n.textHeight = 10
        n.pivot = SCNMatrix4MakeTranslation((lo.x + hi.x) / 2, lo.y, 0)
        n.position = Self.v(p)
        n.renderingOrder = 1000 + priority
        n.constraints = [SCNBillboardConstraint()]
        // Until the first layout: about right for a view 6 m away.
        let s0 = 0.012 * (large ? 1.0 : 0.8)
        n.scale = SCNVector3(s0, s0, s0)
        return n
    }

    /// Size every label to `points` on screen for this camera, and hide labels behind the camera, off screen, or
    /// overlapping a more important one. `viewport` is in points. Safe to call from the render thread.
    nonisolated static func layoutTags(_ tags: [TagNode], camera pov: SCNNode, viewport: CGSize, points: Double) {
        guard viewport.width > 1, viewport.height > 1, !tags.isEmpty else { return }
        let fov = Double(pov.camera?.fieldOfView ?? 45)
        let m = pov.simdWorldTransform // the model transform: the presentation one is not up to date in the delegate
        let eye = SIMD3<Double>(Double(m.columns.3.x), Double(m.columns.3.y), Double(m.columns.3.z))
        let fwd = -simd_normalize(SIMD3<Double>(Double(m.columns.2.x), Double(m.columns.2.y), Double(m.columns.2.z)))
        let upv = simd_normalize(SIMD3<Double>(Double(m.columns.1.x), Double(m.columns.1.y), Double(m.columns.1.z)))
        let right = simd_normalize(simd_cross(fwd, upv))
        let aspect = Double(viewport.width / viewport.height)
        let tanV = tan(fov * .pi / 360)
        var items: [LabelLayout.Item] = []
        var onScreen: [Bool] = []
        for t in tags {
            // The anchor point (simdWorldPosition would include the pivot).
            let w = t.parent?.simdConvertPosition(t.simdPosition, to: nil) ?? t.simdPosition
            let s = CameraFit.project(SIMD3(Double(w.x), Double(w.y), Double(w.z)), eye: eye, basis: (right, upv, fwd), vfovDegrees: fov, aspect: aspect)
            let width = points * t.textWidth / t.textHeight
            let x = s.x * Double(viewport.width) - width / 2, y = s.y * Double(viewport.height)
            let visible = s.depth > 0.05 && x + width > 0 && x < Double(viewport.width) && y + points > 0 && y < Double(viewport.height)
            onScreen.append(visible)
            items.append(LabelLayout.Item(x: x, y: visible ? y : -1e6 - Double(items.count) * 100, width: width, height: points, priority: visible ? t.priority : Int.min / 2))
            if s.depth > 0.05 {
                // World height that shows as `points` at this depth.
                let k = Float(points * 2 * s.depth * tanV / Double(viewport.height) / t.textHeight)
                t.simdScale = SIMD3(k, k, k)
            }
        }
        let shown = LabelLayout.visible(items)

        for (i, t) in tags.enumerated() {
            let hide = !(onScreen[i] && shown[i])
            if t.isHidden != hide { t.isHidden = hide }
        }
    }

    /// Moves the camera to `preset`, fitted to the room for a view `aspect` (width / height) wide; returns the
    /// point it looks at (the orbit centre).
    func placeCamera(_ c: Coordinator, _ s: RoomState, _ preset: CameraRequest.Preset, aspect: Double = 1.6) -> SCNVector3 {
        let r = s.room
        // The box in SceneKit coordinates.
        let lo = SIMD3<Double>(0, 0, -r.depth), hi = SIMD3<Double>(r.width, r.height, 0)
        func put(_ p: CameraFit.Placement) -> SCNVector3 {
            let target = SCNVector3(p.target.x, p.target.y, p.target.z)
            c.camera.position = SCNVector3(p.eye.x, p.eye.y, p.eye.z)
            c.camera.look(at: target, up: SCNVector3(p.up.x, p.up.y, p.up.z), localFront: SCNVector3(0, 0, -1))
            return target
        }
        switch preset {
        case .overview, .standard:
            // From the front right and well above: a deep room reads front to back instead of bunching up.
            return put(CameraFit.fit(lo: lo, hi: hi, fromTarget: CameraFit.direction(azimuth: 28, elevation: 42), aspect: aspect))
        case .front:
            // From the front, a little above: front wall nearest, left on screen is -x (like the Front grid).
            return put(CameraFit.fit(lo: lo, hi: hi, fromTarget: CameraFit.direction(azimuth: 0, elevation: 20), aspect: aspect))
        case .above:
            // Straight down; up on screen is the back wall (room +z, SceneKit -z), so the front wall is at the bottom.
            return put(CameraFit.fit(lo: lo, hi: hi, fromTarget: SIMD3(0, 1, 0), worldUp: SIMD3(0, 0, -1), aspect: aspect, margin: 0.05))
        case .behindUser:
            guard let head = RoomMath.nudgeHead(s) else { return placeCamera(c, s, .overview, aspect: aspect) }
            let fl = (head.forward.x * head.forward.x + head.forward.z * head.forward.z).squareRoot()
            let f = fl < 0.1 ? Vec3(0, 0, 1) : Vec3(head.forward.x / fl, 0, head.forward.z / fl)
            let p = head.pos
            // Behind and above the head (its marker is not drawn in this view, so it does not block the camera).
            let eye = Vec3(p.x - f.x * 1.6, p.y + 0.9, p.z - f.z * 1.6)
            let look = Vec3(p.x + f.x * 2.0, max(0, p.y - 0.6), p.z + f.z * 2.0)
            c.camera.position = Self.v(eye)
            c.camera.look(at: Self.v(look), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
            return Self.v(look)
        }
    }

    private static func key(_ s: RoomState) -> String {
        var k = "\(s.room)|\(s.cursor)|\(s.objects.map { "\($0.id)\($0.x),\($0.y),\($0.z),\($0.rotation)" })|\(s.landmarks)"
        if let h = s.headset, h.connected, let head = h.head {
            // Round so tiny head jitter does not rebuild the scene every frame.
            let r = { (v: Double) in (v * 50).rounded() / 50 }
            k += "|\(r(head.pos.x)),\(r(head.pos.y)),\(r(head.pos.z)),\(r(head.forward.x)),\(r(head.forward.z))"
        }
        if let ch = s.chess { k += "|\(ch.board)" }
        if let t = s.tower {
            // Millimetre rounding: settling jitter does not rebuild the scene.
            let r = { (v: Double) in (v * 1000).rounded() / 1000 }
            k += "|\(t.base)|\(t.active ?? "")|" + t.blocks.map { "\($0.id)\(r($0.x)),\(r($0.y)),\(r($0.z)),\(r($0.q.x)),\(r($0.q.y)),\(r($0.q.z)),\(r($0.q.w))" }.joined()
        }
        for t in s.trees { k += "|\(t)" }
        if let b = s.browser { k += "|\(b.pos)\(b.yaw)\(b.width)\(b.height)" }
        // Props and dice move: round to millimetres so resting ones do not rebuild the scene.
        let mm = { (v: Double) in (v * 1000).rounded() / 1000 }
        for p in s.props { k += "|\(p.id)\(mm(p.x)),\(mm(p.y)),\(mm(p.z)),\(mm(p.q.x)),\(mm(p.q.y)),\(mm(p.q.z))\(p.held ?? "")" }
        for d in s.dice {
            k += "|\(d.id)\(d.covered)\(mm(d.cup.pose.x)),\(mm(d.cup.pose.y)),\(mm(d.cup.pose.z)),\(mm(d.cup.pose.q.x)),\(mm(d.cup.pose.q.z))"
            for die in d.dice { if let p = die.pose { k += "\(mm(p.x)),\(mm(p.y)),\(mm(p.z)),\(mm(p.q.x)),\(mm(p.q.y)),\(mm(p.q.z))" } }
        }
        for it in s.decor { k += "|\(it)" }
        return k
    }

    static func v(_ p: Vec3) -> SCNVector3 { SCNVector3(p.x, p.y, -p.z) }
    /// A room-frame rotation in SceneKit (same conversion as the cubes').
    static func q(_ q: Quat) -> SCNQuaternion { SCNQuaternion(-q.x, -q.y, q.z, q.w) }

    private func line(_ a: Vec3, _ b: Vec3, _ color: NSColor) -> SCNNode {
        let src = SCNGeometrySource(vertices: [Self.v(a), Self.v(b)])
        let el = SCNGeometryElement(indices: [Int32(0), 1], primitiveType: .line)
        let g = SCNGeometry(sources: [src], elements: [el])
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .constant
        g.materials = [m]
        return SCNNode(geometry: g)
    }

    private func wireBox(_ lo: Vec3, _ hi: Vec3, _ color: NSColor) -> SCNNode {
        let n = SCNNode()
        let c = [
            Vec3(lo.x, lo.y, lo.z), Vec3(hi.x, lo.y, lo.z), Vec3(hi.x, lo.y, hi.z), Vec3(lo.x, lo.y, hi.z),
            Vec3(lo.x, hi.y, lo.z), Vec3(hi.x, hi.y, lo.z), Vec3(hi.x, hi.y, hi.z), Vec3(lo.x, hi.y, hi.z),
        ]
        for (i, j) in [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4), (0, 4), (1, 5), (2, 6), (3, 7)] {
            n.addChildNode(line(c[i], c[j], color))
        }
        return n
    }

    /// The fit panel's proposals: orange boxes with edges thick enough to read in a screenshot; the highlighted one
    /// thicker, filled, and named.
    private func addFit(_ fit: FitOverlay, into root: SCNNode) {
        let orange = NSColor(red: 0.93, green: 0.45, blue: 0.05, alpha: 1)
        for b in fit.boxes {
            let lit = fit.highlight == b.id
            let bx = b.box
            let lo = Vec3(bx.x - bx.w / 2, bx.y - bx.h / 2, bx.z - bx.d / 2)
            let hi = Vec3(bx.x + bx.w / 2, bx.y + bx.h / 2, bx.z + bx.d / 2)
            root.addChildNode(thickBox(lo, hi, orange, radius: lit ? 0.018 : 0.009))
            if lit {
                let box = SCNBox(width: max(bx.w, 0.01), height: max(bx.h, 0.01), length: max(bx.d, 0.01), chamferRadius: 0)
                box.materials = [material(orange, transparency: 0.3)]
                let n = SCNNode(geometry: box)
                n.position = Self.v(Vec3(bx.x, bx.y, bx.z))
                n.renderingOrder = 10
                root.addChildNode(n)
            }
            if lit || b.isNew || b.labelled {
                root.addChildNode(tag(b.title, at: Vec3(bx.x, bx.top + 0.03, bx.z), color: orange, priority: lit ? 60 : 30))
            }
        }
    }

    /// A box's 12 edges as thin cylinders (lines are one pixel wide).
    private func thickBox(_ lo: Vec3, _ hi: Vec3, _ color: NSColor, radius: Double) -> SCNNode {
        let n = SCNNode()
        let c = [
            Vec3(lo.x, lo.y, lo.z), Vec3(hi.x, lo.y, lo.z), Vec3(hi.x, lo.y, hi.z), Vec3(lo.x, lo.y, hi.z),
            Vec3(lo.x, hi.y, lo.z), Vec3(hi.x, hi.y, lo.z), Vec3(hi.x, hi.y, hi.z), Vec3(lo.x, hi.y, hi.z),
        ]
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .constant
        // Drawn over the mesh: a proposal's edges lie on the real furniture's top and on the floor.
        m.readsFromDepthBuffer = false
        m.writesToDepthBuffer = false
        n.renderingOrder = 500
        for (i, j) in [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4), (0, 4), (1, 5), (2, 6), (3, 7)] {
            let a = Self.v(c[i]), b = Self.v(c[j])
            let d = SIMD3<Float>(Float(b.x - a.x), Float(b.y - a.y), Float(b.z - a.z))
            let len = simd_length(d)
            guard len > 1e-4 else { continue }
            let cyl = SCNCylinder(radius: radius, height: CGFloat(len))
            cyl.radialSegmentCount = 6
            cyl.materials = [m]
            let e = SCNNode(geometry: cyl)
            e.renderingOrder = 500
            e.simdPosition = SIMD3<Float>(Float(a.x + b.x) / 2, Float(a.y + b.y) / 2, Float(a.z + b.z) / 2)
            // The cylinder stands along +y: turn +y onto the edge.
            let u = d / len
            let up = SIMD3<Float>(0, 1, 0)
            let dot = simd_dot(up, u)
            if dot < -0.9999 {
                e.simdOrientation = simd_quatf(angle: .pi, axis: SIMD3(1, 0, 0))
            } else if dot < 0.9999 {
                e.simdOrientation = simd_quatf(from: up, to: u)
            }
            n.addChildNode(e)
        }
        return n
    }

    /// Text as part of an object (e.g. the 福 on its diamond): world-sized, unlike the name labels (`tag`).
    func label(_ text: String, at p: Vec3, color: NSColor, size baseSize: Double) -> SCNNode {
        let size = baseSize
        let t = SCNText(string: text, extrusionDepth: 0)
        t.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        t.flatness = 0.2
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .constant
        t.materials = [m]
        let n = SCNNode(geometry: t)
        let (lo, hi) = n.boundingBox
        n.pivot = SCNMatrix4MakeTranslation((lo.x + hi.x) / 2, lo.y, 0)
        let s = size / 10
        n.scale = SCNVector3(s, s, s)
        n.position = Self.v(p)
        n.constraints = [SCNBillboardConstraint()]
        return n
    }

    private func material(_ c: NSColor, transparency: Double = 1) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = c
        m.transparency = transparency
        return m
    }

    private func build(into root: SCNNode, _ s: RoomState) {
        let r = s.room
        addLights(into: root, r)
        if let mesh {
            // The real room's surfaces, under everything else (labels and markers stay readable on top).
            let mn = SCNNode(geometry: mesh)
            mn.name = "room-mesh"
            mn.renderingOrder = -1
            root.addChildNode(mn)
        }
        root.addChildNode(wireBox(.zero, Vec3(r.width, r.height, r.depth), NSColor(red: 0.45, green: 0.6, blue: 0.85, alpha: 1)))
        // Floor: a light surface (unlit, so it is never a dark slab) a hair below y = 0, under the mesh's floor.
        let floor = SCNPlane(width: r.width, height: r.depth)
        let fm = SCNMaterial()
        fm.diffuse.contents = NSColor(white: 0.93, alpha: 1)
        fm.lightingModel = .constant
        fm.isDoubleSided = false
        floor.materials = [fm]
        let fn = SCNNode(geometry: floor)
        fn.eulerAngles.x = -.pi / 2
        fn.position = SCNVector3(r.width / 2, -0.004, -r.depth / 2)
        root.addChildNode(fn)
        // Faint metre lines on the floor, to judge distances.
        let grid = NSColor(white: 0.80, alpha: 1)
        var gx = 1.0
        while gx < r.width - 1e-6 { root.addChildNode(line(Vec3(gx, 0.002, 0), Vec3(gx, 0.002, r.depth), grid)); gx += 1 }
        var gz = 1.0
        while gz < r.depth - 1e-6 { root.addChildNode(line(Vec3(0, 0.002, gz), Vec3(r.width, 0.002, gz), grid)); gz += 1 }
        // Wall names, so "front" is readable (least important labels: hidden first where they overlap).
        let wallName = NSColor(white: 0.45, alpha: 1)
        root.addChildNode(tag("Front", at: Vec3(r.width / 2, 0.05, 0), color: wallName, priority: 20))
        if large {
            root.addChildNode(tag("Back", at: Vec3(r.width / 2, 0.05, r.depth), color: wallName, priority: 10))
            root.addChildNode(tag("Left", at: Vec3(0, 0.05, r.depth / 2), color: wallName, priority: 10))
            root.addChildNode(tag("Right", at: Vec3(r.width, 0.05, r.depth / 2), color: wallName, priority: 10))
        }

        let green = NSColor(red: 0.16, green: 0.45, blue: 0.22, alpha: 1)
        for lm in s.landmarks {
            let d = max(lm.d, 0.01)
            let lo = Vec3(lm.x - lm.w / 2, lm.y - lm.h / 2, lm.z - d / 2)
            let hi = Vec3(lm.x + lm.w / 2, lm.y + lm.h / 2, lm.z + d / 2)
            root.addChildNode(wireBox(lo, hi, green))
            if mesh == nil {
                // With the room mesh the box is only an outline, so it does not hide the real furniture's shape.
                let box = SCNBox(width: max(lm.w, 0.01), height: max(lm.h, 0.01), length: d, chamferRadius: 0)
                box.materials = [material(NSColor(red: 0.6, green: 0.85, blue: 0.6, alpha: 1), transparency: 0.25)]
                let bn = SCNNode(geometry: box)
                bn.position = Self.v(lm.center)
                root.addChildNode(bn)
            }
            // Bigger landmarks win where names overlap (then the older one).
            let volume = max(lm.w, 0.01) * max(lm.h, 0.01) * d
            root.addChildNode(tag(lm.name, at: Vec3(lm.x, lm.y + lm.h / 2 + 0.03, lm.z), color: green,
                                  priority: 40 + min(9, Int((volume * 4).rounded(.down)))))
        }

        if let fit { addFit(fit, into: root) }

        for o in s.objects {
            let b = SCNBox(width: o.size, height: o.size, length: o.size, chamferRadius: 0)
            b.materials = [material(NSColor(Color(hex: o.color) ?? .blue))]
            let n = SCNNode(geometry: b)
            n.position = Self.v(o.position)
            let q = o.rotation // room quat -> right-handed z-mirrored frame: (-x, -y, z, w)
            n.orientation = SCNQuaternion(-q.x, -q.y, q.z, q.w)
            root.addChildNode(n)
        }

        if let ch = s.chess {
            let b = ch.board
            let slab = SCNBox(width: 10 * b.cell, height: 0.02, length: 11 * b.cell, chamferRadius: 0)
            slab.materials = [material(NSColor(red: 0.93, green: 0.8, blue: 0.55, alpha: 1))]
            let n = SCNNode(geometry: slab)
            n.position = Self.v(Vec3(b.x, b.y - 0.01, b.z))
            n.eulerAngles.y = CGFloat(-b.yaw)
            root.addChildNode(n)
            root.addChildNode(tag("Chessboard", at: Vec3(b.x, b.y + 0.06, b.z), color: .brown, priority: 70))
        }

        if let t = s.tower {
            let ps = Tower.plateSize(t.size)
            let plate = SCNBox(width: ps.x, height: ps.y, length: ps.z, chamferRadius: 0)
            plate.materials = [material(NSColor(red: 0.55, green: 0.42, blue: 0.30, alpha: 1))]
            let pn = SCNNode(geometry: plate)
            pn.position = Self.v(Tower.plateCenter(t.base))
            pn.eulerAngles.y = CGFloat(-t.base.yaw)
            root.addChildNode(pn)
            for b in t.blocks {
                // A block's long side is its own local x.
                let g = SCNBox(width: t.size.l, height: t.size.h, length: t.size.w, chamferRadius: 0.002)
                let shade = 0.88 + 0.12 * Tower.variation(for: b.id)
                g.materials = [material(b.id == t.active
                    ? NSColor(red: 0.12, green: 0.45, blue: 0.95, alpha: 1)
                    : NSColor(red: 0.87 * shade, green: 0.68 * shade, blue: 0.42 * shade, alpha: 1))]
                let n = SCNNode(geometry: g)
                n.position = Self.v(b.position)
                let q = b.q // same room → SceneKit conversion as cubes
                n.orientation = SCNQuaternion(-q.x, -q.y, q.z, q.w)
                root.addChildNode(n)
            }
            let top = (t.blocks.map(\.y).max() ?? t.base.y) + 0.08
            root.addChildNode(tag("Block Tower", at: Vec3(t.base.x, top, t.base.z), color: .brown, priority: 70))
        }

        for t in s.trees { addTree(t, to: root) }

        if let b = s.browser {
            // The page as a translucent blue plane; SCNPlane faces +z, which yaw turns to the page's normal.
            let plane = SCNPlane(width: b.width, height: b.height)
            let m = material(NSColor(red: 0.16, green: 0.38, blue: 0.85, alpha: 0.45))
            m.isDoubleSided = true
            plane.materials = [m]
            let n = SCNNode(geometry: plane)
            n.position = Self.v(b.pos)
            n.eulerAngles.y = CGFloat(b.yaw)
            root.addChildNode(n)
            root.addChildNode(tag("Browser", at: Vec3(b.pos.x, b.pos.y + b.height / 2 + 0.08, b.pos.z),
                                  color: NSColor(red: 0.16, green: 0.38, blue: 0.85, alpha: 1), priority: 70))
        }

        // From behind you the camera is just behind the head: its marker would fill the view, so it is left out.
        if let hs = s.headset, hs.connected, let head = hs.head, camera.preset != .behindUser {
            let sphere = SCNSphere(radius: 0.1)
            sphere.materials = [material(NSColor(red: 0.04, green: 0.56, blue: 0.35, alpha: 1))]
            let hn = SCNNode(geometry: sphere)
            hn.position = Self.v(head.pos)
            root.addChildNode(hn)
            let f = head.forward
            let tip = Vec3(head.pos.x + f.x * 0.5, head.pos.y + f.y * 0.5, head.pos.z + f.z * 0.5)
            root.addChildNode(line(head.pos, tip, NSColor(red: 0.04, green: 0.56, blue: 0.35, alpha: 1)))
            if large {
                // An arrowhead at the end of the facing line.
                let cone = SCNCone(topRadius: 0, bottomRadius: 0.06, height: 0.16)
                cone.materials = [material(NSColor(red: 0.04, green: 0.56, blue: 0.35, alpha: 1))]
                let an = SCNNode(geometry: cone)
                an.position = Self.v(tip)
                // The cone points along its +y; turn +y onto the facing direction (in SceneKit coordinates).
                let d = Self.v(Vec3(f.x, f.y, f.z))
                let len = (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
                if len > 1e-6 {
                    let dn = SCNVector3(d.x / len, d.y / len, d.z / len)
                    let axis = SCNVector3(dn.z, 0, -dn.x) // (0,1,0) × dn
                    let al = (axis.x * axis.x + axis.z * axis.z).squareRoot()
                    let angle = acos(max(-1, min(1, dn.y)))
                    if al > 1e-6 { an.rotation = SCNVector4(axis.x / al, 0, axis.z / al, angle) }
                    else if dn.y < 0 { an.rotation = SCNVector4(1, 0, 0, CGFloat.pi) }
                }
                root.addChildNode(an)
            }
            root.addChildNode(tag("You", at: Vec3(head.pos.x, head.pos.y + 0.12, head.pos.z),
                                  color: NSColor(red: 0.04, green: 0.56, blue: 0.35, alpha: 1), priority: 90))
        }

        let cs = SCNSphere(radius: 0.06)
        cs.materials = [material(.black)]
        let cn = SCNNode(geometry: cs)
        cn.position = Self.v(s.cursor)
        root.addChildNode(cn)
        if large {
            // The AI's own marker, named so a screenshot reader can tell it from the user's.
            root.addChildNode(tag("Cursor", at: Vec3(s.cursor.x, s.cursor.y + 0.08, s.cursor.z), color: .black, priority: 100))
        }
        if !s.bubble.isEmpty {
            root.addChildNode(tag(s.bubble.count > 40 ? String(s.bubble.prefix(40)) + "…" : s.bubble,
                                  at: Vec3(s.cursor.x, s.cursor.y + (large ? 0.3 : 0.1), s.cursor.z), color: .black, priority: 110))
        }
    }

    /// A key light from above the front right, a weaker fill from the back left and ambient light, so the room
    /// mesh's walls, floor and furniture each get their own shade (the live view and the offscreen renders alike).
    private func addLights(into root: SCNNode, _ r: RoomSize) {
        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 900
        key.position = SCNVector3(r.width, r.height * 2, 0)
        key.look(at: SCNVector3(r.width * 0.4, 0, -r.depth * 0.6))
        root.addChildNode(key)
        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .directional
        fill.light?.intensity = 300
        fill.position = SCNVector3(0, r.height * 1.5, -r.depth)
        fill.look(at: SCNVector3(r.width * 0.6, 0, -r.depth * 0.3))
        root.addChildNode(fill)
        let amb = SCNNode()
        amb.light = SCNLight()
        amb.light?.type = .ambient
        amb.light?.intensity = 330
        root.addChildNode(amb)
    }

    /// Trunk, tiered foliage, the balls, the hung lights (glowing when on) and the star (no twinkle here).
    private func addTree(_ t: TreeState, to root: SCNNode) {
        let trunk = SCNCylinder(radius: t.trunkRadius, height: t.trunkHeight)
        trunk.materials = [material(NSColor(red: 0.42, green: 0.27, blue: 0.14, alpha: 1))]
        let tn = SCNNode(geometry: trunk)
        tn.position = Self.v(Vec3(t.base.x, t.base.y + t.trunkHeight / 2, t.base.z))
        root.addChildNode(tn)
        // Foliage: five overlapping tiers inside the ornament cone, darker toward the bottom.
        let fh = t.height - t.trunkHeight
        for (i, tb) in [0.0, 0.2, 0.4, 0.58, 0.75].enumerated() {
            let span = min(0.34, 1 - tb)
            let cone = SCNCone(topRadius: t.radius(at: tb + span) * 0.35, bottomRadius: t.radius(at: tb), height: span * fh)
            let g = 0.30 + 0.03 * Double(i)
            cone.materials = [material(NSColor(red: 0.07, green: g, blue: 0.13, alpha: 1))]
            let cn = SCNNode(geometry: cone)
            cn.position = Self.v(Vec3(t.base.x, t.y(at: tb) + span * fh / 2, t.base.z))
            root.addChildNode(cn)
        }
        for o in t.ornaments {
            let col = NSColor(Color(hex: Tree.hex(o)) ?? .red)
            let g: SCNSphere
            if o.isLight {
                g = SCNSphere(radius: max(0.008, t.bulbRadius * 1.4))
                let m = SCNMaterial()
                m.diffuse.contents = t.lights == .off ? col.blended(withFraction: 0.6, of: .darkGray) ?? col : col
                m.lightingModel = .constant
                g.materials = [m]
            } else {
                g = SCNSphere(radius: max(t.ballRadius, 0.012))
                g.materials = [material(col)]
            }
            let n = SCNNode(geometry: g)
            n.position = Self.v(t.position(of: o))
            root.addChildNode(n)
        }
        if t.star {
            let st = SCNSphere(radius: max(0.02, t.starRadius * 0.6))
            let m = SCNMaterial()
            m.diffuse.contents = NSColor(red: 1, green: 0.84, blue: 0.2, alpha: 1)
            m.lightingModel = .constant
            st.materials = [m]
            let n = SCNNode(geometry: st)
            n.position = Self.v(t.starPosition)
            root.addChildNode(n)
        }
        let top = t.starPosition.y + t.starRadius + 0.06
        root.addChildNode(tag(t.name, at: Vec3(t.base.x, top, t.base.z), color: NSColor(red: 0.10, green: 0.45, blue: 0.20, alpha: 1), priority: 70))
    }
}
