// A Christmas tree seen from where the headset user stands (the tree's zoom chip), and the right-click items
// every view offers on a tree. The picture faces the user: screen left is their left, up is up; the half of the
// tree facing them is drawn solid and takes clicks, the far half's balls and lights are faint and only counted.
// It follows the user round the tree with hysteresis (RoomCore TreeSide) and holds still while a menu is open.
// Without a headset it shows the side facing the front of the room and says so.

import AppKit
import RoomCore
import SwiftUI

// MARK: - Menu items on a tree

/// The tree items of a right-click menu, each naming the tree ("Tree 2: Hang Ball Here (my side)").
@MainActor
struct TreeMenu {
    let model: ConsoleModel

    /// Where I Point first (while, or up to 15 s after, a hand points at this tree), then hang a ball or a light at
    /// the clicked spot (with the side it lands on relative to me), remove the ball or light under the click, the
    /// lights (current one ticked), the star, remove all lights / balls, remove the tree.
    func add(_ m: NSMenu, _ t: TreeState, ornament: String?, spot: TreeSpot?) {
        let n = t.name
        let bearing = model.viewBearing(t)
        if let p = model.treePointing(on: t.id) {
            let words = Tree.spotWords(p.spot, bearing: bearing)
            let when = p.live ? "Where I Point" : "Where I Pointed \(p.ago) s Ago"
            m.addItem(hangMenu(t, title: "\(n): Hang Light \(when) (\(words))", spot: p.spot, light: true))
            m.addItem(hangMenu(t, title: "\(n): Hang Ball \(when) (\(words))", spot: p.spot, light: false))
            m.addItem(.separator())
        }
        if let spot {
            let side = Tree.sideSuffix(spot.angle, bearing: bearing)
            m.addItem(hangMenu(t, title: "\(n): Hang Ball Here\(side)", spot: spot, light: false))
            m.addItem(hangMenu(t, title: "\(n): Hang Light Here\(side)", spot: spot, light: true))
        }
        if let id = ornament, let o = t.ornaments.first(where: { $0.id == id }) {
            let title = "\(n): Remove This \(o.isLight ? "Light" : "Ball") (\(Tree.colorTitle(o)))"
            m.addItem(ClosureMenuItem(title) { model.send(.treeOrnamentRemove(tree: t.id, id: id)) })
        }
        m.addItem(.separator())
        for (mode, title) in [(TreeLights.on, "Lights: On"), (.twinkle, "Lights: Twinkle"), (.off, "Lights: Off")] {
            let i = ClosureMenuItem("\(n): \(title)") { model.send(.treeLights(tree: t.id, mode: mode)) }
            i.state = t.lights == mode ? .on : .off
            m.addItem(i)
        }
        m.addItem(ClosureMenuItem("\(n): \(t.star ? "Remove Star" : "Star on Top")") { model.send(.treeStar(tree: t.id, on: !t.star)) })
        let nl = t.hungLights.count, nb = t.ornaments.count - nl
        m.addItem(ClosureMenuItem(nl == 0 ? "\(n): Remove All Lights" : "\(n): Remove All Lights (\(nl))", enabled: nl > 0) {
            model.send(.treeOrnamentsClear(tree: t.id, kind: .light))
        })
        m.addItem(ClosureMenuItem(nb == 0 ? "\(n): Remove All Balls" : "\(n): Remove All Balls (\(nb))", enabled: nb > 0) {
            model.send(.treeOrnamentsClear(tree: t.id, kind: .ball))
        })
        m.addItem(ClosureMenuItem("Remove \(n)") { model.send(.treeRemove(tree: t.id)) })
    }

    /// A "Hang Ball / Light …" item with one colour per submenu entry, all hanging at `spot`.
    private func hangMenu(_ t: TreeState, title: String, spot: TreeSpot, light: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        sub.delegate = model.menuTracker
        if light {
            for c in LightColor.allCases {
                let i = ClosureMenuItem(Tree.colorTitle(c)) { model.send(.treeLightAdd(tree: t.id, color: c, angle: spot.angle, t: spot.t)) }
                i.image = Self.swatch(Tree.hex(c), bulb: true)
                i.setAccessibilityLabel("Hang a \(Tree.colorTitle(c).lowercased()) light on \(t.name)")
                sub.addItem(i)
            }
        } else {
            for c in OrnamentColor.allCases {
                let i = ClosureMenuItem(Tree.colorTitle(c)) { model.send(.treeOrnamentAdd(tree: t.id, color: c, angle: spot.angle, t: spot.t)) }
                i.image = Self.swatch(Tree.hex(c))
                i.setAccessibilityLabel("Hang a \(c.rawValue) ball on \(t.name)")
                sub.addItem(i)
            }
        }
        item.submenu = sub
        return item
    }

    /// A small filled circle for a colour menu item (a light: a smaller dot in a soft halo).
    static func swatch(_ hex: String, bulb: Bool = false) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            let col = NSColor(Color(hex: hex) ?? .red)
            if bulb {
                col.withAlphaComponent(0.35).setFill()
                NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
                col.setFill()
                NSBezierPath(ovalIn: r.insetBy(dx: 3.5, dy: 3.5)).fill()
                return true
            }
            col.setFill()
            NSColor.black.withAlphaComponent(0.5).setStroke()
            let p = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            p.fill()
            p.stroke()
            return true
        }
    }

    /// Every item title of a menu, submenus indented (for the snapshot log).
    static func titles(_ m: NSMenu, indent: String = "") -> [String] {
        m.items.flatMap { i -> [String] in
            if i.isSeparatorItem { return ["\(indent)----"] }
            let own = "\(indent)\(i.title)\(i.isEnabled ? "" : " [disabled]")\(i.state == .on ? " [ticked]" : "")"
            return [own] + (i.submenu.map { titles($0, indent: indent + "    ") } ?? [])
        }
    }
}

// MARK: - The picture

/// What is under a point of the tree picture.
enum TreeSideHit: Equatable {
    case ornament(String)
    case foliage(TreeSpot)
    case trunk
    case none
}

/// Draws one tree seen from bearing `bearing` (nil: from the front of the room, bearing 0) and hit-tests it.
struct TreeSidePainter {
    let state: RoomState
    let tree: TreeState
    let bearing: Double?
    let size: CGSize
    /// Where a hand points (or pointed) on this tree, with its words.
    let pointing: (side: String, spot: TreeSpot, ago: Int, live: Bool)?

    var b: Double { bearing ?? 0 }
    private var r0: Double { tree.foliageRadius }
    private var top: Double { tree.starPosition.y + tree.starRadius }
    /// Metres → points, the whole tree with room for the side labels.
    var k: Double {
        let w = 2 * r0 * 1.5, h = (top - tree.base.y) * 1.12
        return max(1e-6, min(size.width / w, size.height / h))
    }

    func pt(u: Double, y: Double) -> CGPoint {
        let midY = (tree.base.y + top) / 2
        return CGPoint(x: size.width / 2 + u * k, y: size.height / 2 - (y - midY) * k)
    }

    func plane(_ p: CGPoint) -> (u: Double, y: Double) {
        let midY = (tree.base.y + top) / 2
        return ((p.x - size.width / 2) / k, midY - (p.y - size.height / 2) / k)
    }

    var ballPoints: Double { max(tree.ballRadius * k, 6) }
    var bulbPoints: Double { max(tree.bulbRadius * k, 4) }

    /// The ornaments on my side, bottom first; and the ones on the far side.
    var nearOrnaments: [TreeOrnament] { tree.ornaments.filter { Tree.facesViewer($0.angle, bearing: b) }.sorted { $0.t < $1.t } }
    var farOrnaments: [TreeOrnament] { tree.ornaments.filter { !Tree.facesViewer($0.angle, bearing: b) } }

    func point(of o: TreeOrnament) -> CGPoint {
        let v = tree.sideView(TreeSpot(angle: o.angle, t: o.t), bearing: b)
        return pt(u: v.u, y: v.y)
    }

    func hit(_ s: CGPoint) -> TreeSideHit {
        var best: (String, Double)?
        for o in nearOrnaments {
            let p = point(of: o)
            let d = hypot(p.x - s.x, p.y - s.y)
            if d <= (o.isLight ? bulbPoints : ballPoints) + 4, d < (best?.1 ?? .infinity) { best = (o.id, d) }
        }
        if let best { return .ornament(best.0) }
        let q = plane(s)
        if let sp = tree.spot(sideU: q.u, y: q.y, bearing: b, slack: 6 / k) { return .foliage(sp) }
        if trunkRect.insetBy(dx: -4, dy: -4).contains(s) { return .trunk }
        return .none
    }

    /// The spot a click means (on an ornament: the foliage spot under it, so "Hang … Here" still works).
    func spot(_ s: CGPoint) -> TreeSpot? {
        let q = plane(s)
        return tree.spot(sideU: q.u, y: q.y, bearing: b, slack: 6 / k)
    }

    var trunkRect: CGRect {
        let a = pt(u: -tree.trunkRadius, y: tree.foliageBottomY), c = pt(u: tree.trunkRadius, y: tree.base.y)
        var r = CGRect(x: a.x, y: a.y, width: c.x - a.x, height: c.y - a.y)
        if r.width < 6 { r = r.insetBy(dx: (r.width - 6) / 2, dy: 0) }
        return r
    }

    func draw(_ ctx: inout GraphicsContext) {
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Palette.room))
        // What it stands on.
        let g0 = pt(u: -r0 * 1.45, y: tree.base.y), g1 = pt(u: r0 * 1.45, y: tree.base.y)
        ctx.fill(Path(CGRect(x: g0.x, y: g0.y, width: g1.x - g0.x, height: 6)), with: .color(Palette.major))
        ctx.draw(Text(tree.supportText(state.landmarks)).font(.system(size: 12)).foregroundColor(Palette.label),
                 at: CGPoint(x: g1.x, y: g0.y + 16), anchor: .trailing)
        // My left and right.
        let sideY = pt(u: 0, y: tree.y(at: 0.15)).y
        let sideFont = Font.system(size: 15, weight: .semibold)
        ctx.draw(Text("◀ my left").font(sideFont).foregroundColor(Palette.head), at: CGPoint(x: g0.x, y: sideY), anchor: .leading)
        ctx.draw(Text("my right ▶").font(sideFont).foregroundColor(Palette.head), at: CGPoint(x: g1.x, y: sideY), anchor: .trailing)

        // Trunk and foliage.
        ctx.fill(Path(trunkRect), with: .color(Palette.trunk))
        var tri = Path()
        tri.move(to: pt(u: -r0, y: tree.foliageBottomY))
        tri.addLine(to: pt(u: r0, y: tree.foliageBottomY))
        tri.addLine(to: pt(u: 0, y: tree.tipY))
        tri.closeSubpath()
        ctx.fill(tri, with: .color(Palette.treeGreen))
        ctx.stroke(tri, with: .color(Palette.treeDark), lineWidth: 1.5)
        var tiers = Path()
        for tt in [1.0 / 3, 2.0 / 3] {
            let r = tree.radius(at: tt), y = tree.y(at: tt)
            tiers.move(to: pt(u: -r, y: y))
            tiers.addLine(to: pt(u: r, y: y))
        }
        ctx.stroke(tiers, with: .color(.white.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

        // The far half: faint rings, not clickable.
        for o in farOrnaments {
            let p = point(of: o)
            let r = (o.isLight ? bulbPoints : ballPoints) * 0.8
            let col = Color(hex: Tree.hex(o)) ?? .red
            ctx.stroke(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(col.opacity(0.45)),
                       style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
        }
        // Wires: solid where both ends are on my side.
        var near = Path(), far = Path()
        for w in tree.wires {
            for (a, c) in zip(w, w.dropFirst()) {
                let va = tree.sideView(point: a, bearing: b), vc = tree.sideView(point: c, bearing: b)
                if va.near && vc.near {
                    near.move(to: pt(u: va.u, y: va.y)); near.addLine(to: pt(u: vc.u, y: vc.y))
                } else {
                    far.move(to: pt(u: va.u, y: va.y)); far.addLine(to: pt(u: vc.u, y: vc.y))
                }
            }
        }
        ctx.stroke(far, with: .color(Palette.wire.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        ctx.stroke(near, with: .color(Palette.wire), lineWidth: 2)
        // My side: solid.
        let br = ballPoints, lr = bulbPoints
        for o in nearOrnaments {
            let p = point(of: o)
            let col = Color(hex: Tree.hex(o)) ?? .red
            if o.isLight {
                let dot = Path(ellipseIn: CGRect(x: p.x - lr, y: p.y - lr, width: 2 * lr, height: 2 * lr))
                if tree.lights == .off {
                    ctx.fill(dot, with: .color(col.opacity(0.5)))
                    ctx.stroke(dot, with: .color(.black.opacity(0.7)), lineWidth: 1)
                } else {
                    let h = lr * 2.6
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - h, y: p.y - h, width: 2 * h, height: 2 * h)), with: .color(col.opacity(0.35)))
                    ctx.fill(dot, with: .color(col))
                }
            } else {
                let disc = Path(ellipseIn: CGRect(x: p.x - br, y: p.y - br, width: 2 * br, height: 2 * br))
                ctx.fill(disc, with: .color(col))
                ctx.stroke(disc, with: .color(.black.opacity(0.55)), lineWidth: 1)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - br * 0.5, y: p.y - br * 0.6, width: br * 0.45, height: br * 0.45)),
                         with: .color(.white.opacity(0.7)))
            }
        }
        if tree.star {
            let sp = pt(u: 0, y: tree.starPosition.y)
            let sr = max(tree.starRadius * k, 10)
            var path = Path()
            for i in 0..<10 {
                let a = Double(i) * .pi / 5 - .pi / 2
                let rr = i % 2 == 0 ? sr : sr * 0.45
                let q = CGPoint(x: sp.x + rr * cos(a), y: sp.y + rr * sin(a))
                if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
            }
            path.closeSubpath()
            ctx.fill(path, with: .color(Palette.star))
            ctx.stroke(path, with: .color(Palette.woodLine), lineWidth: 1)
        }
        // Where a hand points (or pointed).
        if let p = pointing {
            let v = tree.sideView(p.spot, bearing: b)
            let c = pt(u: v.u, y: v.y)
            let r = 14.0
            let ring = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            let style = v.near ? StrokeStyle(lineWidth: 3) : StrokeStyle(lineWidth: 2.5, dash: [4, 3])
            ctx.stroke(ring, with: .color(.white), lineWidth: 6)
            ctx.stroke(ring, with: .color(Palette.pointing), style: style)
            var x = Path()
            x.move(to: CGPoint(x: c.x - r - 6, y: c.y)); x.addLine(to: CGPoint(x: c.x + r + 6, y: c.y))
            x.move(to: CGPoint(x: c.x, y: c.y - r - 6)); x.addLine(to: CGPoint(x: c.x, y: c.y + r + 6))
            ctx.stroke(x, with: .color(Palette.pointing), lineWidth: 2)
            let label = "\(p.side) hand \(p.live ? "points" : "pointed \(p.ago) s ago") here (\(Tree.spotWords(p.spot, bearing: bearing)))"
            let t = ctx.resolve(Text(label).font(.system(size: 13, weight: .bold)).foregroundColor(Palette.pointing))
            let sz = t.measure(in: CGSize(width: 600, height: 40))
            let leftSide = c.x > size.width / 2
            let at = CGPoint(x: leftSide ? c.x - r - 10 - sz.width : c.x + r + 10, y: c.y - sz.height / 2 - 18)
            let box = CGRect(x: at.x - 4, y: at.y - 2, width: sz.width + 8, height: sz.height + 4)
            ctx.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(.white.opacity(0.9)))
            ctx.draw(t, at: CGPoint(x: box.midX, y: box.midY), anchor: .center)
        }
    }
}

// MARK: - The view

struct TreeSideView: View {
    let model: ConsoleModel
    let tree: TreeState

    var body: some View {
        if let s = model.state {
            let bearing = model.viewBearing(tree)
            let pointing = model.treePointing(on: tree.id)
            let counts = tree.sideCounts(bearing: bearing ?? 0)
            let sideName = bearing == nil ? "Front side (facing the front of the room)" : "My side"
            let farName = bearing == nil ? "back side" : "far side"
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(tree.sideViewTitle(bearing: bearing, in: s))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(bearing == nil ? Palette.red : Color.primary)
                    Spacer()
                    Button("Back to Room Grid") { model.zoomWholeRoom() }
                        .controlSize(.large)
                        .accessibilityLabel("Leave the tree view and show the whole room grid")
                }
                Text("\(sideName): \(counts.near) (solid, right-click to hang here) · \(farName): \(counts.far) (faint, not clickable)")
                    .font(.callout)
                Text("Left and right are as I see them (same as the Headset view) · up is up · lights \(Tree.lightsWord(tree.lights)) · star \(tree.star ? "on" : "off")")
                    .font(.callout).foregroundStyle(.secondary)
                if let p = pointing {
                    Text("Pointing at \(tree.name): \(Tree.spotWords(p.spot, bearing: bearing)) (\(p.side.lowercased()) hand\(p.live ? "" : ", \(p.ago) s ago")) · right-click the tree → Hang … Where I Point")
                        .font(.callout.weight(.semibold)).foregroundStyle(Palette.pointing)
                }
                GeometryReader { geo in
                    let painter = TreeSidePainter(state: s, tree: tree, bearing: bearing, size: geo.size, pointing: pointing)
                    ZStack {
                        Canvas { ctx, _ in painter.draw(&ctx) }
                        GridInput(onClick: { _ in }, onPan: { _, _ in }, onZoom: { _, _ in }, menu: { p in menu(at: p, painter) })
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(tree.sideViewTitle(bearing: bearing, in: s))
                    .accessibilityValue("\(sideName): \(counts.near). \(farName): \(counts.far).")
                    .accessibilityHint("Right-click the tree to hang a ball or a light on that spot.")
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.12)))
            }
        }
    }

    private func menu(at p: CGPoint, _ painter: TreeSidePainter) -> NSMenu {
        let m = NSMenu()
        m.delegate = model.menuTracker
        m.autoenablesItems = false
        switch painter.hit(p) {
        case .ornament(let id):
            TreeMenu(model: model).add(m, tree, ornament: id, spot: painter.spot(p))
        case .foliage(let sp):
            TreeMenu(model: model).add(m, tree, ornament: nil, spot: sp)
        case .trunk:
            TreeMenu(model: model).add(m, tree, ornament: nil, spot: nil)
        case .none:
            if model.treePointing(on: tree.id) != nil { TreeMenu(model: model).add(m, tree, ornament: nil, spot: nil) }
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Back to Room Grid") { model.zoomWholeRoom() })
        if let s = model.state {
            m.addItem(ClosureMenuItem(model.undoTitle, enabled: !s.placements.isEmpty) { model.send(.placementUndo) })
        }
        return m
    }
}
