// Xiangqi rules: a Swift port of shared/xiangqi.ts (legal targets, check,
// ICCS notation), for highlighting legal destinations in the clients. The
// server stays the referee: clients send chess.move and show its `error`.
//
// Board frame: file 0..8 from Red's left, rank 0..9 from Red's back rank.
// Red moves "up" (+rank), Black "down" (-rank).

import Foundation

public extension ChessSide {
    var other: ChessSide { self == .red ? .black : .red }
    var name: String { self == .red ? "Red" : "Black" }
}

public enum XiangqiRules {
    public static let fileLetters = Array("abcdefghi")

    public static let pieceNames: [String: String] = [
        "K": "King", "A": "Advisor", "B": "Elephant", "N": "Horse", "R": "Chariot", "C": "Cannon", "P": "Pawn",
    ]

    public static func onBoard(_ file: Int, _ rank: Int) -> Bool {
        file >= 0 && file < Xiangqi.files && rank >= 0 && rank < Xiangqi.ranks
    }

    // MARK: notation

    public static func squareName(_ sq: ChessSquare) -> String {
        guard onBoard(sq.file, sq.rank) else { return "?" }
        return "\(fileLetters[sq.file])\(sq.rank)"
    }

    public static func iccs(_ m: ChessMove) -> String { squareName(m.from) + squareName(m.to) }

    public static func parseIccs(_ s: String) -> ChessMove? {
        let c = Array(s)
        guard c.count == 4,
              let f1 = fileLetters.firstIndex(of: c[0]), let r1 = c[1].wholeNumberValue,
              let f2 = fileLetters.firstIndex(of: c[2]), let r2 = c[3].wholeNumberValue
        else { return nil }
        return ChessMove(from: ChessSquare(file: f1, rank: r1), to: ChessSquare(file: f2, rank: r2))
    }

    // MARK: board lookup

    struct Grid {
        var cells: [ChessPiece?]
        init(_ pieces: [ChessPiece]) {
            cells = Array(repeating: nil, count: Xiangqi.files * Xiangqi.ranks)
            for p in pieces where XiangqiRules.onBoard(p.file, p.rank) { cells[p.file + p.rank * Xiangqi.files] = p }
        }
        func at(_ f: Int, _ r: Int) -> ChessPiece? {
            XiangqiRules.onBoard(f, r) ? cells[f + r * Xiangqi.files] : nil
        }
    }

    static func inPalace(_ side: ChessSide, _ f: Int, _ r: Int) -> Bool {
        guard f >= 3, f <= 5 else { return false }
        return side == .red ? (0...2).contains(r) : (7...9).contains(r)
    }

    static func ownHalf(_ side: ChessSide, _ r: Int) -> Bool { side == .red ? r <= 4 : r >= 5 }

    static let ortho = [(1, 0), (-1, 0), (0, 1), (0, -1)]
    static let diag = [(1, 1), (1, -1), (-1, 1), (-1, -1)]

    /// Targets by movement rules only, ignoring check and the flying-general rule.
    static func pseudoTargets(_ g: Grid, _ p: ChessPiece) -> [ChessSquare] {
        var out: [ChessSquare] = []
        func tryAdd(_ f: Int, _ r: Int) {
            guard onBoard(f, r) else { return }
            if let q = g.at(f, r), q.side == p.side { return }
            out.append(ChessSquare(file: f, rank: r))
        }
        let f = p.file, r = p.rank, side = p.side
        switch p.type.uppercased() {
        case "K":
            for (df, dr) in ortho where inPalace(side, f + df, r + dr) { tryAdd(f + df, r + dr) }
        case "A":
            for (df, dr) in diag where inPalace(side, f + df, r + dr) { tryAdd(f + df, r + dr) }
        case "B":
            for (df, dr) in diag {
                let tf = f + 2 * df, tr = r + 2 * dr
                guard onBoard(tf, tr), ownHalf(side, tr), g.at(f + df, r + dr) == nil else { continue }
                tryAdd(tf, tr)
            }
        case "N":
            for (df, dr) in ortho {
                guard onBoard(f + df, r + dr), g.at(f + df, r + dr) == nil else { continue }
                if df == 0 {
                    tryAdd(f + 1, r + 2 * dr); tryAdd(f - 1, r + 2 * dr)
                } else {
                    tryAdd(f + 2 * df, r + 1); tryAdd(f + 2 * df, r - 1)
                }
            }
        case "R":
            for (df, dr) in ortho {
                var tf = f + df, tr = r + dr
                while onBoard(tf, tr) {
                    if let q = g.at(tf, tr) {
                        if q.side != side { out.append(ChessSquare(file: tf, rank: tr)) }
                        break
                    }
                    out.append(ChessSquare(file: tf, rank: tr))
                    tf += df; tr += dr
                }
            }
        case "C":
            for (df, dr) in ortho {
                var screened = false
                var tf = f + df, tr = r + dr
                while onBoard(tf, tr) {
                    let q = g.at(tf, tr)
                    if !screened {
                        if q == nil { out.append(ChessSquare(file: tf, rank: tr)) } else { screened = true }
                    } else if let q {
                        if q.side != side { out.append(ChessSquare(file: tf, rank: tr)) }
                        break
                    }
                    tf += df; tr += dr
                }
            }
        case "P":
            let fwd = side == .red ? 1 : -1
            tryAdd(f, r + fwd)
            if !ownHalf(side, r) { tryAdd(f + 1, r); tryAdd(f - 1, r) }
        default:
            break
        }
        return out
    }

    /// True if `side`'s king is attacked, missing, or faces the other king on an open file.
    public static func isInCheck(_ pieces: [ChessPiece], _ side: ChessSide) -> Bool {
        guard let king = pieces.first(where: { $0.type == "K" && $0.side == side }) else { return true }
        let g = Grid(pieces)
        if let enemy = pieces.first(where: { $0.type == "K" && $0.side == side.other }), enemy.file == king.file {
            let lo = min(king.rank, enemy.rank), hi = max(king.rank, enemy.rank)
            let blocked = (lo + 1..<max(lo + 1, hi)).contains { g.at(king.file, $0) != nil }
            if !blocked { return true }
        }
        for p in pieces where p.side != side && p.type != "K" {
            if pseudoTargets(g, p).contains(where: { $0.file == king.file && $0.rank == king.rank }) { return true }
        }
        return false
    }

    static func movePieces(_ pieces: [ChessPiece], _ from: ChessSquare, _ to: ChessSquare) -> [ChessPiece] {
        var out: [ChessPiece] = []
        for var p in pieces {
            if p.file == to.file && p.rank == to.rank { continue }
            if p.file == from.file && p.rank == from.rank { p.file = to.file; p.rank = to.rank }
            out.append(p)
        }
        return out
    }

    /// Legal destinations of the piece on `from` (any side), ignoring whose turn it is.
    public static func legalTargets(_ pieces: [ChessPiece], from: ChessSquare) -> [ChessSquare] {
        let g = Grid(pieces)
        guard let p = g.at(from.file, from.rank) else { return [] }
        return pseudoTargets(g, p).filter { !isInCheck(movePieces(pieces, from, $0), p.side) }
    }

    /// Legal destinations for highlighting: empty when there is no piece, it is not
    /// that side's turn, or the game is over.
    public static func legalMoves(_ chess: ChessState, from: ChessSquare) -> [ChessSquare] {
        guard chess.status == "playing",
              let p = chess.pieces.first(where: { $0.file == from.file && $0.rank == from.rank }),
              p.side == chess.turn
        else { return [] }
        return legalTargets(chess.pieces, from: from)
    }

    public static func allLegalMoves(_ pieces: [ChessPiece], side: ChessSide) -> [ChessMove] {
        var out: [ChessMove] = []
        for p in pieces where p.side == side {
            for to in legalTargets(pieces, from: p.square) { out.append(ChessMove(from: p.square, to: to)) }
        }
        return out
    }

    /// The starting position with the server's ids (`<side>-<type>-<n>`, numbered by file).
    public static func initialPieces() -> [ChessPiece] {
        let back = ["R", "N", "B", "A", "K", "A", "B", "N", "R"]
        var out: [ChessPiece] = []
        for side in [ChessSide.red, .black] {
            var counts: [String: Int] = [:]
            func put(_ t: String, _ f: Int, _ redRank: Int) {
                let n = counts[t, default: 0]
                counts[t] = n + 1
                out.append(ChessPiece(id: "\(side.rawValue)-\(t)-\(n)", type: t, side: side, file: f,
                                      rank: side == .red ? redRank : 9 - redRank))
            }
            for (f, t) in back.enumerated() { put(t, f, 0) }
            put("C", 1, 2); put("C", 7, 2)
            for f in [0, 2, 4, 6, 8] { put("P", f, 3) }
        }
        return out
    }

    /// "Red to move", "Black to move · Check", "Red wins", ...
    public static func statusText(_ chess: ChessState) -> String {
        switch chess.status {
        case "red_wins": return chess.inCheck ? "Checkmate · Red wins" : "Red wins"
        case "black_wins": return chess.inCheck ? "Checkmate · Black wins" : "Black wins"
        case "draw": return "Draw"
        default: return "\(chess.turn.name) to move" + (chess.inCheck ? " · Check" : "")
        }
    }
}

public extension ChessState {
    func piece(at sq: ChessSquare) -> ChessPiece? { pieces.first { $0.file == sq.file && $0.rank == sq.rank } }
}
