// Physical props: balls, balloons and dice sets with a dice cup (骰盅). Shapes, real sizes and the
// tuning the server's physics (server/propsSim.ts) uses, the state and message types, message
// validation and the die-face rule. The Swift mirror is visionos/RoomCore Props.swift; the
// description (in Chinese) is docs/protocol.md, "props" and "dice". Keep the three in sync.

import { clamp, surfaceAt, surfaceTop, type Room, type SurfaceBox, type Vec3 } from "./coords";
import type { HandSide, Quat } from "./protocol";

// ---------- Balls ----------

export const BALL_VARIANTS = ["soccer", "basketball", "beach", "tennis", "bouncy"] as const;
export type BallVariant = (typeof BALL_VARIANTS)[number];

export interface BallSpec {
  /** Radius (m). */
  radius: number;
  /** Mass (kg). */
  mass: number;
  /** Coefficient of restitution against a hard floor (combined with Max, so the floor's 0 does not halve it). */
  restitution: number;
  friction: number;
  /** Rolling resistance coefficient: a rolling ball loses this × g of speed per second (m/s²/g). */
  rolling: number;
  /** Drag coefficient Cd of F = ½ ρ Cd π r² v². */
  drag: number;
  /** What the clients draw. */
  look: string;
}

/**
 * Real balls. Bounce height dropped onto a hard floor is about restitution² of the drop (a little less with
 * air drag): basketball dropped from 1.8 m comes back to about 1.3 m, soccer ball about 60 %, tennis ball
 * about 57 % (the ITF test: 254 cm → 135–147 cm), the rubber bouncy ball about 85 %, the beach ball much less
 * from a height because the air slows it.
 */
export const BALLS: Record<BallVariant, BallSpec> = {
  // Size 5: 68–70 cm round, 410–450 g.
  soccer: { radius: 0.11, mass: 0.43, restitution: 0.79, friction: 0.6, rolling: 0.03, drag: 0.3, look: "white with black pentagons (truncated icosahedron: 12 black pentagons, 20 white hexagons)" },
  // Size 7: 75 cm round, 620 g.
  basketball: { radius: 0.119, mass: 0.62, restitution: 0.87, friction: 0.7, rolling: 0.02, drag: 0.47, look: "orange #d9641e pebbled leather, 8 black seams (two great circles and two curved side seams)" },
  // A 40 cm inflatable beach ball, 120 g.
  beach: { radius: 0.2, mass: 0.12, restitution: 0.7, friction: 0.5, rolling: 0.06, drag: 0.47, look: "6 vinyl gores from pole to pole: red, white, blue, white, yellow, white; small white caps at both poles" },
  // ITF: 6.54–6.86 cm, 56–59.4 g.
  tennis: { radius: 0.0335, mass: 0.058, restitution: 0.76, friction: 0.7, rolling: 0.04, drag: 0.55, look: "optic yellow #dfff4f felt with one white curved seam" },
  // A 45 mm solid rubber bouncy ball (super ball), 50 g.
  bouncy: { radius: 0.0225, mass: 0.05, restitution: 0.93, friction: 0.9, rolling: 0.015, drag: 0.47, look: "glossy solid rubber, swirled magenta #e64980 and cyan #22b8cf" },
};

export const DEFAULT_BALL_VARIANT: BallVariant = "soccer";

// ---------- Balloons ----------

export const BALLOON_COLORS = ["red", "pink", "orange", "yellow", "green", "blue", "purple", "gold"] as const;
export type BalloonColor = (typeof BALLOON_COLORS)[number];
/** The colour of each balloon (latex; gold is a metallic foil look). */
export const BALLOON_HEX: Record<BalloonColor, string> = {
  red: "#e03131",
  pink: "#f06595",
  orange: "#f76707",
  yellow: "#fcc419",
  green: "#37b24d",
  blue: "#1c7ed6",
  purple: "#7048e8",
  gold: "#d4a72c",
};
export const BALLOON_SHAPES = ["round", "heart"] as const;
export type BalloonShape = (typeof BALLOON_SHAPES)[number];
export const BALLOON_GASES = ["helium", "air"] as const;
export type BalloonGas = (typeof BALLOON_GASES)[number];

/**
 * An 11-inch latex balloon. Physically it is a sphere of BALLOON_RADIUS whatever its shape (a heart is drawn
 * BALLOON_HEART wide/tall/thick around the same centre). Its knot is at the bottom (local −y), the string hangs
 * from the knot and is drawn by the clients only (not simulated). Gravity does not act on it directly: the
 * server applies the net of weight and buoyancy (`lift`, + up) and air drag, and keeps it upright (knot down)
 * like the real thing whose weight hangs below its centre.
 */
export const BALLOON_RADIUS = 0.14;
export const BALLOON_HEART = { width: 0.3, height: 0.28, thickness: 0.15 };
export const BALLOON_KNOT = 0.012;
export interface BalloonSpec {
  /**
   * Mass that has to be accelerated (kg): the rubber (≈ 3.5 g) plus the gas inside plus the air it drags along
   * (half its volume), which is why a tapped balloon drifts instead of shooting off.
   */
  mass: number;
  /** Net vertical force (N): buoyancy minus the weight of rubber, gas and string. */
  lift: number;
  /** Drag: F = linearDrag·v + ½ ρ Cd π r² v². */
  drag: number;
  linearDrag: number;
  restitution: number;
  friction: number;
  /** Length of the string the clients draw from the knot (m). */
  stringLength: number;
}
export const BALLOONS: Record<BalloonGas, BalloonSpec> = {
  // Rises at about 0.5 m/s and rests against the ceiling, its ribbon hanging down.
  helium: { mass: 0.012, lift: 0.0055, drag: 0.47, linearDrag: 0.002, restitution: 0.4, friction: 0.3, stringLength: 1.2 },
  // Sinks at about 1 m/s and bounces softly on the floor.
  air: { mass: 0.024, lift: -0.025, drag: 0.47, linearDrag: 0.002, restitution: 0.4, friction: 0.3, stringLength: 0.3 },
};

/** Air density (kg/m³) for drag. */
export const AIR_DENSITY = 1.2;

// ---------- Prop state ----------

export const PROP_KINDS = ["ball", "balloon"] as const;
export type PropKind = (typeof PROP_KINDS)[number];
export const MAX_PROPS = 60;

interface PropBase {
  /** "prop-…", stable for the prop's life. */
  id: string;
  /** "Ball 3" / "Balloon 2": the smallest number of that kind not in use. */
  name: string;
  /** Centre, room metres. */
  x: number;
  y: number;
  z: number;
  /** Rotation in the room frame, read back from the physics. */
  q: Quat;
  /** Radius (m), from BALLS / BALLOON_RADIUS. */
  radius: number;
  /** The hand holding it; absent when nobody does. */
  held?: HandSide;
}
export interface BallProp extends PropBase {
  kind: "ball";
  variant: BallVariant;
}
export interface BalloonProp extends PropBase {
  kind: "balloon";
  color: BalloonColor;
  shape: BalloonShape;
  gas: BalloonGas;
}
export type Prop = BallProp | BalloonProp;

export function propRadius(p: { kind: "ball"; variant: BallVariant } | { kind: "balloon" }): number {
  return p.kind === "ball" ? BALLS[p.variant].radius : BALLOON_RADIUS;
}

/** "Ball N" / "Balloon N" / "Dice N" with the smallest N not used. */
export function nameFor(word: string, existing: readonly { name: string }[]): string {
  const used = new Set(existing.map((t) => t.name));
  let n = 1;
  while (used.has(`${word} ${n}`)) n += 1;
  return `${word} ${n}`;
}

/** Where a new prop of radius r appears: inside the room (r from every wall, floor and ceiling) and never inside a table or seat. */
export function spawnPoint(p: Vec3, r: number, room: Room, landmarks: readonly SurfaceBox[]): Vec3 {
  const c = (v: number, size: number) => (size > 2 * r ? clamp(v, r, size - r) : size / 2);
  const x = c(p.x, room.width);
  const z = c(p.z, room.depth);
  let y = c(p.y, room.height);
  const s = surfaceAt(landmarks, x, z);
  if (s && y < surfaceTop(s) + r && y > s.y - s.h / 2 - r) y = Math.min(surfaceTop(s) + r, room.height - r);
  return { x, y, z };
}

// ---------- Dice and dice cup ----------

/**
 * One die: a cube with rounded edges and corners. Standard pips, opposite faces sum to 7. Chinese dice:
 * the 1 (one big pip) and the 4 are red, the other pips black.
 */
export const DIE = {
  /** Edge length (m). */
  size: 0.016,
  /** Radius of the rounding of edges and corners (m); the collider is a round cuboid with this border. */
  edgeRadius: 0.0018,
  mass: 0.0045,
  friction: 0.45,
  restitution: 0.45,
  /** Pip radius (m), the single pip of the 1 is pipRadiusOne. Pips sit at −pipOffset, 0, +pipOffset from the face centre. */
  pipRadius: 0.0016,
  pipRadiusOne: 0.0032,
  pipOffset: 0.0045,
  /** Pip depth (they are drilled hemispheres). */
  pipDepth: 0.0008,
  bodyColor: "#f7f3e8",
  pipColor: "#1b1b1b",
  redPipColor: "#c92a2a",
} as const;

/** The tray the cup sits on: a round disc, bottom centre at `base`. */
export const DICE_TRAY = { radius: 0.062, thickness: 0.012, mass: 0.09, friction: 0.5, color: "#5c1a1b", feltColor: "#1f5d3a" } as const;

/**
 * The cup, open end down, axis along its local +y, origin at the centre of its rim (its lowest point when
 * upright). A slightly tapered tube closed at the top, with a round knob. It is round, so its rotation about its
 * axis does not show.
 */
export const DICE_CUP = {
  rimOuterRadius: 0.046,
  rimInnerRadius: 0.042,
  topOuterRadius: 0.04,
  topInnerRadius: 0.036,
  /** Rim to the outside of the top (m). */
  height: 0.088,
  topThickness: 0.005,
  /** Knob: a ball of this radius whose centre is knobCenter above the rim. */
  knobRadius: 0.01,
  knobCenter: 0.092,
  mass: 0.075,
  color: "#7a1f1f",
  knobColor: "#d4a72c",
} as const;

export const MIN_DICE = 1;
export const MAX_DICE = 6;
export const DEFAULT_DICE = 5;
export const MAX_DICE_SETS = 4;

/** Inner radius of the cup at a height above its rim (inside the tube). */
export function cupInnerRadius(h: number): number {
  const top = DICE_CUP.height - DICE_CUP.topThickness;
  const t = clamp(h / top, 0, 1);
  return DICE_CUP.rimInnerRadius + (DICE_CUP.topInnerRadius - DICE_CUP.rimInnerRadius) * t;
}

/**
 * Where the dice lie on the tray (x, z from the tray centre, m) for a set of n: one in the middle and the rest
 * on a ring, so they never touch whatever their yaw and all fit inside the cup.
 */
export function diceSlots(n: number): Array<{ x: number; z: number }> {
  const k = clamp(Math.round(n), MIN_DICE, MAX_DICE);
  if (k === 1) return [{ x: 0, z: 0 }];
  if (k === 2) return [{ x: -0.012, z: 0 }, { x: 0.012, z: 0 }];
  const ring = (count: number, r: number, a0: number) =>
    Array.from({ length: count }, (_, i) => ({ x: r * Math.cos(a0 + (2 * Math.PI * i) / count), z: r * Math.sin(a0 + (2 * Math.PI * i) / count) }));
  if (k === 3) return ring(3, 0.0145, Math.PI / 2);
  if (k === 4) return ring(4, 0.0163, Math.PI / 4);
  return [{ x: 0, z: 0 }, ...ring(k - 1, k === 5 ? 0.0245 : 0.025, Math.PI / 4)];
}

export type DiceAction = "shake" | "lift" | "cover" | "drop" | "seat";

/** A pose: position + rotation (room frame). */
export interface Pose {
  x: number;
  y: number;
  z: number;
  q: Quat;
}

export interface DieState {
  /** "<set>.d1" … "<set>.d6". */
  id: string;
  /** Centre and rotation; absent while the set is covered (nobody may know how the dice lie under the cup). */
  x?: number;
  y?: number;
  z?: number;
  q?: Quat;
  /** The face up (dieValue), present only while the set is uncovered, the cup is off and the die is at rest flat. */
  value?: number;
  held?: HandSide;
}

export interface DiceCupState extends Pose {
  /** "<set>.cup". */
  id: string;
  held?: HandSide;
}

export interface DiceSet {
  /** "dice-…". Its cup is "<id>.cup", its dice "<id>.d1" … */
  id: string;
  /** "Dice 1" … */
  name: string;
  /** The tray: centre of its bottom face. */
  base: Pose;
  /** The cup: centre of its rim. While covered it is base + (0, DICE_TRAY.thickness, 0) in the tray's frame. */
  cup: DiceCupState;
  dice: DieState[];
  /** The cup sits over the dice on the tray. */
  covered: boolean;
  /** Dice are rattling (a scripted shake, or the closed set held and moved fast): for sound. */
  shaking: boolean;
  /** What the server is doing with it, or null: shake, lift, cover (asked for), drop (the closed set let go of), seat (the cup put back). */
  action: DiceAction | null;
  /** The hand holding the whole closed set. */
  held?: HandSide;
  /** Sum of all values: present only when every die has a value. */
  total?: number;
}

// ---------- Die faces ----------

/**
 * Which face is where on a die, in its local frame (room conventions: x right, y up, z into the room). The 1-2-3
 * corner runs counterclockwise (a right-handed die, the common one): +y 1, −z 2, +x 3, −x 4, +z 5, −y 6.
 * `u` and `v` are the face's own axes for the pip layout (DIE_PIPS): looking at the face from outside, u to
 * the right and v up.
 */
export const DIE_FACES: ReadonlyArray<{ value: number; normal: Vec3; u: Vec3; v: Vec3 }> = [
  { value: 1, normal: { x: 0, y: 1, z: 0 }, u: { x: 1, y: 0, z: 0 }, v: { x: 0, y: 0, z: 1 } },
  { value: 2, normal: { x: 0, y: 0, z: -1 }, u: { x: 1, y: 0, z: 0 }, v: { x: 0, y: 1, z: 0 } },
  { value: 3, normal: { x: 1, y: 0, z: 0 }, u: { x: 0, y: 0, z: 1 }, v: { x: 0, y: 1, z: 0 } },
  { value: 4, normal: { x: -1, y: 0, z: 0 }, u: { x: 0, y: 0, z: -1 }, v: { x: 0, y: 1, z: 0 } },
  { value: 5, normal: { x: 0, y: 0, z: 1 }, u: { x: -1, y: 0, z: 0 }, v: { x: 0, y: 1, z: 0 } },
  { value: 6, normal: { x: 0, y: -1, z: 0 }, u: { x: 1, y: 0, z: 0 }, v: { x: 0, y: 0, z: -1 } },
];

/** Pip centres of each value on its face, in units of DIE.pipOffset along the face's u and v. */
export const DIE_PIPS: Record<number, ReadonlyArray<readonly [number, number]>> = {
  1: [[0, 0]],
  2: [[-1, 1], [1, -1]],
  3: [[-1, 1], [0, 0], [1, -1]],
  4: [[-1, 1], [1, 1], [-1, -1], [1, -1]],
  5: [[-1, 1], [1, 1], [0, 0], [-1, -1], [1, -1]],
  6: [[-1, 1], [-1, 0], [-1, -1], [1, 1], [1, 0], [1, -1]],
};

/** A face counts as up when its normal is within about 15° of straight up. */
export const DIE_FLAT_COS = 0.966;

/** Rotate v by the unit quaternion q. */
export function rotate(q: Quat, v: Vec3): Vec3 {
  const tx = 2 * (q.y * v.z - q.z * v.y);
  const ty = 2 * (q.z * v.x - q.x * v.z);
  const tz = 2 * (q.x * v.y - q.y * v.x);
  return {
    x: v.x + q.w * tx + (q.y * tz - q.z * ty),
    y: v.y + q.w * ty + (q.z * tx - q.x * tz),
    z: v.z + q.w * tz + (q.x * ty - q.y * tx),
  };
}

/** The value on top of a die with rotation q, or null when it is cocked (no face within DIE_FLAT_COS of up). */
export function dieValue(q: Quat, flatCos = DIE_FLAT_COS): number | null {
  let best = -2;
  let value = 0;
  for (const f of DIE_FACES) {
    const up = rotate(q, f.normal).y;
    if (up > best) {
      best = up;
      value = f.value;
    }
  }
  return best >= flatCos ? value : null;
}

/** A rotation that puts `value` on top, turned by `yaw` about +y. */
export function dieRotationFor(value: number, yaw = 0): Quat {
  // Rotation taking the face's normal to +y.
  const f = DIE_FACES.find((d) => d.value === value) ?? DIE_FACES[0]!;
  const n = f.normal;
  let r: Quat;
  if (n.y > 0.5) r = { x: 0, y: 0, z: 0, w: 1 };
  else if (n.y < -0.5) r = { x: 1, y: 0, z: 0, w: 0 };
  else {
    // Axis n × up, angle 90°.
    const ax = { x: -n.z, y: 0, z: n.x };
    const s = Math.SQRT1_2;
    r = { x: ax.x * s, y: 0, z: ax.z * s, w: s };
  }
  const y = { x: 0, y: Math.sin(yaw / 2), z: 0, w: Math.cos(yaw / 2) };
  return qmul(y, r);
}

export function qmul(a: Quat, b: Quat): Quat {
  return {
    w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
    x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
    y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
    z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
  };
}

/** What a grab id names: a ball or balloon, a whole closed dice set, a set's cup or one die. */
export type GrabTarget =
  | { kind: "prop"; prop: Prop }
  | { kind: "set"; set: DiceSet }
  | { kind: "cup"; set: DiceSet }
  | { kind: "die"; set: DiceSet; die: DieState };

export function grabTarget(id: string, props: readonly Prop[], dice: readonly DiceSet[]): GrabTarget | null {
  const p = props.find((x) => x.id === id);
  if (p) return { kind: "prop", prop: p };
  for (const s of dice) {
    if (id === s.id) return { kind: "set", set: s };
    if (id === `${s.id}.cup`) return { kind: "cup", set: s };
    const d = s.dice.find((x) => x.id === id);
    if (d) return { kind: "die", set: s, die: d };
  }
  return null;
}

/**
 * Which id the headset should send for a pinch at `p` near a set: while covered, `<set>.cup` when the pinch is
 * on the top half of the cup (near the knob), else `<set>` (side or base); while open, the nearest of the cup
 * and the dice (by distance to their surface).
 */
export function diceGrabId(set: DiceSet, p: Vec3): string {
  if (set.covered) {
    const local = p.y - set.cup.y;
    return local > DICE_CUP.height * 0.55 ? set.cup.id : set.id;
  }
  let best = set.cup.id;
  let bestD = distanceToCup(set.cup, p);
  for (const d of set.dice) {
    if (d.x === undefined || d.y === undefined || d.z === undefined) continue;
    const dd = Math.hypot(p.x - d.x, p.y - d.y, p.z - d.z) - DIE.size / 2;
    if (dd < bestD) {
      bestD = dd;
      best = d.id;
    }
  }
  return best;
}

/** Distance from p to the cup's outside (a capsule along its axis, rim to knob), ≤ 0 inside. */
export function distanceToCup(cup: Pose, p: Vec3): number {
  const axis = rotate(cup.q, { x: 0, y: 1, z: 0 });
  return distanceToSegment(p, cup, axis, DICE_CUP.knobCenter) - DICE_CUP.rimOuterRadius;
}

/** Distance from p to the whole closed set (a capsule up the tray's axis from its bottom to the knob, tray radius). */
export function distanceToSet(base: Pose, p: Vec3): number {
  const axis = rotate(base.q, { x: 0, y: 1, z: 0 });
  return distanceToSegment(p, base, axis, DICE_TRAY.thickness + DICE_CUP.knobCenter) - DICE_TRAY.radius;
}

function distanceToSegment(p: Vec3, a: Vec3, axis: Vec3, len: number): number {
  const d = { x: p.x - a.x, y: p.y - a.y, z: p.z - a.z };
  const t = clamp(d.x * axis.x + d.y * axis.y + d.z * axis.z, 0, len);
  return Math.hypot(d.x - axis.x * t, d.y - axis.y * t, d.z - axis.z * t);
}

// ---------- Messages ----------

export type PropMessage =
  | ({ type: "prop.add"; x: number; y: number; z: number } & (
      | { kind: "ball"; variant?: BallVariant }
      | { kind: "balloon"; color?: BalloonColor; shape?: BalloonShape; gas?: BalloonGas }
    ))
  | { type: "prop.remove"; id: string }
  | { type: "props.clear" }
  | { type: "prop.toss"; id: string }
  | { type: "prop.grab"; id: string; hand: HandSide }
  | { type: "prop.release"; hand: HandSide }
  | { type: "dice.place"; x: number; y: number; z: number; count?: number }
  | { type: "dice.shake"; set: string }
  | { type: "dice.lift"; set: string }
  | { type: "dice.cover"; set: string }
  | { type: "dice.remove"; set: string };

export type PropErrorCode =
  | "no_prop"
  | "too_many_props"
  | "prop_held"
  | "no_headset"
  | "hand_not_tracked"
  | "too_far"
  | "no_dice"
  | "too_many_dice"
  | "dice_busy"
  | "dice_covered"
  | "dice_not_covered";

const PROP_TYPES = new Set([
  "prop.add",
  "prop.remove",
  "props.clear",
  "prop.toss",
  "prop.grab",
  "prop.release",
  "dice.place",
  "dice.shake",
  "dice.lift",
  "dice.cover",
  "dice.remove",
]);

export const isPropMessageType = (t: string): boolean => PROP_TYPES.has(t);
export const isPropMessage = (m: { type: string }): m is PropMessage => PROP_TYPES.has(m.type);

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
const isNum = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v);
const isId = (v: unknown): v is string => typeof v === "string" && v !== "";
const isHand = (v: unknown): v is HandSide => v === "left" || v === "right";
const oneOf = <T extends string>(list: readonly T[], v: unknown): v is T => typeof v === "string" && (list as readonly string[]).includes(v);

/** Parse a prop or dice message (shared/protocol.ts parseClientMessage hands these over); null when malformed. */
export function parsePropMessage(m: unknown): PropMessage | null {
  if (!isObj(m) || typeof m.type !== "string") return null;
  const pos = isNum(m.x) && isNum(m.y) && isNum(m.z) ? { x: m.x, y: m.y, z: m.z } : null;
  switch (m.type) {
    case "prop.add": {
      if (!pos) return null;
      if (m.kind === "ball") {
        if (m.variant !== undefined && !oneOf(BALL_VARIANTS, m.variant)) return null;
        return m.variant === undefined ? { type: "prop.add", kind: "ball", ...pos } : { type: "prop.add", kind: "ball", ...pos, variant: m.variant };
      }
      if (m.kind === "balloon") {
        if (m.color !== undefined && !oneOf(BALLOON_COLORS, m.color)) return null;
        if (m.shape !== undefined && !oneOf(BALLOON_SHAPES, m.shape)) return null;
        if (m.gas !== undefined && !oneOf(BALLOON_GASES, m.gas)) return null;
        const msg: PropMessage = { type: "prop.add", kind: "balloon", ...pos };
        if (m.color !== undefined) msg.color = m.color;
        if (m.shape !== undefined) msg.shape = m.shape;
        if (m.gas !== undefined) msg.gas = m.gas;
        return msg;
      }
      return null;
    }
    case "prop.remove":
    case "prop.toss":
      return isId(m.id) ? { type: m.type, id: m.id } : null;
    case "props.clear":
      return { type: "props.clear" };
    case "prop.grab":
      return isId(m.id) && isHand(m.hand) ? { type: "prop.grab", id: m.id, hand: m.hand } : null;
    case "prop.release":
      return isHand(m.hand) ? { type: "prop.release", hand: m.hand } : null;
    case "dice.place": {
      if (!pos) return null;
      if (m.count === undefined) return { type: "dice.place", ...pos };
      return Number.isInteger(m.count) && (m.count as number) >= MIN_DICE && (m.count as number) <= MAX_DICE
        ? { type: "dice.place", ...pos, count: m.count as number }
        : null;
    }
    case "dice.shake":
    case "dice.lift":
    case "dice.cover":
    case "dice.remove":
      return isId(m.set) ? { type: m.type, set: m.set } : null;
    default:
      return null;
  }
}
