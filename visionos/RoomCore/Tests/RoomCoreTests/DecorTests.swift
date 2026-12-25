import Foundation
import Testing
@testable import RoomCore

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) < eps }
private func near(_ a: Vec3, _ b: Vec3) -> Bool { near(a.x, b.x) && near(a.y, b.y) && near(a.z, b.z) }

/// Same numbers as shared/decor.test.ts.
@Suite struct DecorTests {
    let room = RoomSize(width: 4, height: 2.5, depth: 5)

    func frame(_ id: String = "decor-1", wall: DecorWall = .back, u: Double = 2, y: Double = 1.5,
               w: Double = 0.4, h: Double = 0.4, d: Double = 0.03) -> DecorState {
        var f = DecorState(id: id, wall: wall, u: u, y: y)
        f.w = w; f.h = h; f.d = d
        return f
    }

    @Test func wallsNormalsAndRight() {
        #expect(Decor.normal(.back) == Vec3(0, 0, -1))
        #expect(Decor.normal(.left) == Vec3(1, 0, 0))
        #expect(Decor.right(.back) == Vec3(1, 0, 0))
        #expect(Decor.right(.front) == Vec3(-1, 0, 0))
        #expect(Decor.right(.left) == Vec3(0, 0, 1))
        #expect(Decor.right(.right) == Vec3(0, 0, -1))
        for w in DecorWall.allCases {
            let n = Decor.normal(w), r = Decor.right(w)
            #expect(near(r.x, -n.z) && near(r.z, n.x))
            let c = Decor.coords(w, Decor.point(w, u: 0.7, y: 1.1, room, out: 0.05), room)
            #expect(near(c.u, 0.7) && near(c.y, 1.1) && near(c.out, 0.05))
        }
        #expect(Decor.point(.right, u: 3, y: 1.2, room, out: 0.1) == Vec3(3.9, 1.2, 3))
    }

    @Test func nearestWallAndClamp() {
        #expect(Decor.nearestWall(Vec3(2, 1, 4.9), room) == .back)
        #expect(Decor.nearestWall(Vec3(2, 1, 0.2), room) == .front)
        #expect(Decor.nearestWall(Vec3(0.1, 1, 2.5), room) == .left)
        #expect(Decor.nearestWall(Vec3(4.3, 1, 2.5), room) == .right)
        #expect(Decor.nearestWall(Vec3(2, 1, 2.5), .default) == .back)
        let c = Decor.clampOnWall(.back, u: 0.1, y: 2.4, w: 0.5, h: 0.4, room)
        #expect(near(c.u, 0.25) && near(c.y, 2.3))
        #expect(Decor.clampOnWall(.back, u: 1, y: 1, w: 5, h: 0.4, room).u == 2)
        #expect(Decor.fits(.left, w: 4.9, h: 1, room))
        #expect(!Decor.fits(.back, w: 4.01, h: 1, room))
    }

    @Test func sizes() {
        let g = Decor.frameGeometry(.medium, aspect: 0.75, mat: false)
        #expect(near(g.h, 0.5) && near(g.openingH, 0.44) && near(g.openingW, 0.33) && near(g.w, 0.39) && near(g.d, 0.025))
        let l = Decor.frameGeometry(.large, aspect: 1.5, mat: true)
        #expect(near(l.w, 0.8) && near(l.openingW, 0.58) && near(l.h, 0.58 / 1.5 + 0.22) && near(l.mat, 0.07))
        #expect(near(Decor.frameGeometry(.medium, aspect: 20, mat: false).openingH, 0.11))
        #expect(Decor.dims(.wreath, .medium) == DecorDims(w: 0.45, h: 0.45, d: 0.1))
        #expect(Decor.dims(.bunting, .large) == DecorDims(w: 3, h: 0.42, d: 0.01))
        #expect(near(Decor.dims(.frame, .small).w, 0.235))
        for s in DecorSize.allCases { #expect(near(Decor.dims(.bunting, s).h, Decor.buntingSag(s) + Decor.buntingFlagH)) }
    }

    @Test func cornersBoxOverlapAndHits() {
        let f = frame(w: 0.4, h: 0.6)
        let c = f.corners(room)
        #expect(near(c[0], Vec3(1.8, 1.8, 5)) && near(c[2], Vec3(2.2, 1.2, 5)))
        #expect(near(frame(wall: .front, w: 0.4, h: 0.6).corners(room)[0], Vec3(2.2, 1.8, 0)))
        #expect(near(frame(wall: .left, u: 3, w: 0.4, h: 0.6).corners(room)[1], Vec3(0, 1.8, 3.2)))
        #expect(near(frame(wall: .right, u: 3, w: 0.4, h: 0.6).corners(room)[1], Vec3(4, 1.8, 2.8)))
        let b = f.box(room)
        #expect(near(b.min, Vec3(1.8, 1.2, 4.97)) && near(b.max, Vec3(2.2, 1.8, 5)))

        let a = frame("a")
        #expect(Decor.overlap(a, frame("x", u: 2.39)))
        #expect(!Decor.overlap(a, frame("x", u: 2.4)))
        #expect(!Decor.overlap(a, frame("x", wall: .front)))

        let bb = frame("b", u: 2.3)
        #expect(Decor.item(at: Vec3(2.25, 1.5, 4.99), in: [a, bb], room)?.id == "b")
        #expect(Decor.item(at: Vec3(1.9, 1.5, 4.5), in: [a, bb], room) == nil)
        #expect(Decor.item(at: Vec3(1.79, 1.5, 5), in: [a, bb], room)?.id == "a")
        #expect(Decor.item(at: Vec3(1.79, 1.5, 5), in: [a, bb], room, tol: 0) == nil)

        let cc = frame("c", wall: .left, u: 2.5)
        let hit = Decor.rayHit(origin: Vec3(2, 1.5, 1), direction: Vec3(0, 0, 2), [a, cc], room)!
        #expect(hit.item.id == "a" && near(hit.dist, 3.97) && near(hit.u, 2))
        let h2 = Decor.rayHit(origin: Vec3(2, 1.5, 2.6), direction: Vec3(-1, 0, 0), [a, cc], room)!
        #expect(h2.item.id == "c" && near(h2.dist, 1.97) && near(h2.u, 2.6))
        #expect(Decor.rayHit(origin: Vec3(2, 1.5, 1), direction: Vec3(0, 0, -1), [a], room) == nil)
        #expect(Decor.rayHit(origin: Vec3(3, 1.5, 1), direction: Vec3(0, 0, 1), [a], room) == nil)
    }

    @Test func namesAndBunting() {
        #expect(Decor.name(.frame, existing: []) == "Frame 1")
        #expect(Decor.name(.knot, existing: [frame()]) == "Chinese Knot 1")
        let b = DecorState(id: "b", name: "Bunting 1", kind: .bunting, u: 2, y: 2)
        let cord = Decor.buntingCord(b, room)
        #expect(cord.count == Decor.buntingCordSegments + 1)
        #expect(near(cord[0], Vec3(1, 2.17, 5)) && near(cord[12], Vec3(2, 2.01, 5)))
        let flags = Decor.buntingFlags(b, room)
        #expect(flags.count == 12 && flags[0].color == "#d62828" && flags[5].color == "#d62828")
        let s = -1 + 1.0 / 12
        #expect(near(flags[0].tip.y, 2.17 - 0.16 * (1 - s * s) - 0.18) && near(flags[0].topLeft.x, 2 + s - 0.07))
        var fb = b; fb.wall = .front
        #expect(Decor.buntingFlags(fb, room)[0].tip.x > 2.5)
    }

    @Test func decodesLeniently() throws {
        let json = #"[{"id":"d1","name":"Frame 1","kind":"frame","wall":"back","u":2,"y":1.5,"w":0.39,"h":0.5,"d":0.025,"size":"medium","style":"gold","mat":true,"image":"0123456789abcdef01234567","aspect":1.5},"#
            + #"{"id":"d2","kind":"clock","wall":"left","u":1,"y":1.8},{"id":"d3","kind":"vase","wall":"back","u":1,"y":1},"#
            + #"{"id":"d4","kind":"fu","wall":"back","u":1,"y":1,"image":"../x"}]"#
        struct L: Decodable { let items: [DecorState]; init(from d: Decoder) throws { items = try LossyArray<DecorState>(from: d).items } }
        let items = try JSONDecoder().decode(L.self, from: Data(json.utf8)).items
        #expect(items.map(\.id) == ["d1", "d2", "d4"])
        #expect(items[0].style == .gold && items[0].mat && items[0].image == "0123456789abcdef01234567" && items[0].aspect == 1.5)
        #expect(items[1].name == "d2" && items[1].size == .medium && near(items[1].w, 0.3) && near(items[1].d, 0.045))
        #expect(items[2].image == nil)
    }

    @Test func messagesEncode() {
        let img = "0123456789abcdef01234567"
        #expect(DecorMessage.add(kind: .frame, at: Vec3(1, 1.5, 4.9), size: .large, style: .gold, mat: true, image: img).json()
            == #"{"image":"0123456789abcdef01234567","kind":"frame","mat":true,"size":"large","style":"gold","type":"decor.add","x":1,"y":1.5,"z":4.9}"#)
        #expect(DecorMessage.add(kind: .fu, at: Vec3(1, 1, 1), wall: .left).json() == #"{"kind":"fu","type":"decor.add","wall":"left","x":1,"y":1,"z":1}"#)
        #expect(DecorMessage.move(id: "d1", at: Vec3(1, 1, 1)).json() == #"{"id":"d1","type":"decor.move","x":1,"y":1,"z":1}"#)
        #expect(DecorMessage.resize(id: "d1", size: .small).json() == #"{"id":"d1","size":"small","type":"decor.resize"}"#)
        #expect(DecorMessage.style(id: "d1", mat: false).json() == #"{"id":"d1","mat":false,"type":"decor.style"}"#)
        #expect(DecorMessage.image(id: "d1", image: nil).json() == #"{"id":"d1","image":null,"type":"decor.image"}"#)
        #expect(DecorMessage.image(id: "d1", image: img).json() == #"{"id":"d1","image":"0123456789abcdef01234567","type":"decor.image"}"#)
        #expect(DecorMessage.remove(id: "d1").json() == #"{"id":"d1","type":"decor.remove"}"#)
        #expect(DecorMessage.clear.json() == #"{"type":"decor.clear"}"#)
    }

    @Test func pictureURLs() {
        let img = "0123456789abcdef01234567"
        #expect(Decor.imageURL(host: "mac.local", port: 4517, id: img)?.absoluteString == "http://mac.local:4517/images/\(img)")
        #expect(Decor.imageURL(host: "mac.local", port: 4517, id: "../etc") == nil)
        let ws = URL(string: "ws://192.168.1.5:4517/ws?role=headset")!
        #expect(Decor.imageURL(server: ws, id: img)?.absoluteString == "http://192.168.1.5:4517/images/\(img)")
        #expect(Decor.imagesURL(server: ws)?.absoluteString == "http://192.168.1.5:4517/images")
        #expect(Decor.imagesURL(server: URL(string: "wss://h/ws")!)?.absoluteString == "https://h/images")
    }

    @Test func roomStateCarriesDecorAndPlacements() throws {
        let base = #"{"room":{"width":4,"height":2.5,"depth":5},"cursor":{"x":0,"y":0,"z":0}"#
        let old = try JSONDecoder().decode(RoomState.self, from: Data((base + "}").utf8))
        #expect(old.decor.isEmpty)
        let json = base + #","decor":[{"id":"decor-1","name":"Wreath 1","kind":"wreath","wall":"left","u":2.5,"y":1.6,"w":0.45,"h":0.45,"d":0.1,"size":"medium"}],"placements":[{"kind":"decor","id":"decor-1"}]}"#
        let s = try JSONDecoder().decode(RoomState.self, from: Data(json.utf8))
        #expect(s.decor.count == 1 && s.decor[0].kind == .wreath && s.decor[0].wall == .left)
        #expect(s.placements == [.decor(id: "decor-1")])
        #expect(ClientMessage.decor(.clear).type == "decor.clear")
        #expect(ClientMessage.decor(.remove(id: "decor-1")).json() == #"{"id":"decor-1","type":"decor.remove"}"#)
    }

    @Test func refusalsHaveChineseText() {
        for code in ["no_decor", "too_many_decor", "decor_overlap", "decor_too_big", "not_a_frame", "no_image",
                     "no_tree", "too_many_trees", "tree_overlap", "too_many_ornaments", "no_ornament", "no_browser", "bad_url"] {
            #expect(Prompts.zhRefusals[code] != nil)
        }
        #expect(Prompts.refusal(code: "decor_overlap", reason: "Overlaps Frame 1 on the back wall: decorations may not overlap", .zh) == "和墙上另一件挂饰叠在一起了")
    }
}
