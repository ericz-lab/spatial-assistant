import Foundation
import Testing
@testable import RoomCore

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) < eps }
private let room = RoomSize.default

@Suite struct LayerMathTests {
    @Test func layerCentres() {
        #expect(near(RoomMath.layerCenterZ(1, room, 32), 0.0625))
        #expect(near(RoomMath.layerCenterZ(21, room, 32), 2.5625))
        #expect(near(RoomMath.layerCenterZ(99, room, 32), RoomMath.layerCenterZ(32, room, 32)))
        #expect(near(RoomMath.layerCenterZ(1, room, 1), 2))
    }

    @Test func zToLayerMatchesServer() {
        #expect(RoomMath.zToLayer(0, room, 32) == 1)
        #expect(RoomMath.zToLayer(0.125, room, 32) == 2) // boundary goes deeper
        #expect(RoomMath.zToLayer(4, room, 32) == 32)
        #expect(RoomMath.zToLayer(-1, room, 32) == 1)
        #expect(RoomMath.zToLayer(2.5625, room, 32) == 21)
        for l in 1...32 { #expect(RoomMath.zToLayer(RoomMath.layerCenterZ(l, room, 32), room, 32) == l) }
    }

    @Test func layerSpanMatchesServer() {
        #expect(RoomMath.layerSpan(z: 2.5625, d: 0, room, 32) == 21...21)
        #expect(RoomMath.layerSpan(z: 2.5625, d: 0.8, room, 32) == 18...24)
        #expect(RoomMath.layerSpan(z: 1.25, d: 0.5, room, 32) == 9...12)
        #expect(RoomMath.layerSpan(z: 2, d: 5, room, 32) == 1...32)
    }

    @Test func cubeTouchesLayer() {
        let c = CubeObject(id: "a", x: 1, y: 0.1, z: RoomMath.layerCenterZ(10, room, 32), size: 0.2)
        #expect(RoomMath.cube(c, touchesLayer: 10, room, 32))
        #expect(RoomMath.cube(c, touchesLayer: 11, room, 32)) // 0.1 + 0.0625 >= 0.125
        #expect(!RoomMath.cube(c, touchesLayer: 12, room, 32))
    }
}

@Suite struct ViewMathTests {
    @Test func frontView() {
        let p = RoomMath.frontUVToXY(u: 0.25, v: 0.2, room)
        #expect(near(p.x, 1) && near(p.y, 2))
        let uv = RoomMath.frontXYToUV(x: 1, y: 2, room)
        #expect(near(uv.u, 0.25) && near(uv.v, 0.2))
        let c = RoomMath.frontUVToXY(u: -1, v: 2, room)
        #expect(c.x == 0 && c.y == 0)
    }

    @Test func topViewFarWallAtTop() {
        let back = RoomMath.topUVToXZ(u: 0.5, v: 0, room)
        #expect(near(back.x, 2) && near(back.z, 4))
        let front = RoomMath.topUVToXZ(u: 0, v: 1, room)
        #expect(near(front.x, 0) && near(front.z, 0))
        let uv = RoomMath.topXZToUV(x: 3, z: 1, room)
        #expect(near(uv.u, 0.75) && near(uv.v, 0.75))
    }
}

@Suite struct HeadMathTests {
    @Test func facingWords() {
        #expect(RoomMath.facingLabel(Vec3(0, 0, -1)) == "front")
        #expect(RoomMath.facingLabel(Vec3(0, -0.12, 0.99)) == "back")
        #expect(RoomMath.facingLabel(Vec3(0.9, 0, 0.3)) == "right")
        #expect(RoomMath.facingLabel(Vec3(-0.9, 0.1, 0.3)) == "left")
        #expect(RoomMath.facingLabel(Vec3(0, -1, 0.2)) == "down")
        #expect(RoomMath.facingLabel(Vec3(0, 0.8, 0.5)) == "up")
        #expect(RoomMath.facingLabel(Vec3(-1, 0, -1)) == "front left")
        #expect(RoomMath.facingLabel(Vec3(1, 0, -1)) == "front right")
        #expect(RoomMath.facingLabel(Vec3(1, -0.3, 1)) == "back right")
        #expect(RoomMath.facingLabel(Vec3(-1, 0, 1)) == "back left")
        #expect(RoomMath.facingLabel(Vec3(sin(0.349), 0, -cos(0.349))) == "front")
        #expect(RoomMath.facingLabel(Vec3(sin(0.436), 0, -cos(0.436))) == "front right")
    }

    @Test func inView() {
        let head = Vec3(2, 1.6, 0.3), fwd = Vec3(0, 0, 1)
        #expect(RoomMath.isInView(head: head, forward: fwd, point: Vec3(2, 1.6, 2)))
        #expect(RoomMath.isInView(head: head, forward: fwd, point: Vec3(2.85, 1.6, 1.2))) // about 43°
        #expect(!RoomMath.isInView(head: head, forward: fwd, point: Vec3(3, 1.6, 0.3)))
        #expect(!RoomMath.isInView(head: head, forward: fwd, point: Vec3(2, 1.6, 0)))
    }

    @Test func comeBackPoint() {
        let p = RoomMath.pointInFront(head: Vec3(2, 1.6, 0.3), forward: Vec3(0, 0, 2), room)
        #expect(near(p.z, 0.9) && near(p.x, 2) && near(p.y, 1.6))
        let clamped = RoomMath.pointInFront(head: Vec3(2, 1.6, 0.3), forward: Vec3(0, 0, -1), room)
        #expect(clamped.z == 0)
    }

    @Test func statusLines() {
        var s = RoomState(cursor: Vec3(2, 1.6, RoomMath.layerCenterZ(9, room, 32)))
        #expect(RoomMath.headsetStatus(s) == "Not connected")
        #expect(RoomMath.cursorStatus(s) == "Layer 9")
        let hands = Hands(left: HandState(pointing: true, target: Vec3(1.76, 1.825, RoomMath.layerCenterZ(15, room, 32))),
                          right: .untracked)
        s.headset = HeadsetState(connected: true, head: HeadPose(pos: Vec3(2, 1.6, 0.1), forward: Vec3(-1, 0, -1)), hands: hands)
        #expect(RoomMath.headsetStatus(s) == "Layer 1 · Facing front left")
        #expect(RoomMath.cursorStatus(s) == "Layer 9 · 0.96 m · Out of view")
        let p = try! #require(RoomMath.pointingHand(s))
        #expect(p.side == "Left")
        #expect(RoomMath.pointingSubtitle(side: p.side, target: p.target, s) == "Left · Layer 15 · X 44% Y 73%")
        s.headset?.count = 2
        #expect(RoomMath.headsetStatus(s) == "Layer 1 · Facing front left · 2 headsets connected, using one (no hands in view)")
        s.headset?.hands?.right = HandState(indexTip: Vec3(2, 1, 1))
        #expect(RoomMath.headsetStatus(s) == "Layer 1 · Facing front left · 2 headsets connected, using the one with hand tracking")
        s.headset?.count = 1
        #expect(RoomMath.headsetStatus(s) == "Layer 1 · Facing front left")
        s.headset?.head = nil
        #expect(RoomMath.headsetStatus(s) == "Connected · waiting for pose")
        #expect(RoomMath.pointingHand(s) == nil)
        s.headset?.count = 3
        #expect(RoomMath.headsetStatus(s) == "Connected · waiting for pose · 3 headsets connected, waiting for one to send a pose")
    }

    @Test func pointingAtTables() {
        // Table 2's top at 0.75 m, x 0.5...1.5, z 1.7...2.3 (front edge at z 1.7).
        let desk = Landmark(id: "lm-desk", name: "Table 2", x: 1, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6, kind: "table")
        let door = Landmark(id: "lm-door", name: "Door 1", x: 1, y: 1, z: 3, w: 1, h: 2, d: 0.1, kind: "door")
        let down = try! #require(RoomMath.pointingHit(origin: Vec3(0.6, 1.3, 1.2), direction: Vec3(0, -1, 1), room, [desk]))
        #expect(down.landmark?.id == "lm-desk")
        #expect(near(down.target.y, 0.75) && near(down.target.z, 1.75))
        let face = try! #require(RoomMath.pointingHit(origin: Vec3(1, 0.5, 0.5), direction: Vec3(0, 0, 1), room, [door, desk]))
        #expect(face.landmark?.id == "lm-desk" && near(face.target.z, 1.7))
        let miss = try! #require(RoomMath.pointingHit(origin: Vec3(3, 0.5, 0.5), direction: Vec3(0, 0, 1), room, [desk]))
        #expect(miss.landmark == nil && near(miss.target.z, 4))
        #expect(RoomMath.pointingHit(origin: Vec3(1, 1, 0.5), direction: Vec3(0, 0, 1), room, [door])?.landmark == nil)
        #expect(RoomMath.pointingHit(origin: Vec3(2, 1, -2), direction: Vec3(0, 0, -1), room, [desk]) == nil)

        // Near = within 0.15 m (or a quarter of the side) of a side.
        #expect(RoomMath.landmarkSpot(desk, at: Vec3(0.6, 0.75, 1.75)) == "Table 2, near front-left corner")
        #expect(RoomMath.landmarkSpot(desk, at: Vec3(1.45, 0.75, 2.25)) == "Table 2, near back-right corner")
        #expect(RoomMath.landmarkSpot(desk, at: Vec3(1, 0.5, 1.7)) == "Table 2, front edge")
        #expect(RoomMath.landmarkSpot(desk, at: Vec3(1.4, 0.75, 2)) == "Table 2, right edge")
        #expect(RoomMath.landmarkSpot(desk, at: Vec3(1, 0.75, 2)) == "Table 2, top")
        // A 0.4 m seat: near is 0.1 m.
        let seat = Landmark(id: "lm-s", name: "Seat 1", x: 1, y: 0.25, z: 1, w: 0.4, h: 0.5, d: 0.4)
        #expect(RoomMath.landmarkSpot(seat, at: Vec3(0.88, 0.5, 1)) == "Seat 1, left edge")
        #expect(RoomMath.landmarkSpot(seat, at: Vec3(0.92, 0.5, 1)) == "Seat 1, top")

        // The console's pointing lines name the table.
        var s = RoomState(landmarks: [desk])
        let right = HandState(indexTip: Vec3(0.6, 1.3, 1.2), pointing: true, target: Vec3(0.6, 0.75, 1.75), targetLandmark: "lm-desk")
        s.headset = HeadsetState(connected: true, head: HeadPose(pos: Vec3(1, 1.2, 0.8), forward: Vec3(0, 0, 1)),
                                 hands: Hands(left: .untracked, right: right))
        let p = try! #require(RoomMath.pointingHand(s))
        #expect(p.spot == "Table 2, near front-left corner")
        #expect(RoomMath.pointingSubtitle(side: p.side, target: p.target, spot: p.spot, s) == "Right · Table 2, near front-left corner · Layer 15")
        s.landmarks = []
        #expect(RoomMath.pointingHand(s)?.spot == nil)
    }

    @Test func handTargetLandmarkJSON() throws {
        let h = HandState(indexTip: Vec3(1, 1, 1), pointing: true, target: Vec3(1, 0.75, 2), targetLandmark: "lm-desk")
        let data = try JSONEncoder().encode(h)
        #expect(String(data: data, encoding: .utf8)!.contains(#""targetLandmark":"lm-desk""#))
        #expect(try JSONDecoder().decode(HandState.self, from: data) == h)
        let plain = String(data: try JSONEncoder().encode(HandState.untracked), encoding: .utf8)!
        #expect(!plain.contains("targetLandmark"))
    }

    @Test func boardFootprint() {
        let b = ChessBoardPose(x: 2, y: 0.75, z: 1.2, yaw: 0)
        // Slab is 0.45 wide (x) and 0.495 deep (z).
        let r = try! #require(RoomMath.boardXRange(b, zMin: 1.0, zMax: 1.1))
        #expect(near(r.lowerBound, 1.775, 1e-9) && near(r.upperBound, 2.225, 1e-9))
        #expect(RoomMath.boardXRange(b, zMin: 2, zMax: 2.1) == nil)
        let turned = ChessBoardPose(x: 2, y: 0.75, z: 1.2, yaw: .pi / 2)
        let r2 = try! #require(RoomMath.boardXRange(turned, zMin: 1.19, zMax: 1.21))
        #expect(near(r2.upperBound - r2.lowerBound, 0.495, 1e-6))
    }

    @Test func nextQuarterTurn() {
        let deg = Double.pi / 180
        func next(_ d: Double) -> Double { ChessBoardPose.nextQuarterTurn(after: d * deg) / deg }
        // A board left at an odd angle squares on the first press, then turns 90° each press.
        #expect(near(next(190.8), 270, 1e-9))
        #expect(near(next(270), 0, 1e-9))
        #expect(near(next(0), 90, 1e-9))
        #expect(near(next(90), 180, 1e-9))
        // On or within ~0.5° of a multiple: a full quarter turn.
        #expect(near(next(180), 270, 1e-9))
        #expect(near(next(179.9), 270, 1e-9))
        #expect(next(269.99999) == 0)
        // Inputs outside [0, 360°) still land in [0, 2π).
        #expect(near(next(-10), 0, 1e-9))
        #expect(near(next(-90), 0, 1e-9))
        #expect(near(next(370), 90, 1e-9))
        #expect(near(next(720), 90, 1e-9))
        for d in stride(from: -400.0, through: 800, by: 7.3) {
            let r = ChessBoardPose.nextQuarterTurn(after: d * deg)
            #expect(r >= 0 && r < 2 * .pi)
        }
    }
}

@Suite struct XiangqiRulesTests {
    private func P(_ side: ChessSide, _ t: String, _ f: Int, _ r: Int) -> ChessPiece {
        ChessPiece(id: "\(side)-\(t)-\(f)\(r)", type: t, side: side, file: f, rank: r)
    }
    private var kings: [ChessPiece] { [P(.red, "K", 3, 0), P(.black, "K", 5, 9)] }
    private func names(_ s: [ChessSquare]) -> [String] { s.map { "\($0.file),\($0.rank)" }.sorted() }
    private func sq(_ f: Int, _ r: Int) -> ChessSquare { ChessSquare(file: f, rank: r) }

    @Test func fortyFourOpeningMoves() {
        let ps = XiangqiRules.initialPieces()
        #expect(ps.count == 32)
        #expect(ps.contains { $0.id == "red-R-1" && $0.file == 8 && $0.rank == 0 })
        #expect(XiangqiRules.allLegalMoves(ps, side: .red).count == 44)
        #expect(XiangqiRules.allLegalMoves(ps, side: .black).count == 44)
    }

    @Test func horseLeg() {
        #expect(XiangqiRules.legalTargets(kings + [P(.red, "N", 4, 4)], from: sq(4, 4)).count == 8)
        let t = names(XiangqiRules.legalTargets(kings + [P(.red, "N", 4, 4), P(.black, "P", 4, 5)], from: sq(4, 4)))
        #expect(t.count == 6 && !t.contains("3,6") && !t.contains("5,6"))
    }

    @Test func cannonScreens() {
        let ps = kings + [P(.red, "C", 1, 2), P(.black, "P", 1, 5), P(.black, "N", 1, 7), P(.black, "R", 1, 8)]
        let t = names(XiangqiRules.legalTargets(ps, from: sq(1, 2)))
        #expect(t.contains("1,4") && !t.contains("1,5") && !t.contains("1,6") && t.contains("1,7") && !t.contains("1,8"))
    }

    @Test func pawns() {
        #expect(names(XiangqiRules.legalTargets(kings + [P(.red, "P", 2, 5)], from: sq(2, 5))) == ["1,5", "2,6", "3,5"])
        #expect(names(XiangqiRules.legalTargets(kings + [P(.black, "P", 6, 4)], from: sq(6, 4))) == ["5,4", "6,3", "7,4"])
    }

    @Test func flyingGeneral() {
        let ps = [P(.red, "K", 4, 0), P(.black, "K", 4, 9), P(.red, "R", 4, 4)]
        let t = names(XiangqiRules.legalTargets(ps, from: sq(4, 4)))
        #expect(t.contains("4,5") && !t.contains("3,4"))
        #expect(names(XiangqiRules.legalTargets([P(.red, "K", 3, 0), P(.black, "K", 4, 9)], from: sq(3, 0))) == ["3,1"])
        #expect(XiangqiRules.isInCheck([P(.red, "K", 4, 0), P(.black, "K", 4, 9)], .red))
    }

    @Test func legalMovesOnlyForSideToMove() {
        let c = ChessState(board: ChessBoardPose(x: 2, y: 0.75, z: 1.2, yaw: 0), pieces: XiangqiRules.initialPieces())
        #expect(!XiangqiRules.legalMoves(c, from: sq(1, 2)).isEmpty) // red cannon, red to move
        #expect(XiangqiRules.legalMoves(c, from: sq(1, 7)).isEmpty) // black cannon
        var over = c
        over.status = "red_wins"
        #expect(XiangqiRules.legalMoves(over, from: sq(1, 2)).isEmpty)
    }

    @Test func iccsAndStatus() {
        let m = try! #require(XiangqiRules.parseIccs("h2e2"))
        #expect(m.from == sq(7, 2) && m.to == sq(4, 2))
        #expect(XiangqiRules.iccs(m) == "h2e2")
        #expect(XiangqiRules.parseIccs("j2e2") == nil)
        var c = ChessState(board: ChessBoardPose(x: 2, y: 0.75, z: 1.2, yaw: 0), pieces: [])
        #expect(XiangqiRules.statusText(c) == "Red to move")
        c.turn = .black; c.inCheck = true
        #expect(XiangqiRules.statusText(c) == "Black to move · Check")
        c.status = "red_wins"
        #expect(XiangqiRules.statusText(c) == "Checkmate · Red wins")
    }
}

@Suite struct ProtocolV2Tests {
    @Test func landmarkDepthAndPlacements() throws {
        let json = """
        {"type":"state","state":{"room":{"width":4,"height":2.5,"depth":4},"layerCount":32,
         "cursor":{"x":2,"y":1.25,"z":1},"bubble":"","objects":[],
         "landmarks":[{"id":"a","name":"Island","x":1.6,"y":0.45,"z":2.5625,"w":1.2,"h":0.9,"d":0.8},
                      {"id":"b","name":"Old","x":1,"y":1,"z":1,"w":0.1,"h":0.1}],
         "headset":{"connected":false,"head":null,"hands":{"left":{"indexTip":null,"palm":null,"pointing":false,"target":null},"right":{"indexTip":null,"palm":null,"pointing":false,"target":null}}},
         "chess":null,
         "placements":[{"kind":"cube","id":"obj-1"},{"kind":"chess"},{"kind":"landmark","id":"a"},{"kind":"weird"},
                       {"kind":"landmarkUpdate","id":"a","prev":{"name":"Island","x":1,"y":0.45,"z":2,"w":1,"h":0.9,"d":0.8}},
                       {"kind":"landmarkUpdate","id":"b"}]}}
        """
        guard case .state(let s)? = ServerMessage.parse(Data(json.utf8)) else { Issue.record("no state"); return }
        #expect(s.landmarks.count == 2)
        #expect(s.landmarks[0].d == 0.8 && s.landmarks[0].isBox)
        #expect(s.landmarks[1].d == 0 && !s.landmarks[1].isBox)
        // An unknown kind is dropped; a landmarkUpdate decodes with or without its prev box.
        #expect(s.placements == [.cube(id: "obj-1"), .chess, .landmark(id: "a"), .landmarkUpdate(id: "a"), .landmarkUpdate(id: "b")])
    }

    @Test func newClientMessages() throws {
        func obj(_ m: ClientMessage) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: Data(m.json().utf8)) as? [String: Any])
        }
        #expect(try obj(.placementUndo)["type"] as? String == "placement.undo")
        #expect(try obj(.objectsClear).count == 1)
        let lm = try obj(.landmarkAdd(name: "Desk", x: 1, y: 0.7, z: 3, w: 1, h: 0.05, d: 0.6))
        #expect(lm["type"] as? String == "landmark.add" && lm["d"] as? Double == 0.6 && lm["name"] as? String == "Desk")
        #expect(lm["kind"] == nil)
        let scanned = try obj(.landmarkAdd(name: "Table 1", x: 1, y: 0.4, z: 3, w: 1, h: 0.8, d: 0.6, kind: "table"))
        #expect(scanned["kind"] as? String == "table")
        let up = try obj(.landmarkUpdate(id: "lm-1", y: 0.34, h: 0.68))
        #expect(up.count == 4 && up["type"] as? String == "landmark.update" && up["id"] as? String == "lm-1")
        #expect(up["y"] as? Double == 0.34 && up["h"] as? Double == 0.68 && up["x"] == nil && up["name"] == nil)
        #expect(try obj(.landmarkUpdate(id: "lm-1", name: "Desk"))["name"] as? String == "Desk")
        #expect(try obj(.chessPlace(x: 1, y: 0.8, z: 1, yaw: 0))["snap"] == nil)
        #expect(try obj(.chessPlace(x: 1, y: 0.8, z: 1, yaw: 0, snap: false))["snap"] as? Bool == false)
        let add = try obj(.objectAdd(x: 1, y: 2, z: 3))
        #expect(add["size"] == nil && add["color"] == nil && add["type"] as? String == "object.add")
        #expect(try obj(.bubbleSet("Hi"))["text"] as? String == "Hi")
        #expect(try obj(.layersSet(16))["count"] as? Int == 16)
        #expect(try obj(.objectRemove(id: "x"))["id"] as? String == "x")
        #expect(try obj(.chessEnd)["type"] as? String == "chess.end")
    }
}

@Suite struct StepPointingTests {
    private func state(right: HandState = .untracked, left: HandState = .untracked) -> RoomState {
        var s = RoomState(cursor: Vec3(2, 1, 1))
        s.headset = HeadsetState(connected: true, head: HeadPose(pos: Vec3(2, 1.6, 0.3), forward: Vec3(0, 0, 1)),
                                 hands: Hands(left: left, right: right))
        return s
    }

    @Test func directionFromTipToTarget() throws {
        let s = state(right: HandState(indexTip: Vec3(2, 1, 1), pointing: true, target: Vec3(0, 1, 1)))
        let p = try #require(RoomMath.pointingDirection(s))
        #expect(p.side == "Right")
        #expect(near(p.direction.x, -1) && near(p.direction.y, 0) && near(p.direction.z, 0))
        #expect(RoomMath.stepSubtitle(side: p.side, direction: p.direction) == "Right hand · mostly left · 0.30 m")
        let c = RoomMath.step(cursor: s.cursor, direction: p.direction, s.room)
        #expect(near(c.x, 1.7) && near(c.y, 1) && near(c.z, 1))
    }

    @Test func rightWinsLeftOtherwiseNilWithoutPointing() throws {
        let l = HandState(indexTip: Vec3(1, 1, 1), pointing: true, target: Vec3(1, 1, 4))
        let r = HandState(indexTip: Vec3(3, 1, 1), pointing: true, target: Vec3(3, 2.5, 1))
        #expect(RoomMath.pointingDirection(state(right: r, left: l))?.side == "Right")
        let left = try #require(RoomMath.pointingDirection(state(left: l)))
        #expect(left.side == "Left")
        #expect(RoomMath.directionWords(left.direction) == "mostly away")
        #expect(RoomMath.pointingDirection(state()) == nil)
        // Pointing flag without a fingertip, or not connected: nil.
        #expect(RoomMath.pointingDirection(state(right: HandState(indexTip: nil, pointing: true, target: Vec3(1, 1, 1)))) == nil)
        var off = state(left: l); off.headset?.connected = false
        #expect(RoomMath.pointingDirection(off) == nil)
    }

    @Test func wordsForEachAxisAndMixes() {
        #expect(RoomMath.directionWords(Vec3(1, 0, 0)) == "mostly right")
        #expect(RoomMath.directionWords(Vec3(0, -1, 0.2)) == "mostly down")
        #expect(RoomMath.directionWords(Vec3(0, 0.1, -1)) == "mostly toward")
        #expect(RoomMath.directionWords(Vec3(-1, 0.6, 0)) == "left and up")
        #expect(RoomMath.directionWords(Vec3(0, 0, 0)) == "nowhere")
    }

    @Test func stepIsClampedToTheRoom() {
        let c = RoomMath.step(cursor: Vec3(3.9, 2.4, 3.9), direction: Vec3(1, 1, 1), .default)
        #expect(c == Vec3(4, 2.5, 4))
        let d = RoomMath.step(cursor: Vec3(2, 1, 1), direction: Vec3(0, 0, 5), .default) // normalised
        #expect(near(d.z, 1.3))
    }
}

@Suite struct NudgeTests {
    let room = RoomSize(width: 4, height: 2.5, depth: 4)
    let head = HeadPose(pos: Vec3(2, 1.6, 0.3), forward: Vec3(0, -0.2, 1)) // looking into the room

    @Test func leftRightFollowTheHeadset() {
        let c = Vec3(2, 1, 2)
        // Facing +z: right is +x.
        let r = RoomMath.nudge(.right, cursor: c, head: head, room)
        #expect(near(r.x, 2.3) && near(r.y, 1) && near(r.z, 2))
        let l = RoomMath.nudge(.left, cursor: c, head: head, room)
        #expect(near(l.x, 1.7))
        // Facing the front wall (-z): right is -x.
        let back = HeadPose(pos: Vec3(2, 1.6, 3), forward: Vec3(0, 0, -1))
        #expect(near(RoomMath.nudge(.right, cursor: c, head: back, room).x, 1.7))
        // Facing +x: right is -z.
        let side = HeadPose(pos: Vec3(0.5, 1.6, 2), forward: Vec3(1, 0, 0))
        #expect(near(RoomMath.nudge(.right, cursor: c, head: side, room).z, 1.7))
        // Looking straight down: falls back to +z forward.
        let down = HeadPose(pos: Vec3(2, 1.6, 2), forward: Vec3(0.01, -1, 0.02))
        #expect(near(RoomMath.nudge(.right, cursor: c, head: down, room).x, 2.3))
        #expect(near(RoomMath.nudge(.up, cursor: c, head: head, room).y, 1.3))
        #expect(near(RoomMath.nudge(.down, cursor: c, head: head, room).y, 0.7))
    }

    @Test func closerAndFurtherAlongHeadToCursor() {
        let c = Vec3(2.6, 1, 1.1) // dx 0.6, dz 0.8, horizontal distance 1.0
        let f = RoomMath.nudge(.further, cursor: c, head: head, room)
        #expect(near(f.x, 2.78) && near(f.z, 1.34) && near(f.y, 1))
        let n = RoomMath.nudge(.closer, cursor: c, head: head, room)
        #expect(near(n.x, 2.42) && near(n.z, 0.86))
        // Stops at 0.30 m from the head, then cannot move.
        let near40 = Vec3(2, 1, 0.7)
        let s = RoomMath.nudge(.closer, cursor: near40, head: head, room)
        #expect(near(s.z, 0.6))
        #expect(RoomMath.nudgeDisabledReason(.closer, cursor: near40, head: head) == nil)
        #expect(RoomMath.nudgeDisabledReason(.closer, cursor: s, head: head) == "Already next to you")
        #expect(RoomMath.nudgeVector(.closer, cursor: Vec3(2, 1, 0.4), head: head).length == 0)
        // Cursor right above the head: further goes along forward.
        let above = RoomMath.nudge(.further, cursor: Vec3(2, 2, 0.31), head: head, room)
        #expect(near(above.z, 0.61) && near(above.x, 2))
        #expect(RoomMath.nudgeDisabledReason(.further, cursor: above, head: head) == nil)
    }

    @Test func roomAxesWithoutHeadsetAndClamp() {
        let c = Vec3(2, 1, 2)
        #expect(RoomMath.nudge(.left, cursor: c, head: nil, room) == Vec3(1.7, 1, 2))
        #expect(near(RoomMath.nudge(.closer, cursor: c, head: nil, room).z, 1.7))
        #expect(near(RoomMath.nudge(.further, cursor: c, head: nil, room).z, 2.3))
        #expect(RoomMath.nudgeDisabledReason(.closer, cursor: Vec3(2, 1, 0), head: nil) == nil)
        #expect(RoomMath.nudge(.right, cursor: Vec3(3.9, 1, 2), head: nil, room).x == 4)
        #expect(RoomMath.nudge(.up, cursor: Vec3(2, 2.4, 2), head: head, room).y == 2.5)
    }

    @Test func texts() {
        #expect(RoomMath.nudgeSubtitle(head: head) == "0.30 m per click · left/right as you (the headset wearer) see it")
        #expect(RoomMath.nudgeSubtitle(head: nil) == "0.30 m per click · room axes (no headset)")
        #expect(RoomMath.nudgeAccessibilityLabel(.left, head: head) == "Nudge cursor left 0.30 m, as the user sees it")
        #expect(RoomMath.nudgeAccessibilityLabel(.closer, head: head) == "Nudge cursor closer to the user 0.30 m, as the user sees it")
        #expect(RoomMath.nudgeAccessibilityLabel(.further, head: nil) == "Nudge cursor further (toward the back wall) 0.30 m, along the room axes")
        #expect(RoomMath.NudgeDirection.closer.title == "Closer")
        var s = RoomState(cursor: Vec3(2, 1, 1))
        #expect(RoomMath.nudgeHead(s) == nil)
        s.headset = HeadsetState(connected: false, head: head)
        #expect(RoomMath.nudgeHead(s) == nil)
        s.headset?.connected = true
        #expect(RoomMath.nudgeHead(s) == head)
    }
}

@Suite struct SurfaceMathTests {
    let room = RoomSize(width: 4, height: 2.5, depth: 4)
    let table = Landmark(id: "t", name: "Desk", x: 1, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6, kind: "table")

    @Test func surfacesByKindOrAutoName() {
        #expect(RoomMath.isSurface(table))
        #expect(RoomMath.isSurface(Landmark(id: "s", name: "Seat 2", x: 0, y: 0, z: 0, w: 1, h: 1, d: 1)))
        #expect(!RoomMath.isSurface(Landmark(id: "s", name: "Seat 2", x: 0, y: 0, z: 0, w: 1, h: 1, d: 1, kind: "door")))
        #expect(!RoomMath.isSurface(Landmark(id: "i", name: "Island", x: 0, y: 0, z: 0, w: 1, h: 1, d: 1)))
        #expect(!RoomMath.isSurface(Landmark(id: "d", name: "Door 1", x: 0, y: 0, z: 0, w: 1, h: 1, d: 1)))
        #expect(!RoomMath.isSurface(Landmark(id: "z", name: "Table 0", x: 0, y: 0, z: 0, w: 1, h: 1, d: 1)))
    }

    @Test func liftAndPlaceMatchServer() {
        let top = 0.75 + RoomMath.cursorSurfaceClearance
        #expect(abs(RoomMath.surfaceTop(table) - 0.75) < 1e-9)
        #expect(RoomMath.surfaceAt([table], x: 1.5, z: 2.3)?.id == "t")
        #expect(RoomMath.surfaceAt([table], x: 1.6, z: 2) == nil)
        #expect(abs(RoomMath.liftAboveSurfaces(Vec3(1, 0.3, 2), [table]).y - top) < 1e-9)
        #expect(RoomMath.liftAboveSurfaces(Vec3(1, 1.2, 2), [table]).y == 1.2)
        #expect(RoomMath.liftAboveSurfaces(Vec3(2, 0.3, 2), [table]).y == 0.3)
        #expect(RoomMath.placeCursor(Vec3(-1, -1, 9), room, []) == Vec3(0, RoomMath.cursorMinY, 4))
    }

    @Test func landmarkDecodesKind() throws {
        let json = #"{"id":"a","name":"Table 1","x":1,"y":0.4,"z":2,"w":1,"h":0.8,"d":0.5,"kind":"table"}"#
        let lm = try JSONDecoder().decode(Landmark.self, from: Data(json.utf8))
        #expect(lm.kind == "table")
        let old = try JSONDecoder().decode(Landmark.self, from: Data(#"{"id":"a","name":"X","x":1,"y":1,"z":1}"#.utf8))
        #expect(old.kind == nil)
    }
}


@Suite struct GoToTargetTests {
    @Test func chessboardHoverIsAboveTheCentre() {
        let p = RoomMath.chessboardHover(ChessBoardPose(x: 2, y: 0.75, z: 1, yaw: 0.4))
        #expect(near(p.x, 2) && near(p.y, 0.9) && near(p.z, 1))
    }

    @Test func towerHoverIsAboveTheHighestBlock() {
        let base = TowerBase(x: 1, y: 0.8, z: 2)
        let empty = TowerState(base: base)
        #expect(near(RoomMath.towerTop(empty), 0.8))
        #expect(near(RoomMath.towerHover(empty).y, 0.95))
        let blocks = [TowerBlock(id: "a", level: 0, slot: 0, x: 1, y: 0.815, z: 2),
                      TowerBlock(id: "b", level: 1, slot: 1, x: 1, y: 0.845, z: 2),
                      // A fallen block lower down does not count as the top.
                      TowerBlock(id: "c", level: 2, slot: 0, x: 1.3, y: 0.4, z: 2)]
        let t = TowerState(base: base, blocks: blocks)
        #expect(near(RoomMath.towerTop(t), 0.86))
        let h = RoomMath.towerHover(t)
        #expect(near(h.x, 1) && near(h.y, 1.01) && near(h.z, 2))
    }

    @Test func treeGoToIsBesideTheTreeOnTheUsersSide() {
        var s = RoomState(room: RoomSize(width: 4, height: 2.5, depth: 4))
        let t = TreeState(base: Vec3(2, 0, 2), height: 1.5)
        // No headset: in front of it (−z), mid height, outside the foliage.
        let front = RoomMath.treeGoTo(t, s)
        let r = t.radius(at: 0.5)
        #expect(near(front.x, 2) && near(front.z, 2 - r - 0.2) && near(front.y, t.y(at: 0.5)))
        // The user stands at +x of the tree: the point is on that side.
        s.headset = HeadsetState(connected: true, head: HeadPose(pos: Vec3(3.5, 1.6, 2), forward: Vec3(-1, 0, 0)))
        let side = RoomMath.treeGoTo(t, s)
        #expect(near(side.x, 2 + r + 0.2) && near(side.z, 2))
        #expect(t.horizontalDistance(to: side) > r)
    }

    @Test func treeGoToNeverEndsInsideTheFoliageAtAWall() {
        // A tree against the front wall, no headset: the front point would be clamped into the foliage,
        // so a side is used.
        let s = RoomState(room: RoomSize(width: 4, height: 2.5, depth: 4))
        let t = TreeState(base: Vec3(2, 0, 0.3), height: 1.5)
        let p = RoomMath.treeGoTo(t, s)
        #expect(t.horizontalDistance(to: p) >= t.radius(at: 0.5) + 0.05)
        #expect(p.z >= 0 && p.x >= 0 && p.x <= 4)
    }

    @Test func diceAndBrowserGoTo() {
        let room = RoomSize(width: 4, height: 2.5, depth: 4)
        let d = DiceSet(id: "dice-1", base: DicePose(x: 1, y: 0.75, z: 1.5))
        let p = RoomMath.diceGoTo(d, room)
        #expect(near(p.x, 1) && near(p.y, 1.0) && near(p.z, 1.5))
        // A page facing the front of the room (yaw 0): the point is 0.25 m toward −z.
        let b = BrowserState(pos: Vec3(2, 1.4, 3), yaw: 0)
        let q = RoomMath.browserGoTo(b, room)
        #expect(near(q.x, 2) && near(q.y, 1.4) && near(q.z, 2.75))
        // Facing +x (yaw π/2).
        let q2 = RoomMath.browserGoTo(BrowserState(pos: Vec3(0.2, 1.4, 2), yaw: .pi / 2), room)
        #expect(near(q2.x, 0.45) && near(q2.z, 2))
    }

    @Test func goToSubtitles() {
        var s = RoomState(cursor: Vec3(2, 1, 1))
        s.layerCount = 32
        #expect(RoomMath.goToSubtitle("tree", z: RoomMath.layerCenterZ(12, s.room, 32), s) == "tree · Layer 12")
    }

    @Test func landmarkSubtitles() {
        var s = RoomState(cursor: Vec3(2, 1, 1))
        s.layerCount = 32
        let desk = Landmark(id: "d", name: "Table 1", x: 1, y: 0.375, z: RoomMath.layerCenterZ(12, s.room, 32), w: 1, h: 0.75, d: 0.1, kind: "table")
        #expect(RoomMath.landmarkGoToSubtitle(desk, s) == "table · Layer 12")
        let sw = Landmark(id: "s", name: "Switch", x: 1, y: 1.2, z: RoomMath.layerCenterZ(3, s.room, 32), w: 0.1, h: 0.1)
        #expect(RoomMath.landmarkGoToSubtitle(sw, s) == "Layer 3")
    }
}
