// Text the Mac console shows for the block tower, so the AI (which reads screenshots) can choose
// a move: the occupancy map, which blocks can be taken, the last move, the "Pull Block" menu
// entries and why pulling is not possible right now. Plus box corners for drawing.
// Pure functions of a `TowerState`; tested in TowerConsoleTests.

import Foundation
import simd

/// One entry of the console's "Pull Block" submenu.
public struct TowerPullChoice: Hashable, Sendable {
    public var id: String
    public var level: Int
    public var slot: Int
    /// e.g. "Level 5 · B (middle) — leaves A-C"
    public var title: String
    /// The level would be left with only one side block or nothing.
    public var risky: Bool
}

public extension Tower {
    /// "B (middle)" / "A (side)" / "C (side)".
    static func slotDescription(_ slot: Int) -> String {
        slotLetter(slot) + (slot == 1 ? " (middle)" : " (side)")
    }

    /// Three characters for the occupied slots of one level, '-' for empty: "ABC", "A-C", "-B-".
    static func pattern(slots: Set<Int>) -> String {
        (0..<3).map { slots.contains($0) ? slotLetter($0) : "-" }.joined()
    }

    /// A pattern that cannot hold the levels above: one side block alone, or nothing.
    static func isRiskyPattern(_ slots: Set<Int>) -> Bool {
        slots.isEmpty || slots == [0] || slots == [2]
    }

    /// The 8 corners of a block in room coords (long side along its own local x).
    static func blockCorners(_ b: TowerBlock, size: TowerBlockSize) -> [Vec3] {
        boxCorners(center: b.position, rotation: b.q, half: SIMD3(size.l / 2, size.h / 2, size.w / 2))
    }

    /// The 8 corners of the base plate in room coords.
    static func plateCorners(_ base: TowerBase, size: TowerBlockSize) -> [Vec3] {
        let p = plateSize(size)
        let yaw = base.yaw
        return boxCorners(center: plateCenter(base), rotation: Quat(x: 0, y: sin(yaw / 2), z: 0, w: cos(yaw / 2)),
                          half: SIMD3(p.x / 2, p.y / 2, p.z / 2))
    }

    static func boxCorners(center c: Vec3, rotation q: Quat, half h: SIMD3<Double>) -> [Vec3] {
        let r = simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w)
        var out: [Vec3] = []
        for sx in [-1.0, 1] {
            for sy in [-1.0, 1] {
                for sz in [-1.0, 1] {
                    let w = r.act(SIMD3(sx * h.x, sy * h.y, sz * h.z))
                    out.append(Vec3(c.x + w.x, c.y + w.y, c.z + w.z))
                }
            }
        }
        return out
    }
}

public extension TowerState {
    /// Occupied slots of `level`.
    func slots(onLevel level: Int) -> Set<Int> { Set(blocks(onLevel: level).map(\.slot)) }

    /// Occupancy, top level first, levels counted from 1: "L12 ABC · L11 A-C · … · L1 ABC".
    /// The block that is being held or moved is shown as '*' in its (old) place.
    var occupancyMap: String {
        guard let top = topLevel else { return "(no blocks)" }
        let act = active.flatMap(block)
        return stride(from: top, through: 0, by: -1).map { k in
            var p = Array(Tower.pattern(slots: slots(onLevel: k)))
            if let a = act, a.level == k, (0..<3).contains(a.slot) { p[a.slot] = "*" }
            return "L\(k + 1) \(String(p))"
        }.joined(separator: " · ")
    }

    /// "Can take: 28 blocks on L1–L11 (not the top level, not a level's last block)" / "Can take: nothing".
    var removableSummary: String {
        let ids = removableIDs
        let levels = blocks.filter { ids.contains($0.id) }.map(\.level)
        guard let lo = levels.min(), let hi = levels.max() else { return "Can take: nothing" }
        let range = lo == hi ? "L\(lo + 1)" : "L\(lo + 1)–L\(hi + 1)"
        let note = active != nil ? " except the moving one" : ""
        return "Can take: \(ids.count) block\(ids.count == 1 ? "" : "s") on \(range)\(note) (not the top level, not a level's last block)"
    }

    /// "Last: human took 5B, set aside on the pile" / "Last: human took 5B, put down beside the tower" / "Last: none".
    var lastMoveText: String {
        guard let m = lastMove else { return "Last: none" }
        return "Last: \(m.by == .human ? "human" : "AI") took \(Tower.placeName(level: m.from.level, slot: m.from.slot)), "
            + (m.put == .down ? "put down beside the tower" : "set aside on the pile")
    }

    /// Blocks the AI may pull, top level first, then A, B, C.
    var pullChoices: [TowerPullChoice] {
        let ids = removableIDs
        return blocks.filter { ids.contains($0.id) }
            .sorted { ($0.level, -$0.slot) > ($1.level, -$1.slot) }
            .map { b in
                var left = slots(onLevel: b.level)
                left.remove(b.slot)
                let risky = Tower.isRiskyPattern(left)
                let title = "Level \(b.level + 1) · \(Tower.slotDescription(b.slot)) — leaves \(Tower.pattern(slots: left))"
                    + (risky ? " (risky)" : "")
                return TowerPullChoice(id: b.id, level: b.level, slot: b.slot, title: title, risky: risky)
            }
    }

    /// Why the AI cannot pull now ("waiting for the human", …); nil when it can.
    var aiPullUnavailableReason: String? {
        switch status {
        case .humanWins, .aiWins: return "game over"
        case .playing: break
        }
        switch phase {
        case .held: return "the human is holding a block"
        case .moving: return "a block is moving"
        case .settling: return "the tower is settling"
        case .idle: break
        }
        if turn == .human { return "waiting for the human" }
        return removableIDs.isEmpty ? "no block can be taken" : nil
    }
}
