// Xiangqi board placement in the room (see docs/protocol.md, "象棋棋盘坐标").
//
// Intersections are (file, rank): file 0..8 from Red's left, rank 0..9 from Red's
// back rank. Board-local metres, origin at the board centre on its top surface:
//   lx = (file - 4) * cell,  lz = (rank - 4.5) * cell
// Local -> room, yaw in radians about +y:
//   room.x = board.x + lx*cos(yaw) + lz*sin(yaw)
//   room.z = board.z - lx*sin(yaw) + lz*cos(yaw)
//   room.y = board.y
// So at yaw 0 Red sits on the low-z side looking toward +z.

import type { Vec3 } from "./coords";

export const FILES = 9;
export const RANKS = 10;
export const DEFAULT_CELL = 0.045;
/** The board slab: 10 cells wide (x), 11 cells deep (z), this thick, top surface at board.y. */
export const BOARD_THICKNESS = 0.02;

export interface ChessBoard {
  x: number;
  y: number;
  z: number;
  /** Radians about +y, normalised to [0, 2π). */
  yaw: number;
  /** Spacing between adjacent intersections, metres. */
  cell: number;
}

export interface Square {
  file: number;
  rank: number;
}

export function onBoard(file: number, rank: number): boolean {
  return Number.isInteger(file) && Number.isInteger(rank) && file >= 0 && file < FILES && rank >= 0 && rank < RANKS;
}

/** Wrap an angle into [0, 2π). */
export function normalizeYaw(yaw: number): number {
  const t = Math.PI * 2;
  const r = ((yaw % t) + t) % t;
  return r >= t - 1e-12 ? 0 : r;
}

/** Slab size in metres: width along local x, depth along local z. */
export function boardSlabSize(cell: number): { width: number; depth: number; thickness: number } {
  return { width: 10 * cell, depth: 11 * cell, thickness: BOARD_THICKNESS };
}

/** Board-local metres of an intersection. */
export function squareToLocal(sq: Square, cell: number): { lx: number; lz: number } {
  return { lx: (sq.file - 4) * cell, lz: (sq.rank - 4.5) * cell };
}

/** Board-local (lx, lz) to room coordinates, on the board's top surface. */
export function localToRoom(board: ChessBoard, lx: number, lz: number): Vec3 {
  const c = Math.cos(board.yaw);
  const s = Math.sin(board.yaw);
  return { x: board.x + lx * c + lz * s, y: board.y, z: board.z - lx * s + lz * c };
}

/** Room point to board-local (lx, lz); the inverse of localToRoom (y is ignored). */
export function roomToLocal(board: ChessBoard, p: Vec3): { lx: number; lz: number } {
  const c = Math.cos(board.yaw);
  const s = Math.sin(board.yaw);
  const dx = p.x - board.x;
  const dz = p.z - board.z;
  return { lx: dx * c - dz * s, lz: dx * s + dz * c };
}

/** Room coordinates of an intersection, on the board's top surface. */
export function squareToRoom(board: ChessBoard, sq: Square): Vec3 {
  const { lx, lz } = squareToLocal(sq, board.cell);
  return localToRoom(board, lx, lz);
}

/** Nearest intersection to a room point (y ignored), or null when it rounds off the board. */
export function roomToSquare(board: ChessBoard, p: Vec3): Square | null {
  const { lx, lz } = roomToLocal(board, p);
  const file = Math.round(lx / board.cell + 4) + 0; // + 0 turns -0 into 0
  const rank = Math.round(lz / board.cell + 4.5) + 0;
  return onBoard(file, rank) ? { file, rank } : null;
}
