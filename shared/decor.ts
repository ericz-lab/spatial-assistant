// Wall decorations (pure): picture frames, Christmas wreaths, wall clocks, Chinese knots, 福 signs,
// Christmas stockings and bunting. See docs/protocol.md "墙面挂饰坐标" and "decor".
//
// Every item hangs flat on one of the four walls. Its position is given in wall coordinates:
//   wall  "back" (z = depth), "front" (z = 0), "left" (x = 0) or "right" (x = width)
//   u     the room coordinate along the wall: x on the back and front walls, z on the left and right walls
//   y     the height of the item's centre
// w × h is its outer size along the wall (w horizontal, h vertical) and d how far it stands out from the wall
// into the room, all metres. The back of the item touches the wall plane; its front face is d into the room.
// Sizes are real-world sizes, fixed per kind and size class (small / medium / large); a frame's shape also
// follows its picture (aspect) and its mat.
//
// Seen by someone standing in the room facing the wall, "right" is:
//   back +x, front −x, left +z, right −z
// and the inward normal (from the wall into the room) is:
//   back (0,0,−1), front (0,0,+1), left (+1,0,0), right (−1,0,0)

import { clamp, normalize, type Room, type Vec3 } from "./coords";

export const DECOR_KINDS = ["frame", "wreath", "clock", "knot", "fu", "stocking", "bunting"] as const;
export type DecorKind = (typeof DECOR_KINDS)[number];
export const isDecorKind = (v: unknown): v is DecorKind => typeof v === "string" && (DECOR_KINDS as readonly string[]).includes(v);

export const DECOR_WALLS = ["back", "front", "left", "right"] as const;
export type DecorWall = (typeof DECOR_WALLS)[number];
export const isDecorWall = (v: unknown): v is DecorWall => typeof v === "string" && (DECOR_WALLS as readonly string[]).includes(v);

export const DECOR_SIZES = ["small", "medium", "large"] as const;
export type DecorSize = (typeof DECOR_SIZES)[number];
export const isDecorSize = (v: unknown): v is DecorSize => typeof v === "string" && (DECOR_SIZES as readonly string[]).includes(v);

/** Frame moulding finishes. */
export const FRAME_STYLES = ["wood", "black", "gold", "white"] as const;
export type FrameStyle = (typeof FRAME_STYLES)[number];
export const isFrameStyle = (v: unknown): v is FrameStyle => typeof v === "string" && (FRAME_STYLES as readonly string[]).includes(v);

/** How many decorations the room holds at most. */
export const MAX_DECOR = 60;
export const DEFAULT_DECOR_SIZE: DecorSize = "medium";
export const DEFAULT_FRAME_STYLE: FrameStyle = "wood";
/** Picture width / height of a frame that has never had a picture (portrait 3:4). */
export const DEFAULT_FRAME_ASPECT = 0.75;
/** A picture's aspect is clamped to this range before the frame takes it (very long panoramas stay framable). */
export const MIN_FRAME_ASPECT = 0.25;
export const MAX_FRAME_ASPECT = 4;

/** English names, used for "Frame 1", "Chinese Knot 2", ... and in the console. */
export const DECOR_LABELS: Record<DecorKind, string> = {
  frame: "Frame",
  wreath: "Wreath",
  clock: "Clock",
  knot: "Chinese Knot",
  fu: "Fu Sign",
  stocking: "Stocking",
  bunting: "Bunting",
};

export const WALL_LABELS: Record<DecorWall, string> = {
  back: "back wall",
  front: "front wall",
  left: "left wall",
  right: "right wall",
};

/** w × h along the wall, d out from it (metres). */
export interface DecorDims {
  w: number;
  h: number;
  d: number;
}

/**
 * Outer sizes of every kind except the frame (whose shape follows its picture, frameGeometry), per size class.
 * wreath: outer diameter of the ring (w = h). clock: diameter of the case. knot: the knot's width, h from the
 * top of the hanging loop to the end of the tassel. fu: the diamond's diagonals (a square turned 45°).
 * stocking: cuff width × hanging loop to heel/toe bottom. bunting: the distance between the two ends × (sag +
 * flag height).
 */
export const DECOR_DIMS: Record<Exclude<DecorKind, "frame">, Record<DecorSize, DecorDims>> = {
  wreath: { small: { w: 0.3, h: 0.3, d: 0.08 }, medium: { w: 0.45, h: 0.45, d: 0.1 }, large: { w: 0.6, h: 0.6, d: 0.12 } },
  clock: { small: { w: 0.25, h: 0.25, d: 0.04 }, medium: { w: 0.3, h: 0.3, d: 0.045 }, large: { w: 0.4, h: 0.4, d: 0.05 } },
  knot: { small: { w: 0.14, h: 0.4, d: 0.02 }, medium: { w: 0.2, h: 0.6, d: 0.02 }, large: { w: 0.28, h: 0.85, d: 0.025 } },
  fu: { small: { w: 0.3, h: 0.3, d: 0.002 }, medium: { w: 0.42, h: 0.42, d: 0.002 }, large: { w: 0.6, h: 0.6, d: 0.002 } },
  stocking: { small: { w: 0.18, h: 0.3, d: 0.06 }, medium: { w: 0.25, h: 0.45, d: 0.07 }, large: { w: 0.32, h: 0.6, d: 0.08 } },
  bunting: { small: { w: 1.2, h: 0.28, d: 0.01 }, medium: { w: 2, h: 0.34, d: 0.01 }, large: { w: 3, h: 0.42, d: 0.01 } },
};

// ---------- Frames ----------

/** Outer long side of a frame per size class (the other side follows the picture). */
export const FRAME_LONG_SIDE: Record<DecorSize, number> = { small: 0.3, medium: 0.5, large: 0.8 };
/** Width of the moulding (the frame's own border, seen from the front). */
export const FRAME_MOULDING: Record<DecorSize, number> = { small: 0.02, medium: 0.03, large: 0.04 };
/** Width of the white mat (passe-partout) between the moulding and the picture, when the frame has one. */
export const FRAME_MAT: Record<DecorSize, number> = { small: 0.03, medium: 0.05, large: 0.07 };
/** How far the frame stands out from the wall. */
export const FRAME_DEPTH: Record<DecorSize, number> = { small: 0.02, medium: 0.025, large: 0.03 };

export interface FrameGeometry extends DecorDims {
  /** Moulding width and mat width (0 without a mat). */
  moulding: number;
  mat: number;
  /** The opening that shows the picture: (w − 2·(moulding + mat)) × (h − 2·(moulding + mat)), the picture's aspect. */
  openingW: number;
  openingH: number;
}

export const clampFrameAspect = (a: number) => clamp(Number.isFinite(a) && a > 0 ? a : DEFAULT_FRAME_ASPECT, MIN_FRAME_ASPECT, MAX_FRAME_ASPECT);

/**
 * The frame's outer size and border widths. The outer long side is FRAME_LONG_SIDE[size]; the opening has the
 * picture's aspect (width / height): with b = moulding + mat, a landscape picture (aspect ≥ 1) gives w = L,
 * openingW = L − 2b, openingH = openingW / aspect, h = openingH + 2b; a portrait one h = L, openingH = L − 2b,
 * openingW = openingH · aspect, w = openingW + 2b.
 */
export function frameGeometry(size: DecorSize, aspect: number, mat: boolean): FrameGeometry {
  const a = clampFrameAspect(aspect);
  const L = FRAME_LONG_SIDE[size];
  const moulding = FRAME_MOULDING[size];
  const m = mat ? FRAME_MAT[size] : 0;
  const b = moulding + m;
  let openingW: number;
  let openingH: number;
  if (a >= 1) {
    openingW = L - 2 * b;
    openingH = openingW / a;
  } else {
    openingH = L - 2 * b;
    openingW = openingH * a;
  }
  return { w: openingW + 2 * b, h: openingH + 2 * b, d: FRAME_DEPTH[size], moulding, mat: m, openingW, openingH };
}

/** Outer size of any kind. Frames need their aspect and mat (defaults: DEFAULT_FRAME_ASPECT, no mat). */
export function decorDims(kind: DecorKind, size: DecorSize, frame?: { aspect: number; mat: boolean }): DecorDims {
  if (kind === "frame") {
    const g = frameGeometry(size, frame?.aspect ?? DEFAULT_FRAME_ASPECT, frame?.mat ?? false);
    return { w: g.w, h: g.h, d: g.d };
  }
  return { ...DECOR_DIMS[kind][size] };
}

// ---------- Bunting ----------

/** Flags per size class; every flag is a triangle BUNTING_FLAG_W wide (top edge) and BUNTING_FLAG_H tall. */
export const BUNTING_FLAGS: Record<DecorSize, number> = { small: 7, medium: 12, large: 18 };
export const BUNTING_FLAG_W = 0.14;
export const BUNTING_FLAG_H = 0.18;
/** How far the cord sags at its middle below its two ends. h = sag + BUNTING_FLAG_H. */
export const BUNTING_SAG: Record<DecorSize, number> = { small: 0.1, medium: 0.16, large: 0.24 };
/** Flag colours, repeating from the left end (as seen facing the wall): red, gold, green, blue, white. */
export const BUNTING_COLORS = ["#d62828", "#e3a400", "#2a9d4b", "#1f5fd6", "#f5f5f0"] as const;
/** Points of the drawn cord (segments + 1). */
export const BUNTING_CORD_SEGMENTS = 24;

// ---------- State ----------

interface DecorCommon {
  /** Stable id, made by the server ("decor-…"). */
  id: string;
  /** "Frame 1", "Wreath 2", ...: per kind, the smallest N no other item of that kind has (decorName). */
  name: string;
  wall: DecorWall;
  /** Centre along the wall (x on back / front, z on left / right). */
  u: number;
  /** Height of the centre. */
  y: number;
  /** Outer size along the wall and out from it, from kind + size (+ aspect and mat for frames). */
  w: number;
  h: number;
  d: number;
  size: DecorSize;
}

export interface FrameDecor extends DecorCommon {
  kind: "frame";
  style: FrameStyle;
  /** A white mat (passe-partout) between moulding and picture. */
  mat: boolean;
  /** Picture id in the server's picture store (GET /images/<id>), or null for an empty frame. */
  image: string | null;
  /** Picture width / height (upright), clamped to MIN..MAX_FRAME_ASPECT; DEFAULT_FRAME_ASPECT before any picture. */
  aspect: number;
}

export interface PlainDecor extends DecorCommon {
  kind: Exclude<DecorKind, "frame">;
}

export type Decor = FrameDecor | PlainDecor;

/** Picture ids: the first 24 hex digits of the SHA-256 of the picture's bytes. */
export const IMAGE_ID_PATTERN = /^[0-9a-f]{24}$/;
export const isImageId = (v: unknown): v is string => typeof v === "string" && IMAGE_ID_PATTERN.test(v);

// ---------- Walls ----------

/** Length of the wall along u. */
export function wallLength(wall: DecorWall, room: Room): number {
  return wall === "back" || wall === "front" ? room.width : room.depth;
}

/** Unit normal pointing from the wall into the room. */
export function wallNormal(wall: DecorWall): Vec3 {
  switch (wall) {
    case "back":
      return { x: 0, y: 0, z: -1 };
    case "front":
      return { x: 0, y: 0, z: 1 };
    case "left":
      return { x: 1, y: 0, z: 0 };
    case "right":
      return { x: -1, y: 0, z: 0 };
  }
}

/** Unit "right" as seen by someone in the room facing the wall. */
export function wallRight(wall: DecorWall): Vec3 {
  switch (wall) {
    case "back":
      return { x: 1, y: 0, z: 0 };
    case "front":
      return { x: -1, y: 0, z: 0 };
    case "left":
      return { x: 0, y: 0, z: 1 };
    case "right":
      return { x: 0, y: 0, z: -1 };
  }
}

/** The room point at (u, y) on the wall, `out` metres into the room (0: on the wall plane). */
export function wallPoint(wall: DecorWall, u: number, y: number, room: Room, out = 0): Vec3 {
  switch (wall) {
    case "back":
      return { x: u, y, z: room.depth - out };
    case "front":
      return { x: u, y, z: out };
    case "left":
      return { x: out, y, z: u };
    case "right":
      return { x: room.width - out, y, z: u };
  }
}

/** A room point in that wall's coordinates: u and y, and how far it is from the wall into the room. */
export function wallCoords(wall: DecorWall, p: Vec3, room: Room): { u: number; y: number; out: number } {
  switch (wall) {
    case "back":
      return { u: p.x, y: p.y, out: room.depth - p.z };
    case "front":
      return { u: p.x, y: p.y, out: p.z };
    case "left":
      return { u: p.z, y: p.y, out: p.x };
    case "right":
      return { u: p.z, y: p.y, out: room.width - p.x };
  }
}

/** The wall nearest to a point (distance to the wall plane; ties go back, front, left, right). */
export function nearestWall(p: Vec3, room: Room): DecorWall {
  let best: DecorWall = "back";
  let bestD = Infinity;
  for (const w of DECOR_WALLS) {
    const d = Math.abs(wallCoords(w, p, room).out);
    if (d < bestD - 1e-12) {
      best = w;
      bestD = d;
    }
  }
  return best;
}

/** Whether a w × h item fits on the wall at all. */
export function fitsOnWall(wall: DecorWall, w: number, h: number, room: Room): boolean {
  return w <= wallLength(wall, room) + 1e-9 && h <= room.height + 1e-9;
}

/**
 * (u, y) moved the least so the whole w × h item is on the wall: u in [w/2, length − w/2], y in [h/2, height −
 * h/2]. Along a side the item does not fit it is centred.
 */
export function clampOnWall(wall: DecorWall, u: number, y: number, w: number, h: number, room: Room): { u: number; y: number } {
  const len = wallLength(wall, room);
  const cu = len >= w ? clamp(u, w / 2, len - w / 2) : len / 2;
  const cy = room.height >= h ? clamp(y, h / 2, room.height - h / 2) : room.height / 2;
  return { u: cu, y: cy };
}

// ---------- Items ----------

type Placed = Pick<DecorCommon, "wall" | "u" | "y" | "w" | "h" | "d">;

/** Centre of the item on the wall plane (its back). Its front face is at decorCenter + d·wallNormal. */
export function decorCenter(item: Placed, room: Room): Vec3 {
  return wallPoint(item.wall, item.u, item.y, room);
}

/** The four outer corners on the wall plane, as seen facing the wall: top-left, top-right, bottom-right, bottom-left. */
export function decorCorners(item: Placed, room: Room, out = 0): [Vec3, Vec3, Vec3, Vec3] {
  const r = wallRight(item.wall);
  const sgn = r.x + r.z; // +1 when u grows to the right (back, left), −1 when it grows to the left (front, right)
  const left = item.u - (sgn * item.w) / 2;
  const right = item.u + (sgn * item.w) / 2;
  const top = item.y + item.h / 2;
  const bottom = item.y - item.h / 2;
  const p = (u: number, y: number) => wallPoint(item.wall, u, y, room, out);
  return [p(left, top), p(right, top), p(right, bottom), p(left, bottom)];
}

/** Axis-aligned box the item fills (on the wall plane out to d into the room), for the console's views. */
export function decorBox(item: Placed, room: Room): { min: Vec3; max: Vec3 } {
  const a = wallPoint(item.wall, item.u - item.w / 2, item.y - item.h / 2, room, 0);
  const b = wallPoint(item.wall, item.u + item.w / 2, item.y + item.h / 2, room, item.d);
  return {
    min: { x: Math.min(a.x, b.x), y: Math.min(a.y, b.y), z: Math.min(a.z, b.z) },
    max: { x: Math.max(a.x, b.x), y: Math.max(a.y, b.y), z: Math.max(a.z, b.z) },
  };
}

/** Whether two items overlap: same wall and their w × h rectangles share area (touching is allowed). */
export function decorOverlap(a: Placed, b: Placed): boolean {
  if (a.wall !== b.wall) return false;
  return Math.abs(a.u - b.u) < (a.w + b.w) / 2 - 1e-9 && Math.abs(a.y - b.y) < (a.h + b.h) / 2 - 1e-9;
}

/** The first item in `others` that `item` would overlap, or undefined. */
export function overlappingDecor<T extends Placed>(item: Placed, others: readonly T[]): T | undefined {
  return others.find((o) => decorOverlap(item, o));
}

/**
 * The item a room point is on: the newest one whose box (decorBox) grown by `tol` on every side contains p, or
 * null. For a click in the console: a Front view click on the back wall's layer, a Top view click near a side
 * wall, or a point on the wall the headset reports.
 */
export function decorAt<T extends Placed>(items: readonly T[], room: Room, p: Vec3, tol = 0.02): T | null {
  for (let i = items.length - 1; i >= 0; i--) {
    const it = items[i]!;
    const { min, max } = decorBox(it, room);
    if (
      p.x >= min.x - tol && p.x <= max.x + tol &&
      p.y >= min.y - tol && p.y <= max.y + tol &&
      p.z >= min.z - tol && p.z <= max.z + tol
    ) {
      return it;
    }
  }
  return null;
}

/**
 * Where a ray (origin o, direction dir, need not be unit) first meets an item's front face (the w × h rectangle d
 * into the room), coming from the room side. Returns the nearest item with the distance along the unit
 * direction, the point and its (u, y) on the wall, or null.
 */
export function rayDecorHit<T extends Placed>(
  o: Vec3,
  dir: Vec3,
  items: readonly T[],
  room: Room,
): { item: T; dist: number; point: Vec3; u: number; y: number } | null {
  const u = normalize(dir);
  let best: { item: T; dist: number; point: Vec3; u: number; y: number } | null = null;
  for (const it of items) {
    const n = wallNormal(it.wall);
    const denom = u.x * n.x + u.y * n.y + u.z * n.z;
    if (denom >= -1e-12) continue; // parallel, or going away from the wall
    const out = wallCoords(it.wall, o, room).out;
    const s = (out - it.d) / -denom;
    if (s < 0) continue;
    const p = { x: o.x + s * u.x, y: o.y + s * u.y, z: o.z + s * u.z };
    const c = wallCoords(it.wall, p, room);
    if (Math.abs(c.u - it.u) > it.w / 2 + 1e-9 || Math.abs(c.y - it.y) > it.h / 2 + 1e-9) continue;
    if (!best || s < best.dist) best = { item: it, dist: s, point: p, u: c.u, y: c.y };
  }
  return best;
}

/** The name of the next item of that kind: "<label> N" with N the smallest positive number not in use. */
export function decorName(kind: DecorKind, items: readonly { name: string }[]): string {
  const used = new Set(items.map((d) => d.name));
  let n = 1;
  while (used.has(`${DECOR_LABELS[kind]} ${n}`)) n += 1;
  return `${DECOR_LABELS[kind]} ${n}`;
}

/** The outer size an item should have now (frames: from aspect and mat). */
export function dimsOf(item: Pick<Decor, "kind" | "size"> & { aspect?: number; mat?: boolean }): DecorDims {
  return item.kind === "frame"
    ? decorDims("frame", item.size, { aspect: item.aspect ?? DEFAULT_FRAME_ASPECT, mat: item.mat ?? false })
    : decorDims(item.kind, item.size);
}

/** The item with its size recomputed and moved onto the wall (room.set, a loaded layout). */
export function refitDecor<T extends Decor>(item: T, room: Room): T {
  const dims = dimsOf(item);
  return { ...item, ...dims, ...clampOnWall(item.wall, item.u, item.y, dims.w, dims.h, room) };
}

/** The frame's border widths and opening, for drawing. */
export function frameGeometryOf(f: Pick<FrameDecor, "size" | "aspect" | "mat">): FrameGeometry {
  return frameGeometry(f.size, f.aspect, f.mat);
}

/**
 * The bunting's cord, BUNTING_CORD_SEGMENTS + 1 points from the left end to the right end (as seen facing the
 * wall), on the wall plane: with s from −w/2 to w/2 the offset to the right of the centre, the cord is at height
 * top − sag·(1 − (2s/w)²), top = y + h/2.
 */
export function buntingCord(item: Placed & { size: DecorSize }, room: Room, out = 0): Vec3[] {
  const pts: Vec3[] = [];
  for (let i = 0; i <= BUNTING_CORD_SEGMENTS; i++) {
    const s = -item.w / 2 + (i / BUNTING_CORD_SEGMENTS) * item.w;
    pts.push(buntingPoint(item, s, room, out));
  }
  return pts;
}

/** Height of the cord at s (metres to the right of the centre, as seen facing the wall). */
export function buntingCordY(item: Pick<Placed, "y" | "w" | "h"> & { size: DecorSize }, s: number): number {
  const top = item.y + item.h / 2;
  const k = (2 * s) / item.w;
  return top - BUNTING_SAG[item.size] * (1 - k * k);
}

function buntingPoint(item: Placed & { size: DecorSize }, s: number, room: Room, out: number): Vec3 {
  const r = wallRight(item.wall);
  const sgn = r.x + r.z;
  return wallPoint(item.wall, item.u + sgn * s, buntingCordY(item, s), room, out);
}

/**
 * The flags, from the left end: flag i's top edge is centred at s_i = −w/2 + (i + ½)·w/n (n = BUNTING_FLAGS)
 * and runs along the cord from s_i − FLAG_W/2 to s_i + FLAG_W/2 (both corners on the cord, so flags tilt with
 * it); its tip is BUNTING_FLAG_H straight below the cord at s_i. Colours repeat BUNTING_COLORS.
 */
export function buntingFlags(
  item: Placed & { size: DecorSize },
  room: Room,
  out = 0,
): Array<{ topLeft: Vec3; topRight: Vec3; tip: Vec3; color: string }> {
  const n = BUNTING_FLAGS[item.size];
  const flags: Array<{ topLeft: Vec3; topRight: Vec3; tip: Vec3; color: string }> = [];
  for (let i = 0; i < n; i++) {
    const s = -item.w / 2 + ((i + 0.5) * item.w) / n;
    const mid = buntingPoint(item, s, room, out);
    flags.push({
      topLeft: buntingPoint(item, s - BUNTING_FLAG_W / 2, room, out),
      topRight: buntingPoint(item, s + BUNTING_FLAG_W / 2, room, out),
      tip: { ...mid, y: mid.y - BUNTING_FLAG_H },
      color: BUNTING_COLORS[i % BUNTING_COLORS.length]!,
    });
  }
  return flags;
}

/** Text for the / page and the console, e.g. "Frame 1 on the back wall at 1.20 m, 1.50 m high (medium, wood, with a picture)". */
export function decorSummary(item: Decor): string {
  const extra = item.kind === "frame" ? `, ${item.style}${item.mat ? ", mat" : ""}, ${item.image ? "with a picture" : "empty"}` : "";
  return `${item.name} on the ${WALL_LABELS[item.wall]} at ${item.u.toFixed(2)} m, ${item.y.toFixed(2)} m high (${item.size}${extra})`;
}

// ---------- Validation ----------

const isNum = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v);

/**
 * A decoration read back from disk (or anywhere untrusted): null when id, name, kind, wall or u / y are missing
 * or wrong. A missing or unknown size is medium, a frame's unknown style wood, mat false, image null unless a
 * valid id, aspect the default unless a positive number. Size and position are recomputed for `room`.
 */
export function normalizeDecor(v: unknown, room: Room): Decor | null {
  if (typeof v !== "object" || v === null || Array.isArray(v)) return null;
  const o = v as Record<string, unknown>;
  if (typeof o.id !== "string" || o.id === "" || typeof o.name !== "string" || o.name === "") return null;
  if (!isDecorKind(o.kind) || !isDecorWall(o.wall) || !isNum(o.u) || !isNum(o.y)) return null;
  const size = isDecorSize(o.size) ? o.size : DEFAULT_DECOR_SIZE;
  const common = { id: o.id, name: o.name, wall: o.wall, u: o.u, y: o.y, w: 0, h: 0, d: 0, size };
  const item: Decor =
    o.kind === "frame"
      ? {
          ...common,
          kind: "frame",
          style: isFrameStyle(o.style) ? o.style : DEFAULT_FRAME_STYLE,
          mat: o.mat === true,
          image: isImageId(o.image) ? o.image : null,
          aspect: isNum(o.aspect) && o.aspect > 0 ? clampFrameAspect(o.aspect) : DEFAULT_FRAME_ASPECT,
        }
      : { ...common, kind: o.kind };
  return refitDecor(item, room);
}

// ---------- Messages ----------

export type DecorMessage =
  | {
      type: "decor.add";
      kind: DecorKind;
      x: number;
      y: number;
      z: number;
      wall?: DecorWall;
      size?: DecorSize;
      style?: FrameStyle;
      mat?: boolean;
      image?: string;
    }
  | { type: "decor.move"; id: string; x: number; y: number; z: number; wall?: DecorWall }
  | { type: "decor.resize"; id: string; size: DecorSize }
  | { type: "decor.style"; id: string; style?: FrameStyle; mat?: boolean }
  | { type: "decor.image"; id: string; image: string | null }
  | { type: "decor.remove"; id: string }
  | { type: "decor.clear" };

const isId = (v: unknown): v is string => typeof v === "string" && v !== "";

/** Parse a decor.* message (already JSON-parsed, with a string type); null when malformed. Extra fields are dropped. */
export function parseDecorMessage(m: Record<string, unknown>): DecorMessage | null {
  const p = isNum(m.x) && isNum(m.y) && isNum(m.z) ? { x: m.x, y: m.y, z: m.z } : null;
  if (m.wall !== undefined && !isDecorWall(m.wall)) return null;
  const wall = m.wall === undefined ? {} : { wall: m.wall as DecorWall };
  switch (m.type) {
    case "decor.add": {
      if (!isDecorKind(m.kind) || !p) return null;
      if (m.size !== undefined && !isDecorSize(m.size)) return null;
      if (m.style !== undefined && !isFrameStyle(m.style)) return null;
      if (m.mat !== undefined && typeof m.mat !== "boolean") return null;
      if (m.image !== undefined && m.image !== null && !isImageId(m.image)) return null;
      const msg: DecorMessage = { type: "decor.add", kind: m.kind, ...p, ...wall };
      if (m.size !== undefined) msg.size = m.size as DecorSize;
      if (m.style !== undefined) msg.style = m.style as FrameStyle;
      if (m.mat !== undefined) msg.mat = m.mat as boolean;
      if (typeof m.image === "string") msg.image = m.image;
      return msg;
    }
    case "decor.move":
      return isId(m.id) && p ? { type: "decor.move", id: m.id, ...p, ...wall } : null;
    case "decor.resize":
      return isId(m.id) && isDecorSize(m.size) ? { type: "decor.resize", id: m.id, size: m.size } : null;
    case "decor.style": {
      if (!isId(m.id)) return null;
      if (m.style !== undefined && !isFrameStyle(m.style)) return null;
      if (m.mat !== undefined && typeof m.mat !== "boolean") return null;
      if (m.style === undefined && m.mat === undefined) return null;
      const msg: DecorMessage = { type: "decor.style", id: m.id };
      if (m.style !== undefined) msg.style = m.style as FrameStyle;
      if (m.mat !== undefined) msg.mat = m.mat as boolean;
      return msg;
    }
    case "decor.image":
      if (!isId(m.id) || !(m.image === null || isImageId(m.image))) return null;
      return { type: "decor.image", id: m.id, image: m.image as string | null };
    case "decor.remove":
      return isId(m.id) ? { type: "decor.remove", id: m.id } : null;
    case "decor.clear":
      return { type: "decor.clear" };
    default:
      return null;
  }
}
