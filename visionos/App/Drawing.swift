// CoreGraphics/UIKit drawing for textures: text labels, the xiangqi board grid and piece tops.
// Text goes through UIKit attributed strings so Chinese glyphs fall back to a system CJK font.

import RealityKit
import RoomCore
import UIKit

@MainActor
enum Drawing {
    // MARK: colours

    static func color(hex: String, fallback: UIColor = .systemBlue) -> UIColor {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return fallback }
        return UIColor(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                       blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    static func texture(_ image: CGImage) -> TextureResource? {
        try? TextureResource(image: image, withName: nil, options: .init(semantic: .color))
    }

    static func unlit(texture: TextureResource) -> UnlitMaterial {
        var m = UnlitMaterial()
        m.color = .init(tint: .white, texture: .init(texture))
        m.blending = .transparent(opacity: .init(floatLiteral: 1))
        return m
    }

    // MARK: text label

    struct LabelStyle {
        var fontSize: CGFloat = 40
        var weight: UIFont.Weight = .semibold
        var text: UIColor = .white
        var background: UIColor = UIColor(white: 0.08, alpha: 0.78)
        var maxWidth: CGFloat = 900
        var padding: CGFloat = 22
        var corner: CGFloat = 22
    }

    /// Renders `text` into an image; returns the image and its aspect (width / height).
    static func label(_ text: String, style: LabelStyle = LabelStyle()) -> (CGImage, CGFloat)? {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: style.fontSize, weight: style.weight),
            .foregroundColor: style.text,
            .paragraphStyle: para,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let bounds = str.boundingRect(with: CGSize(width: style.maxWidth, height: 4000),
                                      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let size = CGSize(width: ceil(bounds.width) + style.padding * 2, height: ceil(bounds.height) + style.padding * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let img = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            style.background.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: style.corner).fill()
            str.draw(with: CGRect(x: style.padding, y: style.padding, width: ceil(bounds.width), height: ceil(bounds.height)),
                     options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
        guard let cg = img.cgImage else { return nil }
        return (cg, size.width / size.height)
    }

    /// A billboarded text plane. `height` is metres per `style.fontSize`-sized line (approx).
    static func labelEntity(_ text: String, lineHeight: Float, style: LabelStyle = LabelStyle()) -> ModelEntity {
        let e = ModelEntity()
        e.components.set(BillboardComponent())
        setLabel(e, text: text, lineHeight: lineHeight, style: style)
        return e
    }

    static func setLabel(_ e: ModelEntity, text: String, lineHeight: Float, style: LabelStyle = LabelStyle()) {
        guard !text.isEmpty, let (img, aspect) = label(text, style: style), let tex = texture(img) else {
            e.model = nil
            return
        }
        let pxPerMetre = Float(style.fontSize * 1.25) / lineHeight
        let h = Float(img.height) / pxPerMetre
        let w = h * Float(aspect)
        e.model = ModelComponent(mesh: .generatePlane(width: w, height: h, cornerRadius: 0), materials: [unlit(texture: tex)])
        e.components.set(LabelSize(width: w, height: h))
    }

    struct LabelSize: Component { var width: Float; var height: Float }

    // MARK: xiangqi board

    /// Grid texture for a 10 x 11 cell slab (cell = `px` pixels). Symmetric under 180°, so UV orientation does not matter.
    static func boardImage(px: CGFloat = 96) -> CGImage? {
        let size = CGSize(width: 10 * px, height: 11 * px)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let g = ctx.cgContext
            UIColor(red: 0.86, green: 0.70, blue: 0.47, alpha: 1).setFill()
            g.fill(CGRect(origin: .zero, size: size))
            func pt(_ f: CGFloat, _ r: CGFloat) -> CGPoint { CGPoint(x: (f + 1) * px, y: (r + 1) * px) }
            g.setStrokeColor(UIColor(red: 0.25, green: 0.14, blue: 0.06, alpha: 1).cgColor)
            g.setLineWidth(px * 0.045)
            g.setLineCap(.round)
            // Ranks (horizontal).
            for r in 0...9 { g.move(to: pt(0, CGFloat(r))); g.addLine(to: pt(8, CGFloat(r))) }
            // Files: edges run through, inner files break at the river (between rank 4 and 5).
            for f in 0...8 {
                if f == 0 || f == 8 {
                    g.move(to: pt(CGFloat(f), 0)); g.addLine(to: pt(CGFloat(f), 9))
                } else {
                    g.move(to: pt(CGFloat(f), 0)); g.addLine(to: pt(CGFloat(f), 4))
                    g.move(to: pt(CGFloat(f), 5)); g.addLine(to: pt(CGFloat(f), 9))
                }
            }
            // Palace diagonals.
            for (r0, r1) in [(0, 2), (7, 9)] {
                g.move(to: pt(3, CGFloat(r0))); g.addLine(to: pt(5, CGFloat(r1)))
                g.move(to: pt(5, CGFloat(r0))); g.addLine(to: pt(3, CGFloat(r1)))
            }
            g.strokePath()
            // Outer frame.
            g.setLineWidth(px * 0.09)
            g.stroke(CGRect(x: px * 0.82, y: px * 0.82, width: 8 * px + px * 0.36, height: 9 * px + px * 0.36))
        }
        return img.cgImage
    }

    /// Top face of a piece: ring + character, transparent outside the disc.
    static func pieceTopImage(glyph: String, side: ChessSide, px: CGFloat = 192) -> CGImage? {
        let size = CGSize(width: px, height: px)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let ink = side == .red ? UIColor(red: 0.75, green: 0.08, blue: 0.06, alpha: 1) : UIColor(white: 0.08, alpha: 1)
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let g = ctx.cgContext
            let disc = CGRect(origin: .zero, size: size).insetBy(dx: px * 0.02, dy: px * 0.02)
            UIColor(red: 0.95, green: 0.86, blue: 0.68, alpha: 1).setFill()
            g.fillEllipse(in: disc)
            ink.setStroke()
            g.setLineWidth(px * 0.035)
            g.strokeEllipse(in: disc.insetBy(dx: px * 0.08, dy: px * 0.08))
            let font = UIFont(name: "STKaiti", size: px * 0.56) ?? UIFont.systemFont(ofSize: px * 0.56, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
            let s = NSAttributedString(string: glyph, attributes: attrs)
            let b = s.size()
            s.draw(at: CGPoint(x: (px - b.width) / 2, y: (px - b.height) / 2))
        }
        return img.cgImage
    }
}
