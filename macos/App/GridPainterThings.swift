// The grid's balls, balloons, dice sets and wall decorations: hit testing (RoomCore picks in plane coordinates,
// with screen-sized minimums so small things stay clickable) and drawing.

import RoomCore
import SwiftUI

extension GridPainter {
    /// The current layer's depth band, as RoomCore's picks take it.
    var band: ClosedRange<Double> { layerBand.lo...layerBand.hi }

    /// Balls are drawn at least this big (points) so a tennis ball stays visible and clickable.
    static let minPropPoints = 6.0
    /// Width (points) of the edge-on strip a side-wall item is drawn as in Front view, and of a Top view wall item.
    static let wallStripPoints = 8.0

    /// How many times larger dice sets are drawn at this zoom (1 when close enough to see them as they are).
    var diceScale: Double { DiceSpec.displayScale(pointsPerMetre: k) }

    func plane(_ s: CGPoint) -> PlanePoint { vp.toPlane(x: s.x, y: s.y) }

    func propAt(_ s: CGPoint) -> Prop? {
        Props.pick(state.props, mode, at: plane(s), band: band, minRadius: Self.minPropPoints / k, slack: 4 / k)
    }

    func diceAt(_ s: CGPoint) -> DiceSet? {
        DiceSpec.pick(state.dice, mode, at: plane(s), band: band, scale: diceScale, slack: 6 / k)
    }

    func decorAt(_ s: CGPoint) -> DecorState? {
        let p = plane(s)
        switch mode {
        case .front:
            return Decor.pick(state.decor, frontX: p.a, y: p.b, band: band, room, sideWidth: Self.wallStripPoints / k, slack: 4 / k)
        case .top:
            return Decor.pick(state.decor, topX: p.a, z: p.b, room, thickness: (Self.wallStripPoints + 4) / k, slack: 4 / k)
        }
    }

    /// Where a right-click at this room point hangs a new item: Front, the back wall (or a side wall at the room's
    /// left / right edge, within 0.15 m or 20 points); Top, the nearest wall at eye level.
    func decorTarget(_ at: Vec3) -> DecorTarget {
        switch mode {
        case .front:
            return Decor.frontTarget(x: at.x, y: at.y, layerZ: at.z, room, edge: max(Decor.sideWallEdge, 20 / k))
        case .top:
            return Decor.topTarget(x: at.x, z: at.z, room)
        }
    }
}

// MARK: - Labels

extension GridPainter {
    /// A small dark label on a white backing, kept on screen (lighter than a pill, for things that come in numbers).
    func tag(_ ctx: inout GraphicsContext, _ text: String, at p: CGPoint, color: Color = Palette.black, anchor: UnitPoint = .top, faint: Bool = false) {
        // A label whose thing is off screen would be pinned to the edge and misread as being there: leave it out.
        guard p.x > -20, p.x < vp.width + 20, p.y > -30, p.y < vp.height + 20 else { return }
        let t = ctx.resolve(Text(text).font(.system(size: 11, weight: .semibold)).foregroundColor(color))
        let sz = t.measure(in: CGSize(width: 500, height: 40))
        var box = CGRect(x: p.x - anchor.x * (sz.width + 8), y: p.y - anchor.y * (sz.height + 4), width: sz.width + 8, height: sz.height + 4)
        box.origin.x = min(max(box.minX, 2), vp.width - box.width - 2)
        box.origin.y = min(max(box.minY, 2), vp.height - box.height - 2)
        var c = ctx
        if faint { c.opacity = 0.5 }
        c.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(.white.opacity(0.85)))
        c.draw(t, at: CGPoint(x: box.midX, y: box.midY), anchor: .center)
    }
}

// MARK: - Balls and balloons

extension GridPainter {
    /// Screen radius of a prop (balls at true size, at least minPropPoints).
    func propPoints(_ p: Prop) -> Double { max(p.radius * k, Self.minPropPoints) }

    /// Front: the ones outside the current layer first (faint), so those in it are drawn on top. Top: lower first.
    func drawProps(_ ctx: inout GraphicsContext) {
        let order = mode == .front
            ? state.props.filter { !$0.touchesLayer(band) } + state.props.filter { $0.touchesLayer(band) }
            : state.props.sorted { $0.y < $1.y }
        for p in order { drawProp(&ctx, p) }
    }

    func drawProp(_ ctx: inout GraphicsContext, _ p: Prop) {
        let faint = mode == .front && !p.touchesLayer(band)
        let c = pt(p.position)
        let r = propPoints(p)
        var labelY = c.y + r + 3
        if p.kind == .ball, let v = p.variant {
            let angle = Props.screenAngle(p.q, mode)
            ctx.withCGContext { cg in BallArt.draw(v, in: cg, center: c, radius: r, angle: angle, alpha: faint ? 0.35 : 1) }
        } else {
            labelY = drawBalloon(&ctx, p, center: c, radius: r, faint: faint)
        }
        if p.held != nil {
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r - 4, y: c.y - r - 4, width: 2 * r + 8, height: 2 * r + 8)),
                       with: .color(Palette.select), lineWidth: 3)
        }
        var label = p.name
        if let h = p.held { label += " · held (\(h) hand)" } else if r >= 10 { label += " · " + (p.kind == .ball ? (p.variant ?? .soccer).title : (p.gas == .air ? "air" : "helium")) }
        tag(&ctx, label, at: CGPoint(x: c.x, y: labelY), faint: faint)
    }

    /// A balloon's outline centred at c (Front: round is a slightly tall oval, heart a heart; Top: seen from above).
    func balloonPath(_ p: Prop, center c: CGPoint, radius r: Double) -> Path {
        let heart = p.shape == .heart
        if mode == .top {
            let w = heart ? max(Props.balloonHeart.width * k, 2 * r) : 2 * r
            let h = heart ? w * Props.balloonHeart.thickness / Props.balloonHeart.width : 2 * r
            let a = Props.screenAngle(p.q, .top)
            return Path(ellipseIn: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
                .applying(CGAffineTransform(rotationAngle: a).concatenating(CGAffineTransform(translationX: c.x, y: c.y)))
        }
        if !heart { return Path(ellipseIn: CGRect(x: c.x - r * 0.93, y: c.y - r * 1.08, width: 1.86 * r, height: 2.16 * r)) }
        let W = max(Props.balloonHeart.width * k, 2.1 * r), H = W * Props.balloonHeart.height / Props.balloonHeart.width
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: c.y + H / 2))
        path.addCurve(to: CGPoint(x: c.x - W / 2, y: c.y - H * 0.12), control1: CGPoint(x: c.x - W * 0.12, y: c.y + H * 0.32), control2: CGPoint(x: c.x - W / 2, y: c.y + H * 0.12))
        path.addCurve(to: CGPoint(x: c.x, y: c.y - H * 0.3), control1: CGPoint(x: c.x - W / 2, y: c.y - H * 0.6), control2: CGPoint(x: c.x - W * 0.04, y: c.y - H * 0.62))
        path.addCurve(to: CGPoint(x: c.x + W / 2, y: c.y - H * 0.12), control1: CGPoint(x: c.x + W * 0.04, y: c.y - H * 0.62), control2: CGPoint(x: c.x + W / 2, y: c.y - H * 0.6))
        path.addCurve(to: CGPoint(x: c.x, y: c.y + H / 2), control1: CGPoint(x: c.x + W / 2, y: c.y + H * 0.12), control2: CGPoint(x: c.x + W * 0.12, y: c.y + H * 0.32))
        path.closeSubpath()
        return path
    }

    /// The balloon, its knot and (Front) its string hanging from the knot, down to the floor at most. Returns where
    /// its label goes.
    func drawBalloon(_ ctx: inout GraphicsContext, _ p: Prop, center c: CGPoint, radius r: Double, faint: Bool) -> Double {
        var g = ctx
        if faint { g.opacity = 0.35 }
        let col = Color(hex: (p.color ?? .red).hex) ?? .red
        let body = balloonPath(p, center: c, radius: r)
        let box = body.boundingRect
        if mode == .front {
            // The string: a gentle wave from the knot down, lying along the floor if it reaches it.
            let knotY = box.maxY
            let len = Props.stringLength(p.gas ?? .helium)
            let floorY = pt(PlanePoint(p.x, 0)).y
            let endY = min(knotY + len * k, floorY)
            var s = Path()
            s.move(to: CGPoint(x: c.x, y: knotY))
            let steps = 16
            for i in 1...steps {
                let t = Double(i) / Double(steps)
                s.addLine(to: CGPoint(x: c.x + sin(t * .pi * 3) * min(4, 0.025 * k), y: knotY + t * (endY - knotY)))
            }
            let left = len * k - (endY - knotY)
            if left > 1 { s.addLine(to: CGPoint(x: c.x + min(left, 0.3 * k), y: endY)) }
            g.stroke(s, with: .color(Color(white: 0.35)), lineWidth: 1)
            var knot = Path()
            let kn = max(2.5, 0.015 * k)
            knot.move(to: CGPoint(x: c.x, y: knotY - 1))
            knot.addLine(to: CGPoint(x: c.x - kn, y: knotY + kn))
            knot.addLine(to: CGPoint(x: c.x + kn, y: knotY + kn))
            knot.closeSubpath()
            g.fill(knot, with: .color(col))
        }
        g.fill(body, with: .linearGradient(Gradient(colors: [col.opacity(0.85), col]), startPoint: CGPoint(x: box.minX, y: box.minY), endPoint: CGPoint(x: box.maxX, y: box.maxY)))
        g.stroke(body, with: .color(.black.opacity(0.45)), lineWidth: 1)
        // A glossy highlight up-left.
        g.fill(Path(ellipseIn: CGRect(x: box.minX + box.width * 0.2, y: box.minY + box.height * 0.14, width: box.width * 0.22, height: box.height * 0.3)),
               with: .color(.white.opacity(0.55)))
        if mode == .top {
            g.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(.black.opacity(0.5)))
        }
        return box.maxY + 3
    }
}

// MARK: - Dice sets

extension GridPainter {
    /// Front: the sets outside the current layer first (faint).
    func drawDiceSets(_ ctx: inout GraphicsContext) {
        let order = mode == .front
            ? state.dice.filter { !$0.touchesLayer(band) } + state.dice.filter { $0.touchesLayer(band) }
            : state.dice
        for d in order { drawDiceSet(&ctx, d) }
    }

    /// Tray (dark red rim, green felt seen from above), the dice with the pips of the face toward the viewer when
    /// they are shown, the cup with its gold knob, all magnified about the tray's centre when the set would be too
    /// small to read; and a label with the values and total or the state.
    func drawDiceSet(_ ctx: inout GraphicsContext, _ d: DiceSet) {
        let m = diceScale
        let faint = mode == .front && !d.touchesLayer(band)
        var g = ctx
        if faint { g.opacity = 0.4 }
        func mag(_ ps: [Vec3]) -> [Vec3] { ps.map { d.magnified($0, m) } }
        let tray = outline(mag(d.trayPoints))
        g.fill(tray, with: .color(Color(hex: DiceSpec.trayColor) ?? .red))
        g.stroke(tray, with: .color(.black.opacity(0.5)), lineWidth: 1)
        if mode == .top {
            g.fill(outline(mag(d.feltPoints)), with: .color(Color(hex: DiceSpec.trayFeltColor) ?? .green))
        }
        let view = mode == .top ? Vec3(0, -1, 0) : Vec3(0, 0, 1)
        let cupFirst = !d.covered
        func drawCup() {
            let cup = outline(mag(d.cupPoints))
            let col = Color(hex: DiceSpec.cupColor) ?? .red
            g.fill(cup, with: .linearGradient(Gradient(colors: [col.opacity(0.85), col, .black.opacity(0.75)]),
                                              startPoint: CGPoint(x: cup.boundingRect.minX, y: cup.boundingRect.midY),
                                              endPoint: CGPoint(x: cup.boundingRect.maxX, y: cup.boundingRect.midY)))
            g.stroke(cup, with: .color(.black.opacity(0.6)), lineWidth: 1)
            if mode == .top {
                // The rim's ring seen from above.
                let rim = outline(mag(DiceGeometry.circle(d.cup.pose, radius: DiceSpec.cupTopOuterRadius, heights: [DiceSpec.cupHeight])))
                g.stroke(rim, with: .color(.black.opacity(0.35)), lineWidth: 1)
            }
            let kc = pt(d.magnified(d.knobCenter, m))
            let kr = max(DiceSpec.knobRadius * k * m, 2.5)
            let knob = Path(ellipseIn: CGRect(x: kc.x - kr, y: kc.y - kr, width: 2 * kr, height: 2 * kr))
            g.fill(knob, with: .color(Color(hex: DiceSpec.knobColor) ?? .yellow))
            g.stroke(knob, with: .color(.black.opacity(0.4)), lineWidth: 0.8)
        }
        if cupFirst { drawCup() }
        // Dice, far / low ones first.
        let shown = d.dice.compactMap { die in die.pose.map { (die, $0) } }
            .sorted { mode == .top ? $0.1.y < $1.1.y : $0.1.z > $1.1.z }
        for (die, pose) in shown {
            let body = outline(mag(DiceGeometry.dieCorners(pose)))
            g.fill(body, with: .color(Color(hex: DiceSpec.dieColor) ?? .white))
            g.stroke(body, with: .color(.black.opacity(die.held != nil ? 0 : 0.55)), lineWidth: 0.8)
            if die.held != nil { g.stroke(body, with: .color(Palette.select), lineWidth: 2) }
            guard DiceSpec.dieSize * k * m >= 6 else { continue }
            let face = DiceGeometry.faceToward(pose, view: view)
            let pr = max((face.value == 1 ? DiceSpec.pipRadiusOne : DiceSpec.pipRadius) * k * m, 0.9)
            for pip in DiceGeometry.pips(pose, face: face) {
                let c = pt(d.magnified(pip.center, m))
                g.fill(Path(ellipseIn: CGRect(x: c.x - pr, y: c.y - pr, width: 2 * pr, height: 2 * pr)),
                       with: .color(Color(hex: pip.red ? DiceSpec.redPipColor : DiceSpec.pipColor) ?? .black))
            }
        }
        if !cupFirst { drawCup() }
        let box = rect(d.displayRect(mode, scale: m))
        if d.held != nil || d.cup.held != nil {
            g.stroke(Path(roundedRect: box.insetBy(dx: -4, dy: -4), cornerRadius: 5), with: .color(Palette.select), lineWidth: 3)
        }
        if d.shaking {
            // A few motion marks either side while the dice rattle.
            var marks = Path()
            for s in [-1.0, 1.0] {
                for i in 0..<3 {
                    let x = s < 0 ? box.minX - 6 - Double(i) * 4 : box.maxX + 6 + Double(i) * 4
                    marks.move(to: CGPoint(x: x, y: box.midY - 6)); marks.addLine(to: CGPoint(x: x, y: box.midY + 6))
                }
            }
            g.stroke(marks, with: .color(Palette.black.opacity(0.6)), lineWidth: 1.5)
        }
        var label = "\(d.name): \(d.valuesText ?? d.stateText)"
        if m > 1.5 { label += String(format: " · drawn %.0f× size", m) }
        pill(&ctx, label, at: CGPoint(x: box.midX - 40, y: box.maxY + 13), fill: Color(hex: DiceSpec.trayColor) ?? .red, faint: faint)
    }
}

// MARK: - Wall decorations

extension GridPainter {
    /// A colour that stands for the kind where it is only a strip (side walls in Front, every wall in Top).
    static func decorHex(_ it: DecorState) -> String {
        switch it.kind {
        case .frame: DecorArt.frameHex(it.style)
        case .wreath: "#2b6a34"
        case .clock: "#5f6368"
        case .knot, .fu, .stocking: "#c4161c"
        case .bunting: "#e3a400"
        }
    }

    /// Back wall items first (behind everything), then the side walls, the front wall last.
    func drawDecor(_ ctx: inout GraphicsContext) {
        let rank: (DecorState) -> Int = { $0.wall == .back ? 0 : $0.wall == .front ? 2 : 1 }
        for it in state.decor.sorted(by: { rank($0) < rank($1) }) {
            switch mode {
            case .front: drawDecorFront(&ctx, it)
            case .top: drawDecorTop(&ctx, it)
            }
        }
    }

    /// The item's outer rectangle on screen (back / front wall items in Front view).
    func wallRect(_ it: DecorState) -> CGRect {
        let ps = it.corners(room).map { pt($0) }
        let xs = ps.map(\.x), ys = ps.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    func drawDecorFront(_ ctx: inout GraphicsContext, _ it: DecorState) {
        let here = it.touchesLayer(band, room)
        switch it.wall {
        case .back:
            let r = wallRect(it)
            var g = ctx
            if !here { g.opacity = 0.8 }
            drawDecorFace(&g, it, r)
            var label = it.name
            if it.isFrame && it.image == nil { label += " · no picture" }
            let below = it.kind == .bunting ? (Decor.buntingFlags(it, room).map { pt($0.tip).y }.max() ?? r.maxY) : r.maxY
            tag(&ctx, label, at: CGPoint(x: r.midX, y: below + 3))
        case .front:
            // Seen from behind (the viewer stands outside the front wall): only its outline.
            let r = wallRect(it)
            var g = ctx
            g.opacity = here ? 0.9 : 0.5
            let path = Path(roundedRect: r, cornerRadius: 2)
            g.fill(path, with: .color(Palette.label.opacity(0.12)))
            g.stroke(path, with: .color(Palette.label), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            tag(&ctx, "\(it.name) · front wall, seen from behind", at: CGPoint(x: r.midX, y: r.minY - 3), anchor: .bottom, faint: !here)
        case .left, .right:
            // Edge-on: a strip along the room's side, the item's height.
            let top = pt(PlanePoint(0, it.y + it.h / 2)).y, bottom = pt(PlanePoint(0, it.y - it.h / 2)).y
            let wpt = max(it.d * k, Self.wallStripPoints)
            let edge = pt(PlanePoint(it.wall == .left ? 0 : room.width, 0)).x
            let x = it.wall == .left ? edge : edge - wpt
            let strip = CGRect(x: x, y: top, width: wpt, height: bottom - top)
            var g = ctx
            if !here { g.opacity = 0.3 }
            let col = Color(hex: Self.decorHex(it)) ?? .red
            g.fill(Path(roundedRect: strip, cornerRadius: 2), with: .color(col))
            g.stroke(Path(roundedRect: strip, cornerRadius: 2), with: .color(.black.opacity(0.5)), lineWidth: 1)
            if here {
                let at = CGPoint(x: it.wall == .left ? strip.maxX + 4 : strip.minX - 4, y: strip.midY)
                tag(&ctx, "\(it.name) · \(it.wall.label)", at: at, anchor: it.wall == .left ? .leading : .trailing)
            }
        }
    }

    /// Top view: a short thick bar just inside its wall, with its name further in.
    func drawDecorTop(_ ctx: inout GraphicsContext, _ it: DecorState) {
        let c = it.corners(room)
        var a = pt(c[0]), b = pt(c[1])
        let n = Decor.normal(it.wall)
        let nx = n.x, ny = -n.z // screen: x right, y down (far wall at the top)
        let off = Self.wallStripPoints / 2 + 1
        a.x += nx * off; a.y += ny * off; b.x += nx * off; b.y += ny * off
        var line = Path()
        line.move(to: a); line.addLine(to: b)
        let col = Color(hex: Self.decorHex(it)) ?? .red
        ctx.stroke(line, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: Self.wallStripPoints + 2, lineCap: .butt))
        ctx.stroke(line, with: .color(col), style: StrokeStyle(lineWidth: Self.wallStripPoints, lineCap: .butt))
        let mid = CGPoint(x: (a.x + b.x) / 2 + nx * 10, y: (a.y + b.y) / 2 + ny * 10)
        let anchor: UnitPoint = switch it.wall {
        case .back: .top
        case .front: .bottom
        case .left: .leading
        case .right: .trailing
        }
        tag(&ctx, it.name, at: mid, anchor: anchor)
    }

    /// The item face-on in its outer rectangle: what someone in the room sees on the wall.
    func drawDecorFace(_ g: inout GraphicsContext, _ it: DecorState, _ r: CGRect) {
        switch it.kind {
        case .frame: drawFrame(&g, it, r)
        case .wreath: drawWreath(&g, r)
        case .clock: drawClock(&g, r)
        case .knot: drawKnot(&g, r)
        case .fu: drawFu(&g, r)
        case .stocking: drawStocking(&g, r)
        case .bunting: drawBunting(&g, it)
        }
    }

    func drawFrame(_ g: inout GraphicsContext, _ it: DecorState, _ r: CGRect) {
        let geo = it.frameGeometry
        let mould = max(geo.moulding * k, 2), mat = geo.mat * k
        // A soft shadow on the wall, the moulding with a lighter inner bevel, the mat, the picture.
        g.fill(Path(r.offsetBy(dx: 2, dy: 3)), with: .color(.black.opacity(0.18)))
        let col = Color(hex: DecorArt.frameHex(it.style)) ?? .brown
        g.fill(Path(r), with: .color(col))
        g.stroke(Path(r), with: .color(.black.opacity(0.55)), lineWidth: 1)
        let innerEdge = r.insetBy(dx: mould, dy: mould)
        g.stroke(Path(r.insetBy(dx: mould * 0.45, dy: mould * 0.45)), with: .color(.white.opacity(it.style == .white ? 0.9 : 0.25)), lineWidth: max(0.5, mould * 0.2))
        if mat > 0 { g.fill(Path(innerEdge), with: .color(Color(red: 0.97, green: 0.96, blue: 0.93))) }
        let opening = innerEdge.insetBy(dx: mat, dy: mat)
        if let id = it.image, let img = pictures[id] {
            g.draw(Image(decorative: img, scale: 1), in: opening)
        } else {
            g.fill(Path(opening), with: .color(Color(white: 0.85)))
            if opening.height >= 22 && opening.width >= 40 {
                g.draw(Text(it.image == nil ? "no picture" : "loading…").font(.system(size: 10, weight: .medium)).foregroundColor(Palette.label),
                       at: CGPoint(x: opening.midX, y: opening.midY), anchor: .center)
            }
        }
        g.stroke(Path(opening), with: .color(.black.opacity(0.35)), lineWidth: 0.8)
    }

    func drawWreath(_ g: inout GraphicsContext, _ r: CGRect) {
        let c = CGPoint(x: r.midX, y: r.midY), R = r.width / 2
        let ringR = R * 0.72, band = R * 0.5
        g.stroke(Path(ellipseIn: CGRect(x: c.x - ringR, y: c.y - ringR, width: 2 * ringR, height: 2 * ringR)),
                 with: .color(Color(red: 0.12, green: 0.36, blue: 0.17)), lineWidth: band)
        // Sprigs of lighter and darker green, and red berries, around the ring.
        for i in 0..<28 {
            let a = Double(i) / 28 * 2 * .pi
            let rr = ringR + (i % 2 == 0 ? 0.22 : -0.22) * band
            let p = CGPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a))
            let s = max(1.5, band * 0.32)
            g.fill(Path(ellipseIn: CGRect(x: p.x - s, y: p.y - s * 0.6, width: 2 * s, height: 1.2 * s)),
                   with: .color(i % 3 == 0 ? Color(red: 0.24, green: 0.55, blue: 0.27) : Color(red: 0.08, green: 0.28, blue: 0.12)))
        }
        for i in 0..<9 {
            let a = Double(i) / 9 * 2 * .pi + 0.3
            let p = CGPoint(x: c.x + ringR * cos(a), y: c.y + ringR * sin(a))
            let s = max(1.2, band * 0.13)
            g.fill(Path(ellipseIn: CGRect(x: p.x - s, y: p.y - s, width: 2 * s, height: 2 * s)), with: .color(Color(red: 0.8, green: 0.1, blue: 0.1)))
        }
        // The bow at the bottom.
        let red = Color(red: 0.79, green: 0.12, blue: 0.13)
        let bc = CGPoint(x: c.x, y: c.y + ringR), bw = R * 0.42
        var bow = Path()
        bow.move(to: bc); bow.addLine(to: CGPoint(x: bc.x - bw, y: bc.y - bw * 0.5)); bow.addLine(to: CGPoint(x: bc.x - bw, y: bc.y + bw * 0.5)); bow.closeSubpath()
        bow.move(to: bc); bow.addLine(to: CGPoint(x: bc.x + bw, y: bc.y - bw * 0.5)); bow.addLine(to: CGPoint(x: bc.x + bw, y: bc.y + bw * 0.5)); bow.closeSubpath()
        bow.move(to: bc); bow.addLine(to: CGPoint(x: bc.x - bw * 0.5, y: bc.y + bw * 1.1)); bow.addLine(to: CGPoint(x: bc.x - bw * 0.2, y: bc.y + bw * 1.1)); bow.closeSubpath()
        bow.move(to: bc); bow.addLine(to: CGPoint(x: bc.x + bw * 0.5, y: bc.y + bw * 1.1)); bow.addLine(to: CGPoint(x: bc.x + bw * 0.2, y: bc.y + bw * 1.1)); bow.closeSubpath()
        g.fill(bow, with: .color(red))
        g.fill(Path(ellipseIn: CGRect(x: bc.x - bw * 0.22, y: bc.y - bw * 0.22, width: bw * 0.44, height: bw * 0.44)), with: .color(red.opacity(0.8)))
    }

    /// The clock shows this Mac's time, like the headset's shows its own.
    func drawClock(_ g: inout GraphicsContext, _ r: CGRect) {
        let c = CGPoint(x: r.midX, y: r.midY), R = r.width / 2
        let face = Path(ellipseIn: r)
        g.fill(face, with: .color(.white))
        g.stroke(Path(ellipseIn: r.insetBy(dx: R * 0.04, dy: R * 0.04)), with: .color(Color(white: 0.2)), lineWidth: max(1.5, R * 0.08))
        var ticks = Path()
        for i in 0..<12 {
            let a = Double(i) / 12 * 2 * .pi
            let l = i % 3 == 0 ? 0.2 : 0.1
            ticks.move(to: CGPoint(x: c.x + R * 0.82 * sin(a), y: c.y - R * 0.82 * cos(a)))
            ticks.addLine(to: CGPoint(x: c.x + R * (0.82 - l) * sin(a), y: c.y - R * (0.82 - l) * cos(a)))
        }
        g.stroke(ticks, with: .color(Color(white: 0.15)), lineWidth: max(1, R * 0.04))
        let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        let minute = Double(comps.minute ?? 0) + Double(comps.second ?? 0) / 60
        let hour = Double((comps.hour ?? 0) % 12) + minute / 60
        var hands = Path()
        for (frac, len) in [(hour / 12, 0.48), (minute / 60, 0.7)] {
            let a = frac * 2 * .pi
            hands.move(to: c); hands.addLine(to: CGPoint(x: c.x + R * len * sin(a), y: c.y - R * len * cos(a)))
        }
        g.stroke(hands, with: .color(Color(white: 0.1)), style: StrokeStyle(lineWidth: max(1.2, R * 0.06), lineCap: .round))
        g.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(Palette.red))
    }

    /// Hanging cord, the red knot (a diamond with its lattice and gold edge), a bead, the tassel.
    func drawKnot(_ g: inout GraphicsContext, _ r: CGRect) {
        let red = Color(red: 0.77, green: 0.09, blue: 0.11), gold = Color(red: 0.85, green: 0.68, blue: 0.2)
        let cx = r.midX
        let s = min(r.width, r.height * 0.36) / 2
        let kc = CGPoint(x: cx, y: r.minY + r.height * 0.1 + s)
        var cord = Path()
        cord.move(to: CGPoint(x: cx, y: r.minY)); cord.addLine(to: CGPoint(x: cx, y: kc.y - s))
        g.stroke(cord, with: .color(red), lineWidth: max(1, s * 0.12))
        var diamond = Path()
        diamond.move(to: CGPoint(x: cx, y: kc.y - s)); diamond.addLine(to: CGPoint(x: cx + s, y: kc.y))
        diamond.addLine(to: CGPoint(x: cx, y: kc.y + s)); diamond.addLine(to: CGPoint(x: cx - s, y: kc.y)); diamond.closeSubpath()
        g.fill(diamond, with: .color(red))
        var lattice = Path()
        for t in [-0.5, 0.0, 0.5] {
            lattice.move(to: CGPoint(x: cx + s * (t - 0.5) * 1, y: kc.y + s * (t + 0.5) * 1 - s))
            lattice.addLine(to: CGPoint(x: cx + s * (t + 0.5), y: kc.y + s * (t + 0.5)))
            lattice.move(to: CGPoint(x: cx - s * (t - 0.5), y: kc.y + s * (t + 0.5) - s))
            lattice.addLine(to: CGPoint(x: cx - s * (t + 0.5), y: kc.y + s * (t + 0.5)))
        }
        g.stroke(lattice, with: .color(Color(red: 0.5, green: 0.03, blue: 0.05)), lineWidth: max(0.6, s * 0.06))
        g.stroke(diamond, with: .color(gold), lineWidth: max(0.8, s * 0.08))
        let beadY = kc.y + s + max(2, s * 0.2)
        let br = max(1.5, s * 0.16)
        g.fill(Path(ellipseIn: CGRect(x: cx - br, y: beadY - br, width: 2 * br, height: 2 * br)), with: .color(gold))
        let tTop = beadY + br, tBottom = r.maxY
        var tassel = Path()
        for i in -4...4 {
            tassel.move(to: CGPoint(x: cx + Double(i) * s * 0.03, y: tTop))
            tassel.addLine(to: CGPoint(x: cx + Double(i) * s * 0.07, y: tBottom))
        }
        g.stroke(tassel, with: .color(red), lineWidth: max(0.8, s * 0.06))
        g.fill(Path(CGRect(x: cx - s * 0.18, y: tTop, width: s * 0.36, height: max(2, s * 0.22))), with: .color(gold))
    }

    /// Red paper turned 45° with 福 upright on it.
    func drawFu(_ g: inout GraphicsContext, _ r: CGRect) {
        var d = Path()
        d.move(to: CGPoint(x: r.midX, y: r.minY)); d.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        d.addLine(to: CGPoint(x: r.midX, y: r.maxY)); d.addLine(to: CGPoint(x: r.minX, y: r.midY)); d.closeSubpath()
        g.fill(d, with: .color(Color(red: 0.84, green: 0.12, blue: 0.15)))
        g.stroke(d, with: .color(Color(red: 0.85, green: 0.68, blue: 0.2)), lineWidth: max(1, r.width * 0.02))
        if r.width >= 12 {
            g.draw(Text("福").font(.system(size: r.width * 0.42, weight: .heavy)).foregroundColor(Color(red: 0.1, green: 0.05, blue: 0.03)),
                   at: CGPoint(x: r.midX, y: r.midY), anchor: .center)
        }
    }

    /// A red stocking, white cuff on top, the toe toward the viewer's right.
    func drawStocking(_ g: inout GraphicsContext, _ r: CGRect) {
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        var sock = Path()
        sock.move(to: p(0.08, 0.2)); sock.addLine(to: p(0.62, 0.2)); sock.addLine(to: p(0.62, 0.62))
        sock.addCurve(to: p(1.0, 0.86), control1: p(0.7, 0.7), control2: p(1.0, 0.68))
        sock.addCurve(to: p(0.62, 1.0), control1: p(1.0, 1.02), control2: p(0.8, 1.0))
        sock.addLine(to: p(0.32, 1.0))
        sock.addCurve(to: p(0.08, 0.74), control1: p(0.15, 1.0), control2: p(0.08, 0.9))
        sock.closeSubpath()
        g.fill(sock, with: .color(Color(red: 0.77, green: 0.09, blue: 0.11)))
        g.stroke(sock, with: .color(.black.opacity(0.45)), lineWidth: 1)
        let cuff = CGRect(x: r.minX, y: r.minY + r.height * 0.04, width: r.width * 0.7, height: r.height * 0.2)
        g.fill(Path(roundedRect: cuff, cornerRadius: cuff.height * 0.3), with: .color(Color(white: 0.97)))
        g.stroke(Path(roundedRect: cuff, cornerRadius: cuff.height * 0.3), with: .color(.black.opacity(0.3)), lineWidth: 0.8)
        // The loop it hangs by.
        let lr = max(1.5, r.width * 0.06)
        g.stroke(Path(ellipseIn: CGRect(x: r.minX + r.width * 0.05, y: r.minY - lr, width: 2 * lr, height: 2 * lr)),
                 with: .color(Color(white: 0.4)), lineWidth: 1)
        // Heel and toe patches.
        g.fill(Path(ellipseIn: CGRect(x: p(0.76, 0.78).x, y: p(0.76, 0.78).y, width: r.width * 0.22, height: r.height * 0.2)),
               with: .color(Color(white: 0.97).opacity(0.85)))
    }

    /// The sagging cord and its triangular flags.
    func drawBunting(_ g: inout GraphicsContext, _ it: DecorState) {
        var cord = Path()
        for (i, v) in Decor.buntingCord(it, room).enumerated() {
            if i == 0 { cord.move(to: pt(v)) } else { cord.addLine(to: pt(v)) }
        }
        for f in Decor.buntingFlags(it, room) {
            var tri = Path()
            tri.move(to: pt(f.topLeft)); tri.addLine(to: pt(f.topRight)); tri.addLine(to: pt(f.tip)); tri.closeSubpath()
            g.fill(tri, with: .color(Color(hex: f.color) ?? .red))
            g.stroke(tri, with: .color(.black.opacity(0.35)), lineWidth: 0.8)
        }
        g.stroke(cord, with: .color(Color(white: 0.3)), lineWidth: 1.2)
    }
}
