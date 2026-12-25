import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RoomCore

@Suite struct DecorConsoleTests {
    let room = RoomSize(width: 4, height: 2.5, depth: 5)

    @Test func titles() {
        #expect(DecorKind.allCases.map(\.menuTitle) == ["Picture Frame", "Wreath", "Clock", "Chinese Knot", "Fu Sign (福)", "Stocking", "Bunting"])
        #expect(FrameStyle.gold.title == "Gold" && DecorSize.large.title == "Large" && DecorWall.left.title == "Left Wall")
    }

    @Test func frontViewHangsOnTheBackWallUnlessAtASideEdge() {
        let t = Decor.frontTarget(x: 1.2, y: 1.4, layerZ: 2.3, room)
        #expect(t == DecorTarget(wall: .back, u: 1.2, y: 1.4))
        #expect(t.menuTitle == "Hang on Back Wall")
        #expect(t.point(.frame, .medium, room) == Vec3(1.2, 1.4, 5))
        let l = Decor.frontTarget(x: 0.1, y: 1.4, layerZ: 2.3, room)
        #expect(l.wall == .left && l.u == 2.3 && l.point(.wreath, .medium, room) == Vec3(0, 1.4, 2.3))
        #expect(Decor.frontTarget(x: 3.95, y: 1, layerZ: 0.4, room, edge: 0.2).wall == .right)
        #expect(Decor.frontTarget(x: 0.3, y: 1, layerZ: 0.4, room, edge: 0.2).wall == .back)
    }

    @Test func topViewHangsOnTheNearestWallAtEyeLevel() {
        let t = Decor.topTarget(x: 1, z: 4.8, room)
        #expect(t.wall == .back && t.u == 1 && t.y == nil)
        #expect(t.point(.clock, .medium, room) == Vec3(1, 1.5, 5))
        #expect(Decor.topTarget(x: 3.9, z: 2, room) == DecorTarget(wall: .right, u: 2, y: nil))
        #expect(Decor.topTarget(x: 2, z: 0.1, room).wall == .front)
        // Bunting: its top 0.15 m under the ceiling (medium is 0.34 tall).
        #expect(abs(Decor.defaultHeight(.bunting, .medium, room) - (2.5 - 0.15 - 0.17)) < 1e-9)
        // A tall knot in a low room stays on the wall.
        #expect(abs(Decor.defaultHeight(.knot, .large, RoomSize(width: 4, height: 1.6, depth: 4)) - (1.6 - 0.425)) < 1e-9)
    }

    @Test func refusalsMatchTheServer() {
        let f = DecorState(id: "decor-1", name: "Frame 1", kind: .frame, wall: .back, u: 2, y: 1.5)
        let items = [f]
        #expect(Decor.addRefusal(.clock, at: DecorTarget(wall: .back, u: 2.1, y: 1.5), in: items, room) == "overlaps Frame 1")
        #expect(Decor.addRefusal(.clock, at: DecorTarget(wall: .back, u: 3, y: 1.5), in: items, room) == nil)
        // Clamped onto the wall first: a clock at the very corner moves to u = 0.15, clear of the frame.
        #expect(Decor.addRefusal(.clock, at: DecorTarget(wall: .back, u: 0, y: 1.5), in: items, room) == nil)
        let small = RoomSize(width: 2.5, height: 2.5, depth: 5)
        #expect(Decor.addRefusal(.bunting, at: DecorTarget(wall: .back, u: 1, y: 2), size: .large, in: [], small) == "too big for the back wall")
        let many = (0..<Decor.maxDecor).map { DecorState(id: "d\($0)", kind: .fu, wall: .left, u: 1, y: 1) }
        #expect(Decor.addRefusal(.fu, at: DecorTarget(wall: .back, u: 1, y: 1), in: many, room) == "60 decorations is the most")
        // Moving and resizing ignore the item itself.
        #expect(Decor.moveRefusal(f, to: DecorTarget(wall: .back, u: 2.05, y: 1.5), in: items, room) == nil)
        let c = DecorState(id: "decor-2", name: "Clock 1", kind: .clock, wall: .back, u: 2.4, y: 1.5)
        #expect(Decor.changeRefusal(f, size: .large, in: [f, c], room) == "overlaps Clock 1")
        #expect(Decor.changeRefusal(f, size: .small, in: [f, c], room) == nil)
    }

    @Test func pickInFrontAndTop() {
        let back = DecorState(id: "a", name: "Frame 1", kind: .frame, wall: .back, u: 2, y: 1.5)
        let left = DecorState(id: "b", name: "Wreath 1", kind: .wreath, wall: .left, u: 2.5, y: 1.5)
        let bunting = DecorState(id: "c", name: "Bunting 1", kind: .bunting, wall: .back, u: 2, y: 2.1)
        let items = [back, left, bunting]
        let band = 2.4...2.6
        #expect(Decor.pick(items, frontX: 2.0, y: 1.5, band: band, room, sideWidth: 0.05)?.id == "a")
        #expect(Decor.pick(items, frontX: 0.03, y: 1.5, band: band, room, sideWidth: 0.05)?.id == "b")
        #expect(Decor.pick(items, frontX: 2.0, y: 2.1, band: band, room, sideWidth: 0.05)?.id == "c")
        #expect(Decor.pick(items, frontX: 3.0, y: 0.5, band: band, room, sideWidth: 0.05) == nil)
        #expect(Decor.pick(items, topX: 2.1, z: 4.98, room, thickness: 0.06)?.id == "a")
        #expect(Decor.pick(items, topX: 0.02, z: 2.6, room, thickness: 0.06)?.id == "b")
        #expect(Decor.pick(items, topX: 2, z: 4, room, thickness: 0.06) == nil)
        #expect(left.touchesLayer(band, room) && !back.touchesLayer(band, room))
    }

    @Test func statusText() {
        var f = DecorState(id: "a", name: "Frame 1", kind: .frame, wall: .back, u: 1.2, y: 1.5, style: .gold, mat: true)
        #expect(f.statusText() == "Frame 1: back wall at x 1.20, 1.50 m up · medium \(String(format: "%.2f × %.2f m", f.w, f.h)) · gold, mat · no picture")
        f.image = "3f2a9c0d1e4b5a6978c0d1e2"
        #expect(f.statusText(pictureSize: (1600, 1200)).hasSuffix("· gold, mat · picture 1600 × 1200"))
        let w = DecorState(id: "b", name: "Wreath 1", kind: .wreath, wall: .left, u: 2.5, y: 1.6)
        #expect(w.statusText() == "Wreath 1: left wall at z 2.50, 1.60 m up · medium 0.45 × 0.45 m")
    }
}

@Suite struct PictureUploadTests {
    /// A w × h picture whose left half is red and right half blue, encoded with that EXIF orientation.
    func picture(_ w: Int, _ h: Int, orientation: Int = 1, type: UTType = .jpeg, alpha: Bool = false) -> Data {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
        if alpha { ctx.clear(CGRect(x: 0, y: 0, width: w, height: h)) }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: w / 2, y: 0, width: w - w / 2, height: alpha ? h / 2 : h))
        let out = NSMutableData()
        let dst = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, ctx.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(dst))
        return out as Data
    }

    /// RGB of a pixel (x right, y down from the top) of a decoded picture.
    func pixel(_ data: Data, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        let src = CGImageSourceCreateWithData(data as CFData, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        var buf = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &buf, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        return (Int(buf[0]), Int(buf[1]), Int(buf[2]))
    }

    @Test func fit() {
        #expect(PictureUpload.fit(width: 4032, height: 3024) == (2048, 1536))
        #expect(PictureUpload.fit(width: 3000, height: 6000) == (1024, 2048))
        #expect(PictureUpload.fit(width: 800, height: 600) == (800, 600))
    }

    @Test func rotatedPhotoComesOutUpright() throws {
        // Stored 300 × 200, orientation 6 (turn 90° clockwise to show): upright it is 200 × 300 with red on top.
        let data = picture(300, 200, orientation: 6)
        #expect(PictureUpload.uprightSize(data)! == (200, 300))
        let p = try PictureUpload.prepare(data)
        #expect(p.width == 200 && p.height == 300 && p.sourceWidth == 200 && p.sourceHeight == 300)
        #expect(PictureUpload.uprightSize(p.data)! == (200, 300))
        let top = pixel(p.data, 100, 20), bottom = pixel(p.data, 100, 280)
        #expect(top.0 > 200 && top.2 < 60)
        #expect(bottom.2 > 200 && bottom.0 < 60)
        #expect(p.data.prefix(3) == Data([0xFF, 0xD8, 0xFF]))
    }

    @Test func bigPictureIsShrunkAndTransparentPNGFlattened() throws {
        let big = try PictureUpload.prepare(picture(5000, 3000))
        #expect(big.width == 2048 && big.height == 1229 && big.sourceWidth == 5000)
        #expect(big.data.count <= PictureUpload.maxBytes)
        let png = try PictureUpload.prepare(picture(64, 64, type: .png, alpha: true))
        // The transparent top-right quarter is white, not black.
        let c = pixel(png.data, 56, 8)
        #expect(c.0 > 230 && c.1 > 230 && c.2 > 230)
        // A tight byte limit makes it smaller rather than failing.
        let tight = try PictureUpload.prepare(picture(1600, 1200), maxBytes: 9000)
        #expect(tight.data.count <= 9000 && tight.width < 1600)
    }

    @Test func unreadableAndResponses() {
        #expect(throws: PictureUpload.Failure.unreadable) { try PictureUpload.prepare(Data("hello".utf8)) }
        let ok = PictureUpload.parseUpload(Data(#"{"id":"3f2a9c0d1e4b5a6978c0d1e2","width":4032,"height":3024}"#.utf8))
        #expect(ok == PictureInfo(id: "3f2a9c0d1e4b5a6978c0d1e2", width: 4032, height: 3024))
        #expect(PictureUpload.parseUpload(Data(#"{"id":"../x","width":1,"height":1}"#.utf8)) == nil)
        let list = PictureUpload.parseList(Data(#"[{"id":"3f2a9c0d1e4b5a6978c0d1e2","width":10,"height":20},{"id":"bad"}]"#.utf8))
        #expect(list.map(\.sizeText) == ["10 × 20"])
        #expect(PictureUpload.bytesText(2_400_000) == "2.4 MB" && PictureUpload.bytesText(340_000) == "340 KB")
    }
}
