// The 3D preview's balls, balloons, dice sets and wall decorations: simple stand-ins at their real size and pose
// (room (x, y, z) drawn at SceneKit (x, y, −z); rotations converted like the cubes'), so the room reads at a glance.

import AppKit
import RoomCore
import Metal
import SceneKit

extension Preview3DView {
    func addThings(into root: SCNNode, _ s: RoomState, _ c: Coordinator) {
        for p in s.props { root.addChildNode(prop(p, c)) }
        for d in s.dice { root.addChildNode(diceSet(d, c)) }
        for it in s.decor { root.addChildNode(decor(it, s.room)) }
    }

    private static func color(_ hex: String, _ a: CGFloat = 1) -> NSColor {
        NSColor(cgColor: BallArt.cg(hex, a)) ?? .gray
    }

    private static func mat(_ contents: Any, shiny: Bool = false) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = contents
        m.lightingModel = .blinn
        if shiny { m.specular.contents = NSColor(white: 0.8, alpha: 1); m.shininess = 0.6 }
        return m
    }

    // MARK: Balls and balloons

    private func prop(_ p: Prop, _ c: Coordinator) -> SCNNode {
        let n = SCNNode()
        n.position = Self.v(p.position)
        n.orientation = Self.q(p.q)
        if p.kind == .ball {
            let v = p.variant ?? .soccer
            let g = SCNSphere(radius: p.radius)
            g.segmentCount = 36
            if c.ballTextures[v] == nil { c.ballTextures[v] = Self.ballTexture(v) }
            g.materials = [Self.mat(c.ballTextures[v]!, shiny: v == .bouncy || v == .beach)]
            n.geometry = g
        } else {
            let col = Self.color((p.color ?? .red).hex)
            let g = SCNSphere(radius: p.radius)
            g.segmentCount = 32
            let m = Self.mat(col, shiny: true)
            m.transparency = 0.92
            g.materials = [m]
            let body = SCNNode(geometry: g)
            body.scale = SCNVector3(1, 1.15, 1)
            if p.shape == .heart { body.scale = SCNVector3(1.1, 0.95, 0.8) }
            n.addChildNode(body)
            // Knot and string (the string hangs straight down in the balloon's frame).
            let knot = SCNNode(geometry: SCNCone(topRadius: 0, bottomRadius: p.radius * 0.12, height: p.radius * 0.18))
            knot.geometry?.materials = [Self.mat(col)]
            knot.position = SCNVector3(0, -p.radius * 1.2, 0)
            n.addChildNode(knot)
            if p.gas != .air {
                let len = min(1.0, max(0.2, p.y - p.radius * 1.3))
                let str = SCNNode(geometry: SCNCylinder(radius: 0.0015, height: len))
                str.geometry?.materials = [Self.mat(NSColor(white: 0.85, alpha: 1))]
                str.position = SCNVector3(0, -p.radius * 1.3 - len / 2, 0)
                n.addChildNode(str)
            }
        }
        return n
    }

    /// An equirectangular pattern for the sphere (u round the equator, v pole to pole).
    static func ballTexture(_ v: BallVariant) -> NSImage {
        let w = 512, h = 256
        let img = NSImage(size: NSSize(width: w, height: h))
        img.lockFocus()
        guard let g = NSGraphicsContext.current?.cgContext else { img.unlockFocus(); return img }
        let W = CGFloat(w), H = CGFloat(h)
        g.setFillColor(BallArt.cg(BallArt.baseHex(v)))
        g.fill(CGRect(x: 0, y: 0, width: W, height: H))
        switch v {
        case .soccer:
            // Black patches: two at the poles, five round each band.
            g.setFillColor(BallArt.cg("#1b1b1b"))
            g.fill(CGRect(x: 0, y: H - 22, width: W, height: 22))
            g.fill(CGRect(x: 0, y: 0, width: W, height: 22))
            for i in 0..<5 {
                for (row, off) in [(H * 0.68, 0.0), (H * 0.32, 0.5)] {
                    let cx = (CGFloat(i) + CGFloat(off)) / 5 * W + W / 10
                    let path = CGMutablePath()
                    for k in 0..<5 {
                        let a = CGFloat(k) / 5 * 2 * .pi - .pi / 2
                        let pt = CGPoint(x: cx + cos(a) * 30, y: row + sin(a) * 26)
                        k == 0 ? path.move(to: pt) : path.addLine(to: pt)
                    }
                    path.closeSubpath()
                    g.addPath(path)
                    g.fillPath()
                }
            }
        case .basketball:
            g.setStrokeColor(BallArt.cg("#2b1a0e"))
            g.setLineWidth(4)
            g.stroke(CGRect(x: -2, y: H / 2 - 2, width: W + 4, height: 4))
            for x in [W * 0.25, W * 0.75] { g.move(to: CGPoint(x: x, y: 0)); g.addLine(to: CGPoint(x: x, y: H)) }
            g.strokePath()
            for x0 in [0, W / 2] {
                g.move(to: CGPoint(x: x0, y: 0))
                g.addCurve(to: CGPoint(x: x0, y: H), control1: CGPoint(x: x0 + W * 0.22, y: H * 0.3), control2: CGPoint(x: x0 + W * 0.22, y: H * 0.7))
            }
            g.strokePath()
        case .beach:
            let cols = ["#e03131", "#ffffff", "#1c7ed6", "#fcc419", "#ffffff", "#37b24d"]
            for (i, h) in cols.enumerated() {
                g.setFillColor(BallArt.cg(h))
                g.fill(CGRect(x: CGFloat(i) / 6 * W, y: 0, width: W / 6 + 1, height: H))
            }
            g.setFillColor(BallArt.cg("#ffffff"))
            g.fill(CGRect(x: 0, y: H - 18, width: W, height: 18))
            g.fill(CGRect(x: 0, y: 0, width: W, height: 18))
        case .tennis:
            g.setStrokeColor(BallArt.cg("#ffffff"))
            g.setLineWidth(7)
            g.move(to: CGPoint(x: 0, y: H / 2))
            for i in 1...64 {
                let x = CGFloat(i) / 64 * W
                g.addLine(to: CGPoint(x: x, y: H / 2 + sin(x / W * 4 * .pi) * H * 0.28))
            }
            g.strokePath()
        case .bouncy:
            g.setStrokeColor(BallArt.cg("#ffd43b"))
            g.setLineWidth(10)
            g.move(to: CGPoint(x: 0, y: H * 0.2))
            for i in 1...64 {
                let x = CGFloat(i) / 64 * W
                g.addLine(to: CGPoint(x: x, y: H * 0.5 + sin(x / W * 2 * .pi) * H * 0.3))
            }
            g.strokePath()
        }
        img.unlockFocus()
        return img
    }

    // MARK: Dice

    private func diceSet(_ d: DiceSet, _ c: Coordinator) -> SCNNode {
        let n = SCNNode()
        // Tray: a dark-red disc with green felt on top; `base` is the tray's top centre.
        let tray = SCNNode(geometry: SCNCylinder(radius: DiceSpec.trayRadius, height: DiceSpec.trayThickness))
        tray.geometry?.materials = [Self.mat(Self.color(DiceSpec.trayColor))]
        tray.position = Self.v(d.base.position)
        tray.orientation = Self.q(d.base.q)
        tray.pivot = SCNMatrix4MakeTranslation(0, DiceSpec.trayThickness / 2, 0)
        let felt = SCNNode(geometry: SCNCylinder(radius: DiceSpec.trayRadius * 0.86, height: 0.001))
        felt.geometry?.materials = [Self.mat(Self.color(DiceSpec.trayFeltColor))]
        felt.position = SCNVector3(0, DiceSpec.trayThickness / 2 + 0.0005, 0)
        tray.addChildNode(felt)
        n.addChildNode(tray)

        // Dice: rounded cubes with a pip picture on each face (SceneKit's box order is +z, +x, −z, −x, +y, −y,
        // which after the z flip is room −z 2, +x 3, +z 5, −x 4, +y 1, −y 6).
        for die in d.dice {
            guard let p = die.pose else { continue }
            let g = SCNBox(width: DiceSpec.dieSize, height: DiceSpec.dieSize, length: DiceSpec.dieSize, chamferRadius: DiceSpec.dieEdgeRadius)
            g.materials = [2, 3, 5, 4, 1, 6].map { v in
                if c.dieFaces[v] == nil { c.dieFaces[v] = Self.dieFace(v) }
                return Self.mat(c.dieFaces[v]!, shiny: true)
            }
            let dn = SCNNode(geometry: g)
            dn.position = Self.v(p.position)
            dn.orientation = Self.q(p.q)
            n.addChildNode(dn)
        }

        // Cup: pose is the rim centre, its axis local +y, open end down; a tapered shell with a gold knob.
        let cup = SCNNode()
        cup.position = Self.v(d.cup.pose.position)
        cup.orientation = Self.q(d.cup.pose.q)
        let shell = SCNCone(topRadius: DiceSpec.cupTopOuterRadius, bottomRadius: DiceSpec.cupRimOuterRadius, height: DiceSpec.cupHeight)
        let m = Self.mat(Self.color(DiceSpec.cupColor), shiny: true)
        m.transparency = d.covered ? 1 : 0.85
        shell.materials = [m, m, m]
        let sn = SCNNode(geometry: shell)
        sn.position = SCNVector3(0, DiceSpec.cupHeight / 2, 0)
        cup.addChildNode(sn)
        let knob = SCNNode(geometry: SCNSphere(radius: DiceSpec.knobRadius))
        knob.geometry?.materials = [Self.mat(Self.color(DiceSpec.knobColor), shiny: true)]
        knob.position = SCNVector3(0, DiceSpec.knobCenter, 0)
        cup.addChildNode(knob)
        n.addChildNode(cup)
        return n
    }

    /// An ivory face with its pips (the one and the fours in red, as on Chinese dice).
    static func dieFace(_ v: Int) -> NSImage {
        let s: CGFloat = 128
        let img = NSImage(size: NSSize(width: s, height: s))
        img.lockFocus()
        if let g = NSGraphicsContext.current?.cgContext {
            g.setFillColor(BallArt.cg(DiceSpec.dieColor))
            g.fill(CGRect(x: 0, y: 0, width: s, height: s))
            let red = v == 1 || v == 4
            g.setFillColor(BallArt.cg(red ? DiceSpec.redPipColor : DiceSpec.pipColor))
            let o = s * CGFloat(DiceSpec.pipOffset / DiceSpec.dieSize)
            let r = s * CGFloat((v == 1 ? DiceSpec.pipRadiusOne : DiceSpec.pipRadius) / DiceSpec.dieSize)
            for (a, b) in DiceSpec.pips[v] ?? [] {
                let cx = s / 2 + CGFloat(a) * o, cy = s / 2 + CGFloat(b) * o
                g.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
            }
        }
        img.unlockFocus()
        return img
    }

    // MARK: Wall decorations

    private func decor(_ it: DecorState, _ room: RoomSize) -> SCNNode {
        let n = SCNNode()
        let d = max(it.d, 0.01)
        n.position = Self.v(Decor.point(it.wall, u: it.u, y: it.y, room, out: d / 2))
        // Turn the item's local +z (SceneKit) to face into the room.
        n.eulerAngles.y = switch it.wall {
        case .back: 0
        case .front: .pi
        case .left: .pi / 2
        case .right: -.pi / 2
        }
        let red = Self.color("#c92a2a"), gold = Self.color("#d4a72c")
        switch it.kind {
        case .frame:
            let fc = Self.color(DecorArt.frameHex(it.style))
            let box = SCNBox(width: it.w, height: it.h, length: d, chamferRadius: 0.004)
            box.materials = [Self.mat(fc, shiny: it.style == .gold)]
            n.addChildNode(SCNNode(geometry: box))
            let border = min(it.w, it.h) * (it.mat ? 0.2 : 0.09)
            if it.mat {
                let mp = SCNNode(geometry: SCNPlane(width: it.w - 0.06 * min(it.w, it.h) * 2, height: it.h - 0.06 * min(it.w, it.h) * 2))
                mp.geometry?.materials = [Self.mat(Self.color("#f4f1e8"))]
                mp.position = SCNVector3(0, 0, d / 2 + 0.0008)
                n.addChildNode(mp)
            }
            let pic = SCNNode(geometry: SCNPlane(width: it.w - border * 2, height: it.h - border * 2))
            if let id = it.image, let img = pictures[id] {
                let m = SCNMaterial()
                m.diffuse.contents = img
                m.lightingModel = .constant
                pic.geometry?.materials = [m]
            } else {
                pic.geometry?.materials = [Self.mat(NSColor(white: 0.72, alpha: 1))]
            }
            pic.position = SCNVector3(0, 0, d / 2 + 0.0015)
            n.addChildNode(pic)
        case .wreath:
            let r = it.w / 2
            let t = SCNNode(geometry: SCNTorus(ringRadius: r * 0.75, pipeRadius: r * 0.25))
            t.geometry?.materials = [Self.mat(Self.color("#2f6b34"))]
            t.eulerAngles.x = .pi / 2
            n.addChildNode(t)
            for i in 0..<8 {
                let a = Double(i) / 8 * 2 * .pi
                let b = SCNNode(geometry: SCNSphere(radius: r * 0.06))
                b.geometry?.materials = [Self.mat(red, shiny: true)]
                b.position = SCNVector3(cos(a) * r * 0.75, sin(a) * r * 0.75, r * 0.22)
                n.addChildNode(b)
            }
            let bow = SCNNode(geometry: SCNBox(width: r * 0.6, height: r * 0.25, length: r * 0.1, chamferRadius: r * 0.05))
            bow.geometry?.materials = [Self.mat(red)]
            bow.position = SCNVector3(0, -r * 0.75, r * 0.28)
            n.addChildNode(bow)
        case .clock:
            let r = it.w / 2
            let body = SCNNode(geometry: SCNCylinder(radius: r, height: d))
            body.geometry?.materials = [Self.mat(Self.color("#3a3a3a")), Self.mat(NSColor.white), Self.mat(Self.color("#3a3a3a"))]
            body.eulerAngles.x = .pi / 2
            n.addChildNode(body)
            let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
            let mins = Double((now.hour ?? 0) % 12 * 60 + (now.minute ?? 0))
            for (len, angle, wdt) in [(r * 0.55, mins / 720 * 2 * .pi, r * 0.08), (r * 0.8, Double(now.minute ?? 0) / 60 * 2 * .pi, r * 0.05)] {
                let hand = SCNNode(geometry: SCNBox(width: wdt, height: len, length: 0.002, chamferRadius: 0))
                hand.geometry?.materials = [Self.mat(NSColor.black)]
                hand.pivot = SCNMatrix4MakeTranslation(0, -len / 2, 0)
                hand.position = SCNVector3(0, 0, d / 2 + 0.002)
                hand.eulerAngles.z = -angle
                n.addChildNode(hand)
            }
        case .knot:
            let k = SCNNode(geometry: SCNBox(width: it.w * 0.7, height: it.w * 0.7, length: 0.02, chamferRadius: 0.005))
            k.geometry?.materials = [Self.mat(red)]
            k.eulerAngles.z = .pi / 4
            k.position = SCNVector3(0, it.h / 2 - it.w * 0.55, 0)
            n.addChildNode(k)
            let bead = SCNNode(geometry: SCNSphere(radius: it.w * 0.08))
            bead.geometry?.materials = [Self.mat(gold, shiny: true)]
            bead.position = SCNVector3(0, it.h / 2 - it.w * 1.15, 0.01)
            n.addChildNode(bead)
            let tl = it.h - it.w * 1.3
            let tassel = SCNNode(geometry: SCNCone(topRadius: it.w * 0.05, bottomRadius: it.w * 0.15, height: max(0.05, tl)))
            tassel.geometry?.materials = [Self.mat(red)]
            tassel.position = SCNVector3(0, -it.h / 2 + max(0.05, tl) / 2, 0)
            n.addChildNode(tassel)
        case .fu:
            let side = it.w / 1.414
            let sq = SCNNode(geometry: SCNBox(width: side, height: side, length: d, chamferRadius: 0))
            sq.geometry?.materials = [Self.mat(red)]
            sq.eulerAngles.z = .pi / 4
            n.addChildNode(sq)
            let t = label("福", at: .zero, color: gold, size: side * 0.6)
            t.constraints = []
            t.position = SCNVector3(0, -side * 0.3, d / 2 + 0.002)
            n.addChildNode(t)
        case .stocking:
            let leg = SCNNode(geometry: SCNBox(width: it.w * 0.6, height: it.h * 0.75, length: d, chamferRadius: 0.01))
            leg.geometry?.materials = [Self.mat(red)]
            leg.position = SCNVector3(-it.w * 0.15, it.h * 0.05, 0)
            n.addChildNode(leg)
            let foot = SCNNode(geometry: SCNBox(width: it.w * 0.9, height: it.h * 0.25, length: d, chamferRadius: 0.02))
            foot.geometry?.materials = [Self.mat(red)]
            foot.position = SCNVector3(it.w * 0.05, -it.h * 0.36, 0)
            n.addChildNode(foot)
            let cuff = SCNNode(geometry: SCNBox(width: it.w * 0.7, height: it.h * 0.18, length: d * 1.4, chamferRadius: 0.01))
            cuff.geometry?.materials = [Self.mat(NSColor.white)]
            cuff.position = SCNVector3(-it.w * 0.15, it.h * 0.41, 0)
            n.addChildNode(cuff)
        case .bunting:
            let flags = 9
            let cols = ["#e03131", "#fcc419", "#37b24d", "#1c7ed6", "#f8f9fa"]
            for i in 0..<flags {
                let t = (Double(i) + 0.5) / Double(flags)
                let x = (t - 0.5) * it.w
                let sag = it.h * 0.35 * (1 - pow(2 * t - 1, 2))
                let tri = SCNNode(geometry: Self.triangle(it.w / Double(flags) * 0.8, it.h * 0.6))
                tri.geometry?.materials = [Self.mat(Self.color(cols[i % cols.count]))]
                tri.geometry?.firstMaterial?.isDoubleSided = true
                tri.position = SCNVector3(x, it.h / 2 - sag, 0)
                n.addChildNode(tri)
            }
        }
        return n
    }

    /// A downward-pointing flag, top edge at y = 0.
    private static func triangle(_ w: Double, _ h: Double) -> SCNGeometry {
        let src = SCNGeometrySource(vertices: [SCNVector3(-w / 2, 0, 0), SCNVector3(0, -h, 0), SCNVector3(w / 2, 0, 0)])
        let el = SCNGeometryElement(indices: [Int32(0), 1, 2], primitiveType: .triangles)
        return SCNGeometry(sources: [src], elements: [el])
    }
}

// MARK: - Offscreen render for snapshots

extension Preview3DView {
    /// Whole room from the usual corner, and a view of the back wall from the middle of the room.
    static func snapshotCameras(_ r: RoomSize) -> [(String, Vec3, Vec3)] {
        let c = Vec3(r.width / 2, r.height / 2, r.depth / 2)
        let span = max(r.width, r.height, r.depth)
        return [
            ("room", Vec3(c.x + span * 0.9, c.y + span * 0.9, c.z - span * 1.5), c),
            ("back-wall", Vec3(r.width / 2, 1.4, r.depth * 0.25), Vec3(r.width / 2, 1.5, r.depth)),
            ("floor", Vec3(r.width * 0.5, 1.2, 0.3), Vec3(r.width * 0.5, 0.2, r.depth * 0.45)),
        ]
    }

    @MainActor
    static func render(_ s: RoomState, pictures: [String: CGImage], eye: Vec3, look: Vec3, to path: String) {
        let view = Preview3DView(state: s, camera: CameraRequest(preset: .standard), pictures: pictures)
        let c = Coordinator()
        view.build3D(into: c.content, s, c)
        c.scene.rootNode.addChildNode(c.content)
        let cam = SCNNode()
        cam.camera = SCNCamera()
        cam.camera?.fieldOfView = 55
        cam.camera?.zNear = 0.02
        cam.position = v(eye)
        cam.look(at: v(look))
        c.scene.rootNode.addChildNode(cam)
        var tags: [TagNode] = []
        c.content.enumerateHierarchy { n, _ in if let t = n as? TagNode { tags.append(t) } }
        layoutTags(tags, camera: cam, viewport: CGSize(width: 700, height: 450), points: view.tagPoints)
        // The lights come with the scene (Preview3DView.addLights).
        c.scene.background.contents = NSColor(white: 0.97, alpha: 1)
        let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        r.scene = c.scene
        r.pointOfView = cam
        let img = r.snapshot(atTime: 0, with: CGSize(width: 1400, height: 900), antialiasingMode: .multisampling4X)
        if let t = img.tiffRepresentation, let b = NSBitmapImageRep(data: t), let png = b.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }

    /// The scene as the live view draws it (`large` labels and markers, a camera preset, a 45° lens), rendered
    /// offscreen: snapshots use it for the 3D main view, which the in-process window snapshot leaves blank.
    @MainActor
    static func renderImage(_ s: RoomState, pictures: [String: CGImage], large: Bool, preset: CameraRequest.Preset,
                            size: CGSize, mesh: SCNGeometry? = nil, fit: FitOverlay? = nil) -> CGImage? {
        let view = Preview3DView(state: s, camera: CameraRequest(preset: preset), large: large, pictures: pictures, mesh: mesh, fit: fit)
        let c = Coordinator()
        view.build3D(into: c.content, s, c)
        c.scene.rootNode.addChildNode(c.content)
        c.camera.camera = SCNCamera()
        c.camera.camera?.fieldOfView = 45
        c.camera.camera?.zNear = 0.05
        c.scene.rootNode.addChildNode(c.camera)
        _ = view.placeCamera(c, s, preset, aspect: Double(size.width / max(size.height, 1)))
        // Labels sized as in a window drawn at 2 pixels per point.
        var tags: [TagNode] = []
        c.content.enumerateHierarchy { n, _ in if let t = n as? TagNode { tags.append(t) } }
        layoutTags(tags, camera: c.camera, viewport: CGSize(width: size.width / 2, height: size.height / 2), points: view.tagPoints)
        // The lights come with the scene (Preview3DView.addLights).
        c.scene.background.contents = NSColor(white: 0.97, alpha: 1)
        let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        r.scene = c.scene
        r.pointOfView = c.camera
        let img = r.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
