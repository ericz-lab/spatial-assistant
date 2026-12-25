// Block tower geometry and rules (mirrors shared/tower.ts; contract in docs/protocol.md).
//
// Tower-local frame: origin at the centre of the base plate's TOP surface, y up. Local → room
// (same as the chess board):
//   room.x = base.x + lx·cos(yaw) + lz·sin(yaw)
//   room.y = base.y + ly
//   room.z = base.z − lx·sin(yaw) + lz·cos(yaw)
// Level k (0 = bottom), slot s ∈ {0,1,2}:
//   even k: long axis along local x, centre (0, (k+0.5)·h, (s−1)·w)
//   odd  k: long axis along local z, centre ((s−1)·w, (k+0.5)·h, 0)
// A block's own long axis is its local x; its quaternion is in the room frame like cubes' `q`.
//
// Rules: a pulled block is taken out and set aside beside the tower (nothing goes on top). Any block
// still in the tower may be taken except the top level's and a level's last one. Whoever makes the
// tower fall loses; so does a player to move with nothing left to take.
//
// Used by the headset (rendering, which blocks may be grabbed, the label) and the Mac console
// (status line, which blocks the AI may pull).

import Foundation
import simd

public enum Tower {
    /// Default block size (metres).
    public static let blockLength = 0.15
    public static let blockWidth = 0.05
    public static let blockHeight = 0.03
    /// Default and allowed number of levels for `tower.start`.
    public static let defaultLevels = 12
    public static let levelRange = 3...18
    /// The base plate: (l + margin) square, `plateThickness` thick, its top surface at base.y.
    public static let plateMargin = 0.06
    public static let plateThickness = 0.02

    /// "A" / "B" (middle) / "C" for slots 0 / 1 / 2; "?" otherwise.
    public static func slotLetter(_ slot: Int) -> String {
        switch slot {
        case 0: "A"
        case 1: "B"
        case 2: "C"
        default: "?"
        }
    }

    /// A place for people, as shared/tower.ts `placeName`: level counted from 1 at the bottom plus the
    /// slot letter, so level 0 slot 1 → "1B".
    public static func placeName(level: Int, slot: Int) -> String { "\(level + 1)\(slotLetter(slot))" }

    /// Tower-local centre of the ideal block at (level, slot).
    public static func localCenter(level: Int, slot: Int, size: TowerBlockSize = .default) -> Vec3 {
        let y = (Double(level) + 0.5) * size.h
        let off = Double(slot - 1) * size.w
        return level % 2 == 0 ? Vec3(0, y, off) : Vec3(off, y, 0)
    }

    /// Whether blocks on `level` lie with their long axis along tower-local x (even levels) or z (odd).
    public static func runsAlongLocalX(level: Int) -> Bool { level % 2 == 0 }

    /// Room-frame rotation of a block on `level`: a rotation about +y taking the block's local x
    /// (its long axis) onto the level's long axis in the room. (Blocks are symmetric, so a half turn
    /// more is the same pose; compare axes, not quaternions.)
    public static func blockRotation(level: Int, yaw: Double) -> Quat {
        // Rotating (1,0,0) by θ about +y gives (cos θ, 0, −sin θ): local x is θ = yaw,
        // local z (sin yaw, 0, cos yaw) is θ = yaw − π/2.
        let theta = runsAlongLocalX(level: level) ? yaw : yaw - .pi / 2
        return Quat(x: 0, y: sin(theta / 2), z: 0, w: cos(theta / 2))
    }

    /// Ideal room pose (centre + rotation) of the block at (level, slot) on `base`.
    public static func blockPose(level: Int, slot: Int, base: TowerBase,
                                 size: TowerBlockSize = .default) -> (position: Vec3, rotation: Quat) {
        let l = localCenter(level: level, slot: slot, size: size)
        return (base.localToRoom(l), blockRotation(level: level, yaw: base.yaw))
    }

    /// Base plate box size along tower-local (x, y, z).
    public static func plateSize(_ size: TowerBlockSize = .default) -> Vec3 {
        Vec3(size.l + plateMargin, plateThickness, size.l + plateMargin)
    }

    /// Room centre of the base plate (half its thickness below base.y).
    public static func plateCenter(_ base: TowerBase) -> Vec3 {
        Vec3(base.x, base.y - plateThickness / 2, base.z)
    }

    /// Where to start a tower for someone at `head`: ~0.55 m in front of them, its top surface about
    /// 0.75 m below their eyes (not below the floor), yawed so tower-local +z points away from them.
    /// Without a usable head pose: the middle of the room, near the front, at 0.75 m.
    public static func startPose(head: HeadPose?, room: RoomSize) -> (position: Vec3, yaw: Double) {
        var p = Vec3(room.width / 2, 0.75, min(0.8, room.depth / 2))
        var yaw = 0.0
        if let head {
            let f = head.forward
            let flat = (f.x * f.x + f.z * f.z).squareRoot()
            if flat > 0.1 {
                p = Vec3(head.pos.x + f.x / flat * 0.55, max(0, head.pos.y - 0.75), head.pos.z + f.z / flat * 0.55)
                yaw = atan2(f.x, f.z)
            }
        }
        return (RoomGeometry.clamp(p, to: room), yaw)
    }

    /// A deterministic value in [0, 1) from a block id (FNV-1a), for per-block colour variation.
    public static func variation(for id: String) -> Double {
        var h: UInt32 = 2_166_136_261
        for b in id.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        return Double(h % 10_000) / 10_000
    }
}

public extension TowerBase {
    /// Tower-local point → room.
    func localToRoom(_ l: Vec3) -> Vec3 {
        let c = cos(yaw), s = sin(yaw)
        return Vec3(x + l.x * c + l.z * s, y + l.y, z - l.x * s + l.z * c)
    }

    /// Room point → tower-local (inverse of `localToRoom`).
    func roomToLocal(_ p: Vec3) -> Vec3 {
        let dx = p.x - x, dz = p.z - z
        let c = cos(yaw), s = sin(yaw)
        return Vec3(dx * c - dz * s, p.y - y, dx * s + dz * c)
    }

    /// RealityKit rotation of the tower inside the right-handed room-local frame (a room yaw θ
    /// about +y is −θ there), as for the chess board.
    var localRotationAngle: Float { Float(-yaw) }
}

public extension TowerState {
    /// Highest level that still has a block in the tower (nil when there is none).
    var topLevel: Int? { blocks.filter(\.inTower).map(\.level).max() }

    /// Blocks still in the tower on `level`.
    func blocks(onLevel level: Int) -> [TowerBlock] { blocks.filter { $0.inTower && $0.level == level } }

    /// Ids of the blocks that may be taken out: still in the tower, below the top level, not the last
    /// block of their level, and not the active one (shared/tower.ts isRemovable).
    var removableIDs: Set<String> {
        guard let top = topLevel else { return [] }
        return Set(blocks.filter { b in
            b.inTower && b.level < top && b.id != active && blocks(onLevel: b.level).count >= 2
        }.map(\.id))
    }

    func isRemovable(_ id: String) -> Bool { removableIDs.contains(id) }

    /// Blocks the human and the AI have taken out so far.
    var takenCounts: (human: Int, ai: Int) {
        (blocks.filter { $0.takenBy == .human }.count, blocks.filter { $0.takenBy == .ai }.count)
    }

    /// Number of levels with any block (top + 1).
    var levelCount: Int { (topLevel ?? -1) + 1 }

    func block(_ id: String) -> TowerBlock? { blocks.first { $0.id == id } }

    /// The game is on and nothing is moving.
    var isWaitingForMove: Bool { status == .playing && phase == .idle }

    /// The human may grab / pull a block right now.
    var isHumansTurnToMove: Bool { isWaitingForMove && turn == .human }

    /// The AI may pull a block right now (what the console checks before `tower.pull`).
    var isAIsTurnToMove: Bool { isWaitingForMove && turn == .ai }

    /// Short English status from the human's (headset) point of view: the state line, then the counts
    /// line ("You 3 · AI 2").
    var statusText: String { statusLine + "\n" + countsText }

    /// "You 3 · AI 2": blocks each player has taken.
    var countsText: String { "You \(takenCounts.human) · AI \(takenCounts.ai)" }

    /// The first line of `statusText`.
    var statusLine: String {
        switch status {
        case .humanWins: return endReason == .noMoves ? "The AI has no block left to take — you win!" : "Tower fell — you win!"
        case .aiWins: return endReason == .noMoves ? "No block left for you to take — the AI wins" : "Tower fell — the AI wins"
        case .playing: break
        }
        switch (turn, phase) {
        case (.human, .idle): return "Your turn — pinch a block and pull it out"
        case (.human, .held): return "Pull it out and put it down beside the tower"
        case (.human, .moving): return "Setting your block aside…"
        case (.ai, .moving): return "AI is taking a block out…"
        case (_, .settling): return "Waiting for the tower to settle…"
        case (.ai, _): return "AI's turn"
        }
    }

    /// "taken: human 3 · AI 2".
    var neutralCountsText: String { "taken: human \(takenCounts.human) · AI \(takenCounts.ai)" }

    /// Neutral status line (for the console), e.g. "Tower: AI to move, 12 levels, 5 moves done, taken: human 3 · AI 2".
    var neutralStatusText: String {
        let who = turn == .human ? "human" : "AI"
        switch status {
        case .humanWins:
            return (endReason == .noMoves ? "Tower: no block left for the AI to take — the human wins" : "Tower: fell — the human wins")
                + ", \(neutralCountsText)"
        case .aiWins:
            return (endReason == .noMoves ? "Tower: no block left for the human to take — the AI wins" : "Tower: fell — the AI wins")
                + ", \(neutralCountsText)"
        case .playing: break
        }
        let what: String
        switch phase {
        case .idle: what = "\(who) to move"
        case .held: what = "\(who) is holding \(activeName)"
        case .moving: what = "setting \(activeName) aside for the \(who)"
        case .settling: what = "settling after the \(who)'s move"
        }
        return "Tower: \(what), \(levelCount) levels, \(moves) move\(moves == 1 ? "" : "s") done, \(neutralCountsText)"
    }

    private var activeName: String {
        guard let a = active, let b = block(a) else { return "a block" }
        return "block " + Tower.placeName(level: b.level, slot: b.slot)
    }
}

public extension Optional where Wrapped == TowerState {
    /// "Tower: none" when there is no tower, else the neutral status line.
    var neutralStatusText: String { self?.neutralStatusText ?? "Tower: none" }
}
