// Draws the grid (Front: one depth layer; Top: the room from above) and answers
// "what is under this point" for clicks. Pure function of a state snapshot plus
// the local view settings, so the same geometry serves drawing and hit-testing.

import RoomCore
import SwiftUI
import simd

enum GridHit: Equatable {
    case square(ChessSquare)
    case cube(String)
    case landmark(String)
    /// A ball or light on a Christmas tree (Front: only the front half's): the tree's id and the ornament's.
    case ornament(tree: String, id: String)
    /// A Christmas tree's foliage or trunk (the tree's id).
    case tree(String)
    /// The browser panel.
    case browser
    /// A ball or balloon (its id).
    case prop(String)
    /// A dice set (its id).
    case dice(String)
    /// A wall decoration (its id).
    case decor(String)
    case none
}

enum Palette {
    static let page = Color(red: 0.95, green: 0.95, blue: 0.96)
    static let room = Color.white
    static let minor = Color(red: 0.92, green: 0.93, blue: 0.95)
    static let major = Color(red: 0.76, green: 0.78, blue: 0.82)
    static let label = Color(red: 0.45, green: 0.47, blue: 0.52)
    static let regionFill = Color(red: 0.88, green: 0.96, blue: 0.87)
    static let regionStroke = Color(red: 0.30, green: 0.58, blue: 0.32)
    static let regionPill = Color(red: 0.16, green: 0.40, blue: 0.22)
    static let wood = Color(red: 0.95, green: 0.85, blue: 0.64)
    static let woodLine = Color(red: 0.45, green: 0.30, blue: 0.15)
    static let red = Color(red: 0.77, green: 0.14, blue: 0.11)
    static let black = Color(red: 0.08, green: 0.09, blue: 0.10)
    static let head = Color(red: 0.04, green: 0.56, blue: 0.35)
    static let pointing = Color(red: 0.85, green: 0.28, blue: 0.06)
    static let select = Color(red: 0.12, green: 0.45, blue: 0.95)
    static let legal = Color(red: 0.10, green: 0.65, blue: 0.30)
    static let layerBand = Color(red: 0.86, green: 0.91, blue: 1.0)
    static let towerWood = Color(red: 0.87, green: 0.68, blue: 0.42)
    static let towerPlate = Color(red: 0.55, green: 0.42, blue: 0.30)
    static let treeGreen = Color(red: 0.11, green: 0.46, blue: 0.22)
    static let treeDark = Color(red: 0.05, green: 0.30, blue: 0.13)
    static let trunk = Color(red: 0.42, green: 0.27, blue: 0.14)
    static let star = Color(red: 1.0, green: 0.80, blue: 0.10)
    static let wire = Color(red: 0.02, green: 0.16, blue: 0.06)
    static let browser = Color(red: 0.16, green: 0.38, blue: 0.85)
}

struct GridPainter {
    let state: RoomState
    let mode: GridMode
    let vp: GridViewport
    let selection: ChessSquare?
    let legal: [ChessSquare]
    /// Frame pictures by image id, decoded and upright (PictureStore).
    var pictures: [String: CGImage] = [:]

    var room: RoomSize { state.room }
    var layer: Int { RoomMath.zToLayer(state.cursor.z, room, state.layerCount) }
    var k: Double { vp.scale }
    var layerBand: (lo: Double, hi: Double) {
        let t = RoomMath.layerThickness(room, state.layerCount)
        return (Double(layer - 1) * t, Double(layer) * t)
    }

    func pt(_ p: PlanePoint) -> CGPoint {
        let s = vp.toScreen(p)
        return CGPoint(x: s.x, y: s.y)
    }

    func pt(_ v: Vec3) -> CGPoint { pt(mode.plane(v)) }

    func rect(_ r: PlaneRect, minPoints: Double = 0) -> CGRect {
        let a = pt(PlanePoint(r.minA, r.maxB)), b = pt(PlanePoint(r.maxA, r.minB))
        var cr = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        if cr.width < minPoints { cr = cr.insetBy(dx: (cr.width - minPoints) / 2, dy: 0) }
        if cr.height < minPoints { cr = cr.insetBy(dx: 0, dy: (cr.height - minPoints) / 2) }
        return cr
    }

    // MARK: which things show in this view

    func landmarkOnLayer(_ lm: Landmark) -> Bool {
        RoomMath.layers(of: lm, room, state.layerCount).contains(layer)
    }

    func cubeVisible(_ o: CubeObject) -> Bool {
        mode == .top || RoomMath.cube(o, touchesLayer: layer, room, state.layerCount)
    }

    /// Board intersections drawn in this view, with their screen positions.
    func squares(_ b: ChessBoardPose) -> [(sq: ChessSquare, p: CGPoint)] {
        var out: [(ChessSquare, CGPoint)] = []
        let band = layerBand
        for f in 0..<Xiangqi.files {
            for r in 0..<Xiangqi.ranks {
                let room = b.intersectionToRoom(file: f, rank: r)
                if mode == .front && !(room.z >= band.lo && room.z < band.hi) { continue }
                out.append((ChessSquare(file: f, rank: r), pt(room)))
            }
        }
        return out
    }

    var pieceRadius: Double {
        guard let b = state.chess?.board else { return 0 }
        return max(b.cell * 0.44 * k, 7)
    }

    // MARK: hit testing

    func hit(_ s: CGPoint) -> GridHit {
        if let c = state.chess {
            let r = pieceRadius
            var best: (ChessSquare, Double)?
            for (sq, p) in squares(c.board) {
                let d = hypot(p.x - s.x, p.y - s.y)
                if d <= max(r, 10), d < (best?.1 ?? .infinity) { best = (sq, d) }
            }
            if let best { return .square(best.0) }
        }
        if let o = ornamentHit(s) { return .ornament(tree: o.tree, id: o.id) }
        if let p = propAt(s) { return .prop(p.id) }
        if let d = diceAt(s) { return .dice(d.id) }
        let slack = 6.0
        for o in state.objects.reversed() where cubeVisible(o) {
            if cubeOutline(o).boundingRect.insetBy(dx: -slack, dy: -slack).contains(s) { return .cube(o.id) }
        }
        if let t = treeAt(s) { return .tree(t.id) }
        if onBrowser(s) { return .browser }
        if let d = decorAt(s) { return .decor(d.id) }
        for lm in state.landmarks.reversed() where mode == .top || landmarkOnLayer(lm) {
            if rect(mode.rect(of: lm), minPoints: 12).contains(s) { return .landmark(lm.id) }
        }
        return .none
    }

    // MARK: drawing

    func draw(_ ctx: inout GraphicsContext, size: CGSize) {
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Palette.page))
        let roomRect = rect(mode.roomRect(room))
        ctx.fill(Path(roomRect), with: .color(Palette.room))
        if mode == .top {
            // The cursor's layer as a band, so depth layers stay visible from above.
            let band = layerBand
            let r = rect(PlaneRect(minA: 0, minB: band.lo, maxA: room.width, maxB: band.hi))
            ctx.fill(Path(r), with: .color(Palette.layerBand))
        }
        drawGridLines(&ctx, roomRect)
        ctx.stroke(Path(roomRect), with: .color(Palette.major), lineWidth: 1.5)
        drawLandmarks(&ctx)
        drawDecor(&ctx)
        if let c = state.chess { drawChess(&ctx, c) }
        if let t = state.tower { drawTower(&ctx, t) }
        // Front: trees outside the current layer first (faint), so the ones in it are drawn on top.
        for t in state.trees.sorted(by: { (mode == .front && !treeTouchesLayer($0) ? 0 : 1) < (mode == .front && !treeTouchesLayer($1) ? 0 : 1) }) {
            drawTree(&ctx, t)
        }
        if let b = state.browser { drawBrowser(&ctx, b) }
        drawCubes(&ctx)
        drawDiceSets(&ctx)
        drawProps(&ctx)
        drawHeadset(&ctx)
        drawCursor(&ctx)
        drawCaption(&ctx)
    }

    private func gridStep() -> Double {
        for s in [0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2, 5] where s * k >= 22 { return s }
        return 10
    }

    private func drawGridLines(_ ctx: inout GraphicsContext, _ roomRect: CGRect) {
        let step = gridStep()
        let majorEvery = step < 1 ? (step >= 0.25 ? 1.0 : step * 4) : step
        let full = mode.roomRect(room)
        var inner = ctx
        inner.clip(to: Path(roomRect))
        func lines(along limit: Double, vertical: Bool) {
            var v = 0.0
            while v <= limit + 1e-9 {
                let isMajor = abs(v / majorEvery - (v / majorEvery).rounded()) < 1e-6
                var p = Path()
                if vertical {
                    let x = pt(PlanePoint(v, 0)).x
                    p.move(to: CGPoint(x: x, y: roomRect.minY)); p.addLine(to: CGPoint(x: x, y: roomRect.maxY))
                } else {
                    let y = pt(PlanePoint(0, v)).y
                    p.move(to: CGPoint(x: roomRect.minX, y: y)); p.addLine(to: CGPoint(x: roomRect.maxX, y: y))
                }
                inner.stroke(p, with: .color(isMajor ? Palette.major : Palette.minor), lineWidth: 1)
                if isMajor && v > 1e-9 && v < limit - 1e-9 {
                    let t = Text(Self.metres(v)).font(.system(size: 11)).foregroundColor(Palette.label)
                    if vertical {
                        inner.draw(t, at: CGPoint(x: pt(PlanePoint(v, 0)).x + 3, y: min(roomRect.maxY, vp.height) - 3), anchor: .bottomLeading)
                    } else {
                        inner.draw(t, at: CGPoint(x: max(roomRect.minX, 0) + 4, y: pt(PlanePoint(0, v)).y + 2), anchor: .topLeading)
                    }
                }
                v += step
            }
        }
        lines(along: full.maxA, vertical: true)
        lines(along: full.maxB, vertical: false)
    }

    static func metres(_ v: Double) -> String {
        if abs(v - v.rounded()) < 1e-6 { return "\(Int(v.rounded())) m" }
        return String(format: "%.2f m", v)
    }

    func pill(_ ctx: inout GraphicsContext, _ text: String, at p: CGPoint, fill: Color, faint: Bool = false) {
        let t = ctx.resolve(Text(text).font(.system(size: 12, weight: .semibold)).foregroundColor(.white))
        let sz = t.measure(in: CGSize(width: 400, height: 40))
        // Keep the whole pill on screen.
        let x = min(max(p.x, 2), vp.width - sz.width - 14)
        let box = CGRect(x: x, y: max(p.y - sz.height / 2 - 3, 2), width: sz.width + 12, height: sz.height + 6)
        var c = ctx
        if faint { c.opacity = 0.45 }
        c.fill(Path(roundedRect: box, cornerRadius: box.height / 2), with: .color(fill))
        c.draw(t, at: CGPoint(x: box.midX, y: box.midY), anchor: .center)
    }

    private func drawLandmarks(_ ctx: inout GraphicsContext) {
        for lm in state.landmarks {
            let here = mode == .top || landmarkOnLayer(lm)
            let r = rect(mode.rect(of: lm), minPoints: 8)
            let path = Path(roundedRect: r, cornerRadius: 3)
            var c = ctx
            if here {
                c.fill(path, with: .color(Palette.regionFill.opacity(0.85)))
                c.stroke(path, with: .color(Palette.regionStroke), style: StrokeStyle(lineWidth: 2, dash: [7, 4]))
            } else {
                c.opacity = 0.35
                c.stroke(path, with: .color(Palette.label), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
            }
            let span = RoomMath.layers(of: lm, room, state.layerCount)
            let where_ = span.count == 1 ? "Layer \(span.lowerBound)" : "Layers \(span.lowerBound)–\(span.upperBound)"
            let label = here && mode == .front ? lm.name : "\(lm.name) · \(where_)"
            pill(&ctx, label, at: CGPoint(x: max(r.minX + 6, 2), y: r.minY), fill: Palette.regionPill, faint: !here)
        }
    }

    /// Screen outline of a cube: its rotated square projected onto this view's plane.
    func cubeOutline(_ o: CubeObject) -> Path {
        let h = o.size / 2
        let q = simd_quatd(ix: o.rotation.x, iy: o.rotation.y, iz: o.rotation.z, r: o.rotation.w)
        let corners: [SIMD3<Double>] = mode == .front
            ? [SIMD3(-h, -h, 0), SIMD3(h, -h, 0), SIMD3(h, h, 0), SIMD3(-h, h, 0)]
            : [SIMD3(-h, 0, -h), SIMD3(h, 0, -h), SIMD3(h, 0, h), SIMD3(-h, 0, h)]
        var p = Path()
        for (i, c) in corners.enumerated() {
            let w = q.act(c)
            let s = pt(Vec3(o.x + w.x, o.y + w.y, o.z + w.z))
            if i == 0 { p.move(to: s) } else { p.addLine(to: s) }
        }
        p.closeSubpath()
        // Keep tiny cubes clickable / visible.
        if p.boundingRect.width < 6 {
            let c = pt(o.position)
            return Path(CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6))
        }
        return p
    }

    private func drawCubes(_ ctx: inout GraphicsContext) {
        for o in state.objects where cubeVisible(o) {
            var c = ctx
            if mode == .front && RoomMath.zToLayer(o.z, room, state.layerCount) != layer { c.opacity = 0.35 }
            let p = cubeOutline(o)
            c.fill(p, with: .color(Color(hex: o.color) ?? .blue))
            c.stroke(p, with: .color(.black.opacity(0.35)), lineWidth: 1)
        }
    }

    private func drawHeadset(_ ctx: inout GraphicsContext) {
        guard let hs = state.headset, hs.connected, let head = hs.head else { return }
        let headLayer = RoomMath.zToLayer(head.pos.z, room, state.layerCount)
        let c = pt(head.pos)
        var g = ctx
        if mode == .front && headLayer != layer { g.opacity = 0.45 }
        g.stroke(Path(ellipseIn: CGRect(x: c.x - 12, y: c.y - 12, width: 24, height: 24)), with: .color(Palette.head), lineWidth: 2.5)
        if mode == .top {
            let f = head.forward
            let len = (f.x * f.x + f.z * f.z).squareRoot()
            if len > 1e-3 {
                var a = Path()
                a.move(to: c)
                a.addLine(to: CGPoint(x: c.x + f.x / len * 30, y: c.y - f.z / len * 30))
                g.stroke(a, with: .color(Palette.head), lineWidth: 3)
            }
        }
        g.draw(Text("You · Layer \(headLayer)").font(.system(size: 13, weight: .bold)).foregroundColor(Palette.head),
               at: CGPoint(x: c.x + 16, y: c.y), anchor: .leading)
        if let hands = hs.hands {
            for (name, h) in [("Left", hands.left), ("Right", hands.right)] {
                guard h.pointing, let t = h.target else { continue }
                let p = pt(t)
                var x = Path()
                x.move(to: CGPoint(x: p.x - 8, y: p.y - 8)); x.addLine(to: CGPoint(x: p.x + 8, y: p.y + 8))
                x.move(to: CGPoint(x: p.x + 8, y: p.y - 8)); x.addLine(to: CGPoint(x: p.x - 8, y: p.y + 8))
                ctx.stroke(x, with: .color(Palette.pointing), lineWidth: 2.5)
                let label = RoomMath.pointingSpot(h, state) ?? "Layer \(RoomMath.zToLayer(t.z, room, state.layerCount))"
                ctx.draw(Text("\(name) hand → \(label)")
                    .font(.system(size: 12)).foregroundColor(Palette.pointing), at: CGPoint(x: p.x + 11, y: p.y), anchor: .leading)
            }
        }
    }

    private func drawCursor(_ ctx: inout GraphicsContext) {
        let c = pt(state.cursor)
        let r = CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)
        ctx.fill(Path(ellipseIn: r), with: .color(.black))
        ctx.stroke(Path(ellipseIn: r), with: .color(.white), lineWidth: 2)
    }

    private func drawCaption(_ ctx: inout GraphicsContext) {
        let text: String
        switch mode {
        case .front:
            let b = layerBand
            text = "Front view · Layer \(layer) of \(state.layerCount) · depth \(String(format: "%.2f–%.2f", b.lo, b.hi)) m"
        case .top:
            text = "Top view · far wall at the top · cursor height \(String(format: "%.2f", state.cursor.y)) m · blue band = Layer \(layer)"
        }
        let t = ctx.resolve(Text(text).font(.system(size: 12, weight: .medium)).foregroundColor(Palette.label))
        let sz = t.measure(in: CGSize(width: 900, height: 40))
        let box = CGRect(x: 8, y: 8, width: sz.width + 12, height: sz.height + 6)
        ctx.fill(Path(roundedRect: box, cornerRadius: 5), with: .color(.white.opacity(0.85)))
        ctx.draw(t, at: CGPoint(x: box.midX, y: box.midY), anchor: .center)
    }

    // MARK: chess

    private func drawChess(_ ctx: inout GraphicsContext, _ c: ChessState) {
        let b = c.board
        if mode == .top { drawBoardTop(&ctx, b) } else { drawBoardFront(&ctx, b) }
        let vis = squares(b)
        let visible = Dictionary(uniqueKeysWithValues: vis.map { ($0.sq, $0.p) })
        let r = pieceRadius
        if let last = c.lastMove {
            for sq in [last.from, last.to] {
                if let p = visible[sq] {
                    let box = CGRect(x: p.x - r - 2, y: p.y - r - 2, width: 2 * r + 4, height: 2 * r + 4)
                    ctx.stroke(Path(box), with: .color(Palette.select.opacity(0.6)), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                }
            }
        }
        for piece in c.pieces {
            guard let p = visible[piece.square] else { continue }
            let color = piece.side == .red ? Palette.red : Palette.black
            let disc = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
            ctx.fill(Path(ellipseIn: disc), with: .color(Color(red: 0.99, green: 0.96, blue: 0.88)))
            ctx.stroke(Path(ellipseIn: disc), with: .color(color), lineWidth: max(1.5, r * 0.12))
            if piece.type == "K" && c.inCheck && piece.side == c.turn {
                ctx.stroke(Path(ellipseIn: disc.insetBy(dx: -4, dy: -4)), with: .color(Palette.red), lineWidth: 3)
            }
            ctx.draw(Text(Xiangqi.glyph(type: piece.type, side: piece.side))
                .font(.system(size: max(9, r * 1.15), weight: .bold)).foregroundColor(color), at: p, anchor: .center)
            if piece.square == selection {
                ctx.stroke(Path(ellipseIn: disc.insetBy(dx: -3, dy: -3)), with: .color(Palette.select), lineWidth: 3)
            }
        }
        for sq in legal {
            guard let p = visible[sq] else { continue }
            let d = max(8, r * 0.55)
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)), with: .color(Palette.legal))
        }
    }

    private func drawBoardTop(_ ctx: inout GraphicsContext, _ b: ChessBoardPose) {
        var slab = Path()
        for (i, c) in RoomMath.boardCorners(b).enumerated() {
            let p = pt(PlanePoint(c.x, c.z))
            if i == 0 { slab.move(to: p) } else { slab.addLine(to: p) }
        }
        slab.closeSubpath()
        ctx.fill(slab, with: .color(Palette.wood))
        ctx.stroke(slab, with: .color(Palette.woodLine), lineWidth: 1.5)
        func sp(_ f: Double, _ r: Double) -> CGPoint {
            let l = SIMD2((f - 4) * b.cell, (r - 4.5) * b.cell)
            return pt(b.localToRoom(lx: l.x, lz: l.y))
        }
        var lines = Path()
        for r in 0...9 { lines.move(to: sp(0, Double(r))); lines.addLine(to: sp(8, Double(r))) }
        for f in 0...8 {
            if f == 0 || f == 8 {
                lines.move(to: sp(Double(f), 0)); lines.addLine(to: sp(Double(f), 9))
            } else {
                lines.move(to: sp(Double(f), 0)); lines.addLine(to: sp(Double(f), 4))
                lines.move(to: sp(Double(f), 5)); lines.addLine(to: sp(Double(f), 9))
            }
        }
        for (r0, r1) in [(0.0, 2.0), (7.0, 9.0)] {
            lines.move(to: sp(3, r0)); lines.addLine(to: sp(5, r1))
            lines.move(to: sp(5, r0)); lines.addLine(to: sp(3, r1))
        }
        ctx.stroke(lines, with: .color(Palette.woodLine), lineWidth: 1)
        // File letters on Red's side, rank numbers on the left, when big enough to read.
        if b.cell * k >= 16 {
            let font = Font.system(size: 10, weight: .medium)
            for f in 0...8 {
                ctx.draw(Text(String(XiangqiRules.fileLetters[f])).font(font).foregroundColor(Palette.woodLine), at: sp(Double(f), -0.75), anchor: .center)
            }
            for r in 0...9 {
                ctx.draw(Text("\(r)").font(font).foregroundColor(Palette.woodLine), at: sp(-0.75, Double(r)), anchor: .center)
            }
            ctx.draw(Text("Red").font(.system(size: 10, weight: .bold)).foregroundColor(Palette.red), at: sp(4, -0.75), anchor: .center)
        }
    }

    private func drawBoardFront(_ ctx: inout GraphicsContext, _ b: ChessBoardPose) {
        let band = layerBand
        guard let xr = RoomMath.boardXRange(b, zMin: band.lo, zMax: band.hi) else { return }
        let top = pt(PlanePoint(xr.lowerBound, b.y)), bottom = pt(PlanePoint(xr.upperBound, b.y - 0.02))
        let r = CGRect(x: top.x, y: top.y, width: max(bottom.x - top.x, 2), height: max(bottom.y - top.y, 4))
        ctx.fill(Path(r), with: .color(Palette.wood))
        ctx.stroke(Path(r), with: .color(Palette.woodLine), lineWidth: 1)
        ctx.draw(Text("Chessboard cross-section").font(.system(size: 11)).foregroundColor(Palette.woodLine),
                 at: CGPoint(x: r.minX, y: r.maxY + 3), anchor: .topLeading)
    }
}

// MARK: - Block tower

extension GridPainter {
    /// Front: whether a box with these corners reaches into the current layer's depth band.
    func touchesLayer(_ corners: [Vec3]) -> Bool {
        let band = layerBand
        let zs = corners.map(\.z)
        return zs.max()! >= band.lo && zs.min()! < band.hi
    }

    /// Screen outline of a box: the convex hull of its projected corners.
    func outline(_ corners: [Vec3]) -> Path {
        let pts = corners.map { pt($0) }.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [CGPoint] = [], upper: [CGPoint] = []
        for p in pts {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        for p in pts.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        let hull = Array(lower.dropLast()) + Array(upper.dropLast())
        var path = Path()
        guard let first = hull.first else { return path }
        path.move(to: first)
        for p in hull.dropFirst() { path.addLine(to: p) }
        path.closeSubpath()
        return path
    }

    /// Base plate and blocks. Front: only what reaches into the current layer (blocks whose centre is
    /// in another layer drawn faint). Top: everything, lower levels first. The active block is outlined
    /// in blue.
    func drawTower(_ ctx: inout GraphicsContext, _ t: TowerState) {
        let plate = Tower.plateCorners(t.base, size: t.size)
        let plateHere = mode == .top || touchesLayer(plate)
        if plateHere {
            let p = outline(plate)
            ctx.fill(p, with: .color(Palette.towerPlate))
            ctx.stroke(p, with: .color(.black.opacity(0.4)), lineWidth: 1)
        }
        // The set-aside pile's footprint: a dashed square with a "Set aside" tag (taken blocks lie there).
        if let a = t.aside {
            let half = t.size.l / 2
            let r = simd_quatd(angle: a.yaw, axis: SIMD3(0, 1, 0))
            let corners = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].flatMap { sx, sz -> [Vec3] in
                let w = r.act(SIMD3(sx * half, 0, sz * half))
                return [Vec3(a.x + w.x, a.y, a.z + w.z), Vec3(a.x + w.x, a.y + t.size.h, a.z + w.z)]
            }
            if mode == .top || touchesLayer(corners) {
                let p = outline(corners)
                ctx.stroke(p, with: .color(Palette.towerPlate.opacity(0.8)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                let c = t.takenCounts
                let box = p.boundingRect
                pill(&ctx, "Set aside · human \(c.human) · AI \(c.ai)", at: CGPoint(x: box.minX, y: box.maxY + 12), fill: Palette.towerPlate.opacity(0.7))
            }
        }
        let blocks = mode == .top ? t.blocks.sorted { $0.y < $1.y } : t.blocks
        var activePath: Path?
        for b in blocks {
            let corners = Tower.blockCorners(b, size: t.size)
            if mode == .front && !touchesLayer(corners) { continue }
            let p = outline(corners)
            var c = ctx
            if mode == .front && RoomMath.zToLayer(b.z, room, state.layerCount) != layer { c.opacity = 0.4 }
            let shade = 0.88 + 0.12 * Tower.variation(for: b.id)
            c.fill(p, with: .color(Palette.towerWood.opacity(shade)))
            c.stroke(p, with: .color(Palette.woodLine.opacity(0.7)), lineWidth: 0.8)
            if b.id == t.active { activePath = p }
        }
        if let a = activePath {
            ctx.stroke(a, with: .color(Palette.select), lineWidth: 3)
        }
        if plateHere {
            let box = outline(plate).boundingRect
            let label = t.status == .playing ? "Block Tower" : (t.endReason == .noMoves ? "Block Tower · no block left" : "Block Tower · fell")
            pill(&ctx, label, at: CGPoint(x: box.minX, y: box.maxY + 12), fill: Palette.towerPlate)
        }
    }
}

// MARK: - Christmas tree

extension GridPainter {
    /// Screen radius of a ball (kept clickable when zoomed out).
    func ballPoints(_ t: TreeState) -> Double { max(t.ballRadius * k, 5) }
    /// Screen radius of a light bulb: smaller than a ball, but still a clear target.
    func bulbPoints(_ t: TreeState) -> Double { max(t.bulbRadius * k, 3.5) }

    /// Balls and lights drawn in this view, bottom first (Front: the front half only, which faces the viewer).
    func visibleOrnaments(_ t: TreeState) -> [TreeOrnament] {
        t.ornaments.filter { mode == .top || Tree.facesFront($0.angle) }.sorted { $0.t < $1.t }
    }

    /// Trees in the order a click tries them: Front, the ones in the current layer (drawn on top) first.
    private var treesTopFirst: [TreeState] {
        guard mode == .front else { return state.trees }
        return state.trees.filter { treeTouchesLayer($0) } + state.trees.filter { !treeTouchesLayer($0) }
    }

    /// The ball or light under (or within a few points of) a screen point, and its tree: the nearest one,
    /// trees drawn on top first.
    func ornamentHit(_ s: CGPoint) -> (tree: String, id: String)? {
        for t in treesTopFirst {
            var best: (String, Double)?
            for o in visibleOrnaments(t).reversed() {
                let r = (o.isLight ? bulbPoints(t) : ballPoints(t)) + 4
                let p = pt(t.position(of: o))
                let d = hypot(p.x - s.x, p.y - s.y)
                if d <= r, d < (best?.1 ?? .infinity) { best = (o.id, d) }
            }
            if let best { return (t.id, best.0) }
        }
        return nil
    }

    /// The tree a screen point means and the spot on its foliage (Front: the front-facing side), within
    /// 6 points (RoomCore Tree.pick: Front prefers the trees in the current layer, then the nearest trunk).
    func treeSpot(_ s: CGPoint) -> (tree: TreeState, spot: TreeSpot)? {
        let p = vp.toPlane(x: s.x, y: s.y)
        let slack = 6 / max(k, 1e-6)
        switch mode {
        case .front:
            let b = layerBand
            return Tree.pick(state.trees, frontX: p.a, y: p.b, layer: b.lo...b.hi, slack: slack)
        case .top: return Tree.pick(state.trees, topX: p.a, z: p.b, slack: slack)
        }
    }

    /// The tree whose foliage or (Front) trunk is under a screen point.
    func treeAt(_ s: CGPoint) -> TreeState? {
        if let hit = treeSpot(s) { return hit.tree }
        guard mode == .front else { return nil }
        return treesTopFirst.first { trunkRect($0).insetBy(dx: -4, dy: -4).contains(s) }
    }

    func trunkRect(_ t: TreeState) -> CGRect {
        rect(PlaneRect(minA: t.base.x - t.trunkRadius, minB: t.base.y, maxA: t.base.x + t.trunkRadius, maxB: t.foliageBottomY),
             minPoints: 4)
    }

    /// Front: whether the tree reaches into the current layer (otherwise it is drawn faint).
    func treeTouchesLayer(_ t: TreeState) -> Bool {
        let band = layerBand
        return t.touchesLayer(band.lo...band.hi)
    }


    private func starPath(center c: CGPoint, radius r: Double) -> Path {
        var p = Path()
        for i in 0..<10 {
            let a = Double(i) * .pi / 5 - .pi / 2
            let rr = i % 2 == 0 ? r : r * 0.45
            let q = CGPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a))
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.closeSubpath()
        return p
    }

    /// Front: trunk and foliage triangle (three tier lines), the front half's wires, balls and lights.
    /// Top: the foliage disc with rings at t = 1/3 and 2/3, every wire, ball and light (lower ones first).
    /// Both: the star when it is on, and a label with the lights state below.
    func drawTree(_ ctx: inout GraphicsContext, _ t: TreeState) {
        var c = ctx
        if mode == .front && !treeTouchesLayer(t) { c.opacity = 0.45 }
        let r0 = t.foliageRadius
        var labelAt: CGPoint
        switch mode {
        case .front:
            let tr = trunkRect(t)
            c.fill(Path(tr), with: .color(Palette.trunk))
            var tri = Path()
            tri.move(to: pt(PlanePoint(t.base.x - r0, t.foliageBottomY)))
            tri.addLine(to: pt(PlanePoint(t.base.x + r0, t.foliageBottomY)))
            tri.addLine(to: pt(PlanePoint(t.base.x, t.tipY)))
            tri.closeSubpath()
            c.fill(tri, with: .color(Palette.treeGreen))
            c.stroke(tri, with: .color(Palette.treeDark), lineWidth: 1.5)
            var tiers = Path()
            for tt in [0.3, 0.55, 0.78] {
                let r = t.radius(at: tt), y = t.y(at: tt)
                tiers.move(to: pt(PlanePoint(t.base.x - r, y)))
                tiers.addLine(to: pt(PlanePoint(t.base.x + r, y)))
            }
            c.stroke(tiers, with: .color(Palette.treeDark.opacity(0.6)), lineWidth: 1)
            labelAt = CGPoint(x: tr.minX - 40, y: tr.maxY + 12)
        case .top:
            let ctr = pt(PlanePoint(t.base.x, t.base.z))
            let rp = r0 * k
            let disc = Path(ellipseIn: CGRect(x: ctr.x - rp, y: ctr.y - rp, width: 2 * rp, height: 2 * rp))
            c.fill(disc, with: .color(Palette.treeGreen))
            c.stroke(disc, with: .color(Palette.treeDark), lineWidth: 1.5)
            for f in [2.0 / 3, 1.0 / 3] {
                let rr = rp * f
                c.stroke(Path(ellipseIn: CGRect(x: ctr.x - rr, y: ctr.y - rr, width: 2 * rr, height: 2 * rr)),
                         with: .color(Palette.treeDark.opacity(0.6)), lineWidth: 1)
            }
            // A tick on the rim where angle 0 (the front of the room) is.
            var tick = Path()
            tick.move(to: CGPoint(x: ctr.x, y: ctr.y + rp - 6)); tick.addLine(to: CGPoint(x: ctr.x, y: ctr.y + rp + 6))
            c.stroke(tick, with: .color(Palette.treeDark), lineWidth: 2)
            labelAt = CGPoint(x: ctr.x - rp, y: ctr.y + rp + 14)
        }
        // Wires between lights hung one after the other (Front: only the stretches on the front half).
        var wires = Path()
        for w in t.wires {
            for (a, b) in zip(w, w.dropFirst()) {
                if mode == .front, let sa = t.coneSpot(a), let sb = t.coneSpot(b),
                   !Tree.facesFront(sa.angle) || !Tree.facesFront(sb.angle) { continue }
                wires.move(to: pt(a)); wires.addLine(to: pt(b))
            }
        }
        c.stroke(wires, with: .color(Palette.wire), lineWidth: 1.5)
        // Balls (a coloured disc with a white highlight) and lights (a small dot with a halo when lit;
        // dark-ringed and dimmer when the lights are off), lower ones first.
        let br = ballPoints(t), lr = bulbPoints(t)
        for o in visibleOrnaments(t) {
            let p = pt(t.position(of: o))
            let col = Color(hex: Tree.hex(o)) ?? .red
            if o.isLight {
                let dot = Path(ellipseIn: CGRect(x: p.x - lr, y: p.y - lr, width: 2 * lr, height: 2 * lr))
                if t.lights == .off {
                    c.fill(dot, with: .color(col.opacity(0.45)))
                    c.stroke(dot, with: .color(.black.opacity(0.7)), lineWidth: 1)
                } else {
                    let h = lr * 2.6
                    c.fill(Path(ellipseIn: CGRect(x: p.x - h, y: p.y - h, width: 2 * h, height: 2 * h)), with: .color(col.opacity(0.35)))
                    c.fill(dot, with: .color(col))
                    c.fill(Path(ellipseIn: CGRect(x: p.x - lr * 0.45, y: p.y - lr * 0.45, width: lr * 0.9, height: lr * 0.9)),
                           with: .color(.white.opacity(0.85)))
                }
            } else {
                let disc = Path(ellipseIn: CGRect(x: p.x - br, y: p.y - br, width: 2 * br, height: 2 * br))
                c.fill(disc, with: .color(col))
                c.stroke(disc, with: .color(.black.opacity(0.55)), lineWidth: 1)
                // A highlight dot so the balls read as balls.
                c.fill(Path(ellipseIn: CGRect(x: p.x - br * 0.5, y: p.y - br * 0.6, width: br * 0.45, height: br * 0.45)),
                       with: .color(.white.opacity(0.7)))
            }
        }
        if t.star {
            let sp = pt(t.starPosition)
            let sr = max(t.starRadius * k, 8)
            let path = starPath(center: sp, radius: sr)
            c.fill(path, with: .color(Palette.star))
            c.stroke(path, with: .color(Palette.woodLine), lineWidth: 1)
        }
        let nl = t.hungLights.count, nb = t.ornaments.count - nl
        let label = "\(t.name) · lights \(Tree.lightsWord(t.lights)) · \(nl) light\(nl == 1 ? "" : "s") · \(nb) ball\(nb == 1 ? "" : "s") · \(t.star ? "star" : "no star")"
        pill(&ctx, label, at: labelAt, fill: Palette.treeDark, faint: mode == .front && !treeTouchesLayer(t))
    }
}

// MARK: - Browser panel

extension GridPainter {
    /// Front: whether the panel reaches into the current layer (otherwise it is drawn faint).
    func browserTouchesLayer(_ b: BrowserState) -> Bool { touchesLayer(b.corners) }

    /// Screen ends of the panel's bottom edge in Top view (left, right as its reader sees them).
    func browserEnds(_ b: BrowserState) -> (CGPoint, CGPoint) {
        let c = b.corners
        return (pt(c[0]), pt(c[1]))
    }

    func onBrowser(_ s: CGPoint) -> Bool {
        guard let b = state.browser else { return false }
        switch mode {
        case .front:
            return outline(b.corners).boundingRect.insetBy(dx: -4, dy: -4).contains(s)
        case .top:
            let (a, c) = browserEnds(b)
            let dx = c.x - a.x, dy = c.y - a.y
            let l2 = max(dx * dx + dy * dy, 1e-9)
            let t = min(1, max(0, ((s.x - a.x) * dx + (s.y - a.y) * dy) / l2))
            return hypot(a.x + t * dx - s.x, a.y + t * dy - s.y) <= 8
        }
    }

    /// Front: the panel's outline (an edge-on panel is a thin bar), faint when it is not in this layer.
    /// Top: a thick line with an arrow the way the page faces. Both: a "Browser · <title> · facing you" label.
    func drawBrowser(_ ctx: inout GraphicsContext, _ b: BrowserState) {
        var c = ctx
        let faint = mode == .front && !browserTouchesLayer(b)
        if faint { c.opacity = 0.4 }
        let head = state.headset?.connected == true ? state.headset?.head : nil
        let title = b.title.isEmpty ? "(loading)" : (b.title.count > 28 ? String(b.title.prefix(27)) + "…" : b.title)
        let label = "Browser · \(title) · \(b.facingText(head: head))"
        var labelAt: CGPoint
        switch mode {
        case .front:
            var box = outline(b.corners).boundingRect
            if box.width < 5 { box = box.insetBy(dx: (box.width - 5) / 2, dy: 0) }
            let path = Path(roundedRect: box, cornerRadius: 3)
            c.fill(path, with: .color(Palette.browser.opacity(0.16)))
            c.stroke(path, with: .color(Palette.browser), lineWidth: 2.5)
            // A title bar strip along the top edge.
            let bar = CGRect(x: box.minX, y: box.minY, width: box.width, height: min(10, box.height / 4))
            c.fill(Path(bar), with: .color(Palette.browser.opacity(0.55)))
            labelAt = CGPoint(x: box.minX, y: box.maxY + 12)
        case .top:
            let (a, e) = browserEnds(b)
            var line = Path()
            line.move(to: a); line.addLine(to: e)
            c.stroke(line, with: .color(Palette.browser), style: StrokeStyle(lineWidth: 6, lineCap: .round))
            // Arrow from the middle the way the page faces.
            let n = b.normal
            let mid = CGPoint(x: (a.x + e.x) / 2, y: (a.y + e.y) / 2)
            let tip = CGPoint(x: mid.x + n.x * 34, y: mid.y - n.z * 34)
            var arrow = Path()
            arrow.move(to: mid); arrow.addLine(to: tip)
            let ang = atan2(tip.y - mid.y, tip.x - mid.x)
            for d in [2.6, -2.6] {
                arrow.move(to: tip)
                arrow.addLine(to: CGPoint(x: tip.x + 9 * cos(ang + d), y: tip.y + 9 * sin(ang + d)))
            }
            c.stroke(arrow, with: .color(Palette.browser), lineWidth: 2.5)
            labelAt = CGPoint(x: min(a.x, e.x), y: max(a.y, e.y, tip.y) + 14)
        }
        pill(&ctx, label, at: labelAt, fill: Palette.browser, faint: faint)
    }
}

extension Color {
    init?(hex: String) {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}
