// Block tower game geometry and rules (pure). See docs/protocol.md, "积木塔坐标" and "tower".
//
// The tower stands on a square base plate. `base` is the centre of the plate's TOP
// surface in room coordinates; `yaw` (radians about +y) turns the tower the same way
// the chess board turns (shared/chessboard.ts):
//   room.x = base.x + lx*cos(yaw) + lz*sin(yaw)
//   room.z = base.z - lx*sin(yaw) + lz*cos(yaw)
//   room.y = base.y + ly
// Level k (0 = bottom), slot s in 0..2:
//   even k: long axis along tower-local x, centre (0, (k+0.5)h, (s-1)w)
//   odd  k: long axis along tower-local z, centre ((s-1)w, (k+0.5)h, 0)
// A block's own long axis is its local x (half extents l/2, h/2, w/2). Its rotation is a
// pure yaw: `yaw` on even levels, `yaw - π/2` on odd ones (so its local x points along
// tower-local +z). The quaternion of a yaw θ is (0, sin θ/2, 0, cos θ/2), like the chess slab.
//
// Rules: a pulled block is taken OUT of the game and set aside on the surface the tower stands
// on (nothing is added on top). Any block still in the tower may be pulled except the top
// level's and the last block of a level. Whoever makes the tower fall loses; a player whose
// turn it is with nothing left to take loses too (the other one made the last good pull).

import { clamp, type Vec3 } from "./coords";
import type { Quat } from "./protocol";

export const BLOCK_L = 0.15;
export const BLOCK_W = 0.05;
export const BLOCK_H = 0.03;
/** The base plate is this much wider than the tower on each axis (l + 0.06). */
export const BASE_PLATE_MARGIN = 0.06;
export const BASE_PLATE_THICKNESS = 0.02;
export const DEFAULT_TOWER_LEVELS = 12;
export const MIN_TOWER_LEVELS = 3;
export const MAX_TOWER_LEVELS = 18;
export const SLOT_LETTERS = ["A", "B", "C"] as const;
/** While the server moves a block for the AI the console's cursor hovers this far above it (m). */
export const TOWER_CURSOR_HEIGHT = 0.08;
/** A block whose centre is this many block heights below its level's centre means the tower fell. */
export const FALL_DROP_LEVELS = 1.5;

export type TowerPlayer = "human" | "ai";
export type TowerStatus = "playing" | "human_wins" | "ai_wins";
export type TowerPhase = "idle" | "held" | "moving" | "settling";
/** Why a finished game ended: the tower fell, or the player to move had no block left to take. */
export type TowerEndReason = "fell" | "no_moves";
/** Where a taken block went: laid in the set-aside pile by the server, or put down by the human where they let go. */
export type TowerPut = "pile" | "down";

export interface TowerBase {
  x: number;
  y: number;
  z: number;
  /** Radians about +y, normalised to [0, 2π). */
  yaw: number;
}

export interface TowerSize {
  l: number;
  w: number;
  h: number;
}

export interface TowerPlace {
  level: number;
  slot: number;
}

export interface TowerBlock {
  /** "tb-<level>-<slot>" of its starting place; stable for the whole game. */
  id: string;
  /** Its place in the tower (where it started; blocks never move to another place). */
  level: number;
  slot: number;
  /** null while it is in the tower; who took it once it has been taken out and set aside. */
  takenBy: TowerPlayer | null;
  /** Centre, room metres (from the physics). */
  x: number;
  y: number;
  z: number;
  q: Quat;
}

export interface TowerMove {
  by: TowerPlayer;
  id: string;
  from: TowerPlace;
  put: TowerPut;
}

/**
 * The set-aside pile: centre of its footprint on the support surface (y = that surface) and
 * the yaw of its bottom layer. It is built like a little tower: 3 blocks per layer, layers
 * crossing (see asidePose). `onFloor` is true when the table had no room and it went to the floor.
 */
export interface TowerAside {
  x: number;
  y: number;
  z: number;
  yaw: number;
  onFloor: boolean;
}

export interface TowerState {
  base: TowerBase;
  size: TowerSize;
  blocks: TowerBlock[];
  turn: TowerPlayer;
  status: TowerStatus;
  phase: TowerPhase;
  active: string | null;
  moves: number;
  lastMove: TowerMove | null;
  aside: TowerAside;
  /** null while playing. */
  endReason: TowerEndReason | null;
}

export const DEFAULT_TOWER_SIZE: TowerSize = { l: BLOCK_L, w: BLOCK_W, h: BLOCK_H };

export function slotLetter(slot: number): string {
  return SLOT_LETTERS[slot] ?? "?";
}

/** "3B" style name for people: level counted from 1, slot letter. */
export function placeName(p: TowerPlace): string {
  return `${p.level + 1}${slotLetter(p.slot)}`;
}

export function blockId(level: number, slot: number): string {
  return `tb-${level}-${slot}`;
}

export function otherPlayer(p: TowerPlayer): TowerPlayer {
  return p === "human" ? "ai" : "human";
}

/** Base plate: a square slab `side` × `thickness` × `side`, top surface at base.y. */
export function basePlateSize(size: TowerSize = DEFAULT_TOWER_SIZE): { side: number; thickness: number } {
  return { side: size.l + BASE_PLATE_MARGIN, thickness: BASE_PLATE_THICKNESS };
}

export function normalizeTowerYaw(yaw: number): number {
  const t = Math.PI * 2;
  const r = ((yaw % t) + t) % t;
  return r >= t - 1e-12 ? 0 : r;
}

/** Tower-local centre of a block at level/slot. */
export function blockLocal(level: number, slot: number, size: TowerSize = DEFAULT_TOWER_SIZE): Vec3 {
  const off = (slot - 1) * size.w;
  const ly = (level + 0.5) * size.h;
  return level % 2 === 0 ? { x: 0, y: ly, z: off } : { x: off, y: ly, z: 0 };
}

export function towerLocalToRoom(base: TowerBase, l: Vec3): Vec3 {
  const c = Math.cos(base.yaw);
  const s = Math.sin(base.yaw);
  return { x: base.x + l.x * c + l.z * s, y: base.y + l.y, z: base.z - l.x * s + l.z * c };
}

export function roomToTowerLocal(base: TowerBase, p: Vec3): Vec3 {
  const c = Math.cos(base.yaw);
  const s = Math.sin(base.yaw);
  const dx = p.x - base.x;
  const dz = p.z - base.z;
  return { x: dx * c - dz * s, y: p.y - base.y, z: dx * s + dz * c };
}

export function yawQuat(yaw: number): Quat {
  return { x: 0, y: Math.sin(yaw / 2), z: 0, w: Math.cos(yaw / 2) };
}

/** Yaw (radians about +y) of a block's own frame on this level. */
export function blockYaw(base: TowerBase, level: number): number {
  return level % 2 === 0 ? base.yaw : base.yaw - Math.PI / 2;
}

/** Unit vector, room frame, along the long axis of blocks on this level (the block's local +x). */
export function longAxis(base: TowerBase, level: number): Vec3 {
  const a = blockYaw(base, level);
  return { x: Math.cos(a), y: 0, z: -Math.sin(a) };
}

/** Ideal pose of a block at level/slot, room frame. */
export function blockPose(base: TowerBase, level: number, slot: number, size: TowerSize = DEFAULT_TOWER_SIZE): Vec3 & { q: Quat } {
  return { ...towerLocalToRoom(base, blockLocal(level, slot, size)), q: yawQuat(blockYaw(base, level)) };
}

/** A fresh tower: `levels` full levels, human to move. Without `aside` the pile goes on the tower-local +x side. */
export function newTower(
  base: TowerBase,
  levels: number = DEFAULT_TOWER_LEVELS,
  size: TowerSize = DEFAULT_TOWER_SIZE,
  aside?: TowerAside,
): TowerState {
  const b = { ...base, yaw: normalizeTowerYaw(base.yaw) };
  const blocks: TowerBlock[] = [];
  for (let level = 0; level < levels; level++) {
    for (let slot = 0; slot < 3; slot++) {
      blocks.push({ id: blockId(level, slot), level, slot, takenBy: null, ...blockPose(b, level, slot, size) });
    }
  }
  return {
    aside: aside ?? asideCandidates(b, size)[0]!,
    endReason: null,
    base: b,
    size: { ...size },
    blocks,
    turn: "human",
    status: "playing",
    phase: "idle",
    active: null,
    moves: 0,
    lastMove: null,
  };
}

/** Number of levels a tower was built with (it always has 3 blocks per starting level). */
export function towerLevels(t: TowerState): number {
  return Math.round(t.blocks.length / 3);
}

/** Whether a block is still in the tower (not taken out). */
export const inTower = (b: TowerBlock): boolean => b.takenBy === null;

/** Highest level that has a block still in the tower (−1 for none). */
export function topLevel(blocks: readonly TowerBlock[], exclude: string | null = null): number {
  let top = -1;
  for (const b of blocks) if (b.id !== exclude && inTower(b) && b.level > top) top = b.level;
  return top;
}

/** Slots of `level` that still hold a block of the tower. */
export function slotsOn(blocks: readonly TowerBlock[], level: number, exclude: string | null = null): Set<number> {
  const s = new Set<number>();
  for (const b of blocks) if (b.id !== exclude && inTower(b) && b.level === level) s.add(b.slot);
  return s;
}

/**
 * Whether a block may be taken: it is still in the tower, not the active one, not on the top
 * level (that keeps the tower's height and its weight on every pull), and not the last block
 * of its level (taking that one only drops the whole top part one level).
 */
export function isRemovable(t: TowerState, id: string): boolean {
  if (id === t.active) return false;
  const b = t.blocks.find((x) => x.id === id);
  if (!b || !inTower(b)) return false;
  return b.level < topLevel(t.blocks) && slotsOn(t.blocks, b.level).size >= 2;
}

export function removableIds(t: TowerState): string[] {
  return t.blocks.filter((b) => isRemovable(t, b.id)).map((b) => b.id);
}

/** Blocks each player has taken out so far. */
export function takenCounts(t: TowerState): Record<TowerPlayer, number> {
  const c = { human: 0, ai: 0 };
  for (const b of t.blocks) if (b.takenBy) c[b.takenBy] += 1;
  return c;
}

/**
 * The state after `by` finished taking block `id` out (it is marked as taken): one more move,
 * lastMove, the other player's turn, back to idle; if the other player then has nothing to
 * take, the game ends and `by` wins ("no_moves").
 */
export function finishMove(t: TowerState, by: TowerPlayer, id: string, put: TowerPut): TowerState {
  const b = t.blocks.find((x) => x.id === id);
  const blocks = t.blocks.map((x) => (x.id === id ? { ...x, takenBy: by } : x));
  const next: TowerState = {
    ...t,
    blocks,
    phase: "idle",
    active: null,
    moves: t.moves + 1,
    lastMove: { by, id, from: { level: b?.level ?? 0, slot: b?.slot ?? 0 }, put },
    turn: otherPlayer(by),
  };
  if (next.status === "playing" && removableIds(next).length === 0) {
    return { ...next, status: by === "human" ? "human_wins" : "ai_wins", endReason: "no_moves" };
  }
  return next;
}

/** Centre height (room y) of a level. */
export function levelCenterY(base: TowerBase, level: number, size: TowerSize = DEFAULT_TOWER_SIZE): number {
  return base.y + (level + 0.5) * size.h;
}

/** True when a block's centre has dropped more than FALL_DROP_LEVELS·h below its level's centre. */
export function blockHasFallen(t: TowerState, b: TowerBlock): boolean {
  return b.y < levelCenterY(t.base, b.level, t.size) - FALL_DROP_LEVELS * t.size.h;
}

/**
 * Whether a block lying in its level's orientation with its centre at `p` (room) has its
 * XZ footprint overlapping the l × l tower column. `margin` shrinks the test slightly so
 * touching edges do not count.
 */
export function footprintOverlapsColumn(t: TowerState, level: number, p: Vec3, margin = 1e-4): boolean {
  const c = roomToTowerLocal(t.base, p);
  const { l, w } = t.size;
  const hx = level % 2 === 0 ? l / 2 : w / 2;
  const hz = level % 2 === 0 ? w / 2 : l / 2;
  return Math.abs(c.x) < l / 2 + hx - margin && Math.abs(c.z) < l / 2 + hz - margin;
}

/** Room y of the top surface of the highest block still in the tower (centre + h/2), ignoring `exclude`; base.y with none. */
export function towerTopY(t: TowerState, exclude: string | null = null): number {
  let top = t.base.y;
  for (const b of t.blocks) if (b.id !== exclude && inTower(b)) top = Math.max(top, b.y + t.size.h / 2);
  return top;
}

/** A block at `p` counts as clear of the tower: no XZ overlap with the column, or entirely above the top. */
export function isClearOfTower(t: TowerState, level: number, p: Vec3, exclude: string | null): boolean {
  if (!footprintOverlapsColumn(t, level, p)) return true;
  return p.y - t.size.h / 2 > towerTopY(t, exclude);
}

/** Whether a block lying in its level's orientation at `p` is over the set-aside pile's square (grown by `margin`), at any height. */
export function isOverAside(t: TowerState, level: number, p: Vec3, margin = ASIDE_GAP / 2): boolean {
  const c = roomToTowerLocal({ x: t.aside.x, y: t.aside.y, z: t.aside.z, yaw: t.aside.yaw }, p);
  // The pile turns with the tower (same yaw on its bottom layer), so the level's axes are the pile's too.
  const { l, w } = t.size;
  const along = normalizeTowerYaw(t.aside.yaw - t.base.yaw) < 1e-9;
  const hx = (level % 2 === 0) === along ? l / 2 : w / 2;
  const hz = (level % 2 === 0) === along ? w / 2 : l / 2;
  return Math.abs(c.x) < l / 2 + hx + margin && Math.abs(c.z) < l / 2 + hz + margin;
}

/**
 * What happens to a block the human lets go of at `p` (lying in its level's orientation):
 * "pile" – it is over the column but entirely above the tower top, or clear of the column and
 *          over the set-aside pile: the server lays it neatly on the pile;
 * "down" – it is clear of the column, or its centre is already out of the column (it would tip
 *          off the edge): it is taken and drops where it is;
 * "back" – its centre is still over the column below the top: it stays where it is and the pull is not done.
 */
export function releaseOutcome(t: TowerState, level: number, p: Vec3, exclude: string | null): "down" | "pile" | "back" {
  if (!footprintOverlapsColumn(t, level, p)) return isOverAside(t, level, p) ? "pile" : "down";
  if (p.y - t.size.h / 2 > towerTopY(t, exclude)) return "pile";
  const c = roomToTowerLocal(t.base, p);
  const half = t.size.l / 2;
  return Math.abs(c.x) <= half && Math.abs(c.z) <= half ? "back" : "down";
}

// ---------- The set-aside pile ----------

/** Gap between the base plate's edge and the pile (m). */
export const ASIDE_GAP = 0.04;
/** The pile's footprint is kept this far inside the table top or the room (m). */
export const ASIDE_EDGE_MARGIN = 0.01;
/** Height reserved above the pile's support when checking for other things (m). */
export const ASIDE_CLEAR_HEIGHT = 0.3;
/** The k-th block put on the pile is let go this far above where it rests. */
export const ASIDE_DROP_GAP = 0.002;

/** Distance from the tower's centre to the pile's centre. */
export function asideDistance(size: TowerSize = DEFAULT_TOWER_SIZE): number {
  return basePlateSize(size).side / 2 + ASIDE_GAP + size.l / 2;
}

/** Pile spots beside the plate at height y (default: the plate's own support), in order of preference: tower-local +x, −x, +z, −z. */
export function asideCandidates(base: TowerBase, size: TowerSize = DEFAULT_TOWER_SIZE, y: number = base.y - BASE_PLATE_THICKNESS): TowerAside[] {
  const d = asideDistance(size);
  return [
    { x: d, z: 0 },
    { x: -d, z: 0 },
    { x: 0, z: d },
    { x: 0, z: -d },
  ].map((l) => ({ ...towerLocalToRoom(base, { x: l.x, y: 0, z: l.z }), y, yaw: base.yaw, onFloor: false }));
}

/** Ideal pose of the k-th block laid on the pile (k = 0 first): 3 per layer, layers crossing, like the tower. */
export function asidePose(aside: TowerAside, k: number, size: TowerSize = DEFAULT_TOWER_SIZE): Vec3 & { q: Quat } {
  const layer = Math.floor(k / 3);
  return blockPose({ x: aside.x, y: aside.y, z: aside.z, yaw: aside.yaw }, layer, k % 3, size);
}

/** An axis-aligned box in the room that the pile must stay out of. */
export interface AsideObstacle {
  minX: number;
  maxX: number;
  minY: number;
  maxY: number;
  minZ: number;
  maxZ: number;
}

/** The surroundings for choosing the pile's spot (built by the server from the room state). */
export interface AsideSurroundings {
  room: { width: number; depth: number };
  /** The top of the table / seat the tower stands on (axis-aligned), or null on the floor. */
  support: { minX: number; maxX: number; minZ: number; maxZ: number; top: number } | null;
  /** Other things: landmarks, the chess board, trees. The support itself may be listed (it ends at its top). */
  obstacles: AsideObstacle[];
}

/** The 4 XZ corners of a pile at `a` (an l × l square turned by its yaw). */
export function asideCorners(a: { x: number; z: number; yaw: number }, size: TowerSize = DEFAULT_TOWER_SIZE): Array<{ x: number; z: number }> {
  const h = size.l / 2;
  const base = { x: a.x, y: 0, z: a.z, yaw: a.yaw };
  return [
    [-h, -h],
    [h, -h],
    [h, h],
    [-h, h],
  ].map(([lx, lz]) => {
    const p = towerLocalToRoom(base, { x: lx!, y: 0, z: lz! });
    return { x: p.x, z: p.z };
  });
}

function asideFits(a: TowerAside, size: TowerSize, env: AsideSurroundings, within: { minX: number; maxX: number; minZ: number; maxZ: number }): boolean {
  const cs = asideCorners(a, size);
  const m = ASIDE_EDGE_MARGIN;
  if (!cs.every((c) => c.x >= within.minX + m && c.x <= within.maxX - m && c.z >= within.minZ + m && c.z <= within.maxZ - m)) return false;
  const minX = Math.min(...cs.map((c) => c.x));
  const maxX = Math.max(...cs.map((c) => c.x));
  const minZ = Math.min(...cs.map((c) => c.z));
  const maxZ = Math.max(...cs.map((c) => c.z));
  const y0 = a.y + 1e-3;
  const y1 = a.y + ASIDE_CLEAR_HEIGHT;
  return !env.obstacles.some((o) => o.maxX > minX && o.minX < maxX && o.maxZ > minZ && o.minZ < maxZ && o.maxY > y0 && o.minY < y1);
}

/**
 * Where the set-aside pile goes: the first spot beside the plate (asideCandidates) that lies
 * on the tower's own support (the table top, or the room floor) and is clear of the obstacles;
 * if the table has no such spot, the floor just outside the table edge nearest the tower
 * (`onFloor`); if nothing fits at all, the first spot beside the plate anyway.
 */
export function chooseAside(base: TowerBase, size: TowerSize, env: AsideSurroundings): TowerAside {
  const room = { minX: 0, maxX: env.room.width, minZ: 0, maxZ: env.room.depth };
  const sup = env.support;
  // Off a table the pile lies on the floor (even under a plate that was put in mid-air).
  const cands = asideCandidates(base, size, sup ? sup.top : 0);
  const area = sup ? { minX: Math.max(0, sup.minX), maxX: Math.min(env.room.width, sup.maxX), minZ: Math.max(0, sup.minZ), maxZ: Math.min(env.room.depth, sup.maxZ) } : room;
  for (const c of cands) if (asideFits(c, size, env, area)) return c;
  if (sup) {
    // The floor beside the table: each edge's point nearest the tower, pushed out past the pile's half-diagonal.
    const out = (size.l / 2) * Math.SQRT2 + ASIDE_GAP;
    const spots = [
      { x: sup.minX - out, z: clamp(base.z, sup.minZ, sup.maxZ), d: base.x - sup.minX },
      { x: sup.maxX + out, z: clamp(base.z, sup.minZ, sup.maxZ), d: sup.maxX - base.x },
      { x: clamp(base.x, sup.minX, sup.maxX), z: sup.minZ - out, d: base.z - sup.minZ },
      { x: clamp(base.x, sup.minX, sup.maxX), z: sup.maxZ + out, d: sup.maxZ - base.z },
    ].sort((a, b) => a.d - b.d);
    for (const s of spots) {
      const a: TowerAside = { x: s.x, y: 0, z: s.z, yaw: base.yaw, onFloor: true };
      if (asideFits(a, size, env, room)) return a;
    }
  }
  return cands[0]!;
}
