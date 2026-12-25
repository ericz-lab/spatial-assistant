import Foundation
import Testing
@testable import RoomCore

private func tower(levels: Int, removing: [(Int, Int)] = [], active: String? = nil) -> TowerState {
    let base = TowerBase(x: 2, y: 0.7, z: 1)
    var blocks: [TowerBlock] = []
    for k in 0..<levels {
        for s in 0..<3 where !removing.contains(where: { $0 == (k, s) }) {
            let p = Tower.blockPose(level: k, slot: s, base: base)
            blocks.append(TowerBlock(id: "tb-\(k)-\(s)", level: k, slot: s, x: p.position.x, y: p.position.y, z: p.position.z, q: p.rotation))
        }
    }
    return TowerState(base: base, blocks: blocks, turn: .ai, active: active)
}

@Suite struct TowerConsoleTests {
    @Test func occupancyMapTopFirst() {
        let t = tower(levels: 4, removing: [(1, 1), (3, 2)])
        #expect(t.occupancyMap == "L4 AB- · L3 ABC · L2 A-C · L1 ABC")
        let moving = tower(levels: 3, active: "tb-0-1")
        #expect(moving.occupancyMap == "L3 ABC · L2 ABC · L1 A*C")
    }

    @Test func removableSummary() {
        // Every level below the top one.
        #expect(tower(levels: 4).removableSummary == "Can take: 9 blocks on L1–L3 (not the top level, not a level's last block)")
        // A level with one block left gives nothing.
        #expect(tower(levels: 3, removing: [(0, 0), (0, 1)]).removableSummary
                == "Can take: 3 blocks on L2 (not the top level, not a level's last block)")
        #expect(tower(levels: 1).removableSummary == "Can take: nothing")
    }

    @Test func pullChoicesOrderedAndAnnotated() {
        let t = tower(levels: 3, removing: [(0, 1)])
        let titles = t.pullChoices.map(\.title)
        #expect(titles == [
            "Level 2 · A (side) — leaves -BC",
            "Level 2 · B (middle) — leaves A-C",
            "Level 2 · C (side) — leaves AB-",
            "Level 1 · A (side) — leaves --C (risky)",
            "Level 1 · C (side) — leaves A-- (risky)",
        ])
        #expect(t.pullChoices.first?.id == "tb-1-0")
        #expect(t.pullChoices.filter(\.risky).count == 2)
    }

    @Test func pullReasonAndLastMove() {
        var t = tower(levels: 4)
        #expect(t.aiPullUnavailableReason == nil)
        t.turn = .human
        #expect(t.aiPullUnavailableReason == "waiting for the human")
        t.turn = .ai; t.phase = .moving
        #expect(t.aiPullUnavailableReason == "a block is moving")
        t.status = .humanWins
        #expect(t.aiPullUnavailableReason == "game over")
        #expect(t.lastMoveText == "Last: none")
        t.lastMove = TowerMove(by: .human, id: "tb-1-1", from: TowerPlace(level: 1, slot: 1), put: .down)
        #expect(t.lastMoveText == "Last: human took 2B, put down beside the tower")
        t.lastMove = TowerMove(by: .ai, id: "tb-2-0", from: TowerPlace(level: 2, slot: 0), put: .pile)
        #expect(t.lastMoveText == "Last: AI took 3A, set aside on the pile")
    }

    @Test func cornersSpanTheBlock() {
        let t = tower(levels: 1)
        let b = t.blocks[1]
        let cs = Tower.blockCorners(b, size: t.size)
        let xs = cs.map(\.x), ys = cs.map(\.y)
        // Level 0 with yaw 0 runs along x: 0.15 long, 0.03 high.
        #expect(abs((xs.max()! - xs.min()!) - 0.15) < 1e-9)
        #expect(abs((ys.max()! - ys.min()!) - 0.03) < 1e-9)
        let pc = Tower.plateCorners(t.base, size: t.size)
        #expect(abs(pc.map(\.y).max()! - 0.7) < 1e-9)
    }
}
