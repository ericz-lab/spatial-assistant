import { describe, expect, test } from "bun:test";
import { DEFAULT_CELL, normalizeYaw, roomToLocal, roomToSquare, squareToRoom, type ChessBoard, type Square } from "./chessboard";
import {
  allLegalMoves,
  applyMove,
  fromIccs,
  initialPieces,
  isInCheck,
  legalMoves,
  legalTargets,
  newGame,
  toIccs,
  undoMove,
  type ChessState,
  type Piece,
  type PieceType,
  type Side,
} from "./xiangqi";

const board: ChessBoard = { x: 2, y: 0.75, z: 1.2, yaw: 0, cell: DEFAULT_CELL };
const sq = (file: number, rank: number): Square => ({ file, rank });
const names = (s: Square[]) => s.map((q) => `${q.file},${q.rank}`).sort();

let pid = 0;
const P = (side: Side, type: PieceType, file: number, rank: number): Piece => ({ id: `t${++pid}`, side, type, file, rank });
/** Minimal legal-looking position: both kings tucked away on different files. */
const kings = () => [P("red", "K", 3, 0), P("black", "K", 5, 9)];
const game = (pieces: Piece[], turn: Side = "red"): ChessState => ({ ...newGame(board), pieces, turn });

describe("board coordinates", () => {
  test("yaw 0: rank 0 is the low-z side, file 0 is the low-x side", () => {
    const a = squareToRoom(board, sq(0, 0));
    expect(a.x).toBeCloseTo(2 - 4 * DEFAULT_CELL);
    expect(a.z).toBeCloseTo(1.2 - 4.5 * DEFAULT_CELL);
    expect(a.y).toBe(0.75);
    const b = squareToRoom(board, sq(8, 9));
    expect(b.x).toBeCloseTo(2 + 4 * DEFAULT_CELL);
    expect(b.z).toBeCloseTo(1.2 + 4.5 * DEFAULT_CELL);
  });

  test("yaw 90°: local +z turns toward +x", () => {
    const b = { ...board, yaw: Math.PI / 2 };
    const p = squareToRoom(b, sq(4, 9)); // lx 0, lz +4.5 cells
    expect(p.x).toBeCloseTo(2 + 4.5 * DEFAULT_CELL);
    expect(p.z).toBeCloseTo(1.2);
  });

  test("room -> square inverts square -> room at any yaw, and rejects off-board points", () => {
    for (const yaw of [0, 0.7, Math.PI / 2, 3, 5.5]) {
      const b = { ...board, yaw };
      for (const s of [sq(0, 0), sq(8, 9), sq(4, 5), sq(2, 7)]) {
        const p = squareToRoom(b, s);
        expect(roomToSquare(b, { ...p, x: p.x + 0.01 })).toEqual(s);
        const l = roomToLocal(b, p);
        expect(l.lx).toBeCloseTo((s.file - 4) * DEFAULT_CELL);
        expect(l.lz).toBeCloseTo((s.rank - 4.5) * DEFAULT_CELL);
      }
      expect(roomToSquare(b, { x: 2 + 1, y: 0, z: 1.2 + 1 })).toBeNull();
    }
  });

  test("normalizeYaw wraps into [0, 2π)", () => {
    expect(normalizeYaw(-Math.PI / 2)).toBeCloseTo((3 * Math.PI) / 2);
    expect(normalizeYaw(5 * Math.PI)).toBeCloseTo(Math.PI);
    expect(normalizeYaw(2 * Math.PI)).toBe(0);
  });
});

describe("setup and notation", () => {
  test("32 pieces with stable ids", () => {
    const ps = initialPieces();
    expect(ps).toHaveLength(32);
    expect(ps.find((p) => p.id === "red-R-0")).toMatchObject({ file: 0, rank: 0 });
    expect(ps.find((p) => p.id === "red-R-1")).toMatchObject({ file: 8, rank: 0 });
    expect(ps.find((p) => p.id === "black-K-0")).toMatchObject({ file: 4, rank: 9 });
    expect(ps.find((p) => p.id === "black-C-1")).toMatchObject({ file: 7, rank: 7 });
    expect(ps.find((p) => p.id === "black-P-4")).toMatchObject({ file: 8, rank: 6 });
    expect(new Set(ps.map((p) => p.id)).size).toBe(32);
  });

  test("Red has 44 legal moves at the start, and so does Black", () => {
    expect(allLegalMoves(initialPieces(), "red")).toHaveLength(44);
    expect(allLegalMoves(initialPieces(), "black")).toHaveLength(44);
  });

  test("ICCS round trip", () => {
    expect(toIccs({ from: sq(7, 2), to: sq(4, 2) })).toBe("h2e2");
    expect(fromIccs("h2e2")).toEqual({ from: sq(7, 2), to: sq(4, 2) });
    expect(fromIccs("j2e2")).toBeNull();
  });
});

describe("piece rules", () => {
  test("king stays in the palace and moves one step orthogonally", () => {
    const t = names(legalTargets([P("red", "K", 3, 0), P("black", "K", 5, 9)], sq(3, 0)));
    expect(t).toEqual(["3,1", "4,0"]);
  });

  test("advisor moves diagonally inside the palace only", () => {
    const ps = [...kings(), P("red", "A", 4, 1)];
    expect(names(legalTargets(ps, sq(4, 1)))).toEqual(["3,2", "5,0", "5,2"]); // 3,0 holds the king
    const ps2 = [...kings(), P("red", "A", 5, 2)];
    expect(names(legalTargets(ps2, sq(5, 2)))).toEqual(["4,1"]);
  });

  test("elephant: blocked eye, and cannot cross the river", () => {
    const ps = [...kings(), P("red", "B", 2, 4)];
    expect(names(legalTargets(ps, sq(2, 4)))).toEqual(["0,2", "4,2"]); // 0,6 and 4,6 are over the river
    const blocked = [...kings(), P("red", "B", 2, 0), P("red", "P", 3, 1)];
    expect(names(legalTargets(blocked, sq(2, 0)))).toEqual(["0,2"]);
    const black = [...kings(), P("black", "B", 2, 5)];
    expect(names(legalTargets(black, sq(2, 5)))).toEqual(["0,7", "4,7"]);
  });

  test("horse: eight targets in the open, leg blocking removes two", () => {
    const ps = [...kings(), P("red", "N", 4, 4)];
    expect(legalTargets(ps, sq(4, 4))).toHaveLength(8);
    const legged = [...kings(), P("red", "N", 4, 4), P("black", "P", 4, 5)];
    const t = names(legalTargets(legged, sq(4, 4)));
    expect(t).toHaveLength(6);
    expect(t).not.toContain("3,6");
    expect(t).not.toContain("5,6");
  });

  test("chariot slides and captures the first enemy", () => {
    const ps = [...kings(), P("red", "R", 0, 4), P("black", "P", 0, 6), P("red", "P", 2, 4)];
    const t = names(legalTargets(ps, sq(0, 4)));
    expect(t).toContain("0,6");
    expect(t).not.toContain("0,7");
    expect(t).toContain("1,4");
    expect(t).not.toContain("2,4");
    expect(t).toContain("0,0");
  });

  test("cannon moves like a chariot but captures over exactly one screen", () => {
    const ps = [...kings(), P("red", "C", 1, 2), P("black", "P", 1, 5), P("black", "N", 1, 7), P("black", "R", 1, 8)];
    const t = names(legalTargets(ps, sq(1, 2)));
    expect(t).toContain("1,3");
    expect(t).toContain("1,4");
    expect(t).not.toContain("1,5"); // cannot capture without a screen
    expect(t).not.toContain("1,6"); // cannot move past a screen without capturing
    expect(t).toContain("1,7"); // captures over the pawn
    expect(t).not.toContain("1,8"); // two screens
  });

  test("pawn: forward only before the river, sideways too after it, never backward", () => {
    const before = [...kings(), P("red", "P", 2, 3)];
    expect(names(legalTargets(before, sq(2, 3)))).toEqual(["2,4"]);
    const after = [...kings(), P("red", "P", 2, 5)];
    expect(names(legalTargets(after, sq(2, 5)))).toEqual(["1,5", "2,6", "3,5"]);
    const black = [...kings(), P("black", "P", 6, 4)];
    expect(names(legalTargets(black, sq(6, 4)))).toEqual(["5,4", "6,3", "7,4"]);
    const last = [...kings(), P("red", "P", 0, 9)];
    expect(names(legalTargets(last, sq(0, 9)))).toEqual(["1,9"]);
  });
});

describe("check", () => {
  test("flying general: kings may not face each other on an open file", () => {
    const ps = [P("red", "K", 4, 0), P("black", "K", 4, 9), P("red", "R", 4, 4)];
    // The chariot screens the kings; it may slide along the file but not leave it.
    const t = names(legalTargets(ps, sq(4, 4)));
    expect(t).toContain("4,5");
    expect(t).not.toContain("3,4");
    // A king may not step onto the other king's file when it is open.
    const ps2 = [P("red", "K", 3, 0), P("black", "K", 4, 9)];
    expect(names(legalTargets(ps2, sq(3, 0)))).toEqual(["3,1"]);
    expect(isInCheck([P("red", "K", 4, 0), P("black", "K", 4, 9)], "red")).toBe(true);
  });

  test("cannot leave the king in check; inCheck is reported", () => {
    let c = game([...kings(), P("red", "R", 0, 5), P("black", "A", 4, 8)]);
    const r = applyMove(c, sq(0, 5), sq(5, 5)); // chariot checks along file 5
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    c = r.chess;
    expect(c.turn).toBe("black");
    expect(c.inCheck).toBe(true);
    // A move that ignores the check is refused.
    const bad = applyMove(c, sq(4, 8), sq(3, 7));
    expect(bad).toEqual({ ok: false, reason: "Illegal move: your king would be in check", code: "king_in_check" });
    // Blocking the check works.
    expect(applyMove(c, sq(4, 8), sq(5, 7)).ok).toBe(true);
  });

  test("checkmate ends the game for the side with no moves", () => {
    const ps = [P("red", "K", 3, 0), P("black", "K", 4, 9), P("red", "R", 0, 8), P("red", "R", 8, 7)];
    const r = applyMove(game(ps), sq(8, 7), sq(8, 9));
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    expect(r.chess.inCheck).toBe(true);
    expect(r.chess.status).toBe("red_wins");
    expect(applyMove(r.chess, sq(4, 9), sq(4, 8))).toEqual({ ok: false, reason: "Game over", code: "game_over" });
  });

  test("stalemate is also a loss for the side to move", () => {
    // Black king in the corner of its palace, boxed in but not in check.
    const ps = [P("red", "K", 4, 0), P("black", "K", 3, 9), P("red", "R", 0, 7)];
    const r = applyMove(game(ps), sq(0, 7), sq(0, 8));
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    // 3,8 is covered by the chariot; 4,9 would face the red king on an open file.
    expect(r.chess.inCheck).toBe(false);
    expect(r.chess.status).toBe("red_wins");
  });
});

describe("game flow", () => {
  test("turn, wrong side, lastMove, moves, undo", () => {
    let c = newGame(board);
    expect(applyMove(c, sq(7, 7), sq(4, 7))).toEqual({ ok: false, reason: "Not your turn: it is Red to move", code: "not_your_turn" });
    expect(applyMove(c, sq(4, 4), sq(4, 5))).toEqual({ ok: false, reason: "No piece at e4", code: "no_piece" });
    const bad = applyMove(c, sq(1, 0), sq(1, 2));
    expect(bad.ok).toBe(false);
    const r = applyMove(c, sq(7, 2), sq(4, 2));
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    c = r.chess;
    expect(c.turn).toBe("black");
    expect(c.moves).toEqual(["h2e2"]);
    expect(c.lastMove).toEqual({ from: sq(7, 2), to: sq(4, 2) });
    expect(legalMoves(c, sq(4, 2))).toEqual([]); // not Red's turn any more
    expect(legalMoves(c, sq(7, 9)).length).toBeGreaterThan(0);
    // Cannon captures a horse: pieces shrink by one.
    const r2 = applyMove(c, sq(7, 9), sq(6, 7));
    if (!r2.ok) throw new Error(r2.reason);
    const r3 = applyMove(r2.chess, sq(1, 2), sq(1, 9)); // red cannon takes the horse over the black cannon
    if (!r3.ok) throw new Error(r3.reason);
    expect(r3.chess.pieces).toHaveLength(31);
    expect(r3.chess.pieces.find((p) => p.id === "black-N-0")).toBeUndefined();
    const u = undoMove(r3.chess)!;
    expect(u.pieces).toHaveLength(32);
    expect(u.turn).toBe("red");
    expect(u.moves).toEqual(["h2e2", "h9g7"]);
    expect(u.lastMove).toEqual({ from: sq(7, 9), to: sq(6, 7) });
    expect(undoMove(newGame(board))).toBeNull();
  });
});
