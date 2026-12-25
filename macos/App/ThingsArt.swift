// Core Graphics drawings of the room's things that are shared by the grid (through GraphicsContext.withCGContext,
// y down) and the menu swatches: each ball kind with its recognisable pattern, the frame finishes.

import AppKit
import RoomCore

enum BallArt {
    static func cg(_ hex: String, _ alpha: CGFloat = 1) -> CGColor {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt32(s, radix: 16) ?? 0
        return CGColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: alpha)
    }

    static func baseHex(_ v: BallVariant) -> String {
        switch v {
        case .soccer: "#f8f8f6"
        case .basketball: "#d9661f"
        case .beach: "#ffffff"
        case .tennis: "#c9dc3a"
        case .bouncy: "#e64980"
        }
    }

    /// A ball of radius r at p, its pattern turned by `angle` (radians, y down), shaded so it reads as a sphere.
    static func draw(_ v: BallVariant, in c: CGContext, center p: CGPoint, radius r: CGFloat, angle: CGFloat, alpha: CGFloat = 1) {
        let disc = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
        c.saveGState()
        c.setAlpha(alpha)
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        c.addEllipse(in: disc)
        c.clip()
        c.setFillColor(cg(baseHex(v)))
        c.fill(disc)
        c.saveGState()
        c.translateBy(x: p.x, y: p.y)
        c.rotate(by: angle)
        switch v {
        case .soccer: soccer(c, r)
        case .basketball: basketball(c, r)
        case .beach: beach(c, r)
        case .tennis: tennis(c, r)
        case .bouncy: bouncy(c, r)
        }
        c.restoreGState()
        shade(c, p, r)
        c.endTransparencyLayer()
        c.restoreGState()
        c.saveGState()
        c.setAlpha(alpha)
        c.setStrokeColor(CGColor(gray: 0, alpha: 0.6))
        c.setLineWidth(1)
        c.strokeEllipse(in: disc)
        c.restoreGState()
    }

    private static func polygon(_ c: CGContext, center: CGPoint, radius: CGFloat, sides: Int, rotation: CGFloat) {
        for i in 0..<sides {
            let a = rotation + CGFloat(i) * 2 * .pi / CGFloat(sides)
            let q = CGPoint(x: center.x + radius * cos(a), y: center.y + radius * sin(a))
            if i == 0 { c.move(to: q) } else { c.addLine(to: q) }
        }
        c.closePath()
    }

    /// Black pentagons on white: one in the middle, five cut by the rim, seams between them.
    private static func soccer(_ c: CGContext, _ r: CGFloat) {
        let black = CGColor(gray: 0.08, alpha: 1)
        c.setFillColor(black)
        polygon(c, center: .zero, radius: 0.34 * r, sides: 5, rotation: -.pi / 2)
        c.fillPath()
        c.setStrokeColor(CGColor(gray: 0.35, alpha: 1))
        c.setLineWidth(max(0.5, r * 0.05))
        for i in 0..<5 {
            let a = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / 5
            let inner = CGPoint(x: 0.34 * r * cos(a), y: 0.34 * r * sin(a))
            let mid = CGPoint(x: 0.66 * r * cos(a), y: 0.66 * r * sin(a))
            c.move(to: inner); c.addLine(to: mid)
            c.strokePath()
            let b = a + .pi / 5
            polygon(c, center: CGPoint(x: 1.0 * r * cos(b), y: 1.0 * r * sin(b)), radius: 0.32 * r, sides: 5, rotation: b + .pi)
            c.fillPath()
            let e1 = CGPoint(x: 0.66 * r * cos(a), y: 0.66 * r * sin(a))
            let e2 = CGPoint(x: 0.7 * r * cos(b), y: 0.7 * r * sin(b))
            c.move(to: e1); c.addLine(to: e2)
            let a2 = a + 2 * .pi / 5
            c.move(to: e2); c.addLine(to: CGPoint(x: 0.66 * r * cos(a2), y: 0.66 * r * sin(a2)))
            c.strokePath()
        }
    }

    /// Black lines on orange: two crossing ribs and the two curved side seams.
    private static func basketball(_ c: CGContext, _ r: CGFloat) {
        c.setStrokeColor(CGColor(gray: 0.08, alpha: 1))
        c.setLineWidth(max(0.8, r * 0.07))
        c.move(to: CGPoint(x: 0, y: -r)); c.addLine(to: CGPoint(x: 0, y: r))
        c.move(to: CGPoint(x: -r, y: 0)); c.addLine(to: CGPoint(x: r, y: 0))
        c.strokePath()
        for s in [-1.0, 1.0] as [CGFloat] {
            c.addArc(center: CGPoint(x: s * 1.45 * r, y: 0), radius: 1.05 * r, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
            c.strokePath()
        }
    }

    /// Six coloured panels meeting at a white cap.
    private static func beach(_ c: CGContext, _ r: CGFloat) {
        let colours = ["#e03131", "#ffffff", "#1c7ed6", "#fcc419", "#ffffff", "#2f9e44"]
        for (i, hex) in colours.enumerated() {
            let a0 = CGFloat(i) * .pi / 3, a1 = a0 + .pi / 3
            c.move(to: .zero)
            c.addArc(center: .zero, radius: r * 1.2, startAngle: a0, endAngle: a1, clockwise: false)
            c.closePath()
            c.setFillColor(cg(hex))
            c.fillPath()
        }
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fillEllipse(in: CGRect(x: -0.2 * r, y: -0.2 * r, width: 0.4 * r, height: 0.4 * r))
        c.setStrokeColor(CGColor(gray: 0.6, alpha: 1))
        c.setLineWidth(0.5)
        c.strokeEllipse(in: CGRect(x: -0.2 * r, y: -0.2 * r, width: 0.4 * r, height: 0.4 * r))
    }

    /// Optic yellow with the white curved seam.
    private static func tennis(_ c: CGContext, _ r: CGFloat) {
        c.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
        c.setLineWidth(max(0.8, r * 0.12))
        for s in [-1.0, 1.0] as [CGFloat] {
            c.addArc(center: CGPoint(x: s * 1.2 * r, y: 0), radius: 0.82 * r, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
            c.strokePath()
        }
    }

    /// A glossy rubber ball with a swirl band.
    private static func bouncy(_ c: CGContext, _ r: CGFloat) {
        c.setStrokeColor(cg("#fcc419"))
        c.setLineWidth(r * 0.32)
        c.move(to: CGPoint(x: -1.1 * r, y: 0.35 * r))
        c.addCurve(to: CGPoint(x: 1.1 * r, y: -0.35 * r), control1: CGPoint(x: -0.3 * r, y: -0.7 * r), control2: CGPoint(x: 0.3 * r, y: 0.7 * r))
        c.strokePath()
    }

    /// A soft highlight up-left and darkening toward the rim.
    private static func shade(_ c: CGContext, _ p: CGPoint, _ r: CGFloat) {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        if let dark = CGGradient(colorsSpace: cs, colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.32)] as CFArray, locations: [0.55, 1]) {
            c.drawRadialGradient(dark, startCenter: CGPoint(x: p.x - 0.2 * r, y: p.y - 0.2 * r), startRadius: 0,
                                 endCenter: CGPoint(x: p.x - 0.2 * r, y: p.y - 0.2 * r), endRadius: 1.25 * r, options: [])
        }
        if let light = CGGradient(colorsSpace: cs, colors: [CGColor(gray: 1, alpha: 0.55), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1]) {
            let h = CGPoint(x: p.x - 0.38 * r, y: p.y - 0.42 * r)
            c.drawRadialGradient(light, startCenter: h, startRadius: 0, endCenter: h, endRadius: 0.45 * r, options: [])
        }
    }
}

enum DecorArt {
    /// Moulding colours per finish.
    static func frameHex(_ s: FrameStyle) -> String {
        switch s {
        case .wood: "#8b5a2b"
        case .black: "#1e1e1e"
        case .gold: "#c9a23a"
        case .white: "#f1f1ee"
        }
    }
}
