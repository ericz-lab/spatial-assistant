// Saving what was put in the room (cubes, Christmas trees, balls and balloons, dice sets, the chess game, the
// block tower, and the undo history for them) to its own file, so a server restart does not lose it. The room
// layout (size, layers, landmarks, wall decor) is in the layout file (server/persist.ts); this file changes far
// more often (the physics moves things), so it is kept apart.
//
// Not saved: the headset (pose, hands), the cursor, the bubble, follow mode, the browser panel (a page the headset
// loads; it would reopen in front of the user), the prompt language, the console count and the mesh (its own file).
//
// Everything is saved at rest: nothing is held and nothing has a scripted action. Each saved item is checked on its
// own; a bad one is dropped and the rest load. Items are refitted into the loaded room on start (as room.set does).

import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import { clampToRoom } from "../shared/coords";
import type { ChessBoard } from "../shared/chessboard";
import { replay } from "../shared/xiangqi";
import {
  BALLOON_COLORS,
  BALLOON_GASES,
  BALLOON_SHAPES,
  BALL_VARIANTS,
  MAX_DICE,
  MAX_DICE_SETS,
  MAX_PROPS,
  MIN_DICE,
  propRadius,
  type DiceSet,
  type DieState,
  type Prop,
} from "../shared/props";
import {
  MAX_ORNAMENTS,
  MAX_TREES,
  clampOrnamentT,
  isColorFor,
  isOrnamentKind,
  isTreeLights,
  normalizeAngle,
  treeName,
  type TreeOrnament,
  type TreeState,
} from "../shared/tree";
import {
  MAX_TOWER_LEVELS,
  MIN_TOWER_LEVELS,
  blockId,
  normalizeTowerYaw,
  type TowerBlock,
  type TowerMove,
  type TowerState,
} from "../shared/tower";
import {
  MAX_OBJECTS,
  type ChessState,
  type CubeObject,
  type LandmarkBox,
  type Placement,
  type Quat,
  type RoomState,
} from "../shared/protocol";

export const SCENE_VERSION = 1;
const MAX_CUBE_SIZE = 2;
const HEX_COLOR = /^#[0-9a-fA-F]{6}$/;
const MAX_PLACEMENTS = 2000;

/** The chess game as saved: where the board is and the moves (replayed by the rules on load). */
export interface SavedChess {
  board: ChessBoard;
  moves: string[];
}

export interface SavedScene {
  objects: CubeObject[];
  trees: TreeState[];
  props: Prop[];
  dice: DiceSet[];
  chess: SavedChess | null;
  tower: TowerState | null;
  placements: Placement[];
}

export const EMPTY_SCENE: SavedScene = { objects: [], trees: [], props: [], dice: [], chess: null, tower: null, placements: [] };

const isNum = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v);
const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
const isStr = (v: unknown): v is string => typeof v === "string" && v !== "" && v.length <= 200;
const oneOf = <T extends string>(list: readonly T[], v: unknown): v is T => typeof v === "string" && (list as readonly string[]).includes(v);

function vec(v: unknown): { x: number; y: number; z: number } | null {
  if (!isObj(v) || !isNum(v.x) || !isNum(v.y) || !isNum(v.z)) return null;
  return { x: v.x, y: v.y, z: v.z };
}

/** A unit quaternion (normalised); null when it is not one. */
function quat(v: unknown): Quat | null {
  if (!isObj(v) || ![v.x, v.y, v.z, v.w].every(isNum)) return null;
  const { x, y, z, w } = v as unknown as Quat;
  const n = Math.hypot(x, y, z, w);
  if (n < 1e-6) return null;
  return { x: x / n, y: y / n, z: z / n, w: w / n };
}

function pose(v: unknown): { x: number; y: number; z: number; q: Quat } | null {
  const p = vec(v);
  const q = isObj(v) ? quat(v.q) : null;
  return p && q ? { ...p, q } : null;
}

/** Each entry of `raw` (when it is an array) through `parse`, bad ones and repeated ids dropped, at most `max`. */
function each<T extends { id: string }>(raw: unknown, max: number, parse: (v: unknown) => T | null): T[] {
  const out: T[] = [];
  if (!Array.isArray(raw)) return out;
  for (const r of raw) {
    if (out.length >= max) break;
    const t = parse(r);
    if (t && !out.some((o) => o.id === t.id)) out.push(t);
  }
  return out;
}

function parseCube(v: unknown): CubeObject | null {
  if (!isObj(v) || !isStr(v.id) || v.kind !== "cube") return null;
  const p = pose(v);
  if (!p || !isNum(v.size) || v.size < 0.01 || v.size > MAX_CUBE_SIZE) return null;
  if (typeof v.color !== "string" || !HEX_COLOR.test(v.color)) return null;
  return { id: v.id, kind: "cube", x: p.x, y: p.y, z: p.z, size: v.size, color: v.color, q: p.q };
}

function parseOrnament(v: unknown): TreeOrnament | null {
  if (!isObj(v) || !isStr(v.id) || !isOrnamentKind(v.kind) || !isColorFor(v.kind, v.color)) return null;
  if (!isNum(v.angle) || !isNum(v.t)) return null;
  return { id: v.id, kind: v.kind, color: v.color, angle: normalizeAngle(v.angle), t: clampOrnamentT(v.t) } as TreeOrnament;
}

function parseTree(v: unknown): TreeState | null {
  if (!isObj(v) || !isStr(v.id) || !isStr(v.name)) return null;
  const base = vec(v.base);
  if (!base || !isNum(v.height) || v.height <= 0 || !isTreeLights(v.lights) || typeof v.star !== "boolean") return null;
  // A bad ball or light is dropped on its own; the tree keeps the rest.
  const ornaments = each(v.ornaments, MAX_ORNAMENTS, parseOrnament);
  return { id: v.id, name: v.name, base, height: v.height, lights: v.lights, star: v.star, ornaments };
}

function parseProp(v: unknown): Prop | null {
  if (!isObj(v) || !isStr(v.id) || !isStr(v.name)) return null;
  const p = pose(v);
  if (!p) return null;
  // Never held after a restart: it is free, at the pose it was saved at.
  if (v.kind === "ball" && oneOf(BALL_VARIANTS, v.variant)) {
    return { id: v.id, name: v.name, kind: "ball", variant: v.variant, ...p, radius: propRadius({ kind: "ball", variant: v.variant }) };
  }
  if (v.kind === "balloon" && oneOf(BALLOON_COLORS, v.color) && oneOf(BALLOON_SHAPES, v.shape) && oneOf(BALLOON_GASES, v.gas)) {
    return { id: v.id, name: v.name, kind: "balloon", color: v.color, shape: v.shape, gas: v.gas, ...p, radius: propRadius({ kind: "balloon" }) };
  }
  return null;
}

function parseDiceSet(v: unknown): DiceSet | null {
  if (!isObj(v) || !isStr(v.id) || !isStr(v.name) || typeof v.covered !== "boolean") return null;
  const base = pose(v.base);
  const cup = pose(v.cup);
  if (!base || !cup || !Array.isArray(v.dice) || v.dice.length < MIN_DICE || v.dice.length > MAX_DICE) return null;
  const id = v.id;
  const covered = v.covered;
  const dice: DieState[] = [];
  for (const [i, raw] of v.dice.entries()) {
    const d: DieState = { id: `${id}.d${i + 1}` };
    // Under the cup nobody may know how the dice lie: no poses (the simulation lays them on the tray).
    const p = covered ? null : pose(raw);
    if (!covered && !p) return null;
    if (p) Object.assign(d, p);
    if (p && isObj(raw) && Number.isInteger(raw.value) && (raw.value as number) >= 1 && (raw.value as number) <= 6) d.value = raw.value as number;
    dice.push(d);
  }
  const set: DiceSet = { id, name: v.name, base, cup: { id: `${id}.cup`, ...cup }, dice, covered, shaking: false, action: null };
  if (dice.every((d) => d.value !== undefined)) set.total = dice.reduce((s, d) => s + (d.value ?? 0), 0);
  return set;
}

function parseChess(v: unknown): SavedChess | null {
  if (!isObj(v) || !isObj(v.board) || !Array.isArray(v.moves) || !v.moves.every((m) => typeof m === "string")) return null;
  const b = v.board;
  if (![b.x, b.y, b.z, b.yaw, b.cell].every(isNum) || (b.cell as number) < 0.01 || (b.cell as number) > 0.2) return null;
  const board = { x: b.x as number, y: b.y as number, z: b.z as number, yaw: b.yaw as number, cell: b.cell as number };
  // The rules replay the moves, so the position, whose turn it is, check and mate all come from them.
  if (!replay(board, v.moves as string[])) return null;
  return { board, moves: [...(v.moves as string[])] };
}

const isPlayer = (v: unknown): v is "human" | "ai" => v === "human" || v === "ai";

function parseTower(v: unknown): TowerState | null {
  if (!isObj(v)) return null;
  const base = vec(v.base);
  const size = v.size;
  const aside = vec(v.aside);
  if (!base || !isObj(v.base) || !isNum(v.base.yaw) || !isObj(size) || ![size.l, size.w, size.h].every((s) => isNum(s) && s > 0)) return null;
  if (!aside || !isObj(v.aside) || !isNum(v.aside.yaw) || typeof v.aside.onFloor !== "boolean") return null;
  if (!isPlayer(v.turn) || !oneOf(["playing", "human_wins", "ai_wins"] as const, v.status) || !Number.isInteger(v.moves)) return null;
  if (!Array.isArray(v.blocks) || v.blocks.length % 3 !== 0) return null;
  const levels = v.blocks.length / 3;
  if (levels < MIN_TOWER_LEVELS || levels > MAX_TOWER_LEVELS) return null;
  const blocks: TowerBlock[] = [];
  for (const raw of v.blocks) {
    if (!isObj(raw) || !Number.isInteger(raw.level) || !Number.isInteger(raw.slot)) return null;
    const level = raw.level as number;
    const slot = raw.slot as number;
    const p = pose(raw);
    if (!p || level < 0 || level >= levels || slot < 0 || slot > 2 || raw.id !== blockId(level, slot)) return null;
    if (!(raw.takenBy === null || isPlayer(raw.takenBy))) return null;
    if (blocks.some((b) => b.id === raw.id)) return null;
    blocks.push({ id: raw.id, level, slot, takenBy: raw.takenBy, ...p });
  }
  let lastMove: TowerMove | null = null;
  const lm = v.lastMove;
  if (isObj(lm) && isPlayer(lm.by) && isStr(lm.id) && isObj(lm.from) && Number.isInteger(lm.from.level) && Number.isInteger(lm.from.slot)
    && (lm.put === "pile" || lm.put === "down")) {
    lastMove = { by: lm.by, id: lm.id, from: { level: lm.from.level as number, slot: lm.from.slot as number }, put: lm.put };
  }
  const status = v.status;
  const endReason = status === "playing" ? null : v.endReason === "no_moves" ? "no_moves" : "fell";
  return {
    base: { ...base, yaw: normalizeTowerYaw(v.base.yaw) },
    size: { l: size.l as number, w: size.w as number, h: size.h as number },
    blocks,
    turn: v.turn,
    status,
    // Always restored settled: nobody holds a block, nothing slides.
    phase: "idle",
    active: null,
    moves: v.moves as number,
    lastMove,
    aside: { ...aside, yaw: v.aside.yaw, onFloor: v.aside.onFloor },
    endReason,
  };
}

function parseBox(v: unknown): LandmarkBox | null {
  if (!isObj(v) || !isStr(v.name) || ![v.x, v.y, v.z, v.w, v.h, v.d].every(isNum)) return null;
  if ((v.w as number) < 0 || (v.h as number) < 0 || (v.d as number) < 0) return null;
  return { name: v.name, x: v.x as number, y: v.y as number, z: v.z as number, w: v.w as number, h: v.h as number, d: v.d as number };
}

function parsePlacement(v: unknown): Placement | null {
  if (!isObj(v)) return null;
  switch (v.kind) {
    case "chess":
    case "tower":
    case "browser":
      return { kind: v.kind };
    case "cube":
    case "landmark":
    case "tree":
    case "prop":
    case "dice":
    case "decor":
      return isStr(v.id) ? { kind: v.kind, id: v.id } : null;
    case "landmarkUpdate": {
      const prev = parseBox(v.prev);
      return isStr(v.id) && prev ? { kind: "landmarkUpdate", id: v.id, prev } : null;
    }
  }
  return null;
}

/** Validate a parsed JSON value as a saved scene; null only when it is not a scene file at all. */
export function parseScene(v: unknown): SavedScene | null {
  if (!isObj(v) || v.version !== SCENE_VERSION) return null;
  const placements: Placement[] = [];
  if (Array.isArray(v.placements)) {
    for (const r of v.placements.slice(-MAX_PLACEMENTS)) {
      const p = parsePlacement(r);
      if (p) placements.push(p);
    }
  }
  return {
    objects: each(v.objects, MAX_OBJECTS, parseCube),
    trees: each(v.trees, MAX_TREES, parseTree),
    props: each(v.props, MAX_PROPS, parseProp),
    dice: each(v.dice, MAX_DICE_SETS, parseDiceSet),
    chess: v.chess == null ? null : parseChess(v.chess),
    tower: v.tower == null ? null : parseTower(v.tower),
    placements,
  };
}

/** Read and validate the scene file; null if it is missing, unreadable or not a scene. Never throws. */
export function loadScene(path: string): SavedScene | null {
  try {
    return parseScene(JSON.parse(readFileSync(path, "utf8")));
  } catch {
    return null;
  }
}

/** Write the scene as JSON (temp file + rename). Throws on failure. */
export function saveScene(path: string, scene: SavedScene): void {
  mkdirSync(dirname(path), { recursive: true });
  const body = JSON.stringify({ version: SCENE_VERSION, ...scene }, null, 1);
  const tmp = `${path}.${process.pid}.tmp`;
  writeFileSync(tmp, body + "\n");
  renameSync(tmp, path);
}

/**
 * What of a state is saved, at rest: hands let go of everything, no dice action. `settledTower` is the last tower
 * state with nobody moving a block (the tower is saved as that while a block is held or sliding).
 */
export function sceneOf(state: RoomState, settledTower: TowerState | null = null): SavedScene {
  const props = state.props.map(({ held: _h, ...p }) => p as Prop);
  const dice = state.dice.map((s): DiceSet => {
    const { held: _h, total: _t, ...rest } = s;
    const { held: _c, ...cup } = s.cup;
    const set: DiceSet = {
      ...rest,
      cup,
      dice: s.dice.map(({ held: _d, ...d }) => (s.covered ? { id: d.id } : d)),
      shaking: false,
      action: null,
    };
    if (s.total !== undefined && !s.covered) set.total = s.total;
    return set;
  });
  let tower = state.tower;
  if (tower && tower.phase !== "idle") tower = settledTower && settledTower.blocks.length === tower.blocks.length ? settledTower : null;
  if (tower) tower = { ...tower, phase: "idle", active: null };
  return {
    objects: state.objects,
    trees: state.trees,
    props,
    dice,
    chess: state.chess && { board: state.chess.board, moves: state.chess.moves },
    tower,
    placements: state.placements.filter((p) => p.kind !== "browser"),
  };
}

/** Whether any of the saved fields changed (the reducer and the physics make new objects only when they change). */
export function sceneChanged(a: RoomState, b: RoomState): boolean {
  return (
    a.objects !== b.objects || a.trees !== b.trees || a.props !== b.props || a.dice !== b.dice || a.chess !== b.chess
    || a.tower !== b.tower || a.placements !== b.placements
  );
}

/**
 * Put a loaded scene onto a state that already has its room and landmarks: the chess game replayed, trees renamed
 * when two share a name, and the undo history kept only for what came back. The caller refits everything into the
 * room afterwards (refitToRoom in server/state.ts).
 */
export function applyScene(state: RoomState, scene: SavedScene): RoomState {
  const trees: TreeState[] = [];
  for (const t of scene.trees) trees.push(trees.some((o) => o.name === t.name) ? { ...t, name: treeName(trees) } : t);
  let chess: ChessState | null = null;
  if (scene.chess) {
    const board = { ...scene.chess.board, ...clampToRoom(scene.chess.board, state.room) };
    chess = replay(board, scene.chess.moves);
  }
  // A tower whose plate is outside this room is not brought back.
  const t = scene.tower;
  const inside = t && clampToRoom(t.base, state.room);
  const tower = t && inside && inside.x === t.base.x && inside.y === t.base.y && inside.z === t.base.z ? t : null;
  return {
    ...state,
    objects: scene.objects.map((o) => ({ ...o })),
    trees,
    props: scene.props.map((p) => ({ ...p })),
    dice: scene.dice.map((d) => ({ ...d })),
    chess,
    tower,
    placements: scene.placements,
  };
}
