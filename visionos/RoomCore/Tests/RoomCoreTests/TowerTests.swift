import Foundation
import simd
import Testing
@testable import RoomCore

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-6) -> Bool { abs(a - b) < eps }
private func near(_ a: Vec3, _ b: Vec3, _ eps: Double = 1e-6) -> Bool {
    near(a.x, b.x, eps) && near(a.y, b.y, eps) && near(a.z, b.z, eps)
}
private func rotate(_ q: Quat, _ v: Vec3) -> Vec3 {
    Vec3(simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w).act(v.simd))
}
/// Same axis up to sign (blocks are symmetric end to end).
private func sameAxis(_ a: Vec3, _ b: Vec3) -> Bool { near(abs(simd_dot(a.simd, b.simd)), 1, 1e-6) }

/// A full ideal tower of `levels` levels.
private func idealTower(levels: Int, base: TowerBase = TowerBase(x: 2, y: 0.7, z: 1)) -> TowerState {
    var blocks: [TowerBlock] = []
    for k in 0..<levels {
        for s in 0..<3 {
            let p = Tower.blockPose(level: k, slot: s, base: base)
            blocks.append(TowerBlock(id: "tb-\(k)-\(s)", level: k, slot: s, x: p.position.x, y: p.position.y, z: p.position.z, q: p.rotation))
        }
    }
    return TowerState(base: base, blocks: blocks)
}

@Suite struct TowerProtocolTests {
    static let sample = """
    {"type":"state","state":{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":2,"y":1.25,"z":1},
     "objects":[],"landmarks":[],"chess":null,
     "placements":[{"kind":"tower"}],
     "tower":{"base":{"x":2,"y":0.7,"z":1.2,"yaw":0.3},"size":{"l":0.15,"w":0.05,"h":0.03},
       "blocks":[
         {"id":"tb-0-0","level":0,"slot":0,"x":2,"y":0.715,"z":1.15,"q":{"x":0,"y":0.149,"z":0,"w":0.989}},
         {"id":"tb-0-1","level":0,"slot":1,"x":2,"y":0.715,"z":1.2,"q":{"x":0,"y":0.149,"z":0,"w":0.989}},
         {"id":"broken","level":0},
         {"id":"tb-1-2","level":3,"slot":1,"x":2,"y":0.8,"z":1.2,"q":{"x":0,"y":0,"z":0,"w":1}},
         {"id":"tb-0-2","level":0,"slot":2,"takenBy":"human","x":2.2,"y":0.695,"z":1.2,"q":{"x":0,"y":0,"z":0,"w":1}}
       ],
       "turn":"ai","status":"playing","phase":"moving","active":"tb-1-2","moves":3,
       "lastMove":{"by":"human","id":"tb-0-2","from":{"level":0,"slot":2},"put":"down"},
       "aside":{"x":2.22,"y":0.68,"z":1.2,"yaw":0.3,"onFloor":false},"endReason":null}}}
    """

    @Test func decodesTower() throws {
        guard case .state(let s)? = ServerMessage.parse(Data(Self.sample.utf8)) else { Issue.record("no state"); return }
        let t = try #require(s.tower)
        #expect(t.base == TowerBase(x: 2, y: 0.7, z: 1.2, yaw: 0.3))
        #expect(t.size == .default)
        #expect(t.blocks.map(\.id) == ["tb-0-0", "tb-0-1", "tb-1-2", "tb-0-2"]) // the broken one is dropped
        #expect(t.blocks[3].takenBy == .human && !t.blocks[3].inTower && t.blocks[0].inTower)
        #expect(t.aside == TowerAside(x: 2.22, y: 0.68, z: 1.2, yaw: 0.3, onFloor: false))
        #expect(t.endReason == nil)
        #expect(t.takenCounts == (human: 1, ai: 0))
        #expect(t.blocks[2].place == TowerPlace(level: 3, slot: 1))
        #expect(t.blocks[0].q.y == 0.149)
        #expect(t.turn == .ai)
        #expect(t.status == .playing)
        #expect(t.phase == .moving)
        #expect(t.active == "tb-1-2")
        #expect(t.moves == 3)
        #expect(t.lastMove == TowerMove(by: .human, id: "tb-0-2", from: TowerPlace(level: 0, slot: 2), put: .down))
        #expect(s.placements == [.tower])
    }

    @Test func missingNullOrMalformedTowerIsNil() {
        let base = #"{"type":"state","state":{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":0,"y":0,"z":0},"objects":[],"landmarks":[]"#
        for tail in ["}}", #","tower":null}}"#, #","tower":{"blocks":[]}}}"#, #","tower":7}}"#] {
            guard case .state(let s)? = ServerMessage.parse(Data((base + tail).utf8)) else { Issue.record("no state for \(tail)"); continue }
            #expect(s.tower == nil)
        }
    }

    @Test func unknownEnumValuesDoNotBreakTheState() throws {
        let json = """
        {"type":"state","state":{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":0,"y":0,"z":0},"objects":[],"landmarks":[],
         "tower":{"base":{"x":1,"y":0,"z":1},"blocks":[],"turn":"cat","status":"draw","phase":"wobbling","active":null,"lastMove":{"by":"x"}}}}
        """
        guard case .state(let s)? = ServerMessage.parse(Data(json.utf8)) else { Issue.record("no state"); return }
        let t = try #require(s.tower)
        #expect(t.base.yaw == 0)
        #expect(t.turn == .ai)
        #expect(t.status == .playing)
        #expect(t.phase == .settling)
        #expect(t.lastMove == nil)
        #expect(t.moves == 0)
        #expect(t.aside == nil && t.endReason == nil)
        #expect(!t.isHumansTurnToMove)
    }

    @Test func encodesMessages() {
        #expect(ClientMessage.towerStart(x: 2, y: 0.7, z: 1).json() == #"{"type":"tower.start","x":2,"y":0.7,"z":1}"#)
        #expect(ClientMessage.towerStart(x: 2, y: 0.7, z: 1, yaw: 0.5, levels: 9).json()
                == #"{"levels":9,"type":"tower.start","x":2,"y":0.7,"yaw":0.5,"z":1}"#)
        #expect(ClientMessage.towerPull(id: "tb-3-1").json() == #"{"id":"tb-3-1","type":"tower.pull"}"#)
        #expect(ClientMessage.towerGrab(id: "tb-3-1").json() == #"{"id":"tb-3-1","type":"tower.grab"}"#)
        #expect(ClientMessage.towerDrag(dx: 0.01, dy: 0, dz: -0.2).json() == #"{"dx":0.01,"dy":0,"dz":-0.2,"type":"tower.drag"}"#)
        #expect(ClientMessage.towerRelease.json() == #"{"type":"tower.release"}"#)
        #expect(ClientMessage.towerReset.json() == #"{"type":"tower.reset"}"#)
        #expect(ClientMessage.towerEnd.json() == #"{"type":"tower.end"}"#)
    }
}

@Suite struct TowerGeometryTests {
    @Test func blockCentres() {
        let base = TowerBase(x: 2, y: 0.7, z: 1, yaw: 0)
        #expect(near(Tower.blockPose(level: 0, slot: 0, base: base).position, Vec3(2, 0.715, 0.95)))
        #expect(near(Tower.blockPose(level: 0, slot: 2, base: base).position, Vec3(2, 0.715, 1.05)))
        #expect(near(Tower.blockPose(level: 1, slot: 0, base: base).position, Vec3(1.95, 0.745, 1)))
        #expect(near(Tower.blockPose(level: 11, slot: 1, base: base).position, Vec3(2, 0.7 + 11.5 * 0.03, 1)))
    }

    @Test func yawFollowsTheChessBoardConvention() {
        let base = TowerBase(x: 1, y: 0, z: 1, yaw: .pi / 2)
        // local +x → room −z, local +z → room +x
        #expect(near(base.localToRoom(Vec3(1, 0, 0)), Vec3(1, 0, 0)))
        #expect(near(base.localToRoom(Vec3(0, 0, 1)), Vec3(2, 0, 1)))
        let chess = ChessBoardPose(x: 1, y: 0, z: 1, yaw: .pi / 2).localToRoom(lx: 0.3, lz: -0.2)
        let tower = base.localToRoom(Vec3(0.3, 0, -0.2))
        #expect(near(chess, tower))
        for p in [Vec3(0.3, 0.2, -0.1), Vec3(-1, 0, 2)] { #expect(near(base.roomToLocal(base.localToRoom(p)), p)) }
    }

    @Test func rotationPutsTheLongAxisAlongTheLevel() {
        for yaw in [0.0, 0.4, -1.2, 2.9] {
            let base = TowerBase(x: 2, y: 0.5, z: 2, yaw: yaw)
            let alongX = Vec3(cos(yaw), 0, -sin(yaw)) // tower-local x in the room
            let alongZ = Vec3(sin(yaw), 0, cos(yaw))  // tower-local z in the room
            for k in 0..<4 {
                let p = Tower.blockPose(level: k, slot: 0, base: base)
                let long = rotate(p.rotation, Vec3(1, 0, 0))
                #expect(sameAxis(long, k % 2 == 0 ? alongX : alongZ))
                // Slots sit across the long axis.
                let s0 = Tower.blockPose(level: k, slot: 0, base: base).position
                let s2 = Tower.blockPose(level: k, slot: 2, base: base).position
                let across = Vec3((s2.simd - s0.simd) / 0.1)
                #expect(sameAxis(across, k % 2 == 0 ? alongZ : alongX))
                #expect(near(rotate(p.rotation, Vec3(0, 1, 0)), Vec3(0, 1, 0)))
            }
        }
    }

    @Test func plateAndLetters() {
        #expect(near(Tower.plateSize(), Vec3(0.21, 0.02, 0.21)))
        #expect(near(Tower.plateCenter(TowerBase(x: 1, y: 0.7, z: 2)), Vec3(1, 0.69, 2)))
        #expect([0, 1, 2, 3].map(Tower.slotLetter) == ["A", "B", "C", "?"])
        #expect(Tower.placeName(level: 0, slot: 1) == "1B")
        #expect(Tower.variation(for: "tb-1-2") == Tower.variation(for: "tb-1-2"))
        #expect((0..<1).contains(Tower.variation(for: "tb-0-0")))
    }

    @Test func startPoseIsInFrontOfTheHead() {
        let head = HeadPose(pos: Vec3(2, 1.6, 0.5), forward: Vec3(0, -0.3, 1))
        let s = Tower.startPose(head: head, room: .default)
        #expect(near(s.position, Vec3(2, 0.85, 1.05)))
        #expect(near(s.yaw, 0))
        let side = Tower.startPose(head: HeadPose(pos: Vec3(2, 1.6, 2), forward: Vec3(1, 0, 0)), room: .default)
        #expect(near(side.yaw, .pi / 2))
        #expect(near(Tower.startPose(head: nil, room: .default).position, Vec3(2, 0.75, 0.8)))
    }
}

@Suite struct TowerRulesTests {
    @Test func anyBlockBelowTheTopLevel() {
        let t = idealTower(levels: 4)
        #expect(t.topLevel == 3)
        #expect(t.removableIDs.count == 9) // levels 0...2
        #expect(!t.isRemovable("tb-3-0"))
        #expect(t.isRemovable("tb-2-1"))
        #expect(t.isRemovable("tb-0-0"))
    }

    @Test func takenBlocksAndALevelsLastBlockAreNotRemovable() {
        var t = idealTower(levels: 4)
        func take(_ id: String, _ by: TowerPlayer) {
            if let i = t.blocks.firstIndex(where: { $0.id == id }) { t.blocks[i].takenBy = by }
        }
        take("tb-1-1", .human)
        #expect(!t.isRemovable("tb-1-1"))
        #expect(t.isRemovable("tb-1-0"))
        take("tb-1-0", .ai)
        #expect(!t.isRemovable("tb-1-2")) // the last one on its level
        #expect(t.removableIDs.count == 6)
        #expect(t.takenCounts == (human: 1, ai: 1))
        // The top level stays the top: taken blocks do not count.
        take("tb-3-0", .ai)
        #expect(t.topLevel == 3)
        #expect(t.blocks(onLevel: 1).map(\.id) == ["tb-1-2"])
    }

    @Test func activeIsNeverRemovable() {
        var t = idealTower(levels: 5)
        t.active = "tb-1-1"
        #expect(!t.isRemovable("tb-1-1"))
        #expect(t.removableIDs.count == 11)
        #expect(TowerState(base: TowerBase(x: 0, y: 0, z: 0)).removableIDs.isEmpty)
    }

    @Test func statusTexts() {
        var t = idealTower(levels: 12)
        #expect(t.statusText == "Your turn — pinch a block and pull it out\nYou 0 · AI 0")
        #expect(t.neutralStatusText == "Tower: human to move, 12 levels, 0 moves done, taken: human 0 · AI 0")
        #expect(t.isHumansTurnToMove && !t.isAIsTurnToMove)
        t.phase = .held; t.active = "tb-4-0"
        #expect(t.statusLine == "Pull it out and put it down beside the tower")
        #expect(t.neutralStatusText == "Tower: human is holding block 5A, 12 levels, 0 moves done, taken: human 0 · AI 0")
        t.phase = .moving
        #expect(t.statusLine == "Setting your block aside…")
        t.phase = .settling
        #expect(t.statusLine == "Waiting for the tower to settle…")
        t.blocks[t.blocks.firstIndex { $0.id == "tb-4-0" }!].takenBy = .human
        t.turn = .ai; t.phase = .idle; t.active = nil; t.moves = 1
        #expect(t.statusText == "AI's turn\nYou 1 · AI 0")
        #expect(t.neutralStatusText == "Tower: AI to move, 12 levels, 1 move done, taken: human 1 · AI 0")
        #expect(t.isAIsTurnToMove)
        t.phase = .moving; t.active = "tb-2-1"
        #expect(t.statusLine == "AI is taking a block out…")
        #expect(t.neutralStatusText == "Tower: setting block 3B aside for the AI, 12 levels, 1 move done, taken: human 1 · AI 0")
        t.status = .humanWins; t.endReason = .fell
        #expect(t.statusLine == "Tower fell — you win!")
        #expect(t.neutralStatusText == "Tower: fell — the human wins, taken: human 1 · AI 0")
        t.status = .aiWins
        #expect(t.statusLine == "Tower fell — the AI wins")
        t.endReason = .noMoves
        #expect(t.statusLine == "No block left for you to take — the AI wins")
        #expect(t.neutralStatusText == "Tower: no block left for the human to take — the AI wins, taken: human 1 · AI 0")
        t.status = .humanWins
        #expect(t.statusLine == "The AI has no block left to take — you win!")
        let none: TowerState? = nil
        #expect(none.neutralStatusText == "Tower: none")
    }
}
