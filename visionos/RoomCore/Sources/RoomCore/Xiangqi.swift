// Xiangqi board geometry.
//
// Intersection (file, rank) in board-local metres: lx = (file - 4) * cell,
// lz = (rank - 4.5) * cell, on the board top (y = board.y). Board-local -> room:
//   room.x = board.x + lx * cos(yaw) + lz * sin(yaw)
//   room.z = board.z - lx * sin(yaw) + lz * cos(yaw)
// Rank 0 is Red's back rank (the user's side); +lz points from Red towards Black.

import Foundation
import simd

public enum Xiangqi {
    public static let files = 9
    public static let ranks = 10

    public static func glyph(type: String, side: ChessSide) -> String {
        let red: [String: String] = ["K": "帥", "A": "仕", "B": "相", "N": "傌", "R": "俥", "C": "炮", "P": "兵"]
        let black: [String: String] = ["K": "將", "A": "士", "B": "象", "N": "馬", "R": "車", "C": "砲", "P": "卒"]
        return (side == .red ? red : black)[type.uppercased()] ?? "?"
    }
}

public extension ChessBoardPose {
    /// Board-local (lx, lz) of an intersection.
    static func local(file: Int, rank: Int, cell: Double) -> SIMD2<Double> {
        SIMD2(Double(file - 4) * cell, (Double(rank) - 4.5) * cell)
    }

    func localToRoom(lx: Double, lz: Double, height: Double = 0) -> Vec3 {
        let c = cos(yaw), s = sin(yaw)
        return Vec3(x + lx * c + lz * s, y + height, z - lx * s + lz * c)
    }

    /// Inverse of `localToRoom` (ignores height): returns (lx, lz).
    func roomToLocal(_ p: Vec3) -> SIMD2<Double> {
        let dx = p.x - x, dz = p.z - z
        let c = cos(yaw), s = sin(yaw)
        return SIMD2(dx * c - dz * s, dx * s + dz * c)
    }

    func intersectionToRoom(file: Int, rank: Int) -> Vec3 {
        let l = Self.local(file: file, rank: rank, cell: cell)
        return localToRoom(lx: l.x, lz: l.y)
    }

    /// Nearest intersection to a board-local point, or nil when it is more than
    /// `slack` cells outside the grid.
    func nearestIntersection(lx: Double, lz: Double, slack: Double = 0.75) -> ChessSquare? {
        let f = lx / cell + 4
        let r = lz / cell + 4.5
        guard f >= -slack, f <= 8 + slack, r >= -slack, r <= 9 + slack else { return nil }
        return ChessSquare(file: min(max(Int(f.rounded()), 0), 8), rank: min(max(Int(r.rounded()), 0), 9))
    }

    func nearestIntersection(room p: Vec3, slack: Double = 0.75) -> ChessSquare? {
        let l = roomToLocal(p)
        return nearestIntersection(lx: l.x, lz: l.y, slack: slack)
    }

    /// Yaw that makes the board's +lz (Red -> Black) point away from `viewer`, so Red faces them.
    static func yawFacingAway(from viewer: Vec3, boardAt p: Vec3) -> Double? {
        let dx = p.x - viewer.x, dz = p.z - viewer.z
        guard dx * dx + dz * dz > 1e-4 else { return nil }
        return atan2(dx, dz)
    }

    /// The next multiple of 90° strictly above `yaw`, normalised into [0, 2π). A yaw already
    /// within 0.01 rad (about 0.5°) of a multiple advances a full quarter turn, so the first
    /// press squares a board left at any angle and later presses turn it 90°.
    static func nextQuarterTurn(after yaw: Double) -> Double {
        let quarter = Double.pi / 2
        let steps = (yaw / quarter + 0.01 / quarter).rounded(.down) + 1
        let r = (steps * quarter).truncatingRemainder(dividingBy: 2 * .pi)
        let n = r < 0 ? r + 2 * .pi : r
        return n >= 2 * .pi - 1e-9 ? 0 : n
    }

    /// RealityKit rotation of the board entity inside the room-local (right-handed) frame:
    /// a room yaw about +y is a rotation of -yaw in the flipped frame.
    var localRotation: simd_quatf { simd_quatf(angle: Float(-yaw), axis: SIMD3<Float>(0, 1, 0)) }

    /// Position of a board-local point in the board entity's own RealityKit space (x, y, -lz).
    static func entityPosition(lx: Double, lz: Double, height: Double) -> SIMD3<Float> {
        SIMD3<Float>(Float(lx), Float(height), Float(-lz))
    }

    static func boardLocal(fromEntityPosition p: SIMD3<Float>) -> SIMD2<Double> {
        SIMD2(Double(p.x), Double(-p.z))
    }
}
