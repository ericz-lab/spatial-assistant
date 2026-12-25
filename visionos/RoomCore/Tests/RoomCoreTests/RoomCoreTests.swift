import Foundation
import simd
import Testing
@testable import RoomCore

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-4) -> Bool { abs(a - b) < eps }
private func near(_ a: Vec3, _ b: Vec3, _ eps: Double = 1e-4) -> Bool {
    near(a.x, b.x, eps) && near(a.y, b.y, eps) && near(a.z, b.z, eps)
}
private func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ eps: Float = 1e-4) -> Bool { simd_distance(a, b) < eps }

/// Rotate v by q using the plain quaternion formula (what the server uses in room coords).
private func rotate(_ q: Quat, _ v: Vec3) -> Vec3 {
    let qq = simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w)
    return Vec3(qq.act(v.simd))
}

@Suite struct RoomFrameTests {
    @Test func roomToLocalFlipsZ() {
        #expect(RoomFrame.roomToLocal(Vec3(1, 2, 3)) == SIMD3<Float>(1, 2, -3))
        #expect(RoomFrame.localToRoom(SIMD3<Float>(1, 2, -3)) == Vec3(1, 2, 3))
    }

    @Test func defaultFramePutsUserAtFrontCentre() {
        let f = RoomFrame.defaultFrame()
        #expect(near(f.origin, SIMD3<Float>(-2, 0, 0)))
        #expect(f.yaw == 0)
        // User at world origin = room (2, 0, 0): middle of the front edge, on the floor.
        #expect(near(f.worldToRoom(.zero), Vec3(2, 0, 0)))
        // One metre in front of the user (-z in RealityKit) is one metre deep into the room.
        #expect(near(f.worldToRoom(SIMD3<Float>(0, 1.5, -1)), Vec3(2, 1.5, 1)))
        // Back-right-top corner.
        #expect(near(f.roomToWorld(Vec3(4, 2.5, 4)), SIMD3<Float>(2, 2.5, -4)))
    }

    @Test func defaultFrameFollowsUserHeading() {
        // User at (1, 0, 1) looking along world +x.
        let f = RoomFrame.defaultFrame(userPosition: SIMD3<Float>(1, 0, 1), forward: SIMD3<Float>(1, 0, 0))
        #expect(near(f.depthAxis, SIMD3<Float>(1, 0, 0)))
        #expect(near(f.rightAxis, SIMD3<Float>(0, 0, 1)))
        #expect(near(f.worldToRoom(SIMD3<Float>(1, 0, 1)), Vec3(2, 0, 0)))
        #expect(near(f.worldToRoom(SIMD3<Float>(3, 1, 1)), Vec3(2, 1, 2)))
    }

    @Test func worldRoundTrip() {
        let f = RoomFrame(origin: SIMD3<Float>(0.3, -0.1, 2), yaw: 0.7, size: .default)
        for p in [Vec3(0, 0, 0), Vec3(1, 2, 3), Vec3(3.9, 0.2, 0.1), Vec3(-1, 5, -2)] {
            #expect(near(f.worldToRoom(f.roomToWorld(p)), p))
        }
        let d = Vec3(0.3, -0.2, 0.9)
        #expect(near(f.worldDirectionToRoom(f.roomDirectionToWorld(d)), d))
        // Direction conversion ignores translation.
        #expect(near(f.roomDirectionToWorld(Vec3(0, 0, 1)), f.depthAxis))
    }

    @Test func transformMatrixMatchesRoomToWorld() {
        let f = RoomFrame(origin: SIMD3<Float>(1, 0, -2), yaw: -1.1, size: .default)
        let p = Vec3(0.5, 1.2, 2.5)
        let l = RoomFrame.roomToLocal(p)
        let w = f.transform * SIMD4<Float>(l, 1)
        #expect(near(SIMD3<Float>(w.x, w.y, w.z), f.roomToWorld(p)))
    }

    @Test(arguments: [
        Quat(x: 0, y: sin(0.4), z: 0, w: cos(0.4)),
        Quat(x: sin(0.3), y: 0, z: 0, w: cos(0.3)),
        Quat(x: 0, y: 0, z: sin(0.6), w: cos(0.6)),
        Quat(x: 0.2, y: 0.5, z: -0.3, w: 0.787),
    ])
    func quaternionMirrorsRotation(q: Quat) {
        // Rotating in room coords then flipping == flipping then rotating with the converted quat.
        let n = (q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w).squareRoot()
        let qn = Quat(x: q.x / n, y: q.y / n, z: q.z / n, w: q.w / n)
        let local = RoomFrame.roomQuatToLocal(qn)
        for v in [Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1), Vec3(0.3, -0.7, 0.2)] {
            let expected = RoomFrame.roomToLocal(rotate(qn, v))
            let got = local.act(RoomFrame.roomToLocal(v))
            #expect(near(got, expected))
        }
        let back = RoomFrame.localQuatToRoom(local)
        #expect(near(back.x, qn.x) && near(back.y, qn.y) && near(back.z, qn.z) && near(back.w, qn.w))
    }

    @Test func identityQuat() {
        let q = RoomFrame.roomQuatToLocal(.identity)
        #expect(near(q.act(SIMD3<Float>(1, 2, 3)), SIMD3<Float>(1, 2, 3)))
    }

    @Test func rebuildFromTransform() throws {
        let f = RoomFrame(origin: SIMD3<Float>(1, 0.2, -3), yaw: 2.1, size: .default)
        let g = try #require(RoomFrame(transform: f.transform, size: f.size))
        #expect(near(g.origin, f.origin))
        #expect(abs(g.yaw - f.yaw) < 1e-4)
    }

    @Test func codableRoundTrip() throws {
        let f = RoomFrame(origin: SIMD3<Float>(1, 2, 3), yaw: 0.5, size: RoomSize(width: 3, height: 2, depth: 5))
        let data = try JSONEncoder().encode(f)
        #expect(try JSONDecoder().decode(RoomFrame.self, from: data) == f)
    }
}

@Suite struct CalibrationTests {
    @Test func axisAligned() throws {
        // Standing anywhere, looking along world -z; first corner at (-1, 0, -0.5).
        let a = SIMD3<Float>(-1, 0, -0.5)
        let b = SIMD3<Float>(2, 2.4, -4.5)
        let f = try Calibration.frame(frontLeftFloor: a, backRightTop: b, headForward: SIMD3<Float>(0, -0.3, -1)).get()
        #expect(near(f.size.width, 3) && near(f.size.height, 2.4) && near(f.size.depth, 4))
        #expect(near(f.worldToRoom(a), Vec3(0, 0, 0)))
        #expect(near(f.worldToRoom(b), Vec3(3, 2.4, 4)))
    }

    @Test func yawedRoom() throws {
        // Looking along world +x: room depth = +x, room right = +z.
        let a = SIMD3<Float>(0, 0.1, 0)
        let b = a + SIMD3<Float>(5, 2, 2) // 5 deep, 2 right, 2 up
        let f = try Calibration.frame(frontLeftFloor: a, backRightTop: b, headForward: SIMD3<Float>(1, 0, 0)).get()
        #expect(near(f.size.width, 2) && near(f.size.height, 2) && near(f.size.depth, 5))
        #expect(near(f.roomToWorld(Vec3(2, 2, 5)), b))
    }

    @Test func rejectsSmallOrInverted() {
        let a = SIMD3<Float>(0, 0, 0)
        let fwd = SIMD3<Float>(0, 0, -1)
        #expect(throws: CalibrationError.self) {
            try Calibration.frame(frontLeftFloor: a, backRightTop: SIMD3<Float>(2, 0.2, -2), headForward: fwd).get()
        }
        // Second corner to the LEFT of the first -> negative width.
        #expect(throws: CalibrationError.self) {
            try Calibration.frame(frontLeftFloor: a, backRightTop: SIMD3<Float>(-2, 2, -2), headForward: fwd).get()
        }
        #expect(throws: CalibrationError.headLooksVertical) {
            try Calibration.frame(frontLeftFloor: a, backRightTop: SIMD3<Float>(2, 2, -2), headForward: SIMD3<Float>(0, -1, 0)).get()
        }
    }
}

@Suite struct GeometryTests {
    let room = RoomSize.default

    @Test func rayFromInsideLeaves() {
        let hit = RoomGeometry.rayBoxHit(origin: Vec3(2, 1, 1), direction: Vec3(0, 0, 1), room: room)
        #expect(hit.map { near($0, Vec3(2, 1, 4)) } == true)
    }

    @Test func rayFromOutsideEnters() {
        let hit = RoomGeometry.rayBoxHit(origin: Vec3(2, 1, -1), direction: Vec3(0, 0, 2), room: room)
        #expect(hit.map { near($0, Vec3(2, 1, 0)) } == true)
        #expect(RoomGeometry.rayBoxHit(origin: Vec3(2, 1, -1), direction: Vec3(0, 0, -1), room: room) == nil)
        #expect(RoomGeometry.rayBoxHit(origin: Vec3(-1, 1, 1), direction: Vec3(0, 1, 0), room: room) == nil)
    }
}

@Suite struct XiangqiTests {
    @Test func intersectionsYawZero() {
        let b = ChessBoardPose(x: 2, y: 0.75, z: 1, yaw: 0, cell: 0.05)
        #expect(near(b.intersectionToRoom(file: 4, rank: 0), Vec3(2, 0.75, 1 - 0.225)))
        #expect(near(b.intersectionToRoom(file: 0, rank: 0), Vec3(1.8, 0.75, 0.775)))
        #expect(near(b.intersectionToRoom(file: 8, rank: 9), Vec3(2.2, 0.75, 1.225)))
    }

    @Test func intersectionsYawed() {
        // yaw = 90deg: lx maps to -z, lz maps to +x.
        let b = ChessBoardPose(x: 0, y: 0, z: 0, yaw: .pi / 2, cell: 0.1)
        #expect(near(b.intersectionToRoom(file: 5, rank: 4), Vec3(-0.05, 0, -0.1)))
    }

    @Test func nearestIntersectionInverts() {
        let b = ChessBoardPose(x: 1.3, y: 0.8, z: 2.1, yaw: 0.6)
        for f in 0..<9 {
            for r in 0..<10 {
                var p = b.intersectionToRoom(file: f, rank: r)
                p.x += 0.01; p.z -= 0.012; p.y += 0.03
                #expect(b.nearestIntersection(room: p) == ChessSquare(file: f, rank: r))
            }
        }
        // Far off the board -> nil.
        #expect(b.nearestIntersection(room: b.localToRoom(lx: 0, lz: 0.5)) == nil)
    }

    @Test func entityPlacementMatchesRoomMath() {
        // Board entity at roomToLocal(centre) rotated by localRotation; child at entityPosition(lx, lz).
        let b = ChessBoardPose(x: 1.0, y: 0.7, z: 2.0, yaw: 0.9, cell: 0.045)
        let centre = RoomFrame.roomToLocal(Vec3(b.x, b.y, b.z))
        for (f, r) in [(0, 0), (8, 9), (3, 6)] {
            let l = ChessBoardPose.local(file: f, rank: r, cell: b.cell)
            let child = ChessBoardPose.entityPosition(lx: l.x, lz: l.y, height: 0)
            let local = centre + b.localRotation.act(child)
            #expect(near(RoomFrame.localToRoom(local), b.intersectionToRoom(file: f, rank: r)))
        }
    }

    @Test func yawFacingAwayPutsRedNearViewer() throws {
        let board = Vec3(2, 0.8, 2)
        let viewer = Vec3(2, 1.6, 0.5)
        let yaw = try #require(ChessBoardPose.yawFacingAway(from: viewer, boardAt: board))
        let b = ChessBoardPose(x: board.x, y: board.y, z: board.z, yaw: yaw)
        let red = b.intersectionToRoom(file: 4, rank: 0)
        let black = b.intersectionToRoom(file: 4, rank: 9)
        #expect(red.distance(to: viewer) < black.distance(to: viewer))
        #expect(near(yaw, 0))
    }

    @Test func glyphs() {
        #expect(Xiangqi.glyph(type: "K", side: .red) == "帥")
        #expect(Xiangqi.glyph(type: "C", side: .black) == "砲")
        #expect(Xiangqi.glyph(type: "P", side: .black) == "卒")
    }
}

@Suite struct ProtocolTests {
    @Test func decodesStateWithoutChessOrRotation() throws {
        let json = """
        {"type":"state","state":{"room":{"width":4,"height":2.5,"depth":4},"layerCount":32,
         "cursor":{"x":2,"y":1.25,"z":1.0625},"bubble":"Hi!",
         "objects":[{"id":"o1","kind":"cube","x":1,"y":0.1,"z":1,"size":0.2,"color":"#2f6fec"},{"id":"bad"}],
         "landmarks":[{"id":"l","name":"Island","x":1.6,"y":0.45,"z":2.5,"w":1.2,"h":0.9}],
         "headset":{"connected":false,"head":null,"hands":{"left":{"indexTip":null,"pointing":false,"target":null},
           "right":{"indexTip":null,"pointing":false,"target":null}}}}}
        """
        guard case .state(let s)? = ServerMessage.parse(Data(json.utf8)) else { Issue.record("no state"); return }
        #expect(s.objects.count == 1)
        #expect(s.objects[0].rotation == .identity)
        #expect(s.landmarks.first?.name == "Island")
        #expect(s.chess == nil)
        #expect(s.bubble == "Hi!")
    }

    @Test func decodesChessAndRotation() throws {
        let json = """
        {"type":"state","state":{"room":{"width":4,"height":2.5,"depth":4},"layerCount":32,
         "cursor":{"x":2,"y":1.25,"z":1},"bubble":"",
         "objects":[{"id":"o1","kind":"cube","x":1,"y":0.1,"z":1,"size":0.2,"color":"#2f6fec","q":{"x":0,"y":0.38,"z":0,"w":0.92}}],
         "landmarks":[],
         "chess":{"board":{"x":2,"y":0.75,"z":1.2,"yaw":0},"pieces":[{"id":"rK","type":"K","side":"red","file":4,"rank":0}],
           "turn":"red","status":"playing","inCheck":false,"lastMove":null,"moves":[]}}}
        """
        guard case .state(let s)? = ServerMessage.parse(Data(json.utf8)) else { Issue.record("no state"); return }
        #expect(s.objects[0].q?.y == 0.38)
        #expect(s.chess?.board.cell == ChessBoardPose.defaultCell)
        #expect(s.chess?.pieces.first?.side == .red)
        #expect(s.chess?.isUsersTurn == true)
    }

    @Test func nullChessAndError() {
        let json = """
        {"type":"state","state":{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":0,"y":0,"z":0},"objects":[],"landmarks":[],"chess":null}}
        """
        guard case .state(let s)? = ServerMessage.parse(Data(json.utf8)) else { Issue.record("no state"); return }
        #expect(s.chess == nil)
        guard case .error(let r, let code)? = ServerMessage.parse(Data(#"{"type":"error","reason":"illegal move"}"#.utf8)) else {
            Issue.record("no error"); return
        }
        #expect(r == "illegal move" && code == nil)
        guard case .error(_, let c)? = ServerMessage.parse(Data(#"{"type":"error","reason":"No tower","code":"no_tower"}"#.utf8)) else {
            Issue.record("no error"); return
        }
        #expect(c == "no_tower")
    }

    @Test func poseEncodesExplicitNulls() throws {
        let msg = ClientMessage.headsetPose(
            head: HeadPose(pos: Vec3(2, 1.6, 0.3), forward: Vec3(0, 0, 1)),
            hands: Hands(left: .untracked, right: HandState(indexTip: Vec3(1, 1, 1), pointing: true, target: Vec3(1, 1, 4), palm: nil)))
        let obj = try #require(JSONSerialization.jsonObject(with: Data(msg.json().utf8)) as? [String: Any])
        #expect(obj["type"] as? String == "headset.pose")
        let hands = try #require(obj["hands"] as? [String: Any])
        let left = try #require(hands["left"] as? [String: Any])
        #expect(left["indexTip"] is NSNull)
        #expect(left["target"] is NSNull)
        #expect(left["palm"] is NSNull)
        #expect(left["pointing"] as? Bool == false)
    }

    /// A snapshot captured from the real Bun server (room.set, chess.start, one move, chess.place).
    @Test func decodesRealServerSnapshot() throws {
        let url = try #require(Bundle.module.url(forResource: "server-state-chess", withExtension: "json", subdirectory: "Fixtures"))
        guard case .state(let s)? = ServerMessage.parse(try Data(contentsOf: url)) else { Issue.record("no state"); return }
        let chess = try #require(s.chess)
        #expect(chess.pieces.count == 32)
        #expect(chess.turn == .black)
        #expect(chess.lastMove == ChessMove(from: ChessSquare(file: 7, rank: 2), to: ChessSquare(file: 4, rank: 2)))
        #expect(chess.board.yaw == 0.5)
        #expect(s.headset?.hands?.right.palm != nil)
        #expect(s.landmarks.count == 2)
    }

    @Test func followDecodesAndEncodes() throws {
        let base = #"{"type":"state","state":{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":0,"y":0,"z":0},"objects":[],"landmarks":[]"#
        guard case .state(let a)? = ServerMessage.parse(Data((base + "}}").utf8)) else { Issue.record("no state"); return }
        #expect(a.follow == .off) // missing on older servers
        guard case .state(let b)? = ServerMessage.parse(Data((base + #","follow":"hand"}}"#).utf8)) else { Issue.record("no state"); return }
        #expect(b.follow == .hand)
        guard case .state(let c)? = ServerMessage.parse(Data((base + #","follow":"dance"}}"#).utf8)) else { Issue.record("no state"); return }
        #expect(c.follow == .off)
        #expect(ClientMessage.followSet(.head).json() == #"{"mode":"head","type":"follow.set"}"#)
    }

    @Test func followStatusWording() {
        let head = HeadPose(pos: Vec3(2, 1.6, 0.3), forward: Vec3(0, 0, 1))
        var s = RoomState()
        #expect(RoomMath.followStatus(s) == "Following: off")
        s.follow = .head
        #expect(RoomMath.followStatus(s) == "Following: you — no headset pose, cursor is waiting")
        s.headset = HeadsetState(connected: true, head: head, hands: Hands(left: HandState(indexTip: Vec3(1, 1, 1)), right: .untracked))
        #expect(RoomMath.followStatus(s) == "Following: 0.60 m in front of you")
        s.follow = .hand
        // The server says which hand it follows; the client does not re-derive "right first".
        #expect(RoomMath.followStatus(s) == "Following: hand not in view — cursor is waiting")
        s.followHand = "left"
        #expect(RoomMath.followStatus(s) == "Following: your left hand")
        s.headset?.hands?.right = HandState(indexTip: Vec3(2, 1, 1))
        #expect(RoomMath.followStatus(s) == "Following: your left hand") // sticky: still the left
        s.headset?.hands?.left = .untracked
        #expect(RoomMath.followStatus(s) == "Following: your left hand is not in view — cursor is waiting")
        s.follow = .off
        #expect(RoomMath.followedHand(s) == nil)
    }

    @Test func followHandDecodes() throws {
        let base = #"{"type":"state","state":{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":0,"y":0,"z":0},"objects":[],"landmarks":[],"follow":"hand""#
        guard case .state(let a)? = ServerMessage.parse(Data((base + "}}").utf8)) else { Issue.record("no state"); return }
        #expect(a.followHand == nil)
        guard case .state(let b)? = ServerMessage.parse(Data((base + #","followHand":"right"}}"#).utf8)) else { Issue.record("no state"); return }
        #expect(b.followHand == "right")
        guard case .state(let c)? = ServerMessage.parse(Data((base + #","followHand":"tail"}}"#).utf8)) else { Issue.record("no state"); return }
        #expect(c.followHand == nil)
        guard case .state(let d)? = ServerMessage.parse(Data((base + #","followHand":null,"headset":{"connected":true,"count":2}}}"#).utf8)) else { Issue.record("no state"); return }
        #expect(d.followHand == nil)
        #expect(d.headset?.count == 2)
    }

    @Test func chessMoveShape() throws {
        let msg = ClientMessage.chessMove(from: ChessSquare(file: 1, rank: 2), to: ChessSquare(file: 4, rank: 2))
        #expect(msg.json() == #"{"from":{"file":1,"rank":2},"to":{"file":4,"rank":2},"type":"chess.move"}"#)
    }
}

@Suite struct HandTests {
    // A right hand lying flat, fingers along -z, wrist at origin.
    func hand(indexExtended: Bool, othersCurled: Bool) -> HandJoints {
        func finger(_ x: Float, extended: Bool) -> FingerJoints {
            let k = SIMD3<Float>(x, 0, -0.09)
            return FingerJoints(knuckle: k, tip: extended ? k + SIMD3(0, 0, -0.08) : SIMD3(x, -0.03, -0.06))
        }
        return HandJoints(wrist: .zero, thumbTip: SIMD3(-0.05, 0, -0.06),
                          index: finger(-0.02, extended: indexExtended), middle: finger(0, extended: !othersCurled),
                          ring: finger(0.02, extended: !othersCurled), little: finger(0.04, extended: !othersCurled),
                          middleMetacarpal: SIMD3(0, 0, -0.05))
    }

    @Test func pointingGesture() {
        #expect(HandHeuristics.isPointingGesture(hand(indexExtended: true, othersCurled: true)))
        #expect(!HandHeuristics.isPointingGesture(hand(indexExtended: true, othersCurled: false)))
        #expect(!HandHeuristics.isPointingGesture(hand(indexExtended: false, othersCurled: true)))
    }

    @Test func poseTargetMirrorsSim() {
        // Default room, user at the front centre; hand at chest height pointing straight ahead.
        let frame = RoomFrame.defaultFrame()
        var h = hand(indexExtended: true, othersCurled: true)
        let lift = SIMD3<Float>(0, 1.2, -0.2)
        h.wrist += lift; h.index.knuckle += lift; h.index.tip += lift
        h.middle.knuckle += lift; h.middle.tip += lift; h.ring.knuckle += lift; h.ring.tip += lift
        h.little.knuckle += lift; h.little.tip += lift; h.thumbTip += lift; h.middleMetacarpal += lift
        let s = PoseBuilder.hand(frame: frame, room: .default, joints: h)
        #expect(s.pointing)
        #expect(s.target.map { near($0.z, 4, 1e-3) } == true)
        #expect(s.palm != nil)
        #expect(PoseBuilder.hand(frame: frame, room: .default, joints: nil) == .untracked)
    }

    @Test func pinchIsEdgeTriggered() {
        var p = PinchDetector()
        let a = SIMD3<Float>(0, 0, 0)
        var events: [Bool] = []
        for d: Float in [0.05, 0.01, 0.005, 0.025, 0.05, 0.01] {
            events.append(p.update(thumbTip: a, indexTip: SIMD3(d, 0, 0)))
        }
        // starts at 0.01, held through 0.025 (hysteresis), released at 0.05, starts again.
        #expect(events == [false, true, false, false, false, true])
    }

    @Test func headPose() {
        let frame = RoomFrame.defaultFrame()
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4<Float>(0, 1.6, 0, 1)
        let h = PoseBuilder.head(frame: frame, deviceTransform: m)
        #expect(near(h.pos, Vec3(2, 1.6, 0)))
        #expect(near(h.forward, Vec3(0, 0, 1)))
    }
}
