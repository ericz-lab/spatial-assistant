// Room coordinate convention (see docs/protocol.md):
// - The room is a box measured in metres.
// - Origin is the front-left-floor corner.
// - x points right (width), y points up (height), z points away from the front (depth).
// - The box is sliced along z into N layers. Layer i (1-based) is the slab
//   (i-1)*depth/N .. i*depth/N; its centre is z = (i - 0.5) * depth / N.
// - The console grid shows one layer as seen from the front: u (0..1) goes left
//   to right, v (0..1) goes top to bottom. x = u * width, y = (1 - v) * height.

export interface Vec3 {
  x: number;
  y: number;
  z: number;
}

export interface Room {
  width: number;
  height: number;
  depth: number;
}

export const DEFAULT_ROOM: Room = { width: 4, height: 2.5, depth: 4 };
export const DEFAULT_LAYER_COUNT = 32;
export const MIN_LAYERS = 1;
export const MAX_LAYERS = 64;
export const MIN_ROOM_SIZE = 0.5;
export const MAX_ROOM_SIZE = 50;

/** Within this half-angle of the head's forward vector a point counts as "Likely in view". */
export const IN_VIEW_HALF_ANGLE_DEG = 45;
/** "Come back to me" puts the cursor this far in front of the head. */
export const COME_BACK_DISTANCE = 0.6;

export function clamp(v: number, lo: number, hi: number): number {
  return Math.min(hi, Math.max(lo, v));
}

export function clampLayerCount(n: number): number {
  return clamp(Math.round(n), MIN_LAYERS, MAX_LAYERS);
}

export function layerThickness(room: Room, layerCount: number): number {
  return room.depth / layerCount;
}

/** Centre depth of a 1-based layer. Out-of-range layers are clamped. */
export function layerCenterZ(layer: number, room: Room, layerCount: number): number {
  const i = clamp(Math.round(layer), 1, layerCount);
  return ((i - 0.5) * room.depth) / layerCount;
}

/** 1-based layer containing depth z. Points outside the box map to the nearest layer. */
export function zToLayer(z: number, room: Room, layerCount: number): number {
  if (!(room.depth > 0)) return 1;
  const i = Math.floor((z / room.depth) * layerCount) + 1;
  return clamp(i, 1, layerCount);
}

/**
 * First and last layer a box spans, given its centre depth z and its depth d
 * (d = 0: just the layer containing z). Used for landmarks.
 */
export function layerSpan(z: number, d: number, room: Room, layerCount: number): { first: number; last: number } {
  const half = Math.max(0, d) / 2;
  if (half === 0) {
    const l = zToLayer(z, room, layerCount);
    return { first: l, last: l };
  }
  // A face lying exactly on a layer boundary does not reach into the next layer.
  const t = room.depth / layerCount;
  const first = zToLayer(z - half, room, layerCount);
  const lastRaw = Math.ceil((z + half) / t - 1e-9);
  return { first, last: clamp(Math.max(first, lastRaw), 1, layerCount) };
}

/** Console grid click (u,v in 0..1, v from the top) to room x,y. */
export function uvToXY(u: number, v: number, room: Room): { x: number; y: number } {
  return { x: clamp(u, 0, 1) * room.width, y: (1 - clamp(v, 0, 1)) * room.height };
}

/** Room x,y to console grid u,v (inverse of uvToXY, not clamped). */
export function xyToUV(x: number, y: number, room: Room): { u: number; v: number } {
  return { u: x / room.width, v: 1 - y / room.height };
}

export function clampToRoom(p: Vec3, room: Room): Vec3 {
  return {
    x: clamp(p.x, 0, room.width),
    y: clamp(p.y, 0, room.height),
    z: clamp(p.z, 0, room.depth),
  };
}

export function isInsideRoom(p: Vec3, room: Room): boolean {
  return p.x >= 0 && p.x <= room.width && p.y >= 0 && p.y <= room.height && p.z >= 0 && p.z <= room.depth;
}

export function sub(a: Vec3, b: Vec3): Vec3 {
  return { x: a.x - b.x, y: a.y - b.y, z: a.z - b.z };
}

export function add(a: Vec3, b: Vec3): Vec3 {
  return { x: a.x + b.x, y: a.y + b.y, z: a.z + b.z };
}

export function scale(a: Vec3, s: number): Vec3 {
  return { x: a.x * s, y: a.y * s, z: a.z * s };
}

export function dot(a: Vec3, b: Vec3): number {
  return a.x * b.x + a.y * b.y + a.z * b.z;
}

export function length(a: Vec3): number {
  return Math.sqrt(dot(a, a));
}

export function distance(a: Vec3, b: Vec3): number {
  return length(sub(a, b));
}

export function normalize(a: Vec3): Vec3 {
  const l = length(a);
  return l > 0 ? scale(a, 1 / l) : { x: 0, y: 0, z: 1 };
}

/** Angle in degrees between the head's forward vector and the direction from head to point. */
export function angleFromForwardDeg(head: Vec3, forward: Vec3, point: Vec3): number {
  const to = sub(point, head);
  if (length(to) === 0) return 0;
  const c = clamp(dot(normalize(forward), normalize(to)), -1, 1);
  return (Math.acos(c) * 180) / Math.PI;
}

export function isInView(head: Vec3, forward: Vec3, point: Vec3, halfAngleDeg = IN_VIEW_HALF_ANGLE_DEG): boolean {
  return angleFromForwardDeg(head, forward, point) <= halfAngleDeg;
}

export type Facing =
  | "front"
  | "front right"
  | "right"
  | "back right"
  | "back"
  | "back left"
  | "left"
  | "front left"
  | "up"
  | "down";

/** Directions around the horizon, clockwise seen from above, starting at front (-z). */
const HORIZON: Facing[] = ["front", "front right", "right", "back right", "back", "back left", "left", "front left"];

/**
 * Which way the head looks, in words. "up" / "down" when it looks more than 45°
 * above or below the horizon; otherwise one of eight 45° sectors around the
 * horizon, each centred on an axis or a diagonal. "front" is toward the z = 0
 * face (forward pointing to -z), "back" toward z = depth, "right" toward +x.
 */
export function facingLabel(forward: Vec3): Facing {
  const horiz = Math.hypot(forward.x, forward.z);
  if (Math.abs(forward.y) > horiz) return forward.y > 0 ? "up" : "down";
  // Azimuth measured from -z (front) toward +x (right).
  const az = Math.atan2(forward.x, -forward.z);
  const sector = Math.round(az / (Math.PI / 4));
  return HORIZON[((sector % 8) + 8) % 8]!;
}

/** Point `dist` metres in front of the head, clamped into the room. */
export function pointInFront(head: Vec3, forward: Vec3, room: Room, dist = COME_BACK_DISTANCE): Vec3 {
  return clampToRoom(add(head, scale(normalize(forward), dist)), room);
}

/**
 * Where a ray hits the room box. If the origin is inside, this is where the ray
 * leaves the box (the wall, floor or ceiling it points at). If the origin is
 * outside, this is where the ray enters. Returns null when it misses.
 */
export function rayBoxHit(origin: Vec3, dir: Vec3, room: Room): Vec3 | null {
  const d = normalize(dir);
  const min = [0, 0, 0];
  const max = [room.width, room.height, room.depth];
  const o = [origin.x, origin.y, origin.z];
  const v = [d.x, d.y, d.z];
  let tNear = -Infinity;
  let tFar = Infinity;
  for (let i = 0; i < 3; i++) {
    const oi = o[i]!;
    const vi = v[i]!;
    const lo = min[i]!;
    const hi = max[i]!;
    if (Math.abs(vi) < 1e-12) {
      if (oi < lo || oi > hi) return null;
      continue;
    }
    let t1 = (lo - oi) / vi;
    let t2 = (hi - oi) / vi;
    if (t1 > t2) [t1, t2] = [t2, t1];
    tNear = Math.max(tNear, t1);
    tFar = Math.min(tFar, t2);
    if (tNear > tFar) return null;
  }
  if (tFar < 0) return null;
  const t = tNear >= 0 ? tNear : tFar;
  return clampToRoom(add(origin, scale(d, t)), room);
}

// ---------- Surfaces (tables and seats) ----------

/** The cursor floats at least this far above a table or seat top it is over (m). */
export const CURSOR_SURFACE_CLEARANCE = 0.08;
/**
 * The cursor's centre never goes below this height (m): the headset draws it as a
 * ball of radius 0.06 m that bobs 0.008 m (visionos/App/SpriteRenderer.swift), so at
 * 0.07 m it just clears the floor.
 */
export const CURSOR_MIN_Y = 0.07;

/** What the surface helpers need of a landmark (shared/protocol.ts Landmark fits). */
export interface SurfaceBox {
  name: string;
  kind?: string;
  x: number;
  y: number;
  z: number;
  w: number;
  h: number;
  d: number;
}

const AUTO_SURFACE_NAME = /^(Table|Seat) [1-9][0-9]*$/;

/**
 * Whether a landmark's top is something to stand things on: kind "table" or "seat",
 * or, with no kind (layouts saved before kind existed), the room scan's auto names
 * "Table N" / "Seat N".
 */
export function isSurface(lm: SurfaceBox): boolean {
  if (lm.kind !== undefined) return lm.kind === "table" || lm.kind === "seat";
  return AUTO_SURFACE_NAME.test(lm.name);
}

/** Height of a landmark box's top face. */
export function surfaceTop(lm: SurfaceBox): number {
  return lm.y + lm.h / 2;
}

/** The surface whose x/z footprint contains (x, z) (edges included); the highest top if several. */
export function surfaceAt<T extends SurfaceBox>(landmarks: readonly T[], x: number, z: number): T | null {
  let best: T | null = null;
  for (const lm of landmarks) {
    if (!isSurface(lm)) continue;
    if (Math.abs(x - lm.x) > lm.w / 2 || Math.abs(z - lm.z) > lm.d / 2) continue;
    if (!best || surfaceTop(lm) > surfaceTop(best)) best = lm;
  }
  return best;
}

/**
 * Distance along a unit ray from o to where it enters the landmark's box, or null when it
 * misses or o is inside the box.
 */
function rayEnterBox(o: Vec3, d: Vec3, lm: SurfaceBox): number | null {
  const lo = [lm.x - lm.w / 2, lm.y - lm.h / 2, lm.z - lm.d / 2];
  const hi = [lm.x + lm.w / 2, lm.y + lm.h / 2, lm.z + lm.d / 2];
  const oa = [o.x, o.y, o.z];
  const va = [d.x, d.y, d.z];
  let tNear = -Infinity;
  let tFar = Infinity;
  for (let i = 0; i < 3; i++) {
    const oi = oa[i]!;
    const vi = va[i]!;
    if (Math.abs(vi) < 1e-12) {
      if (oi < lo[i]! || oi > hi[i]!) return null;
      continue;
    }
    let t1 = (lo[i]! - oi) / vi;
    let t2 = (hi[i]! - oi) / vi;
    if (t1 > t2) [t1, t2] = [t2, t1];
    tNear = Math.max(tNear, t1);
    tFar = Math.min(tFar, t2);
    if (tNear > tFar) return null;
  }
  return tNear >= 0 ? tNear : null;
}

/**
 * Where a pointing finger's ray lands: the nearest table or seat box it enters (whole box,
 * any face), else where it hits the room box (rayBoxHit). Null when the ray misses the room.
 * Mirrors RoomMath.pointingHit; the headset reports `landmark.id` as the hand's targetLandmark.
 */
export function pointingHit<T extends SurfaceBox>(
  origin: Vec3,
  dir: Vec3,
  room: Room,
  landmarks: readonly T[],
): { target: Vec3; landmark: T | null } | null {
  const boxHit = rayBoxHit(origin, dir, room);
  if (!boxHit) return null;
  const d = normalize(dir);
  let best: { t: number; lm: T } | null = null;
  for (const lm of landmarks) {
    if (!isSurface(lm)) continue;
    const t = rayEnterBox(origin, d, lm);
    if (t !== null && (!best || t < best.t)) best = { t, lm };
  }
  if (!best) return { target: boxHit, landmark: null };
  return { target: clampToRoom(add(origin, scale(d, best.t)), room), landmark: best.lm };
}

/** Over a surface and lower than its top + CURSOR_SURFACE_CLEARANCE: raised to that height. */
export function liftAboveSurfaces(p: Vec3, landmarks: readonly SurfaceBox[]): Vec3 {
  const s = surfaceAt(landmarks, p.x, p.z);
  if (!s) return p;
  const minY = surfaceTop(s) + CURSOR_SURFACE_CLEARANCE;
  return p.y < minY ? { ...p, y: minY } : p;
}

/**
 * Where the cursor ends up when a client (or follow mode) puts it at p: clamped into
 * the room, at least CURSOR_MIN_Y above the floor, then lifted above any table or
 * seat it is over (never above the ceiling).
 */
export function placeCursor(p: Vec3, room: Room, landmarks: readonly SurfaceBox[]): Vec3 {
  const c = clampToRoom(p, room);
  const low = { ...c, y: Math.max(c.y, Math.min(CURSOR_MIN_Y, room.height)) };
  const lifted = liftAboveSurfaces(low, landmarks);
  return lifted.y > room.height ? { ...lifted, y: room.height } : lifted;
}

/** "Step the way I'm pointing" and the Nudge buttons move the cursor this far (RoomMath.stepDistance). */
export const STEP_DISTANCE = 0.3;
/** `closer` never brings the cursor nearer than this (horizontally) to the head. */
export const NUDGE_MIN_HEAD_DISTANCE = 0.3;

export type NudgeDirection = "left" | "right" | "up" | "down" | "closer" | "further";

export interface NudgeHead {
  pos: Vec3;
  forward: Vec3;
}

/**
 * Unit direction and length of one console Nudge (RoomMath.nudgeVector). With a head pose:
 * f = forward with y zeroed (looking straight up/down: +z); right = (f.z, 0, -f.x), left the
 * opposite; up/down = ±y; further/closer = ± the horizontal head→cursor direction (f when the
 * cursor is within 0.05 m horizontally). `closer` stops at NUDGE_MIN_HEAD_DISTANCE from the
 * head (length 0 when already there). Without a head pose: room axes (left -x, closer -z).
 */
export function nudgeVector(
  dir: NudgeDirection,
  cursor: Vec3,
  head: NudgeHead | null,
  dist = STEP_DISTANCE,
): { direction: Vec3; length: number } {
  if (!head) {
    const axes: Record<NudgeDirection, Vec3> = {
      left: { x: -1, y: 0, z: 0 },
      right: { x: 1, y: 0, z: 0 },
      up: { x: 0, y: 1, z: 0 },
      down: { x: 0, y: -1, z: 0 },
      closer: { x: 0, y: 0, z: -1 },
      further: { x: 0, y: 0, z: 1 },
    };
    return { direction: axes[dir], length: dist };
  }
  const fl = Math.hypot(head.forward.x, head.forward.z);
  const f = fl < 0.1 ? { x: 0, y: 0, z: 1 } : { x: head.forward.x / fl, y: 0, z: head.forward.z / fl };
  const dx = cursor.x - head.pos.x;
  const dz = cursor.z - head.pos.z;
  const h = Math.hypot(dx, dz);
  const u = h < 0.05 ? f : { x: dx / h, y: 0, z: dz / h };
  switch (dir) {
    case "right":
      return { direction: { x: f.z, y: 0, z: -f.x }, length: dist };
    case "left":
      return { direction: { x: -f.z, y: 0, z: f.x }, length: dist };
    case "up":
      return { direction: { x: 0, y: 1, z: 0 }, length: dist };
    case "down":
      return { direction: { x: 0, y: -1, z: 0 }, length: dist };
    case "further":
      return { direction: u, length: dist };
    case "closer":
      return { direction: { x: -u.x, y: 0, z: -u.z }, length: Math.min(dist, Math.max(0, h - NUDGE_MIN_HEAD_DISTANCE)) };
  }
}

/** The cursor after one Nudge, clamped into the room (RoomMath.nudge). */
export function nudge(dir: NudgeDirection, cursor: Vec3, head: NudgeHead | null, room: Room, dist = STEP_DISTANCE): Vec3 {
  const { direction, length } = nudgeVector(dir, cursor, head, dist);
  return clampToRoom(add(cursor, scale(direction, length)), room);
}
