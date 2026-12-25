// Room state and pure reducers. The server owns the only copy of this state;
// every client message goes through reduce() and the result is broadcast.

import {
  DEFAULT_LAYER_COUNT,
  DEFAULT_ROOM,
  MAX_ROOM_SIZE,
  MIN_ROOM_SIZE,
  clamp,
  clampLayerCount,
  clampToRoom,
  layerCenterZ,
  placeCursor,
  surfaceAt,
  surfaceTop,
} from "../shared/coords";
import { BOARD_THICKNESS, DEFAULT_CELL, boardSlabSize, normalizeYaw, squareToRoom, type ChessBoard } from "../shared/chessboard";
import { applyMove, newGame, undoMove } from "../shared/xiangqi";
import {
  DEFAULT_TOWER_LEVELS,
  TOWER_CURSOR_HEIGHT,
  DEFAULT_TOWER_SIZE,
  basePlateSize,
  chooseAside,
  isRemovable,
  newTower,
  towerLevels,
  type AsideObstacle,
  type TowerAside,
  type TowerBase,
  type TowerPlayer,
  type TowerSize,
  type TowerState,
} from "../shared/tower";
import {
  DEFAULT_BROWSER_HEIGHT,
  DEFAULT_BROWSER_URL,
  DEFAULT_BROWSER_WIDTH,
  besidePose,
  checkBrowserUrl,
  fitPanel,
  placePose,
  type BrowserState,
} from "../shared/browser";
import {
  MAX_ORNAMENTS,
  MAX_TREES,
  clampOrnamentT,
  foliageBaseRadius,
  normalizeAngle,
  overlappingTree,
  placeTree,
  pointingTreeHit,
  treeName,
  type TreeOrnament,
  type TreeState,
} from "../shared/tree";
import { clampPropsToRoom, propPlacementPresent, reduceProps, undoPropPlacement } from "./props";
import { isPropMessage } from "../shared/props";
import {
  DEFAULT_CUBE_COLOR,
  DEFAULT_CUBE_SIZE,
  IDENTITY_QUAT,
  MAX_LANDMARKS,
  MAX_OBJECTS,
  DEFAULT_LANGUAGE,
  type ClientMessage,
  type ErrorCode,
  type HandState,
  type HeadsetState,
  type Landmark,
  type LandmarkBox,
  type Placement,
  type Role,
  type Room,
  type RoomState,
} from "../shared/protocol";
import { isDecorMessage, reduceDecor, refitAllDecor, type ImageLookup } from "./decor";
import { sameRoom } from "../shared/mesh";

const MAX_CUBE_SIZE = 2;

export function emptyHand(): HandState {
  return { indexTip: null, palm: null, pointing: false, target: null };
}

export function disconnectedHeadset(): HeadsetState {
  return { connected: false, count: 0, head: null, hands: { left: emptyHand(), right: emptyHand() } };
}

let idCounter = 0;
export function defaultMakeId(prefix: string): string {
  idCounter += 1;
  return `${prefix}${idCounter.toString(36)}${Math.floor(Math.random() * 1296).toString(36)}`;
}

/** Fresh state with the default room and no landmarks (the user marks or scans their own). */
export function createInitialState(): RoomState {
  const room = { ...DEFAULT_ROOM };
  const layerCount = DEFAULT_LAYER_COUNT;
  const landmarks: Landmark[] = [];
  return {
    room,
    layerCount,
    cursor: { x: room.width / 2, y: room.height / 2, z: layerCenterZ(9, room, layerCount) },
    bubble: "",
    objects: [],
    landmarks,
    headset: disconnectedHeadset(),
    consoles: 0,
    chess: null,
    tower: null,
    trees: [],
    browser: null,
    props: [],
    dice: [],
    decor: [],
    placements: [],
    follow: "off",
    followHand: null,
    language: DEFAULT_LANGUAGE,
    mesh: null,
  };
}

/** When the console's chess move is applied the cursor hovers this far above the destination. */
export const CHESS_CURSOR_HEIGHT = 0.08;

export interface ReduceResult {
  state: RoomState;
  /** Set when the message was well-formed but refused; the server sends it to the sender only. */
  error?: string;
  /** Stable code for the refusal (tower, chess, undo), sent along with `error`. */
  code?: ErrorCode;
}

const refuse = (state: RoomState, error: string, code: ErrorCode): ReduceResult => ({ state, error, code });

type ChessMessage = Extract<ClientMessage, { type: `chess.${string}` }>;

const isChessMessage = (msg: ClientMessage): msg is ChessMessage => msg.type.startsWith("chess.");

type TowerMessage = Extract<ClientMessage, { type: `tower.${string}` }>;

const isTowerMessage = (msg: ClientMessage): msg is TowerMessage => msg.type.startsWith("tower.");

type TreeMessage = Extract<ClientMessage, { type: `tree.${string}` }>;

const isTreeMessage = (msg: ClientMessage): msg is TreeMessage => msg.type.startsWith("tree.");

type BrowserMessage = Extract<ClientMessage, { type: `browser.${string}` }>;

const isBrowserMessage = (msg: ClientMessage): msg is BrowserMessage => msg.type.startsWith("browser.");

/**
 * Apply one validated client message from a client with the given role, reporting
 * refusals. Chess messages go through the rules engine; everything else is reduce().
 */
export function applyMessage(
  state: RoomState,
  msg: ClientMessage,
  role?: Role,
  makeId: (prefix: string) => string = defaultMakeId,
  /** The picture store, for decor.add / decor.image with a picture (server/images.ts). */
  images?: ImageLookup,
): ReduceResult {
  if (isDecorMessage(msg)) return reduceDecor(state, msg, makeId, images);
  if (isChessMessage(msg)) return reduceChess(state, msg, role);
  if (isTowerMessage(msg)) return reduceTower(state, msg, role);
  if (isTreeMessage(msg)) return reduceTree(state, msg, makeId);
  if (isBrowserMessage(msg)) return reduceBrowser(state, msg, role);
  if (isPropMessage(msg)) return reduceProps(state, msg, role, makeId);
  if (msg.type === "placement.undo") return undoPlacement(state);
  if (msg.type === "language.set" && role !== undefined && role !== "console") {
    return { state, error: "Only the console can set the language" };
  }
  if (msg.type === "cursor.set" && role === "headset" && state.follow !== "off") {
    // The cursor is following the headset user; a fingertip push would fight it.
    return { state };
  }
  const next = reduce(state, msg, makeId);
  // A cursor move from the console (the AI clicking the grid) takes control back.
  if (msg.type === "cursor.set" && role === "console" && next.follow !== "off") return { state: { ...next, follow: "off" } };
  return { state: next };
}

const isChessPlacement = (p: Placement) => p.kind === "chess";
const isTowerPlacement = (p: Placement) => p.kind === "tower";
const isBrowserPlacement = (p: Placement) => p.kind === "browser";
const dropPlacement = (ps: Placement[], kind: "cube" | "landmark" | "tree", id: string) =>
  ps.filter((p) => !((p.kind === kind || (kind === "landmark" && p.kind === "landmarkUpdate")) && p.id === id));

/** Whether the thing a placement record points at is still there. */
export function placementPresent(state: RoomState, p: Placement): boolean {
  const prop = propPlacementPresent(state, p);
  if (prop !== undefined) return prop;
  if (p.kind === "cube") return state.objects.some((o) => o.id === p.id);
  if (p.kind === "landmark" || p.kind === "landmarkUpdate") return state.landmarks.some((l) => l.id === p.id);
  if (p.kind === "tower") return state.tower !== null;
  if (p.kind === "tree") return state.trees.some((t) => t.id === p.id);
  if (p.kind === "browser") return state.browser !== null;
  if (p.kind === "decor") return state.decor.some((d) => d.id === p.id);
  return state.chess !== null;
}

/**
 * Remove the newest placement that is still present: a cube or landmark is
 * deleted, a landmark.update is undone (the landmark gets its old box and name back), a chess game or the tower is ended, that tree is removed (with its decorations), the browser is closed. "Nothing to undo" when there is none.
 */
export function undoPlacement(state: RoomState): ReduceResult {
  const ps = [...state.placements];
  while (ps.length > 0) {
    const p = ps.pop()!;
    if (!placementPresent(state, p)) continue;
    const next: RoomState = { ...state, placements: ps };
    const prop = undoPropPlacement(next, p);
    if (prop) return { state: prop };
    if (p.kind === "cube") next.objects = state.objects.filter((o) => o.id !== p.id);
    else if (p.kind === "landmark") next.landmarks = state.landmarks.filter((l) => l.id !== p.id);
    else if (p.kind === "landmarkUpdate") {
      next.landmarks = state.landmarks.map((l) => (l.id === p.id ? { ...l, ...p.prev, ...clampToRoom(p.prev, state.room) } : l));
    }
    else if (p.kind === "tower") next.tower = null;
    else if (p.kind === "tree") next.trees = state.trees.filter((t) => t.id !== p.id);
    else if (p.kind === "browser") next.browser = null;
    else if (p.kind === "decor") next.decor = state.decor.filter((d) => d.id !== p.id);
    else next.chess = null;
    return { state: next };
  }
  return refuse(state, "Nothing to undo", "nothing_to_undo");
}

/**
 * With `snap`, a point over a table or seat gets the y that makes a slab `thickness`
 * thick (its top at y) rest on that surface; otherwise y is kept.
 */
function snapToSurface<P extends { x: number; y: number; z: number }>(state: RoomState, p: P, thickness: number, snap: boolean): P {
  if (!snap) return p;
  const s = surfaceAt(state.landmarks, p.x, p.z);
  return s ? { ...p, y: surfaceTop(s) + thickness } : p;
}

function placeBoard(state: RoomState, p: { x: number; y: number; z: number }, yaw: number, cell: number, snap = true): ChessBoard {
  const c = clampToRoom(p, state.room);
  return { ...clampToRoom(snapToSurface(state, c, BOARD_THICKNESS, snap), state.room), yaw: normalizeYaw(yaw), cell };
}

export function reduceChess(state: RoomState, msg: ChessMessage, role?: Role): ReduceResult {
  const chess = state.chess;
  if (msg.type === "chess.start") {
    const board = placeBoard(state, msg, msg.yaw ?? 0, chess?.board.cell ?? DEFAULT_CELL);
    // Only one game at a time: a new start replaces the old game's placement record.
    const placements: Placement[] = [...state.placements.filter((p) => !isChessPlacement(p)), { kind: "chess" }];
    return { state: { ...state, chess: newGame(board), placements } };
  }
  if (!chess) return refuse(state, "No game", "no_game");
  switch (msg.type) {
    case "chess.place":
      return { state: { ...state, chess: { ...chess, board: placeBoard(state, msg, msg.yaw, chess.board.cell, msg.snap ?? true) } } };
    case "chess.move": {
      const r = applyMove(chess, msg.from, msg.to);
      if (!r.ok) return refuse(state, r.reason, r.code);
      const next: RoomState = { ...state, chess: r.chess };
      if (role === "console") {
        const p = squareToRoom(r.chess.board, msg.to);
        next.cursor = clampToRoom({ ...p, y: p.y + CHESS_CURSOR_HEIGHT }, state.room);
        next.follow = "off"; // the AI moved the cursor itself
      }
      return { state: next };
    }
    case "chess.undo": {
      const prev = undoMove(chess);
      if (!prev) return refuse(state, "Nothing to undo", "nothing_to_undo");
      return { state: { ...state, chess: prev } };
    }
    case "chess.reset":
      return { state: { ...state, chess: newGame(chess.board) } };
    case "chess.end":
      return { state: { ...state, chess: null, placements: state.placements.filter((p) => !isChessPlacement(p)) } };
  }
}

export { TOWER_CURSOR_HEIGHT };

const towerTurnError = (turn: TowerPlayer) => `Not your turn: it is the ${turn === "ai" ? "AI" : "human"}'s turn`;

/** Where a tower base may go: inside the room, the plate (at any yaw) kept off the walls when the room allows. */
function placeTowerBase(state: RoomState, p: { x: number; y: number; z: number }, yaw: number, t?: TowerState) {
  const { width, height, depth } = state.room;
  const half = (basePlateSize(t?.size).side / 2) * Math.SQRT2;
  const cl = (v: number, size: number) => (size > 2 * half ? clamp(v, half, size - half) : size / 2);
  const x = cl(p.x, width);
  const z = cl(p.z, depth);
  // Over a table or seat the plate rests on its top, whatever y was sent.
  const y = snapToSurface(state, { x, y: p.y, z }, basePlateSize(t?.size).thickness, true).y;
  return { x, y: clamp(y, 0, height), z, yaw };
}

/**
 * Where the tower's set-aside pile goes (shared/tower.ts chooseAside): on the table or seat the
 * plate stands on, else the floor, clear of the other landmarks, the chess board and the trees.
 */
export function towerAsideFor(state: RoomState, base: TowerBase, size: TowerSize = DEFAULT_TOWER_SIZE): TowerAside {
  const sup = surfaceAt(state.landmarks, base.x, base.z);
  const top = sup ? surfaceTop(sup) : 0;
  const support =
    sup && Math.abs(top + basePlateSize(size).thickness - base.y) < 1e-6
      ? { minX: sup.x - sup.w / 2, maxX: sup.x + sup.w / 2, minZ: sup.z - sup.d / 2, maxZ: sup.z + sup.d / 2, top }
      : null;
  const obstacles: AsideObstacle[] = state.landmarks.map((l) => ({
    minX: l.x - l.w / 2,
    maxX: l.x + l.w / 2,
    minY: l.y - l.h / 2,
    maxY: l.y + l.h / 2,
    minZ: l.z - l.d / 2,
    maxZ: l.z + l.d / 2,
  }));
  const b = state.chess?.board;
  if (b) {
    const sl = boardSlabSize(b.cell);
    const r = Math.hypot(sl.width, sl.depth) / 2;
    obstacles.push({ minX: b.x - r, maxX: b.x + r, minY: b.y - sl.thickness, maxY: b.y + 0.1, minZ: b.z - r, maxZ: b.z + r });
  }
  for (const t of state.trees) {
    const r = foliageBaseRadius(t.height);
    obstacles.push({ minX: t.base.x - r, maxX: t.base.x + r, minY: t.base.y, maxY: t.base.y + t.height, minZ: t.base.z - r, maxZ: t.base.z + r });
  }
  return chooseAside(base, size, { room: { width: state.room.width, depth: state.room.depth }, support, obstacles });
}

/**
 * Tower messages. start / reset / end and placement records are handled here; pull and
 * grab are validated here and only set phase + active: the timed part (sliding the
 * block out, following the hand, setting it aside, settling, fall detection, turn
 * switch) runs in the physics loop (server/towerSim.ts). drag / release are no-ops for
 * the state; the server passes them to the simulation.
 */
export function reduceTower(state: RoomState, msg: TowerMessage, role?: Role): ReduceResult {
  const tower = state.tower;
  if (msg.type === "tower.start") {
    const base = placeTowerBase(state, msg, msg.yaw ?? 0);
    const placements: Placement[] = [...state.placements.filter((p) => !isTowerPlacement(p)), { kind: "tower" }];
    const tower = newTower(base, msg.levels ?? DEFAULT_TOWER_LEVELS, DEFAULT_TOWER_SIZE, towerAsideFor(state, base));
    return { state: { ...state, tower, placements } };
  }
  if (msg.type === "tower.drag" || msg.type === "tower.release") return { state };
  if (!tower) return refuse(state, "No tower", "no_tower");
  switch (msg.type) {
    case "tower.reset":
      return { state: { ...state, tower: newTower(tower.base, towerLevels(tower), tower.size, towerAsideFor(state, tower.base, tower.size)) } };
    case "tower.end":
      return { state: { ...state, tower: null, placements: state.placements.filter((p) => !isTowerPlacement(p)) } };
    case "tower.grab":
    case "tower.pull": {
      if (msg.type === "tower.grab" && role !== undefined && role !== "headset") {
        return refuse(state, "Only the headset can grab blocks", "only_headset_grabs");
      }
      if (tower.status !== "playing") return refuse(state, "Game over", "game_over");
      const by: TowerPlayer = role === undefined ? tower.turn : role === "console" ? "ai" : "human";
      if (by !== tower.turn) return refuse(state, towerTurnError(tower.turn), "not_your_turn");
      if (tower.phase !== "idle") return refuse(state, "A block is already moving", "block_moving");
      if (!isRemovable(tower, msg.id)) return refuse(state, "That block cannot be taken", "cannot_take");
      const phase = msg.type === "tower.grab" ? "held" : "moving";
      const next: RoomState = { ...state, tower: { ...tower, phase, active: msg.id } };
      if (msg.type === "tower.pull" && by === "ai") {
        const b = tower.blocks.find((x) => x.id === msg.id)!;
        next.cursor = clampToRoom({ x: b.x, y: b.y + TOWER_CURSOR_HEIGHT, z: b.z }, state.room);
        next.follow = "off"; // the AI moves the cursor itself
      }
      return { state: next };
    }
  }
}

/** The refusal for a tree pose that overlaps another tree, or null. */
function overlapRefusal(state: RoomState, pose: { base: { x: number; y: number; z: number }; height: number }, others: readonly TreeState[]) {
  const o = overlappingTree(pose, others);
  return o ? refuse(state, `Too close to ${o.name}: trees may not overlap`, "tree_overlap") : null;
}

/**
 * Christmas tree messages (shared/tree.ts). tree.place adds a tree (a placement record) unless there are
 * MAX_TREES already or it would overlap another; tree.move moves one (keeping its decorations, no new
 * record). Everything else names an existing tree.
 */
export function reduceTree(
  state: RoomState,
  msg: TreeMessage,
  makeId: (prefix: string) => string = defaultMakeId,
): ReduceResult {
  if (msg.type === "tree.place") {
    if (state.trees.length >= MAX_TREES) return refuse(state, `Too many trees: ${MAX_TREES} is the most`, "too_many_trees");
    const pose = placeTree(msg, state.room, state.landmarks);
    const bad = overlapRefusal(state, pose, state.trees);
    if (bad) return bad;
    const fresh: TreeState = { id: makeId("tree-"), name: treeName(state.trees), ...pose, lights: "off", star: false, ornaments: [] };
    return { state: { ...state, trees: [...state.trees, fresh], placements: [...state.placements, { kind: "tree", id: fresh.id }] } };
  }
  const tree = state.trees.find((t) => t.id === msg.tree);
  if (!tree) return refuse(state, "No such tree", "no_tree");
  const set = (t: TreeState): ReduceResult => ({ state: { ...state, trees: state.trees.map((x) => (x.id === t.id ? t : x)) } });
  switch (msg.type) {
    case "tree.move": {
      const pose = placeTree(msg, state.room, state.landmarks, tree);
      const bad = overlapRefusal(state, pose, state.trees.filter((t) => t.id !== tree.id));
      if (bad) return bad;
      return set({ ...tree, ...pose });
    }
    case "tree.remove":
      return {
        state: { ...state, trees: state.trees.filter((t) => t.id !== tree.id), placements: dropPlacement(state.placements, "tree", tree.id) },
      };
    case "tree.ornament.add": {
      if (tree.ornaments.length >= MAX_ORNAMENTS) {
        return refuse(state, `Too many balls and lights: ${MAX_ORNAMENTS} is the most`, "too_many_ornaments");
      }
      const o = {
        id: makeId(msg.kind === "light" ? "light-" : "orn-"),
        kind: msg.kind,
        color: msg.color,
        angle: normalizeAngle(msg.angle),
        t: clampOrnamentT(msg.t),
      } as TreeOrnament;
      return set({ ...tree, ornaments: [...tree.ornaments, o] });
    }
    case "tree.ornament.remove": {
      const ornaments = tree.ornaments.filter((o) => o.id !== msg.id);
      if (ornaments.length === tree.ornaments.length) return refuse(state, "No such ball or light", "no_ornament");
      return set({ ...tree, ornaments });
    }
    case "tree.ornaments.clear": {
      // With a kind only that kind goes; without, everything.
      const ornaments = msg.kind ? tree.ornaments.filter((o) => o.kind !== msg.kind) : [];
      return ornaments.length === tree.ornaments.length ? { state } : set({ ...tree, ornaments });
    }
    case "tree.lights":
      return tree.lights === msg.mode ? { state } : set({ ...tree, lights: msg.mode });
    case "tree.star":
      return tree.star === msg.on ? { state } : set({ ...tree, star: msg.on });
  }
}

/**
 * Browser panel messages (shared/browser.ts). browser.open opens a panel (a placement record) or, when one is
 * open, moves it (and navigates when a url is given); everything else needs a panel. Only the headset's
 * browser.location counts (the console's is ignored), only for the current seq, and never as a refusal (a late
 * report after the panel closed is dropped silently).
 */
export function reduceBrowser(state: RoomState, msg: BrowserMessage, role?: Role): ReduceResult {
  const b = state.browser;
  const size = b ? { width: b.width, height: b.height } : { width: DEFAULT_BROWSER_WIDTH, height: DEFAULT_BROWSER_HEIGHT };
  const head = state.headset.head;
  if (msg.type === "browser.open") {
    let next: string | null = null;
    if (msg.url !== undefined) {
      const c = checkBrowserUrl(msg.url);
      if (!c.ok) return refuse(state, c.reason, "bad_url");
      next = c.url;
    }
    const pose =
      msg.x !== undefined && msg.y !== undefined && msg.z !== undefined
        ? placePose({ x: msg.x, y: msg.y, z: msg.z }, head?.pos ?? null, b?.yaw ?? 0, size, state.room, state.landmarks)
        : besidePose(head, state.cursor, size, state.room, state.landmarks);
    if (b) {
      const moved: BrowserState = { ...b, ...pose };
      if (next !== null) Object.assign(moved, { url: next, title: "", seq: b.seq + 1 });
      return { state: { ...state, browser: moved } };
    }
    const fresh: BrowserState = { ...pose, ...size, url: next ?? DEFAULT_BROWSER_URL, title: "", seq: 1 };
    const placements: Placement[] = [...state.placements.filter((p) => !isBrowserPlacement(p)), { kind: "browser" }];
    return { state: { ...state, browser: fresh, placements } };
  }
  if (msg.type === "browser.location" && ((role !== undefined && role !== "headset") || !b)) return { state };
  if (!b) return refuse(state, "No browser", "no_browser");
  switch (msg.type) {
    case "browser.navigate": {
      const c = checkBrowserUrl(msg.url);
      if (!c.ok) return refuse(state, c.reason, "bad_url");
      // Always a new seq, also for the same address: the sender waits for this echo (RoomCore BrowserSync).
      return { state: { ...state, browser: { ...b, url: c.url, title: "", seq: b.seq + 1 } } };
    }
    case "browser.place":
      return { state: { ...state, browser: { ...b, ...placePose(msg, head?.pos ?? null, b.yaw, size, state.room, state.landmarks) } } };
    case "browser.location": {
      // The headset's web view is the browser: where its page is now and its title, for the seq it belongs to
      // (a report for an older seq arrives after a newer browser.navigate and is dropped). Addresses the panel
      // may not open (about:blank, data:, ...) are dropped too.
      if (msg.seq !== b.seq) return { state };
      const c = checkBrowserUrl(msg.url);
      if (!c.ok) return { state };
      const title = msg.title.trim();
      if (c.url === b.url && title === b.title) return { state };
      return { state: { ...state, browser: { ...b, url: c.url, title } } };
    }
    case "browser.close":
      return { state: { ...state, browser: null, placements: state.placements.filter((p) => !isBrowserPlacement(p)) } };
  }
}

/**
 * Apply one validated client message. Returns a new state object, or the same
 * object when nothing changed (callers use identity to decide whether to broadcast).
 */
/**
 * Everything put back inside `room` (room.set, and a scene loaded on start): landmarks, cubes and the board clamped,
 * trees stood on what is under them, the browser panel, decor, props and dice refitted.
 */
export function fitIntoRoom(state: RoomState, room: Room): RoomState {
  const landmarks = state.landmarks.map((l) => ({ ...l, ...clampToRoom(l, room) }));
  const next: RoomState = {
    ...state,
    room,
    cursor: placeCursor(state.cursor, room, landmarks),
    objects: state.objects.map((o) => ({ ...o, ...clampToRoom(o, room) })),
    landmarks,
    chess: state.chess && { ...state.chess, board: { ...state.chess.board, ...clampToRoom(state.chess.board, room) } },
    // Trees keep their height and are put back inside the new room (they may end up overlapping).
    trees: state.trees.map((t) => ({ ...t, ...placeTree({ ...t.base, height: t.height }, room, landmarks) })),
    browser: state.browser && { ...state.browser, pos: fitPanel(state.browser.pos, state.browser.yaw, state.browser, room, landmarks) },
    decor: refitAllDecor(state.decor, room),
    // A mesh built for another room size no longer fits (a new calibration also moved the room's origin):
    // it is dropped, and the headset uploads a new one after its scan.
    mesh: state.mesh && sameRoom(state.mesh.room, room) ? state.mesh : null,
  };
  return clampPropsToRoom(next);
}

/** Only the placement records whose thing is still there (and one record each for the game, the tower, the browser). */
export function presentPlacements(state: RoomState): RoomState {
  const out: Placement[] = [];
  for (const p of state.placements) {
    if (!placementPresent(state, p)) continue;
    if (p.kind === "chess" || p.kind === "tower" || p.kind === "browser") {
      const i = out.findIndex((q) => q.kind === p.kind);
      if (i >= 0) out.splice(i, 1);
    }
    out.push(p);
  }
  return { ...state, placements: out };
}

export function reduce(
  state: RoomState,
  msg: ClientMessage,
  makeId: (prefix: string) => string = defaultMakeId,
): RoomState {
  switch (msg.type) {
    case "cursor.set":
      // Never inside or under a table / seat, never sunk into the floor.
      return { ...state, cursor: placeCursor(msg, state.room, state.landmarks) };

    case "bubble.set":
      if (msg.text === state.bubble) return state;
      return { ...state, bubble: msg.text };

    case "layers.set": {
      const layerCount = clampLayerCount(msg.count);
      if (layerCount === state.layerCount) return state;
      return { ...state, layerCount };
    }

    case "room.set": {
      const room = {
        width: clamp(msg.width, MIN_ROOM_SIZE, MAX_ROOM_SIZE),
        height: clamp(msg.height, MIN_ROOM_SIZE, MAX_ROOM_SIZE),
        depth: clamp(msg.depth, MIN_ROOM_SIZE, MAX_ROOM_SIZE),
      };
      return fitIntoRoom(state, room);
    }

    case "object.add": {
      if (state.objects.length >= MAX_OBJECTS) return state;
      const p = clampToRoom(msg, state.room);
      const obj = {
        id: makeId("obj-"),
        kind: "cube" as const,
        ...p,
        size: clamp(msg.size ?? DEFAULT_CUBE_SIZE, 0.01, MAX_CUBE_SIZE),
        color: msg.color ?? DEFAULT_CUBE_COLOR,
        q: { ...IDENTITY_QUAT },
      };
      return { ...state, objects: [...state.objects, obj], placements: [...state.placements, { kind: "cube", id: obj.id }] };
    }

    case "object.remove": {
      const objects = state.objects.filter((o) => o.id !== msg.id);
      if (objects.length === state.objects.length) return state;
      return { ...state, objects, placements: dropPlacement(state.placements, "cube", msg.id) };
    }

    case "objects.clear":
      if (state.objects.length === 0) return state;
      return { ...state, objects: [], placements: state.placements.filter((p) => p.kind !== "cube") };

    case "landmark.add": {
      if (state.landmarks.length >= MAX_LANDMARKS) return state;
      const p = clampToRoom(msg, state.room);
      const lm: Landmark = { id: makeId("lm-"), name: msg.name, ...p, w: msg.w, h: msg.h, d: msg.d ?? 0 };
      if (msg.kind) lm.kind = msg.kind;
      return { ...state, landmarks: [...state.landmarks, lm], placements: [...state.placements, { kind: "landmark", id: lm.id }] };
    }

    case "landmark.update": {
      const i = state.landmarks.findIndex((l) => l.id === msg.id);
      if (i < 0) return state;
      const old = state.landmarks[i]!;
      const prev: LandmarkBox = { name: old.name, x: old.x, y: old.y, z: old.z, w: old.w, h: old.h, d: old.d };
      const { type: _t, id: _id, ...change } = msg;
      const box = { ...prev, ...change };
      const next: LandmarkBox = { ...box, ...clampToRoom(box, state.room) };
      if ((Object.keys(prev) as (keyof LandmarkBox)[]).every((k) => prev[k] === next[k])) return state;
      const landmarks = state.landmarks.map((l, j) => (j === i ? { ...l, ...next } : l));
      return { ...state, landmarks, placements: [...state.placements, { kind: "landmarkUpdate", id: old.id, prev }] };
    }

    case "landmark.remove": {
      const landmarks = state.landmarks.filter((l) => l.id !== msg.id);
      if (landmarks.length === state.landmarks.length) return state;
      return { ...state, landmarks, placements: dropPlacement(state.placements, "landmark", msg.id) };
    }

    case "headset.pose": {
      // Follow mode moves the cursor from here; the server runs server/follow.ts after each pose.
      const hands = { left: withTreePointing(msg.hands.left, state.trees), right: withTreePointing(msg.hands.right, state.trees) };
      return {
        ...state,
        headset: { connected: true, count: Math.max(1, state.headset.count), head: msg.head, hands },
      };
    }

    case "follow.set":
      if (msg.mode === state.follow) return state;
      return { ...state, follow: msg.mode };

    case "language.set":
      if (msg.language === state.language) return state;
      return { ...state, language: msg.language };

    case "placement.undo":
      return undoPlacement(state).state;

    default:
      // chess.* / tower.* / tree.* / browser.*: refusals are dropped here; the server uses applyMessage() to report them.
      if (isTowerMessage(msg)) return reduceTower(state, msg, undefined).state;
      if (isTreeMessage(msg)) return reduceTree(state, msg, makeId).state;
      if (isBrowserMessage(msg)) return reduceBrowser(state, msg, undefined).state;
      if (isPropMessage(msg)) return reduceProps(state, msg, undefined, makeId).state;
      if (isDecorMessage(msg)) return reduceDecor(state, msg, makeId).state;
      return reduceChess(state, msg, undefined).state;
  }
}

const mm = (v: number) => Math.round(v * 1000) / 1000;

/**
 * A pointing hand whose ray (fingertip toward its target) meets a tree's foliage before the target: target moves
 * onto the foliage, targetLandmark goes, targetTree names the tree and the spot (angle, t rounded to 1e-3).
 * Any other hand is returned as it came (without a targetTree).
 */
export function withTreePointing(h: HandState, trees: readonly TreeState[]): HandState {
  const { targetTree: _ignored, ...rest } = h;
  if (!rest.pointing || !rest.indexTip || !rest.target || trees.length === 0) return rest;
  const hit = pointingTreeHit(rest.indexTip, rest.target, trees);
  if (!hit) return rest;
  const { targetLandmark: _lm, ...out } = rest;
  return {
    ...out,
    target: { x: mm(hit.point.x), y: mm(hit.point.y), z: mm(hit.point.z) },
    targetTree: { tree: hit.tree.id, angle: mm(hit.spot.angle), t: mm(hit.spot.t) },
  };
}

/** Called by the server whenever the number of headset sockets changes; at zero the pose is cleared. */
export function setHeadsetCount(state: RoomState, count: number): RoomState {
  if (count <= 0) {
    const off = disconnectedHeadset();
    return state.headset.connected || state.headset.count !== 0 ? { ...state, headset: off } : state;
  }
  if (state.headset.connected && state.headset.count === count) return state;
  return { ...state, headset: { ...state.headset, connected: true, count } };
}

/** Called by the server whenever the number of console sockets changes. */
export function setConsoleCount(state: RoomState, count: number): RoomState {
  const n = Math.max(0, count);
  return state.consoles === n ? state : { ...state, consoles: n };
}

/** Called when the pose source closes while other headsets stay: forget its head and hands until another sends a pose. */
export function clearHeadsetPose(state: RoomState): RoomState {
  const { connected, count } = state.headset;
  return { ...state, headset: { ...disconnectedHeadset(), connected, count } };
}
