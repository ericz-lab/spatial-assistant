// Xiangqi (Chinese chess) rules as pure functions. Used by the server to validate
// moves and by clients to highlight legal targets.
//
// Board frame (see shared/chessboard.ts): file 0..8 from Red's left, rank 0..9
// from Red's back rank. Red moves "up" (+rank), Black "down" (-rank).
// Move notation is ICCS: file letter a..i, rank digit 0..9, e.g. "h2e2".

import { FILES, RANKS, onBoard, type ChessBoard, type Square } from "./chessboard";

export type PieceType = "K" | "A" | "B" | "N" | "R" | "C" | "P";
export type Side = "red" | "black";
export type ChessStatus = "playing" | "red_wins" | "black_wins" | "draw";

export interface Piece {
  /** Stable for the whole game, e.g. "red-R-0". */
  id: string;
  type: PieceType;
  side: Side;
  file: number;
  rank: number;
}

export interface ChessMove {
  from: Square;
  to: Square;
}

export interface ChessState {
  board: ChessBoard;
  pieces: Piece[];
  turn: Side;
  status: ChessStatus;
  /** The side to move is in check. */
  inCheck: boolean;
  lastMove: ChessMove | null;
  /** ICCS move list, e.g. ["h2e2", "h9g7"]. */
  moves: string[];
}

export const PIECE_CHARS: Record<Side, Record<PieceType, string>> = {
  red: { K: "帥", A: "仕", B: "相", N: "傌", R: "俥", C: "炮", P: "兵" },
  black: { K: "將", A: "士", B: "象", N: "馬", R: "車", C: "砲", P: "卒" },
};

export const PIECE_NAMES: Record<PieceType, string> = {
  K: "King",
  A: "Advisor",
  B: "Elephant",
  N: "Horse",
  R: "Chariot",
  C: "Cannon",
  P: "Pawn",
};

export const other = (side: Side): Side => (side === "red" ? "black" : "red");
export const sideName = (side: Side) => (side === "red" ? "Red" : "Black");

// ---------- setup ----------

const BACK_RANK: PieceType[] = ["R", "N", "B", "A", "K", "A", "B", "N", "R"];

/** The starting position, ids numbered per side and type by file. */
export function initialPieces(): Piece[] {
  const out: Piece[] = [];
  for (const side of ["red", "black"] as const) {
    const counts: Partial<Record<PieceType, number>> = {};
    const put = (type: PieceType, file: number, redRank: number) => {
      const n = counts[type] ?? 0;
      counts[type] = n + 1;
      out.push({ id: `${side}-${type}-${n}`, type, side, file, rank: side === "red" ? redRank : 9 - redRank });
    };
    BACK_RANK.forEach((t, f) => put(t, f, 0));
    put("C", 1, 2);
    put("C", 7, 2);
    for (const f of [0, 2, 4, 6, 8]) put("P", f, 3);
  }
  return out;
}

export function newGame(board: ChessBoard): ChessState {
  return { board, pieces: initialPieces(), turn: "red", status: "playing", inCheck: false, lastMove: null, moves: [] };
}

// ---------- board lookup ----------

type Grid = (Piece | null)[]; // index file + rank * 9

const idx = (file: number, rank: number) => file + rank * FILES;

function makeGrid(pieces: Piece[]): Grid {
  const g: Grid = new Array(FILES * RANKS).fill(null);
  for (const p of pieces) g[idx(p.file, p.rank)] = p;
  return g;
}

const at = (g: Grid, file: number, rank: number): Piece | null => (onBoard(file, rank) ? (g[idx(file, rank)] ?? null) : null);

function inPalace(side: Side, file: number, rank: number): boolean {
  if (file < 3 || file > 5) return false;
  return side === "red" ? rank >= 0 && rank <= 2 : rank >= 7 && rank <= 9;
}

/** True when (rank) is on `side`'s own half of the river. */
const ownHalf = (side: Side, rank: number) => (side === "red" ? rank <= 4 : rank >= 5);

const ORTHO = [
  [1, 0],
  [-1, 0],
  [0, 1],
  [0, -1],
] as const;
const DIAG = [
  [1, 1],
  [1, -1],
  [-1, 1],
  [-1, -1],
] as const;

/**
 * Moves that follow the piece's movement rules, ignoring whether they leave the
 * mover's king in check or let the kings face each other.
 */
function pseudoTargets(g: Grid, p: Piece): Square[] {
  const out: Square[] = [];
  const tryAdd = (file: number, rank: number) => {
    if (!onBoard(file, rank)) return;
    const q = at(g, file, rank);
    if (q && q.side === p.side) return;
    out.push({ file, rank });
  };
  const { file: f, rank: r, side } = p;
  switch (p.type) {
    case "K":
      for (const [df, dr] of ORTHO) if (inPalace(side, f + df, r + dr)) tryAdd(f + df, r + dr);
      break;
    case "A":
      for (const [df, dr] of DIAG) if (inPalace(side, f + df, r + dr)) tryAdd(f + df, r + dr);
      break;
    case "B":
      for (const [df, dr] of DIAG) {
        const tf = f + 2 * df;
        const tr = r + 2 * dr;
        if (!onBoard(tf, tr) || !ownHalf(side, tr)) continue;
        if (at(g, f + df, r + dr)) continue; // elephant eye blocked
        tryAdd(tf, tr);
      }
      break;
    case "N":
      for (const [df, dr] of ORTHO) {
        if (!onBoard(f + df, r + dr) || at(g, f + df, r + dr)) continue; // horse leg blocked
        // Step one orthogonally, then one diagonally outward.
        if (df === 0) {
          tryAdd(f + 1, r + 2 * dr);
          tryAdd(f - 1, r + 2 * dr);
        } else {
          tryAdd(f + 2 * df, r + 1);
          tryAdd(f + 2 * df, r - 1);
        }
      }
      break;
    case "R":
      for (const [df, dr] of ORTHO) {
        for (let tf = f + df, tr = r + dr; onBoard(tf, tr); tf += df, tr += dr) {
          const q = at(g, tf, tr);
          if (!q) out.push({ file: tf, rank: tr });
          else {
            if (q.side !== side) out.push({ file: tf, rank: tr });
            break;
          }
        }
      }
      break;
    case "C":
      for (const [df, dr] of ORTHO) {
        let screened = false;
        for (let tf = f + df, tr = r + dr; onBoard(tf, tr); tf += df, tr += dr) {
          const q = at(g, tf, tr);
          if (!screened) {
            if (!q) out.push({ file: tf, rank: tr });
            else screened = true;
          } else if (q) {
            if (q.side !== side) out.push({ file: tf, rank: tr });
            break;
          }
        }
      }
      break;
    case "P": {
      const fwd = side === "red" ? 1 : -1;
      tryAdd(f, r + fwd);
      if (!ownHalf(side, r)) {
        tryAdd(f + 1, r);
        tryAdd(f - 1, r);
      }
      break;
    }
  }
  return out;
}

function findKing(pieces: Piece[], side: Side): Piece | undefined {
  return pieces.find((p) => p.type === "K" && p.side === side);
}

/** True if `side`'s king is attacked, or the two kings face each other on an open file. */
export function isInCheck(pieces: Piece[], side: Side): boolean {
  const king = findKing(pieces, side);
  if (!king) return true;
  const g = makeGrid(pieces);
  // Flying general: the kings may not see each other along a file.
  const enemyKing = findKing(pieces, other(side));
  if (enemyKing && enemyKing.file === king.file) {
    const lo = Math.min(king.rank, enemyKing.rank);
    const hi = Math.max(king.rank, enemyKing.rank);
    let blocked = false;
    for (let r = lo + 1; r < hi; r++) if (at(g, king.file, r)) blocked = true;
    if (!blocked) return true;
  }
  for (const p of pieces) {
    if (p.side === side || p.type === "K") continue;
    if (pseudoTargets(g, p).some((t) => t.file === king.file && t.rank === king.rank)) return true;
  }
  return false;
}

/** Pieces after moving whatever stands on `from` to `to` (capturing anything there). */
function movePieces(pieces: Piece[], from: Square, to: Square): Piece[] {
  const out: Piece[] = [];
  for (const p of pieces) {
    if (p.file === to.file && p.rank === to.rank) continue; // captured
    if (p.file === from.file && p.rank === from.rank) out.push({ ...p, file: to.file, rank: to.rank });
    else out.push(p);
  }
  return out;
}

/** Legal destinations for the piece on `from` in this position (any side), ignoring whose turn it is. */
export function legalTargets(pieces: Piece[], from: Square): Square[] {
  const g = makeGrid(pieces);
  const p = at(g, from.file, from.rank);
  if (!p) return [];
  return pseudoTargets(g, p).filter((to) => !isInCheck(movePieces(pieces, from, to), p.side));
}

/**
 * Legal destinations for the piece on `from`, for client highlighting.
 * Empty when there is no piece there, it is not that piece's side to move, or the game is over.
 */
export function legalMoves(chess: ChessState, from: Square): Square[] {
  if (chess.status !== "playing") return [];
  const p = chess.pieces.find((q) => q.file === from.file && q.rank === from.rank);
  if (!p || p.side !== chess.turn) return [];
  return legalTargets(chess.pieces, from);
}

/** Every legal move for `side`. */
export function allLegalMoves(pieces: Piece[], side: Side): ChessMove[] {
  const out: ChessMove[] = [];
  for (const p of pieces) {
    if (p.side !== side) continue;
    const from = { file: p.file, rank: p.rank };
    for (const to of legalTargets(pieces, from)) out.push({ from, to });
  }
  return out;
}

// ---------- notation ----------

const FILE_LETTERS = "abcdefghi";

export function toIccs(m: ChessMove): string {
  return `${FILE_LETTERS[m.from.file]}${m.from.rank}${FILE_LETTERS[m.to.file]}${m.to.rank}`;
}

export function fromIccs(s: string): ChessMove | null {
  const m = /^([a-i])([0-9])([a-i])([0-9])$/.exec(s);
  if (!m) return null;
  return {
    from: { file: FILE_LETTERS.indexOf(m[1]!), rank: Number(m[2]) },
    to: { file: FILE_LETTERS.indexOf(m[3]!), rank: Number(m[4]) },
  };
}

/** Human-readable label of a square, e.g. "e2". */
export const squareName = (sq: Square) => `${FILE_LETTERS[sq.file]}${sq.rank}`;

// ---------- applying moves ----------

/** `code` names the refusal for clients that word it in another language (shared/protocol.ts ErrorCode). */
export type MoveRefusal =
  | "game_over"
  | "off_board"
  | "no_piece"
  | "not_your_turn"
  | "illegal_move"
  | "king_in_check";
export type MoveResult = { ok: true; chess: ChessState } | { ok: false; reason: string; code: MoveRefusal };

/** Validate and apply one move. Never mutates the input. */
export function applyMove(chess: ChessState, from: Square, to: Square): MoveResult {
  if (chess.status !== "playing") return { ok: false, reason: "Game over", code: "game_over" };
  if (!onBoard(from.file, from.rank) || !onBoard(to.file, to.rank)) return { ok: false, reason: "Off the board", code: "off_board" };
  const p = chess.pieces.find((q) => q.file === from.file && q.rank === from.rank);
  if (!p) return { ok: false, reason: `No piece at ${squareName(from)}`, code: "no_piece" };
  if (p.side !== chess.turn) return { ok: false, reason: `Not your turn: it is ${sideName(chess.turn)} to move`, code: "not_your_turn" };
  const g = makeGrid(chess.pieces);
  if (!pseudoTargets(g, p).some((t) => t.file === to.file && t.rank === to.rank)) {
    return {
      ok: false,
      reason: `Illegal move: ${PIECE_NAMES[p.type]} cannot go ${squareName(from)} to ${squareName(to)}`,
      code: "illegal_move",
    };
  }
  const pieces = movePieces(chess.pieces, from, to);
  if (isInCheck(pieces, p.side)) return { ok: false, reason: "Illegal move: your king would be in check", code: "king_in_check" };

  const turn = other(p.side);
  const inCheck = isInCheck(pieces, turn);
  const stuck = allLegalMoves(pieces, turn).length === 0;
  const status: ChessStatus = stuck ? (turn === "red" ? "black_wins" : "red_wins") : "playing";
  const move = { from: { ...from }, to: { ...to } };
  return {
    ok: true,
    chess: { ...chess, pieces, turn, inCheck, status, lastMove: move, moves: [...chess.moves, toIccs(move)] },
  };
}

/** Replay an ICCS move list from the starting position. Returns null if any move fails. */
export function replay(board: ChessBoard, moves: string[]): ChessState | null {
  let c = newGame(board);
  for (const s of moves) {
    const m = fromIccs(s);
    if (!m) return null;
    const r = applyMove(c, m.from, m.to);
    if (!r.ok) return null;
    c = r.chess;
  }
  return c;
}

/** Take back the last move (by replaying all but the last). Null when there is nothing to undo. */
export function undoMove(chess: ChessState): ChessState | null {
  if (chess.moves.length === 0) return null;
  return replay(chess.board, chess.moves.slice(0, -1));
}
