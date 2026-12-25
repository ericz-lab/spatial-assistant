// WebSocket protocol between the state server and its clients.
// Plain JSON text frames, one message per frame, every message has a "type".
// The full description (in Chinese) is docs/protocol.md; keep the two in sync.

import { onBoard, type ChessBoard, type Square } from "./chessboard";
import type { Room, Vec3 } from "./coords";
import { MAX_TITLE_LENGTH, type BrowserState } from "./browser";
import { MAX_TOWER_LEVELS, MIN_TOWER_LEVELS } from "./tower";
import type {
  TowerAside,
  TowerBase,
  TowerBlock,
  TowerEndReason,
  TowerPut,
  TowerMove,
  TowerPhase,
  TowerPlace,
  TowerPlayer,
  TowerSize,
  TowerState,
  TowerStatus,
} from "./tower";
import { isColorFor, isOrnamentKind, isTreeLights } from "./tree";
import type { LightColor, OrnamentColor, OrnamentKind, TreeLights, TreeOrnament, TreePointing, TreeState } from "./tree";
import type { ChessMove, ChessState, ChessStatus, Piece, PieceType, Side } from "./xiangqi";
import { isPropMessageType, parsePropMessage, type DiceSet, type Prop, type PropErrorCode, type PropMessage } from "./props";
import { parseDecorMessage } from "./decor";
import type { Decor, DecorKind, DecorMessage, DecorSize, DecorWall, FrameStyle } from "./decor";

export type { ChessBoard, ChessMove, ChessState, ChessStatus, Piece, PieceType, Room, Side, Square, Vec3 };
export type { TowerAside, TowerBase, TowerBlock, TowerEndReason, TowerMove, TowerPhase, TowerPlace, TowerPlayer, TowerPut, TowerSize, TowerState, TowerStatus };
export type { LightColor, OrnamentColor, OrnamentKind, TreeLights, TreeOrnament, TreeState };
export type { BrowserState };
export type { DiceSet, Prop, PropMessage };
export type { Decor, DecorKind, DecorMessage, DecorSize, DecorWall, FrameStyle };

export const DEFAULT_PORT = 4517;
export const WS_PATH = "/ws";
export type Role = "console" | "headset";

export const MAX_BUBBLE_LENGTH = 500;
export const MAX_NAME_LENGTH = 60;
export const MAX_OBJECTS = 500;
export const MAX_LANDMARKS = 100;
export const DEFAULT_CUBE_SIZE = 0.2;
export const DEFAULT_CUBE_COLOR = "#2f6fec";

// ---------- State ----------

/** Unit quaternion in the room frame. To RealityKit / Three.js (z mirrored) use (-x, -y, z, w). */
export interface Quat {
  x: number;
  y: number;
  z: number;
  w: number;
}

export const IDENTITY_QUAT: Quat = { x: 0, y: 0, z: 0, w: 1 };

export interface CubeObject {
  id: string;
  kind: "cube";
  /** Centre of the cube, room metres. */
  x: number;
  y: number;
  z: number;
  /** Edge length in metres. */
  size: number;
  /** CSS hex colour, e.g. "#2f6fec". */
  color: string;
  /** Rotation, driven by the server's physics. */
  q: Quat;
}

export type RoomObject = CubeObject;

/**
 * A named box in the room (furniture, a switch, ...). x,y,z is the centre of the
 * box; w is its size along x, h along y, d along z (all metres). d = 0 is a flat
 * rectangle in the x-y plane at depth z (the old, pre-box landmark).
 */
export interface Landmark {
  id: string;
  name: string;
  x: number;
  y: number;
  z: number;
  w: number;
  h: number;
  /** Depth along z; always present in state, 0 for a flat landmark. */
  d: number;
  /**
   * What the room scan saw it as; absent for landmarks marked by hand (and in layouts
   * saved before kind existed). Tables and seats are surfaces (shared/coords.ts isSurface).
   */
  kind?: LandmarkKind;
}

/** What landmark.update can change, and what a landmarkUpdate placement record keeps to undo it. */
export interface LandmarkBox {
  name: string;
  x: number;
  y: number;
  z: number;
  w: number;
  h: number;
  d: number;
}

export const LANDMARK_KINDS = ["table", "seat", "door", "window"] as const;
export type LandmarkKind = (typeof LANDMARK_KINDS)[number];

export const isLandmarkKind = (v: unknown): v is LandmarkKind =>
  typeof v === "string" && (LANDMARK_KINDS as readonly string[]).includes(v);

export interface HandState {
  /** Index fingertip position, or null when the hand is not tracked. */
  indexTip: Vec3 | null;
  /** Palm centre, or null when not tracked. Optional when reported; always present in state. */
  palm: Vec3 | null;
  /** True while the index finger is extended into the box. */
  pointing: boolean;
  /** Where the finger's ray lands (a table or seat box first, else the room box), or null. */
  target: Vec3 | null;
  /** Id of the table or seat landmark the target is on; absent when it is on the room box or a tree. */
  targetLandmark?: string;
  /**
   * Set by the server (never taken from the headset): the tree whose foliage the ray from indexTip toward the
   * reported target meets first (shared/tree.ts pointingTreeHit), with the spot on it. `target` is then that
   * foliage point and `targetLandmark` is left out. Absent when the finger is not pointing at a tree.
   */
  targetTree?: TreePointing;
}

export interface HeadPose {
  pos: Vec3;
  /** Unit vector the head looks along, room coordinates. */
  forward: Vec3;
}

export interface HeadsetState {
  connected: boolean;
  /**
   * How many headset connections are open. With more than one, only one of them (the
   * pose source, see server/poseSource.ts) has its headset.pose applied.
   */
  count: number;
  head: HeadPose | null;
  hands: { left: HandState; right: HandState };
}

/**
 * One thing placed through object.add, landmark.add, chess.start, tower.start, tree.place
 * (one record per tree; tree.move adds nothing) or browser.open (a new panel), and one per landmark.update
 * that changed a landmark (with the box it had before), oldest first.
 * placement.undo removes the newest. Entries whose thing is gone are dropped.
 */
export type Placement =
  | { kind: "cube"; id: string }
  | { kind: "landmark"; id: string }
  // landmark.update: the box (and name) that landmark had before; placement.undo puts it back.
  | { kind: "landmarkUpdate"; id: string; prev: LandmarkBox }
  | { kind: "chess" }
  | { kind: "tower" }
  | { kind: "tree"; id: string }
  // prop.add (a ball or balloon) and dice.place (a dice set), shared/props.ts.
  | { kind: "prop"; id: string }
  | { kind: "dice"; id: string }
  | { kind: "browser" }
  | { kind: "decor"; id: string };

/**
 * What the cursor follows. "off": nothing (it stays where it was put). "hand": the
 * tracked index fingertip (right hand first, then sticky), FOLLOW_HAND_OFFSET above it.
 * The server steadies both modes (server/follow.ts).
 * "head": the "Come back to me" point, COME_BACK_DISTANCE in front of the head.
 */
export type FollowMode = "off" | "hand" | "head";
export const FOLLOW_MODES: readonly FollowMode[] = ["off", "hand", "head"];
/** Which hand: used for the hand the cursor follows (state.followHand). */
export type HandSide = "left" | "right";
/** While following a hand the cursor floats this far above the fingertip (metres, +y). */
export const FOLLOW_HAND_OFFSET = 0.08;

/**
 * Language of the headset's game prompts (the tower and chess status labels and refusals).
 * Set by the console (language.set); not saved to disk. The console and the headset's
 * control panel stay English.
 */
export type Language = "zh" | "en";
export const LANGUAGES: readonly Language[] = ["zh", "en"];
export const DEFAULT_LANGUAGE: Language = "zh";

export interface RoomState {
  room: Room;
  layerCount: number;
  /** The console's current layer is derived from cursor.z; there is no separate selected layer. */
  cursor: Vec3;
  bubble: string;
  objects: RoomObject[];
  landmarks: Landmark[];
  headset: HeadsetState;
  /**
   * How many console connections are open. The headset sends its browser pictures (shared/browserMirror.ts)
   * only while at least one console is there to show them.
   */
  consoles: number;
  /** The xiangqi game, or null when none is in progress. */
  chess: ChessState | null;
  /** The block tower game (shared/tower.ts), or null when there is no tower. */
  tower: TowerState | null;
  /** The Christmas trees (shared/tree.ts), oldest first, at most MAX_TREES; [] when there is none. Not physical. */
  trees: TreeState[];
  /** The shared web browser panel (shared/browser.ts), or null when it is closed. */
  browser: BrowserState | null;
  /** Balls and balloons (shared/props.ts), oldest first, at most MAX_PROPS; physical. */
  props: Prop[];
  /** Dice sets with their cups (shared/props.ts), oldest first, at most MAX_DICE_SETS; physical. */
  dice: DiceSet[];
  /** Wall decorations and picture frames (shared/decor.ts), oldest first, at most MAX_DECOR. Saved with the layout. */
  decor: Decor[];
  /** Placement history for placement.undo, oldest first; only things still present. */
  placements: Placement[];
  /** What the cursor follows; set by follow.set, turned off by a console cursor move. */
  follow: FollowMode;
  /**
   * The hand the cursor follows while follow is "hand" (null otherwise, or before any
   * hand was seen). It stays on one hand until that hand has been out of view for 0.5 s.
   */
  followHand: HandSide | null;
  /** Language of the headset's game prompts; default "zh". */
  language: Language;
  /**
   * The stored room mesh (shared/mesh.ts, POST /mesh), or null when there is none. Clients fetch the bytes from
   * GET /mesh when `id` changes. Set by the server only; room.set to another size clears it.
   */
  mesh: MeshInfo | null;
}

/** What the server says about the stored room mesh; the bytes are at GET /mesh. */
export interface MeshInfo {
  /** First 24 hex digits of the SHA-256 of the bytes (also the ETag of GET /mesh). */
  id: string;
  vertices: number;
  triangles: number;
  /** Size of the encoded mesh. */
  bytes: number;
  /** The room the mesh was built for (from its header). */
  room: Room;
  /** When it was stored, ms since the epoch. */
  updatedAt: number;
}

// ---------- Client -> server ----------

export type ClientMessage =
  | { type: "cursor.set"; x: number; y: number; z: number }
  | { type: "bubble.set"; text: string }
  | { type: "layers.set"; count: number }
  | { type: "room.set"; width: number; height: number; depth: number }
  | { type: "object.add"; x: number; y: number; z: number; size?: number; color?: string }
  | { type: "object.remove"; id: string }
  | { type: "objects.clear" }
  | { type: "landmark.add"; name: string; x: number; y: number; z: number; w: number; h: number; d?: number; kind?: LandmarkKind }
  | { type: "landmark.remove"; id: string }
  // Change a landmark in place: any of name and the box; the rest stay. Undoable with placement.undo.
  | ({ type: "landmark.update"; id: string } & Partial<LandmarkBox>)
  | { type: "headset.pose"; head: HeadPose; hands: { left: HandState; right: HandState } }
  | { type: "chess.start"; x: number; y: number; z: number; yaw?: number }
  | { type: "chess.place"; x: number; y: number; z: number; yaw: number; snap?: boolean }
  | { type: "chess.move"; from: Square; to: Square }
  | { type: "chess.undo" }
  | { type: "chess.reset" }
  | { type: "chess.end" }
  | { type: "tower.start"; x: number; y: number; z: number; yaw?: number; levels?: number }
  | { type: "tower.pull"; id: string }
  | { type: "tower.grab"; id: string }
  | { type: "tower.drag"; dx: number; dy: number; dz: number }
  | { type: "tower.release" }
  | { type: "tower.reset" }
  | { type: "tower.end" }
  | { type: "tree.place"; x: number; y: number; z: number; height?: number }
  // Every other tree message names its tree by id (`tree`).
  | { type: "tree.move"; tree: string; x: number; y: number; z: number; height?: number }
  | { type: "tree.remove"; tree: string }
  | ({ type: "tree.ornament.add"; tree: string; angle: number; t: number } & (
      | { kind: "ball"; color: OrnamentColor }
      | { kind: "light"; color: LightColor }
    ))
  | { type: "tree.ornament.remove"; tree: string; id: string }
  | { type: "tree.ornaments.clear"; tree: string; kind?: OrnamentKind }
  | { type: "tree.lights"; tree: string; mode: TreeLights }
  | { type: "tree.star"; tree: string; on: boolean }
  | { type: "browser.open"; url?: string; x?: number; y?: number; z?: number }
  | { type: "browser.navigate"; url: string }
  | { type: "browser.place"; x: number; y: number; z: number }
  | { type: "browser.location"; url: string; title: string; seq: number }
  | { type: "browser.close" }
  | { type: "placement.undo" }
  // prop.* and dice.* (shared/props.ts).
  | PropMessage
  | { type: "follow.set"; mode: FollowMode }
  | { type: "language.set"; language: Language }
  | DecorMessage;

export type ClientMessageType = ClientMessage["type"];

// ---------- Server -> client ----------

/**
 * Stable codes for the tower, chess, tree and browser refusals (and "Nothing to undo") that the headset
 * shows, so it can word them in state.language. `reason` stays English.
 */
export type ErrorCode =
  | "no_game"
  | "no_tower"
  | "game_over"
  | "not_your_turn"
  | "off_board"
  | "no_piece"
  | "illegal_move"
  | "king_in_check"
  | "nothing_to_undo"
  | "only_headset_grabs"
  | "block_moving"
  | "cannot_take"
  | "no_tree"
  | "too_many_trees"
  | "tree_overlap"
  | "too_many_ornaments"
  | "no_ornament"
  | "no_browser"
  // Props and dice (shared/props.ts).
  | PropErrorCode
  | "bad_url"
  | "no_decor"
  | "too_many_decor"
  | "decor_overlap"
  | "decor_too_big"
  | "not_a_frame"
  | "no_image";

/**
 * "error" goes only to the sender of a well-formed message the rules refused (e.g. an illegal
 * chess move). `code` is present for the refusals listed in ErrorCode.
 */
export type ServerMessage = { type: "state"; state: RoomState } | { type: "error"; reason: string; code?: ErrorCode };

// ---------- Validation ----------

type Obj = Record<string, unknown>;

const isObj = (v: unknown): v is Obj => typeof v === "object" && v !== null && !Array.isArray(v);
const isNum = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v);
const isStr = (v: unknown): v is string => typeof v === "string";
const isInt = (v: unknown): v is number => isNum(v) && Number.isInteger(v);
const HEX_COLOR = /^#[0-9a-fA-F]{6}$/;
/** A tree id in a tree message: a non-empty string. */
const isTreeId = (v: unknown): v is string => isStr(v) && v !== "";

function vec3(v: unknown): Vec3 | null {
  if (!isObj(v) || !isNum(v.x) || !isNum(v.y) || !isNum(v.z)) return null;
  return { x: v.x, y: v.y, z: v.z };
}

function nullableVec3(v: unknown): Vec3 | null | undefined {
  if (v === null) return null;
  const r = vec3(v);
  return r ?? undefined; // undefined = invalid
}

function hand(v: unknown): HandState | null {
  if (!isObj(v) || typeof v.pointing !== "boolean") return null;
  const indexTip = nullableVec3(v.indexTip);
  const target = nullableVec3(v.target);
  const palm = v.palm === undefined ? null : nullableVec3(v.palm);
  if (indexTip === undefined || target === undefined || palm === undefined) return null;
  const tl = v.targetLandmark;
  if (tl !== undefined && tl !== null && !(isStr(tl) && tl !== "")) return null;
  // targetTree is the server's (server/state.ts withTreePointing); one sent by a client is dropped here.
  const h: HandState = { indexTip, palm, pointing: v.pointing, target };
  if (isStr(tl) && target !== null) h.targetLandmark = tl.slice(0, MAX_NAME_LENGTH);
  return h;
}

function square(v: unknown): Square | null {
  if (!isObj(v) || !isNum(v.file) || !isNum(v.rank) || !onBoard(v.file, v.rank)) return null;
  return { file: v.file, rank: v.rank };
}

/**
 * Parse one incoming frame. Accepts a JSON string or an already-parsed value.
 * Returns null for anything malformed; the server ignores those.
 * Extra fields are dropped.
 */
export function parseClientMessage(raw: unknown): ClientMessage | null {
  let m: unknown = raw;
  if (typeof raw === "string") {
    try {
      m = JSON.parse(raw);
    } catch {
      return null;
    }
  }
  if (!isObj(m) || !isStr(m.type)) return null;
  if (isPropMessageType(m.type)) return parsePropMessage(m);
  if (m.type.startsWith("decor.")) return parseDecorMessage(m);

  switch (m.type) {
    case "cursor.set": {
      const p = vec3(m);
      return p ? { type: "cursor.set", ...p } : null;
    }
    case "bubble.set":
      return isStr(m.text) ? { type: "bubble.set", text: m.text.slice(0, MAX_BUBBLE_LENGTH) } : null;
    case "layers.set":
      return isNum(m.count) ? { type: "layers.set", count: m.count } : null;
    case "room.set":
      return isNum(m.width) && isNum(m.height) && isNum(m.depth)
        ? { type: "room.set", width: m.width, height: m.height, depth: m.depth }
        : null;
    case "object.add": {
      const p = vec3(m);
      if (!p) return null;
      if (m.size !== undefined && !(isNum(m.size) && m.size > 0)) return null;
      if (m.color !== undefined && !(isStr(m.color) && HEX_COLOR.test(m.color))) return null;
      const msg: ClientMessage = { type: "object.add", ...p };
      if (m.size !== undefined) msg.size = m.size as number;
      if (m.color !== undefined) msg.color = m.color as string;
      return msg;
    }
    case "object.remove":
      return isStr(m.id) ? { type: "object.remove", id: m.id } : null;
    case "objects.clear":
      return { type: "objects.clear" };
    case "landmark.add": {
      const p = vec3(m);
      if (!p || !isStr(m.name) || m.name.trim() === "") return null;
      if (!isNum(m.w) || !isNum(m.h) || m.w < 0 || m.h < 0) return null;
      if (m.d !== undefined && !(isNum(m.d) && m.d >= 0)) return null;
      if (m.kind !== undefined && !isLandmarkKind(m.kind)) return null;
      const lm: ClientMessage = { type: "landmark.add", name: m.name.trim().slice(0, MAX_NAME_LENGTH), ...p, w: m.w, h: m.h };
      if (m.d !== undefined) lm.d = m.d as number;
      if (m.kind !== undefined) lm.kind = m.kind as LandmarkKind;
      return lm;
    }
    case "landmark.remove":
      return isStr(m.id) ? { type: "landmark.remove", id: m.id } : null;
    case "landmark.update": {
      if (!isStr(m.id) || m.id === "") return null;
      const up: Extract<ClientMessage, { type: "landmark.update" }> = { type: "landmark.update", id: m.id };
      if (m.name !== undefined) {
        if (!isStr(m.name) || m.name.trim() === "") return null;
        up.name = m.name.trim().slice(0, MAX_NAME_LENGTH);
      }
      for (const k of ["x", "y", "z"] as const) {
        if (m[k] === undefined) continue;
        if (!isNum(m[k])) return null;
        up[k] = m[k] as number;
      }
      for (const k of ["w", "h", "d"] as const) {
        if (m[k] === undefined) continue;
        if (!isNum(m[k]) || (m[k] as number) < 0) return null;
        up[k] = m[k] as number;
      }
      return up;
    }
    case "headset.pose": {
      if (!isObj(m.head) || !isObj(m.hands)) return null;
      const pos = vec3(m.head.pos);
      const forward = vec3(m.head.forward);
      const left = hand(m.hands.left);
      const right = hand(m.hands.right);
      if (!pos || !forward || !left || !right) return null;
      return { type: "headset.pose", head: { pos, forward }, hands: { left, right } };
    }
    case "chess.start": {
      const p = vec3(m);
      if (!p) return null;
      if (m.yaw !== undefined && !isNum(m.yaw)) return null;
      return m.yaw === undefined ? { type: "chess.start", ...p } : { type: "chess.start", ...p, yaw: m.yaw as number };
    }
    case "chess.place": {
      const p = vec3(m);
      if (!p || !isNum(m.yaw)) return null;
      if (m.snap !== undefined && typeof m.snap !== "boolean") return null;
      return m.snap === undefined ? { type: "chess.place", ...p, yaw: m.yaw } : { type: "chess.place", ...p, yaw: m.yaw, snap: m.snap };
    }
    case "chess.move": {
      const from = square(m.from);
      const to = square(m.to);
      return from && to ? { type: "chess.move", from, to } : null;
    }
    case "chess.undo":
      return { type: "chess.undo" };
    case "chess.reset":
      return { type: "chess.reset" };
    case "chess.end":
      return { type: "chess.end" };
    case "tower.start": {
      const p = vec3(m);
      if (!p) return null;
      if (m.yaw !== undefined && !isNum(m.yaw)) return null;
      if (m.levels !== undefined && !(isInt(m.levels) && m.levels >= MIN_TOWER_LEVELS && m.levels <= MAX_TOWER_LEVELS)) return null;
      const msg: ClientMessage = { type: "tower.start", ...p };
      if (m.yaw !== undefined) msg.yaw = m.yaw as number;
      if (m.levels !== undefined) msg.levels = m.levels as number;
      return msg;
    }
    case "tower.pull":
      return isStr(m.id) && m.id !== "" ? { type: "tower.pull", id: m.id } : null;
    case "tower.grab":
      return isStr(m.id) && m.id !== "" ? { type: "tower.grab", id: m.id } : null;
    case "tower.drag":
      return isNum(m.dx) && isNum(m.dy) && isNum(m.dz) ? { type: "tower.drag", dx: m.dx, dy: m.dy, dz: m.dz } : null;
    case "tower.release":
      return { type: "tower.release" };
    case "tower.reset":
      return { type: "tower.reset" };
    case "tower.end":
      return { type: "tower.end" };
    case "tree.place":
    case "tree.move": {
      const p = vec3(m);
      if (!p) return null;
      if (m.height !== undefined && !(isNum(m.height) && m.height > 0)) return null;
      const h = m.height === undefined ? {} : { height: m.height as number };
      if (m.type === "tree.place") return { type: "tree.place", ...p, ...h };
      return isTreeId(m.tree) ? { type: "tree.move", tree: m.tree, ...p, ...h } : null;
    }
    case "tree.remove":
      return isTreeId(m.tree) ? { type: "tree.remove", tree: m.tree } : null;
    case "tree.ornament.add": {
      // No kind (older clients): a ball.
      const kind = m.kind ?? "ball";
      if (!isTreeId(m.tree) || !isOrnamentKind(kind) || !isColorFor(kind, m.color) || !isNum(m.angle) || !isNum(m.t)) return null;
      return { type: "tree.ornament.add", tree: m.tree, kind, color: m.color, angle: m.angle, t: m.t } as ClientMessage;
    }
    case "tree.ornament.remove":
      return isTreeId(m.tree) && isStr(m.id) && m.id !== "" ? { type: "tree.ornament.remove", tree: m.tree, id: m.id } : null;
    case "tree.ornaments.clear":
      if (!isTreeId(m.tree)) return null;
      if (m.kind === undefined) return { type: "tree.ornaments.clear", tree: m.tree };
      return isOrnamentKind(m.kind) ? { type: "tree.ornaments.clear", tree: m.tree, kind: m.kind } : null;
    case "tree.lights":
      return isTreeId(m.tree) && isTreeLights(m.mode) ? { type: "tree.lights", tree: m.tree, mode: m.mode } : null;
    case "tree.star":
      return isTreeId(m.tree) && typeof m.on === "boolean" ? { type: "tree.star", tree: m.tree, on: m.on } : null;
    case "browser.open": {
      if (m.url !== undefined && !isStr(m.url)) return null;
      const hasPos = m.x !== undefined || m.y !== undefined || m.z !== undefined;
      const p = hasPos ? vec3(m) : null;
      if (hasPos && !p) return null;
      const msg: ClientMessage = { type: "browser.open" };
      if (m.url !== undefined) msg.url = m.url as string;
      if (p) Object.assign(msg, p);
      return msg;
    }
    case "browser.navigate":
      return isStr(m.url) ? { type: "browser.navigate", url: m.url } : null;
    case "browser.place": {
      const p = vec3(m);
      return p ? { type: "browser.place", ...p } : null;
    }
    case "browser.location":
      return isStr(m.url) && isStr(m.title) && isInt(m.seq)
        ? { type: "browser.location", url: m.url, title: m.title.slice(0, MAX_TITLE_LENGTH), seq: m.seq }
        : null;
    case "browser.close":
      return { type: "browser.close" };
    case "placement.undo":
      return { type: "placement.undo" };
    case "follow.set":
      return isStr(m.mode) && (FOLLOW_MODES as readonly string[]).includes(m.mode)
        ? { type: "follow.set", mode: m.mode as FollowMode }
        : null;
    case "language.set":
      return isStr(m.language) && (LANGUAGES as readonly string[]).includes(m.language)
        ? { type: "language.set", language: m.language as Language }
        : null;
    default:
      return null;
  }
}
