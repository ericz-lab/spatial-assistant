// Christmas tree shape and placement (pure). See docs/protocol.md, "圣诞树坐标" and "tree".
//
// `base` is the centre of the bottom of the trunk (on the floor or a table / seat top).
// Everything scales with the tree's `height` h (base to tip):
//   trunk:   a cylinder of radius TRUNK_RADIUS·h from base.y to base.y + TRUNK_HEIGHT·h
//   foliage: one cone from y0 = base.y + TRUNK_HEIGHT·h (radius FOLIAGE_RADIUS·h) to the tip
//            at base.y + h (radius 0). t ∈ [0, 1] runs up the cone: y(t) = y0 + t·(h − TRUNK_HEIGHT·h),
//            radius r(t) = FOLIAGE_RADIUS·h·(1 − t).
// The headset draws branches whose tips reach this cone; balls, lights and the wire between lights
// sit on the cone itself.
//
// Angle (radians about +y, normalised to [0, 2π)): 0 faces the FRONT of the room (−z, toward
// the Front view's viewer), π/2 faces +x (right), π faces +z (the far wall), 3π/2 faces −x (left).
// Seen in the Top view (x right, far wall at the top) it grows counter-clockwise from the bottom.
//   offset(angle) = (sin(angle), 0, −cos(angle))
//   ornament centre = (base.x + r(t)·sin(angle), y(t), base.z − r(t)·cos(angle))

import { clamp, normalize, surfaceAt, surfaceTop, type Room, type SurfaceBox, type Vec3 } from "./coords";
import { normalizeYaw } from "./chessboard";

/** Trunk height and radius as fractions of the tree height. */
export const TRUNK_HEIGHT = 0.12;
export const TRUNK_RADIUS = 0.035;
/** Radius of the foliage cone's bottom as a fraction of the tree height. */
export const FOLIAGE_RADIUS = 0.36;
/** Ball (ornament) radius as a fraction of the tree height. */
export const BALL_RADIUS = 0.022;
/** Star: centre this far above the tip, outer radius (both fractions of the height). */
export const STAR_LIFT = 0.04;
export const STAR_RADIUS = 0.06;
/** The whole tree, star included, reaches base.y + TREE_TOTAL·h. */
export const TREE_TOTAL = 1 + STAR_LIFT + STAR_RADIUS;
/** Ornaments hang between t = 0 and this (so they keep clear of the star). */
export const MAX_ORNAMENT_T = 0.92;
export const MAX_ORNAMENTS = 200;

export const DEFAULT_TREE_HEIGHT_FLOOR = 1.5;
export const DEFAULT_TREE_HEIGHT_SURFACE = 0.6;
export const MIN_TREE_HEIGHT = 0.3;
export const MAX_TREE_HEIGHT = 2.5;

export const ORNAMENT_COLORS = ["red", "gold", "silver", "blue", "green", "white"] as const;
export type OrnamentColor = (typeof ORNAMENT_COLORS)[number];
/** Display colours (the console and headset use the same values). */
export const ORNAMENT_HEX: Record<OrnamentColor, string> = {
  red: "#d62828",
  gold: "#e3a400",
  silver: "#b8bfc7",
  blue: "#1f5fd6",
  green: "#3ccf6e",
  white: "#f5f5f0",
};
export const isOrnamentColor = (v: unknown): v is OrnamentColor =>
  typeof v === "string" && (ORNAMENT_COLORS as readonly string[]).includes(v);

/** What a decoration is: a glass ball or a light bulb (hung one at a time, joined by a wire). */
export const ORNAMENT_KINDS = ["ball", "light"] as const;
export type OrnamentKind = (typeof ORNAMENT_KINDS)[number];
export const isOrnamentKind = (v: unknown): v is OrnamentKind =>
  typeof v === "string" && (ORNAMENT_KINDS as readonly string[]).includes(v);

/** Light bulb colours ("warm" is warm white). */
export const LIGHT_COLORS = ["warm", "red", "green", "blue", "yellow", "pink"] as const;
export type LightColor = (typeof LIGHT_COLORS)[number];
/** Display colours of lit bulbs (the console and headset use the same values). */
export const LIGHT_HEX: Record<LightColor, string> = {
  warm: "#ffd38f",
  red: "#ff3b30",
  green: "#34c759",
  blue: "#2f7bff",
  yellow: "#ffcc00",
  pink: "#ff4fa3",
};
export const isLightColor = (v: unknown): v is LightColor =>
  typeof v === "string" && (LIGHT_COLORS as readonly string[]).includes(v);

/** Whether a colour belongs to that kind's palette. */
export const isColorFor = (kind: OrnamentKind, v: unknown): boolean =>
  kind === "ball" ? isOrnamentColor(v) : isLightColor(v);

/** Bulb radius as a fraction of the tree height (a ball is BALL_RADIUS). */
export const BULB_RADIUS = 0.007;

/**
 * The wire between two lights hung one after the other: it is drawn only when the two bulbs are at most
 * WIRE_MAX_SPAN·h apart (straight line); farther apart a wire would cut across the tree, so the string
 * just stops there. The path has WIRE_SEGMENTS segments; it sags by WIRE_SAG of the straight distance.
 */
export const WIRE_MAX_SPAN = 0.4;
export const WIRE_SEGMENTS = 12;
export const WIRE_SAG = 0.12;

/** "off": the bulbs are dark; "on": they glow; "twinkle": they glow and each one flickers on its own. */
export const TREE_LIGHTS = ["off", "on", "twinkle"] as const;
export type TreeLights = (typeof TREE_LIGHTS)[number];
export const isTreeLights = (v: unknown): v is TreeLights =>
  typeof v === "string" && (TREE_LIGHTS as readonly string[]).includes(v);

/** A ball (`kind` "ball", colour from ORNAMENT_COLORS) or a light bulb ("light", LIGHT_COLORS). */
export type TreeOrnament = {
  id: string;
  /** Radians about +y, [0, 2π); 0 faces the front of the room (−z). */
  angle: number;
  /** 0 = lowest branches .. MAX_ORNAMENT_T. */
  t: number;
} & ({ kind: "ball"; color: OrnamentColor } | { kind: "light"; color: LightColor });

export interface TreeState {
  /** Stable id, made by the server ("tree-…"); every tree message after tree.place names it. */
  id: string;
  /** "Tree N", the smallest N no other tree has (treeName); shown everywhere instead of the id. */
  name: string;
  /** Centre of the bottom of the trunk. */
  base: Vec3;
  /** Base to tip, metres (the star sits above it). */
  height: number;
  lights: TreeLights;
  star: boolean;
  ornaments: TreeOrnament[];
}

/** What the shape needs of a tree. */
export interface TreePose {
  base: Vec3;
  height: number;
}

export const normalizeAngle = normalizeYaw;

export const clampOrnamentT = (t: number) => clamp(t, 0, MAX_ORNAMENT_T);

export const trunkHeight = (h: number) => TRUNK_HEIGHT * h;
export const foliageBaseRadius = (h: number) => FOLIAGE_RADIUS * h;

/** Radius of the foliage cone at t (0 at the bottom of the foliage, 1 at the tip). */
export function foliageRadius(h: number, t: number): number {
  return FOLIAGE_RADIUS * h * (1 - clamp(t, 0, 1));
}

/** Height of the cone at t. */
export function foliageY(tree: TreePose, t: number): number {
  const y0 = tree.base.y + trunkHeight(tree.height);
  return y0 + clamp(t, 0, 1) * (tree.height - trunkHeight(tree.height));
}

/** A point on the cone at (angle, t), pushed `out` metres further out horizontally. */
export function conePoint(tree: TreePose, angle: number, t: number, out = 0): Vec3 {
  const r = foliageRadius(tree.height, t) + out;
  return { x: tree.base.x + r * Math.sin(angle), y: foliageY(tree, t), z: tree.base.z - r * Math.cos(angle) };
}

/** Centre of an ornament hung at (angle, t). */
export function ornamentPosition(tree: TreePose, angle: number, t: number): Vec3 {
  return conePoint(tree, angle, clampOrnamentT(t));
}

/** (angle, t) of the cone point nearest in height and direction to p (for a tap on the foliage). */
export function coneSpot(tree: TreePose, p: Vec3): { angle: number; t: number } {
  const angle = normalizeAngle(Math.atan2(p.x - tree.base.x, -(p.z - tree.base.z)));
  const y0 = tree.base.y + trunkHeight(tree.height);
  const t = (p.y - y0) / (tree.height - trunkHeight(tree.height));
  return { angle, t: clamp(t, 0, 1) };
}

/** Star centre (above the tip). */
export function starPosition(tree: TreePose): Vec3 {
  return { x: tree.base.x, y: tree.base.y + tree.height * (1 + STAR_LIFT), z: tree.base.z };
}

/** The lights in the order they were hung (the order of `ornaments`). */
export function treeLights(ornaments: readonly TreeOrnament[]): TreeOrnament[] {
  return ornaments.filter((o) => o.kind === "light");
}

/**
 * The wire from light a to light b (hung one after the other), as WIRE_SEGMENTS + 1 points from a's
 * centre to b's, or null when they are more than WIRE_MAX_SPAN·h apart. It goes the shortest way round
 * the trunk: angle(u) = a.angle + u·Δ with Δ the angle difference in (−π, π]; t(u) = a.t + u·(b.t − a.t)
 * − sag·sin(πu), where sag = WIRE_SAG·(straight distance)/(h − trunk) (in t, so the wire droops down the
 * cone and stays on its surface; t is kept ≥ 0). Point u is conePoint(angle(u), t(u)).
 */
export function wirePath(
  tree: TreePose,
  a: { angle: number; t: number },
  b: { angle: number; t: number },
): Vec3[] | null {
  const ta = clampOrnamentT(a.t);
  const tb = clampOrnamentT(b.t);
  const pa = conePoint(tree, a.angle, ta);
  const pb = conePoint(tree, b.angle, tb);
  const chord = Math.hypot(pb.x - pa.x, pb.y - pa.y, pb.z - pa.z);
  if (chord > WIRE_MAX_SPAN * tree.height + 1e-9) return null;
  let d = normalizeAngle(b.angle - a.angle);
  if (d > Math.PI) d -= 2 * Math.PI;
  const sag = (WIRE_SAG * chord) / (tree.height - trunkHeight(tree.height));
  const out: Vec3[] = [];
  for (let i = 0; i <= WIRE_SEGMENTS; i++) {
    const u = i / WIRE_SEGMENTS;
    const t = Math.max(0, ta + u * (tb - ta) - sag * Math.sin(Math.PI * u));
    out.push(i === 0 ? pa : i === WIRE_SEGMENTS ? pb : conePoint(tree, a.angle + u * d, t));
  }
  return out;
}

/** Every wire of the tree: one per pair of lights hung one after the other that are close enough. */
export function treeWires(tree: TreePose & { ornaments: readonly TreeOrnament[] }): Vec3[][] {
  const ls = treeLights(tree.ornaments);
  const out: Vec3[][] = [];
  for (let i = 1; i < ls.length; i++) {
    const w = wirePath(tree, ls[i - 1]!, ls[i]!);
    if (w) out.push(w);
  }
  return out;
}

/**
 * Where tree.place puts a tree. It stands on something: over a table or seat top (surfaceAt) base.y
 * is that top, otherwise the floor (0), whatever y was sent. Height: the one sent; else, when moving
 * an existing tree onto the same kind of support (floor / surface; a tree with base.y > 0 counts as
 * on a surface), its current height; else the
 * default (1.5 m on the floor, 0.6 m on a surface). Clamped to MIN..MAX and so the star stays under
 * the ceiling. x, z are clamped so the foliage stays inside the room (centred when the room is
 * narrower than the tree); the support is looked up again at the clamped point.
 */
export function placeTree(
  p: { x: number; y: number; z: number; height?: number },
  room: Room,
  landmarks: readonly SurfaceBox[],
  current?: { base: Vec3; height: number } | null,
): TreePose {
  const support = (x: number, z: number) => surfaceAt(landmarks, x, z);
  const s0 = support(p.x, p.z);
  let h = p.height;
  if (h === undefined && current) {
    const wasOnSurface = current.base.y > 1e-6;
    if (wasOnSurface === (s0 !== null)) h = current.height;
  }
  h ??= s0 ? DEFAULT_TREE_HEIGHT_SURFACE : DEFAULT_TREE_HEIGHT_FLOOR;
  const y0 = s0 ? clamp(surfaceTop(s0), 0, room.height) : 0;
  const hmax = Math.min(MAX_TREE_HEIGHT, (room.height - y0) / TREE_TOTAL);
  h = Math.max(0.05, Math.min(clamp(h, MIN_TREE_HEIGHT, MAX_TREE_HEIGHT), hmax));
  const r = foliageBaseRadius(h);
  const cl = (v: number, size: number) => (size > 2 * r ? clamp(v, r, size - r) : size / 2);
  const x = cl(p.x, room.width);
  const z = cl(p.z, room.depth);
  const s = support(x, z);
  const y = s ? clamp(surfaceTop(s), 0, room.height) : 0;
  return { base: { x, y, z }, height: h };
}

/** How many trees the room holds at most. */
export const MAX_TREES = 6;

/** The name of the next tree: "Tree N" with N the smallest positive number no tree in `trees` is named after. */
export function treeName(trees: readonly { name: string }[]): string {
  const used = new Set(trees.map((t) => t.name));
  let n = 1;
  while (used.has(`Tree ${n}`)) n += 1;
  return `Tree ${n}`;
}

/**
 * Whether two trees overlap: their foliage footprints (circles of radius FOLIAGE_RADIUS·h about the base, in
 * x-z) intersect and their heights (base.y to base.y + TREE_TOTAL·h) overlap. Touching is allowed.
 */
export function treesOverlap(a: TreePose, b: TreePose): boolean {
  const d = Math.hypot(a.base.x - b.base.x, a.base.z - b.base.z);
  if (d >= foliageBaseRadius(a.height) + foliageBaseRadius(b.height) - 1e-9) return false;
  const a1 = a.base.y + TREE_TOTAL * a.height;
  const b1 = b.base.y + TREE_TOTAL * b.height;
  return a.base.y < b1 - 1e-9 && b.base.y < a1 - 1e-9;
}

/** The first tree in `others` that `pose` would overlap, or undefined. */
export function overlappingTree<T extends TreePose>(pose: TreePose, others: readonly T[]): T | undefined {
  return others.find((o) => treesOverlap(pose, o));
}

/** Ball counts per colour, palette order, colours with none left out (lights are not counted). */
export function ornamentCounts(ornaments: readonly TreeOrnament[]): Array<{ color: OrnamentColor; count: number }> {
  const balls = ornaments.filter((o) => o.kind === "ball");
  return ORNAMENT_COLORS.map((color) => ({ color, count: balls.filter((o) => o.color === color).length })).filter(
    (c) => c.count > 0,
  );
}

/** Light counts per colour, palette order, colours with none left out. */
export function lightCounts(ornaments: readonly TreeOrnament[]): Array<{ color: LightColor; count: number }> {
  const ls = treeLights(ornaments);
  return LIGHT_COLORS.map((color) => ({ color, count: ls.filter((o) => o.color === color).length })).filter(
    (c) => c.count > 0,
  );
}

/**
 * Where a ray (origin o, direction d, need not be unit) first meets a tree's foliage: the cone's side or its
 * bottom disc (the trunk and the star are not counted). Returns the distance along the unit direction and the
 * point, or null on a miss and when o is inside the foliage. Mirrors RoomCore Tree.rayHit.
 */
export function rayFoliageHit(o: Vec3, d: Vec3, tree: TreePose): { dist: number; point: Vec3 } | null {
  const u = normalize(d);
  const y0 = tree.base.y + trunkHeight(tree.height);
  const tipY = tree.base.y + tree.height;
  const span = tipY - y0;
  const r0 = foliageBaseRadius(tree.height);
  if (span <= 1e-9) return null;
  const k = r0 / span;
  const ox = o.x - tree.base.x;
  const oz = o.z - tree.base.z;
  const h0 = tipY - o.y; // height of o below the tip
  const inside = h0 >= 0 && h0 <= span && Math.hypot(ox, oz) <= k * h0;
  if (inside) return null;
  let best = Infinity;
  // Side: ox(s)² + oz(s)² = k²·h(s)², with h(s) = h0 − s·u.y, 0 ≤ h ≤ span.
  const a = u.x * u.x + u.z * u.z - k * k * u.y * u.y;
  const b = 2 * (ox * u.x + oz * u.z + k * k * h0 * u.y);
  const c = ox * ox + oz * oz - k * k * h0 * h0;
  const roots: number[] = [];
  if (Math.abs(a) < 1e-12) {
    if (Math.abs(b) > 1e-12) roots.push(-c / b);
  } else {
    const disc = b * b - 4 * a * c;
    if (disc >= 0) {
      const q = Math.sqrt(disc);
      roots.push((-b - q) / (2 * a), (-b + q) / (2 * a));
    }
  }
  for (const s of roots) {
    if (s < 0 || s >= best) continue;
    const h = h0 - s * u.y;
    if (h >= -1e-9 && h <= span + 1e-9) best = s;
  }
  // Bottom disc at y0.
  if (Math.abs(u.y) > 1e-12) {
    const s = (y0 - o.y) / u.y;
    if (s >= 0 && s < best && Math.hypot(ox + s * u.x, oz + s * u.z) <= r0) best = s;
  }
  if (!Number.isFinite(best)) return null;
  return { dist: best, point: { x: o.x + best * u.x, y: o.y + best * u.y, z: o.z + best * u.z } };
}

/** Which tree a pointing finger points at, and where on it (angle and t from coneSpot; t ≤ 1). */
export interface TreePointing {
  tree: string;
  angle: number;
  t: number;
}

/**
 * The nearest tree foliage that the ray from the fingertip toward its reported target meets before that
 * target (so a table or wall in front of the tree still wins). The server runs this on every headset.pose
 * (server/state.ts) and puts the result in the hand's `targetTree`, moving `target` onto the foliage.
 */
export function pointingTreeHit<T extends TreePose & { id: string }>(
  tip: Vec3,
  target: Vec3,
  trees: readonly T[],
): { tree: T; point: Vec3; spot: { angle: number; t: number } } | null {
  const d = { x: target.x - tip.x, y: target.y - tip.y, z: target.z - tip.z };
  const len = Math.hypot(d.x, d.y, d.z);
  if (len < 1e-9) return null;
  let best: { tree: T; point: Vec3; dist: number } | null = null;
  for (const t of trees) {
    const h = rayFoliageHit(tip, d, t);
    if (h && h.dist <= len + 1e-6 && (!best || h.dist < best.dist)) best = { tree: t, point: h.point, dist: h.dist };
  }
  if (!best) return null;
  return { tree: best.tree, point: best.point, spot: coneSpot(best.tree, best.point) };
}
