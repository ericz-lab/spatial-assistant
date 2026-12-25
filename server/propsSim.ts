// The physical part of balls, balloons and dice sets (shared/props.ts). Owned by Physics (server/physics.ts)
// and stepped inside its 60 Hz loop; see docs/protocol.md, "props", "dice" and "物理".
//
// The pure reducer (server/props.ts) records intent: new and removed props, who holds what (`held`), which
// scripted dice action is asked for (`action`). sync() notices the differences and acts on them; every step
// beforeStep() applies air drag, buoyancy, rolling resistance and the hand drive, afterStep() keeps dice
// inside a closed cup and works out the dice values; readProps() / readDice() give the state back.
//
// Holding: the held body stays dynamic (so it still cannot pass through walls and tables) and is driven by
// velocity to the hand: the index tip plus the offset captured at the grab, turned with the palm→tip direction.
// The holding hand's spheres do not touch it while held and for HAND_REGRAB after. On release it gets the
// hand's velocity over the last ~100 ms of the interpolated track (at most THROW_MAX_SPEED).

import RAPIER from "@dimforge/rapier3d-compat";
import type { Vec3 } from "../shared/coords";
import type { HandSide, Quat, RoomState } from "../shared/protocol";
import {
  AIR_DENSITY,
  BALLOONS,
  BALLS,
  DICE_CUP,
  DICE_TRAY,
  DIE,
  cupInnerRadius,
  diceSlots,
  dieRotationFor,
  dieValue,
  qmul,
  rotate,
  type DiceAction,
  type DiceSet,
  type DieState,
  type Pose,
  type Prop,
} from "../shared/props";
import { surfaceAt, surfaceTop } from "../shared/coords";

// ---------- Collision groups ----------
// (membership << 16) | filter, the same bits as server/towerSim.ts: world 1, hand 2, tower 4, soft tip 8.
export const G_WORLD = 0x0001;
export const G_HAND = 0x0002;
export const G_TOWER = 0x0004;
export const G_PROP = 0x0010;
export const G_DICE = 0x0020;
export const G_LEGS = 0x0040;
export const G_HAND_LEFT = 0x0100;
export const G_HAND_RIGHT = 0x0200;
const groups = (member: number, filter: number) => ((member << 16) | filter) >>> 0;
const handBit = (side: HandSide) => (side === "left" ? G_HAND_LEFT : G_HAND_RIGHT);
/** A hand's kinematic spheres: world (cubes, walls), props and dice; each hand has its own bit so a held thing can ignore that hand. */
export const handCollisionGroups = (side: HandSide) => groups(G_HAND | handBit(side), G_WORLD | G_PROP | G_DICE);
/** Cubes: everything as before, but not the legs. */
export const CUBE_COLLISION_GROUPS = groups(0xffff, 0xffff & ~G_LEGS);
const LEGS_COLLISION_GROUPS = groups(G_LEGS, G_PROP);

// ---------- Tuning ----------

const G = 9.81;
/** A hand's spheres pass through what it just let go of for this long (s). */
export const HAND_REGRAB = 0.3;
/** The throw velocity is the hand's mean velocity over this many steps (≈ 100 ms). */
export const THROW_WINDOW_STEPS = 6;
export const THROW_MAX_SPEED = 10;
/** The held body closes the gap to its target in this many steps (on top of following the hand's velocity). */
const HOLD_GAIN_STEPS = 2;
const HOLD_MAX_SPEED = 12;
const HOLD_MAX_SPIN = 40;
/** The legs: a kinematic capsule from the floor to LEGS_TOP at the head's x, z (a little behind the eyes). */
export const LEGS_RADIUS = 0.15;
export const LEGS_TOP = 0.5;
export const LEGS_BEHIND_EYES = 0.08;
/** Below this head height (sitting low, crouching to pick something up) the legs do not kick. */
export const LEGS_MIN_HEAD_Y = 1.0;
const REPORT_INTERVAL = 0.05;
/** prop.toss never throws faster than this (m/s). */
const TOSS_MAX_SPEED = 9;
const TELEPORT = 0.5;
/** Balloons swing back upright (knot down) with this natural frequency (rad/s) and damping ratio. */
const BALLOON_UPRIGHT_W = 3.5;
const BALLOON_UPRIGHT_ZETA = 0.35;
const BALLOON_MAX_SPEED = 4;
/** The cup's colliders are thicker than drawn on the outside (wall) and above (top), so fast dice do not pass through. */
const CUP_WALL_EXTRA = 0.006;
const CUP_TOP_EXTRA = 0.01;
/** Most acceleration (m/s²) the hand drive gives a held closed set (dice inside are thrown about, not through the cup) and anything else. */
const HOLD_MAX_ACCEL_SET = 40;
const HOLD_MAX_ACCEL = 150;
const CUP_SEGMENTS = 16;
/** Scripted motions (m/s). */
const CUP_TRAVEL_SPEED = 0.5;
const DIE_TRAVEL_SPEED = 0.6;
const TRAVEL_MAX_TIME = 1.2;
/** Scripted shake: total, rise and set-down time (s), rise height (m). */
export const SHAKE_TIME = 1.6;
const SHAKE_RISE = 0.25;
const SHAKE_DOWN = 0.3;
const SHAKE_HEIGHT = 0.1;
/** A die is at rest when slower than this (m/s, rad/s) for DIE_REST_TIME. */
const DIE_REST_SPEED = 0.02;
const DIE_REST_SPIN = 0.5;
const DIE_REST_TIME = 0.25;
/** A die at rest but cocked (leaning on something) for this long is nudged. */
const DIE_COCKED_TIME = 0.6;
/** Relative speed of a die inside a held closed set that counts as rattling (m/s), and how long `shaking` lasts after. */
const RATTLE_SPEED = 0.12;
const RATTLE_HOLD = 0.2;
/** A cup let go of within this far (horizontally) of the tray centre, upright within ~25°, seats on it. */
const SEAT_DISTANCE = 0.035;
const SEAT_COS = 0.9;

// ---------- Vector / quaternion helpers ----------

const v3 = (x: number, y: number, z: number): Vec3 => ({ x, y, z });
const add = (a: Vec3, b: Vec3) => v3(a.x + b.x, a.y + b.y, a.z + b.z);
const sub = (a: Vec3, b: Vec3) => v3(a.x - b.x, a.y - b.y, a.z - b.z);
const mul = (a: Vec3, s: number) => v3(a.x * s, a.y * s, a.z * s);
const len = (a: Vec3) => Math.hypot(a.x, a.y, a.z);
const norm = (a: Vec3) => {
  const l = len(a);
  return l > 1e-9 ? mul(a, 1 / l) : v3(0, 0, 0);
};
const cross = (a: Vec3, b: Vec3) => v3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
const dot = (a: Vec3, b: Vec3) => a.x * b.x + a.y * b.y + a.z * b.z;
const capLen = (a: Vec3, m: number) => {
  const l = len(a);
  return l > m ? mul(a, m / l) : a;
};
const conj = (q: Quat): Quat => ({ x: -q.x, y: -q.y, z: -q.z, w: q.w });
const IDQ: Quat = { x: 0, y: 0, z: 0, w: 1 };
const round = (x: number, k = 1e4) => Math.round(x * k) / k;
const roundQ = (q: Quat): Quat => ({ x: round(q.x, 1e5), y: round(q.y, 1e5), z: round(q.z, 1e5), w: round(q.w, 1e5) });
const vec = (t: { x: number; y: number; z: number }) => v3(t.x, t.y, t.z);
const quat = (r: { x: number; y: number; z: number; w: number }): Quat => ({ x: r.x, y: r.y, z: r.z, w: r.w });
const yawQ = (yaw: number): Quat => ({ x: 0, y: Math.sin(yaw / 2), z: 0, w: Math.cos(yaw / 2) });
const smooth = (t: number) => (t <= 0 ? 0 : t >= 1 ? 1 : t * t * (3 - 2 * t));

/** Rotation vector (axis × angle) of q, angle in [0, π]. */
function rotVec(q: Quat): Vec3 {
  const s = q.w < 0 ? -1 : 1;
  const w = Math.min(1, q.w * s);
  const sinHalf = Math.sqrt(Math.max(0, 1 - w * w));
  if (sinHalf < 1e-9) return v3(0, 0, 0);
  const angle = 2 * Math.acos(w);
  return mul(v3(q.x * s, q.y * s, q.z * s), angle / sinHalf);
}

/** Shortest rotation taking unit a to unit b. */
function arc(a: Vec3, b: Vec3): Quat {
  const c = cross(a, b);
  const w = 1 + dot(a, b);
  if (w < 1e-6) {
    const ax = Math.abs(a.x) < 0.9 ? norm(cross(a, v3(1, 0, 0))) : norm(cross(a, v3(0, 1, 0)));
    return { x: ax.x, y: ax.y, z: ax.z, w: 0 };
  }
  const n = Math.hypot(c.x, c.y, c.z, w);
  return { x: c.x / n, y: c.y / n, z: c.z / n, w: w / n };
}

function slerp(a: Quat, b: Quat, t: number): Quat {
  let d = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
  let bb = b;
  if (d < 0) {
    d = -d;
    bb = { x: -b.x, y: -b.y, z: -b.z, w: -b.w };
  }
  if (d > 0.9995) {
    const r = { x: a.x + (bb.x - a.x) * t, y: a.y + (bb.y - a.y) * t, z: a.z + (bb.z - a.z) * t, w: a.w + (bb.w - a.w) * t };
    const n = Math.hypot(r.x, r.y, r.z, r.w);
    return { x: r.x / n, y: r.y / n, z: r.z / n, w: r.w / n };
  }
  const th = Math.acos(d);
  const s = Math.sin(th);
  const wa = Math.sin((1 - t) * th) / s;
  const wb = Math.sin(t * th) / s;
  return { x: a.x * wa + bb.x * wb, y: a.y * wa + bb.y * wb, z: a.z * wa + bb.z * wb, w: a.w * wa + bb.w * wb };
}

/** The yaw-only rotation nearest to q (its local x projected onto the floor). */
function uprightOf(q: Quat): Quat {
  const ax = rotate(q, v3(1, 0, 0));
  return Math.hypot(ax.x, ax.z) < 1e-6 ? IDQ : yawQ(Math.atan2(-ax.z, ax.x));
}

function approach(from: Vec3, to: Vec3, step: number): Vec3 {
  const d = sub(to, from);
  const n = len(d);
  return n <= step ? { ...to } : add(from, mul(d, step / n));
}

// ---------- Records ----------

export interface HandPoints {
  tip: Vec3 | null;
  palm: Vec3 | null;
}
export type Hands = Record<HandSide, HandPoints>;

interface Grab {
  side: HandSide;
  offset: Vec3;
  q0: Quat;
  dir0: Vec3 | null;
}

/** What one body ignores: the hand(s) holding it and those that just let go. */
interface Ignore {
  holding: HandSide | null;
  until: Record<HandSide, number>;
}

interface PropRec {
  body: RAPIER.RigidBody;
  collider: RAPIER.Collider;
  obj: Prop;
  grab: Grab | null;
  ignore: Ignore;
  groups: number;
  /** A balloon pressed against its support (ceiling, floor) at rest: no forces, let it sleep. */
  resting: boolean;
  still: number;
}

interface DieRec {
  id: string;
  body: RAPIER.RigidBody;
  collider: RAPIER.Collider;
  grab: Grab | null;
  ignore: Ignore;
  groups: number;
  rest: number;
  /** A scripted move onto the tray (dice.cover). */
  travel: Travel | null;
}

interface Travel {
  pos: Vec3;
  q0: Quat;
  q1: Quat;
  to: Vec3;
  cruise: number;
  leg: "up" | "over" | "down";
  speed: number;
  total: number;
}

type SetJob =
  | { kind: "shake"; t: number; home: Pose; dir: number; ph: [number, number, number, number] }
  | { kind: "lift"; travel: Travel }
  | { kind: "cover"; action: "cover" | "seat"; stage: "gather" | "cup"; travel: Travel | null }
  | { kind: "drop"; t: number; still: number };

interface SetRec {
  id: string;
  obj: DiceSet;
  /** The tray; while closed it carries the cup's colliders too. Origin: centre of the tray's bottom. */
  tray: RAPIER.RigidBody;
  trayCollider: RAPIER.Collider;
  cupColliders: RAPIER.Collider[];
  /** The cup's own body while open. Origin: centre of its rim. */
  cup: RAPIER.RigidBody | null;
  closed: boolean;
  dice: DieRec[];
  grab: Grab | null;
  cupGrab: Grab | null;
  ignore: Ignore;
  cupIgnore: Ignore;
  groups: number;
  cupGroups: number;
  job: SetJob | null;
  rattleUntil: number;
  /** Something the reducer also writes changed here (a forced release, the end of an action). */
  dirty: boolean;
}

const noIgnore = (): Ignore => ({ holding: null, until: { left: -Infinity, right: -Infinity } });

export class PropsSim {
  private props = new Map<string, PropRec>();
  private sets = new Map<string, SetRec>();
  private legs: { body: RAPIER.RigidBody; collider: RAPIER.Collider; pos: Vec3; target: Vec3; vel: Vec3 } | null = null;
  private legsOn = false;
  private hands: Hands = { left: { tip: null, palm: null }, right: { tip: null, palm: null } };
  /** The hands as last reported (the interpolated spheres lag them by up to one report). */
  private reported: Hands = { left: { tip: null, palm: null }, right: { tip: null, palm: null } };
  /** Interpolated index tip of each hand over the last steps, newest last (null: not tracked). */
  private track: Record<HandSide, Array<Vec3 | null>> = { left: [], right: [] };
  private clock = 0;
  private propsDirty = false;
  private landmarks: RoomState["landmarks"] = [];
  private room: RoomState["room"] = { width: 4, height: 2.5, depth: 4 };
  private head: RoomState["headset"]["head"] = null;
  /** Times a die was put back inside a closed cup (tests). */
  containmentFixes = 0;
  /** Random numbers for shakes, starting faces and nudges (tests may replace it). */
  rand: () => number = Math.random;

  constructor(private world: RAPIER.World, private dt: number) {}

  hasBodies(): boolean {
    return this.props.size > 0 || this.sets.size > 0;
  }

  /** True while anything moves, is held, runs a scripted action, or has a change to read back. */
  awake(): boolean {
    if (this.propsDirty) return true;
    for (const p of this.props.values()) if (p.grab || !p.body.isSleeping()) return true;
    for (const s of this.sets.values()) {
      if (s.dirty || s.job || s.grab || s.cupGrab || !s.tray.isSleeping() || (s.cup && !s.cup.isSleeping())) return true;
      for (const d of s.dice) if (d.grab || d.travel || !d.body.isSleeping()) return true;
    }
    return false;
  }

  wakeAll() {
    for (const p of this.props.values()) {
      p.body.wakeUp();
      p.resting = false;
    }
    for (const s of this.sets.values()) {
      s.tray.wakeUp();
      s.cup?.wakeUp();
      for (const d of s.dice) d.body.wakeUp();
    }
  }

  // ---------- Sync ----------

  /** Mirror the room state: create / remove bodies, start and end holds and scripted actions, move the legs. */
  sync(state: RoomState, hands: Hands) {
    this.hands = hands;
    const hs = state.headset;
    for (const side of ["left", "right"] as const) {
      this.reported[side] = { tip: hs.connected ? hs.hands[side].indexTip : null, palm: hs.connected ? hs.hands[side].palm : null };
    }
    this.landmarks = state.landmarks;
    this.room = state.room;
    this.head = state.headset.connected ? state.headset.head : null;
    this.syncProps(state.props ?? []);
    this.syncDice(state.dice ?? []);
    this.syncLegs();
  }

  private syncProps(props: Prop[]) {
    const seen = new Set<string>();
    for (const p of props) {
      seen.add(p.id);
      let rec = this.props.get(p.id);
      if (!rec) {
        rec = this.makeProp(p);
        this.props.set(p.id, rec);
      } else if (rec.obj !== p) {
        const o = rec.obj;
        if (o.x !== p.x || o.y !== p.y || o.z !== p.z || o.q.x !== p.q.x || o.q.y !== p.q.y || o.q.z !== p.q.z || o.q.w !== p.q.w) {
          // Changed from outside the physics (room.set): teleport.
          rec.body.setTranslation(p, true);
          rec.body.setRotation(p.q, true);
          rec.body.setLinvel(v3(0, 0, 0), true);
          rec.body.setAngvel(v3(0, 0, 0), true);
          rec.resting = false;
        }
      }
      rec.obj = p;
      const want = p.held ?? null;
      const have = rec.grab?.side ?? null;
      if (want !== have) {
        if (have) this.release(rec.body, rec, false, this.propGravity(p));
        if (want) this.startGrab(rec.body, rec, want);
      }
    }
    for (const [id, rec] of this.props) {
      if (seen.has(id)) continue;
      this.world.removeRigidBody(rec.body);
      this.props.delete(id);
    }
  }

  private propGravity(p: Prop) {
    return p.kind === "balloon" ? 0 : 1;
  }

  private makeProp(p: Prop): PropRec {
    const body = this.world.createRigidBody(
      RAPIER.RigidBodyDesc.dynamic()
        .setTranslation(p.x, p.y, p.z)
        .setRotation(p.q)
        .setCcdEnabled(true)
        .setGravityScale(this.propGravity(p))
        .setAngularDamping(p.kind === "balloon" ? 0.5 : 0.05),
    );
    const desc = RAPIER.ColliderDesc.ball(p.radius).setRestitutionCombineRule(RAPIER.CoefficientCombineRule.Max);
    if (p.kind === "ball") {
      const s = BALLS[p.variant];
      desc.setMass(s.mass).setRestitution(s.restitution).setFriction(s.friction);
    } else {
      const s = BALLOONS[p.gas];
      desc.setMass(s.mass).setRestitution(s.restitution).setFriction(s.friction);
    }
    const g = this.propGroups(noIgnore());
    const collider = this.world.createCollider(desc.setCollisionGroups(g), body);
    return { body, collider, obj: p, grab: null, ignore: noIgnore(), groups: g, resting: false, still: 0 };
  }

  /**
   * The hand bits a body ignores: the holding hand, and a hand that let go of it until HAND_REGRAB has passed and
   * the hand is clear of it (`bound`: a sphere around the body), so a fingertip left resting on it does not shove it.
   */
  private ignoredBits(ig: Ignore, bound?: { c: Vec3; r: number }): number {
    let bits = 0;
    for (const side of ["left", "right"] as const) {
      if (ig.holding === side) bits |= handBit(side);
      else if (this.clock < ig.until[side]) {
        bits |= handBit(side);
        if (bound && this.handNear(side, bound)) ig.until[side] = this.clock + 0.1;
      }
    }
    return bits;
  }

  private handNear(side: HandSide, b: { c: Vec3; r: number }): boolean {
    const h = this.hands[side];
    const near = (p: Vec3 | null, r: number) => p !== null && len(sub(p, b.c)) < b.r + r + 0.01;
    return near(h.tip, 0.04) || near(h.palm, 0.06);
  }

  private propGroups(ig: Ignore, bound?: { c: Vec3; r: number }): number {
    let filter = G_WORLD | G_PROP | G_DICE | G_TOWER | G_LEGS | G_HAND_LEFT | G_HAND_RIGHT;
    filter &= ~this.ignoredBits(ig, bound);
    // Held (and just let go of): the legs do not kick it either.
    if (ig.holding || this.clock < Math.max(ig.until.left, ig.until.right)) filter &= ~G_LEGS;
    return groups(G_PROP, filter);
  }

  private diceGroups(ig: Ignore, sealed: boolean, bound?: { c: Vec3; r: number }): number {
    let filter = G_WORLD | G_PROP | G_DICE | G_TOWER | G_HAND_LEFT | G_HAND_RIGHT;
    // Inside a closed cup no hand reaches the dice.
    if (sealed) filter &= ~(G_HAND_LEFT | G_HAND_RIGHT);
    filter &= ~this.ignoredBits(ig, bound);
    return groups(G_DICE, filter);
  }

  // ---------- Holding ----------

  private startGrab(body: RAPIER.RigidBody, owner: { grab: Grab | null; ignore: Ignore }, side: HandSide) {
    // The offset is taken from the hand as reported (what the grab was checked against); the spheres catch up within a report.
    const tip = this.reported[side].tip ?? this.hands[side].tip;
    if (!tip) return;
    const palm = this.reported[side].tip ? this.reported[side].palm : this.hands[side].palm;
    const p = vec(body.translation());
    owner.grab = { side, offset: sub(p, tip), q0: quat(body.rotation()), dir0: palm ? norm(sub(tip, palm)) : null };
    owner.ignore.holding = side;
    body.setBodyType(RAPIER.RigidBodyType.Dynamic, true);
    body.setGravityScale(0, true);
    body.wakeUp();
  }

  /** Let go: the hand's recent velocity (or nothing for a lost hand), gravity back, the hand ignored a moment longer. */
  private release(body: RAPIER.RigidBody, owner: { grab: Grab | null; ignore: Ignore }, lost: boolean, gravity: number, throwIt = true) {
    const g = owner.grab;
    if (!g) return;
    owner.grab = null;
    owner.ignore.holding = null;
    owner.ignore.until[g.side] = this.clock + HAND_REGRAB;
    body.setGravityScale(gravity, true);
    body.setLinvel(lost || !throwIt ? v3(0, 0, 0) : this.handVelocity(g.side), true);
    if (!throwIt) body.setAngvel(v3(0, 0, 0), true);
    body.wakeUp();
  }

  /** The hand's mean velocity over the last THROW_WINDOW_STEPS steps, capped. */
  handVelocity(side: HandSide): Vec3 {
    const t = this.track[side];
    const n = Math.min(THROW_WINDOW_STEPS, t.length - 1);
    const last = t[t.length - 1];
    const first = t[t.length - 1 - n];
    if (n < 1 || !last || !first) return v3(0, 0, 0);
    return capLen(mul(sub(last, first), 1 / (n * this.dt)), THROW_MAX_SPEED);
  }

  /** Drive a held body toward the hand. False when the hand is gone (the caller releases). */
  private drive(body: RAPIER.RigidBody, g: Grab, maxAccel = HOLD_MAX_ACCEL): boolean {
    const tip = this.hands[g.side].tip;
    if (!tip) return false;
    const palm = this.hands[g.side].palm;
    const turn = g.dir0 && palm ? arc(g.dir0, norm(sub(tip, palm))) : IDQ;
    const target = add(tip, rotate(turn, g.offset));
    const tq = qmul(turn, g.q0);
    const t = this.track[g.side];
    const prev = t.length >= 2 ? t[t.length - 2] : null;
    const handV = prev ? mul(sub(tip, prev), 1 / this.dt) : v3(0, 0, 0);
    const p = vec(body.translation());
    const want = capLen(add(handV, mul(sub(target, p), 1 / (HOLD_GAIN_STEPS * this.dt))), HOLD_MAX_SPEED);
    const cur = vec(body.linvel());
    body.setLinvel(add(cur, capLen(sub(want, cur), maxAccel * this.dt)), true);
    const q = quat(body.rotation());
    body.setAngvel(capLen(mul(rotVec(qmul(tq, conj(q))), 1 / (HOLD_GAIN_STEPS * this.dt)), HOLD_MAX_SPIN), true);
    return true;
  }

  // ---------- Legs ----------

  private legsTarget(): { at: Vec3; on: boolean } | null {
    const h = this.head;
    if (!h || this.props.size === 0) return null;
    const f = norm(v3(h.forward.x, 0, h.forward.z));
    return { at: v3(h.pos.x - f.x * LEGS_BEHIND_EYES, LEGS_TOP / 2, h.pos.z - f.z * LEGS_BEHIND_EYES), on: h.pos.y >= LEGS_MIN_HEAD_Y };
  }

  private syncLegs() {
    const t = this.legsTarget();
    if (!t) {
      if (this.legs) this.world.removeRigidBody(this.legs.body);
      this.legs = null;
      return;
    }
    this.legsOn = t.on;
    if (!this.legs) {
      const body = this.world.createRigidBody(RAPIER.RigidBodyDesc.kinematicPositionBased().setTranslation(t.at.x, t.at.y, t.at.z));
      const collider = this.world.createCollider(
        RAPIER.ColliderDesc.capsule(LEGS_TOP / 2 - LEGS_RADIUS, LEGS_RADIUS).setFriction(0.5).setCollisionGroups(LEGS_COLLISION_GROUPS),
        body,
      );
      this.legs = { body, collider, pos: { ...t.at }, target: { ...t.at }, vel: v3(0, 0, 0) };
    }
    const l = this.legs;
    l.collider.setEnabled(t.on);
    if (l.target.x === t.at.x && l.target.z === t.at.z) return;
    const d = sub(t.at, l.pos);
    l.target = { ...t.at };
    if (len(d) > TELEPORT) {
      l.pos = { ...t.at };
      l.vel = v3(0, 0, 0);
      l.body.setTranslation(t.at, true);
    } else {
      l.vel = mul(d, 1 / REPORT_INTERVAL);
    }
  }

  /** Where the legs are and whether they kick (tests). */
  legsState(): { pos: Vec3; on: boolean } | null {
    return this.legs ? { pos: vec(this.legs.body.translation()), on: this.legsOn } : null;
  }

  private stepLegs() {
    const l = this.legs;
    if (!l) return;
    const next = { ...l.pos };
    for (const ax of ["x", "y", "z"] as const) {
      const s = l.vel[ax] * this.dt;
      const left = l.target[ax] - l.pos[ax];
      next[ax] = Math.abs(s) >= Math.abs(left) || Math.sign(s) !== Math.sign(left) ? l.target[ax] : l.pos[ax] + s;
    }
    l.pos = next;
    l.body.setNextKinematicTranslation(next);
  }

  // ---------- Stepping ----------

  /** Before world.step(): record the hands, drive held things and scripted moves, apply air and rolling forces. */
  beforeStep(hands: Hands) {
    this.hands = hands;
    this.clock += this.dt;
    for (const side of ["left", "right"] as const) {
      const t = this.track[side];
      t.push(hands[side].tip ? { ...hands[side].tip! } : null);
      if (t.length > THROW_WINDOW_STEPS + 2) t.shift();
    }
    this.stepLegs();
    for (const rec of this.props.values()) this.stepProp(rec);
    for (const s of this.sets.values()) this.stepSetBefore(s);
  }

  private refreshGroups(c: RAPIER.Collider, owner: { groups: number }, g: number) {
    if (owner.groups === g) return;
    owner.groups = g;
    c.setCollisionGroups(g);
  }

  private stepProp(rec: PropRec) {
    const b = rec.body;
    this.refreshGroups(rec.collider, rec, this.propGroups(rec.ignore, { c: vec(rec.body.translation()), r: rec.obj.radius }));
    if (rec.grab) {
      if (!this.drive(b, rec.grab)) {
        this.release(b, rec, true, this.propGravity(rec.obj));
        this.propsDirty = true;
      }
      return;
    }
    const p = rec.obj;
    const v = vec(b.linvel());
    const speed = len(v);
    if (p.kind === "balloon") {
      const s = BALLOONS[p.gas];
      if (rec.resting) {
        if (b.isSleeping() || speed < 0.05) return;
        rec.resting = false;
      }
      if (b.isSleeping()) b.wakeUp();
      // Pressed against what holds it (ceiling for helium, floor for air) and still: stop pushing, let it sleep.
      if (speed < 0.02) {
        rec.still += this.dt;
        if (rec.still > 0.5 && this.touching(rec, v3(0, Math.sign(s.lift), 0), p.radius + 0.01)) {
          rec.resting = true;
          rec.still = 0;
          b.setLinvel(v3(0, 0, 0), false);
          return;
        }
      } else rec.still = 0;
      const area = Math.PI * p.radius * p.radius;
      const drag = mul(v, -(s.linearDrag + 0.5 * AIR_DENSITY * s.drag * area * speed));
      let nv = add(v, mul(add(drag, v3(0, s.lift, 0)), this.dt / s.mass));
      // Drag never reverses the motion within a step.
      if (dot(nv, v) < 0 && Math.abs(s.lift) * this.dt / s.mass < speed) nv = v3(0, (s.lift * this.dt) / s.mass, 0);
      b.setLinvel(capLen(nv, BALLOON_MAX_SPEED), true);
      // Swing back upright like a pendulum (the knot and string hang below the centre).
      const up = rotate(quat(b.rotation()), v3(0, 1, 0));
      const err = cross(up, v3(0, 1, 0));
      const w = vec(b.angvel());
      const k = BALLOON_UPRIGHT_W * BALLOON_UPRIGHT_W;
      const c = 2 * BALLOON_UPRIGHT_ZETA * BALLOON_UPRIGHT_W;
      b.setAngvel(add(w, mul(sub(mul(err, k), mul(w, c)), this.dt)), true);
      return;
    }
    if (b.isSleeping()) return;
    const s = BALLS[p.variant];
    // Quadratic air drag.
    if (speed > 1e-6) {
      const dv = Math.min(speed, (0.5 * AIR_DENSITY * s.drag * Math.PI * p.radius * p.radius * speed * speed * this.dt) / s.mass);
      b.setLinvel(sub(v, mul(v, dv / speed)), true);
    }
    // Rolling resistance while on something: slow rolling and spin together so it keeps rolling, not sliding.
    const lv = vec(b.linvel());
    const vh = Math.hypot(lv.x, lv.z);
    if (Math.abs(lv.y) < 0.3 && this.touching(rec, v3(0, -1, 0), p.radius + 0.005)) {
      const dec = s.rolling * G * this.dt;
      const k = vh > dec ? (vh - dec) / vh : 0;
      b.setLinvel(v3(lv.x * k, lv.y, lv.z * k), true);
      const w = vec(b.angvel());
      b.setAngvel(mul(w, vh > dec ? k : Math.max(0, 1 - 20 * this.dt)), true);
    }
  }

  /** Whether something (not a hand or the legs) is within `reach` of the prop's centre along dir. */
  private touching(rec: PropRec, dir: Vec3, reach: number): boolean {
    const t = rec.body.translation();
    const hit = this.world.castRay(
      new RAPIER.Ray(t, dir),
      reach,
      true,
      undefined,
      groups(G_PROP, G_WORLD | G_PROP | G_DICE | G_TOWER),
      undefined,
      rec.body,
    );
    return hit !== null;
  }

  /** After world.step(): dice containment, rest and rattle bookkeeping, end of scripted actions. */
  afterStep() {
    for (const s of this.sets.values()) this.stepSetAfter(s);
  }

  // ---------- Toss ----------

  /** Throw a prop in a gentle arc so it arrives at chest height in front of the head. */
  toss(id: string, head: { pos: Vec3; forward: Vec3 }) {
    const rec = this.props.get(id);
    if (!rec || rec.grab) return;
    const f = norm(v3(head.forward.x, 0, head.forward.z));
    const target = v3(head.pos.x + f.x * 0.45, Math.max(0.3, head.pos.y - 0.35), head.pos.z + f.z * 0.45);
    const from = vec(rec.body.translation());
    const d = len(sub(target, from));
    // Shoot (gravity, lift and drag simulated), trying longer and higher arcs when the air slows it too much.
    const T0 = Math.min(1.3, Math.max(0.6, 0.55 + 0.12 * d));
    let vel = v3(0, 0, 0);
    let bestErr = Infinity;
    for (const T of [T0, T0 + 0.3, T0 + 0.6, T0 + 1, T0 + 1.5]) {
      let v = v3((target.x - from.x) / T, (target.y - from.y + 0.5 * G * T * T) / T, (target.z - from.z) / T);
      for (let i = 0; i < 10; i++) v = capLen(add(v, mul(sub(target, this.flight(rec.obj, from, v, T)), 1 / T)), TOSS_MAX_SPEED);
      const err = len(sub(target, this.flight(rec.obj, from, v, T)));
      if (err < bestErr) {
        bestErr = err;
        vel = v;
      }
      if (err < 0.03) break;
    }
    rec.resting = false;
    rec.body.setLinvel(vel, true);
    rec.body.setAngvel(v3((this.rand() - 0.5) * 4, (this.rand() - 0.5) * 4, (this.rand() - 0.5) * 4), true);
  }

  /** Where a prop thrown from p at v is after T seconds of flight (gravity or lift, and drag; no collisions). */
  private flight(p: Prop, from: Vec3, v0: Vec3, T: number): Vec3 {
    let pos = { ...from };
    let v = { ...v0 };
    const area = Math.PI * p.radius * p.radius;
    const steps = Math.round(T / this.dt);
    for (let i = 0; i < steps; i++) {
      const speed = len(v);
      let a: Vec3;
      if (p.kind === "ball") {
        const s = BALLS[p.variant];
        a = add(v3(0, -G, 0), mul(v, -(0.5 * AIR_DENSITY * s.drag * area * speed) / s.mass));
      } else {
        const s = BALLOONS[p.gas];
        a = mul(add(mul(v, -(s.linearDrag + 0.5 * AIR_DENSITY * s.drag * area * speed)), v3(0, s.lift, 0)), 1 / s.mass);
      }
      v = add(v, mul(a, this.dt));
      pos = add(pos, mul(v, this.dt));
    }
    return pos;
  }

  // ---------- Reading back ----------

  /** Props with poses and `held` read from the simulation; the same array when nothing changed. */
  readProps(props: Prop[]): Prop[] {
    let changed = false;
    const out = props.map((p) => {
      const rec = this.props.get(p.id);
      if (!rec) return p;
      if (rec.obj === p && rec.body.isSleeping() && !this.propsDirty) return p;
      const t = rec.body.translation();
      const r = roundQ(quat(rec.body.rotation()));
      const held = rec.grab?.side;
      const x = round(t.x);
      const y = round(t.y);
      const z = round(t.z);
      if (x === p.x && y === p.y && z === p.z && r.x === p.q.x && r.y === p.q.y && r.z === p.q.z && r.w === p.q.w && held === p.held) {
        rec.obj = p;
        return p;
      }
      const n = { ...p, x, y, z, q: r } as Prop;
      if (held) n.held = held;
      else delete n.held;
      changed = true;
      rec.obj = n;
      return n;
    });
    this.propsDirty = false;
    return changed ? out : props;
  }

  // ============================== Dice ==============================

  private syncDice(sets: DiceSet[]) {
    const seen = new Set<string>();
    for (const s of sets) {
      seen.add(s.id);
      let rec = this.sets.get(s.id);
      if (rec && rec.obj !== s) {
        const a = rec.obj.base;
        const b = s.base;
        if (a.x !== b.x || a.y !== b.y || a.z !== b.z || a.q.x !== b.q.x || a.q.y !== b.q.y || a.q.z !== b.q.z || a.q.w !== b.q.w) {
          // Moved from outside the physics (room.set rebuilt it): start over.
          this.removeSet(rec);
          rec = undefined;
        }
      }
      if (!rec) {
        rec = this.makeSet(s);
        this.sets.set(s.id, rec);
        continue;
      }
      if (rec.obj === s) continue;
      const old = rec.obj;
      rec.obj = s;
      this.syncSetHolds(rec, s);
      // A scripted action asked for.
      if (s.action !== old.action && (s.action === "shake" || s.action === "lift" || s.action === "cover") && !rec.job) this.startJob(rec, s.action);
    }
    for (const [id, rec] of this.sets) {
      if (seen.has(id)) continue;
      this.removeSet(rec);
      this.sets.delete(id);
    }
  }

  private removeSet(rec: SetRec) {
    this.world.removeRigidBody(rec.tray);
    if (rec.cup) this.world.removeRigidBody(rec.cup);
    for (const d of rec.dice) this.world.removeRigidBody(d.body);
  }

  private makeSet(s: DiceSet): SetRec {
    const tray = this.world.createRigidBody(
      RAPIER.RigidBodyDesc.dynamic().setTranslation(s.base.x, s.base.y, s.base.z).setRotation(s.base.q).setCcdEnabled(true).setAngularDamping(0.2),
    );
    const g = this.diceGroups(noIgnore(), false);
    const trayCollider = this.world.createCollider(
      RAPIER.ColliderDesc.cylinder(DICE_TRAY.thickness / 2, DICE_TRAY.radius)
        .setTranslation(0, DICE_TRAY.thickness / 2, 0)
        // The cup's weight is carried by the tray's collider whether or not the cup is on it (its own colliders there
        // are massless): a body whose mass changes while it rests on a table gets kicked off it by the solver.
        .setMass(DICE_TRAY.mass + DICE_CUP.mass)
        .setFriction(DICE_TRAY.friction)
        .setRestitution(0.1)
        .setCollisionGroups(g),
      tray,
    );
    const rec: SetRec = {
      id: s.id,
      obj: s,
      tray,
      trayCollider,
      cupColliders: [],
      cup: null,
      closed: s.covered,
      dice: [],
      grab: null,
      cupGrab: null,
      ignore: noIgnore(),
      cupIgnore: noIgnore(),
      groups: g,
      cupGroups: g,
      job: null,
      rattleUntil: -Infinity,
      dirty: true,
    };
    if (s.covered) rec.cupColliders = this.makeCupColliders(tray, DICE_TRAY.thickness, g);
    else {
      rec.cup = this.makeCupBody(s.cup, false);
      rec.cupColliders = this.makeCupColliders(rec.cup, 0, g);
    }
    const slots = diceSlots(s.dice.length);
    const top = DICE_TRAY.thickness + DIE.size / 2 + 0.0005;
    s.dice.forEach((d, i) => {
      let pos: Vec3;
      let q: Quat;
      if (d.x !== undefined && d.y !== undefined && d.z !== undefined && d.q) {
        pos = v3(d.x, d.y, d.z);
        q = d.q;
      } else {
        const sl = slots[i] ?? { x: 0, z: 0 };
        pos = add(vec(s.base), rotate(s.base.q, v3(sl.x, top, sl.z)));
        q = qmul(s.base.q, dieRotationFor(1 + Math.floor(this.rand() * 6), this.rand() * 2 * Math.PI));
      }
      rec.dice.push(this.makeDie(d.id, pos, q, rec.closed));
    });
    this.syncSetHolds(rec, s);
    if (s.action === "shake" || s.action === "lift" || s.action === "cover") this.startJob(rec, s.action);
    return rec;
  }

  private makeDie(id: string, pos: Vec3, q: Quat, sealed: boolean): DieRec {
    const body = this.world.createRigidBody(
      RAPIER.RigidBodyDesc.dynamic()
        .setTranslation(pos.x, pos.y, pos.z)
        .setRotation(q)
        .setCcdEnabled(true)
        .setLinearDamping(0.05)
        .setAngularDamping(0.3)
        .setAdditionalSolverIterations(4),
    );
    const h = DIE.size / 2 - DIE.edgeRadius;
    const g = this.diceGroups(noIgnore(), sealed);
    const collider = this.world.createCollider(
      RAPIER.ColliderDesc.roundCuboid(h, h, h, DIE.edgeRadius)
        .setMass(DIE.mass)
        .setFriction(DIE.friction)
        .setRestitution(DIE.restitution)
        .setRestitutionCombineRule(RAPIER.CoefficientCombineRule.Max)
        .setCollisionGroups(g),
      body,
    );
    return { id, body, collider, grab: null, ignore: noIgnore(), groups: g, rest: 0, travel: null };
  }

  private makeCupBody(pose: Pose, kinematic: boolean): RAPIER.RigidBody {
    const desc = kinematic ? RAPIER.RigidBodyDesc.kinematicPositionBased() : RAPIER.RigidBodyDesc.dynamic();
    return this.world.createRigidBody(desc.setTranslation(pose.x, pose.y, pose.z).setRotation(pose.q).setCcdEnabled(true).setAngularDamping(0.2));
  }

  /** The cup's colliders on `parent`, its rim `y0` above the parent's origin: wall segments (convex hulls), top disc, knob. On the tray (y0 > 0) they are massless. */
  private makeCupColliders(parent: RAPIER.RigidBody, y0: number, g: number): RAPIER.Collider[] {
    const c = DICE_CUP;
    const m = y0 > 0 ? 0 : 1;
    const out: RAPIER.Collider[] = [];
    // Polygon radii chosen so the flat faces are at least the drawn radius from the axis.
    const k = 1 / Math.cos(Math.PI / CUP_SEGMENTS);
    const top = c.height - c.topThickness;
    const rings: Array<[number, number]> = [
      [c.rimInnerRadius * k, 0],
      [(c.rimOuterRadius + CUP_WALL_EXTRA) * k, 0],
      [c.topInnerRadius * k, top],
      [(c.topOuterRadius + CUP_WALL_EXTRA) * k, c.height],
    ];
    const wallMass = c.mass * 0.7;
    for (let i = 0; i < CUP_SEGMENTS; i++) {
      const pts: number[] = [];
      for (const a of [(2 * Math.PI * i) / CUP_SEGMENTS, (2 * Math.PI * (i + 1)) / CUP_SEGMENTS]) {
        for (const [r, y] of rings) pts.push(r * Math.cos(a), y0 + y, r * Math.sin(a));
      }
      const desc = RAPIER.ColliderDesc.convexHull(new Float32Array(pts));
      if (!desc) continue;
      out.push(this.world.createCollider(desc.setMass((m * wallMass) / CUP_SEGMENTS).setFriction(0.4).setRestitution(0.2).setCollisionGroups(g), parent));
    }
    out.push(
      this.world.createCollider(
        RAPIER.ColliderDesc.cylinder((c.topThickness + CUP_TOP_EXTRA) / 2, c.topOuterRadius + CUP_WALL_EXTRA)
          .setTranslation(0, y0 + c.height - (c.topThickness - CUP_TOP_EXTRA) / 2, 0)
          .setMass(m * c.mass * 0.22)
          .setFriction(0.4)
          .setRestitution(0.2)
          .setCollisionGroups(g),
        parent,
      ),
    );
    out.push(
      this.world.createCollider(
        RAPIER.ColliderDesc.ball(c.knobRadius).setTranslation(0, y0 + c.knobCenter, 0).setMass(m * c.mass * 0.08).setFriction(0.5).setCollisionGroups(g),
        parent,
      ),
    );
    return out;
  }

  private trayPose(rec: SetRec): Pose {
    return { ...vec(rec.tray.translation()), q: quat(rec.tray.rotation()) };
  }

  /** Where the cup is: on the tray while closed, else its own body. */
  private cupPose(rec: SetRec): Pose {
    if (rec.cup) return { ...vec(rec.cup.translation()), q: quat(rec.cup.rotation()) };
    const t = this.trayPose(rec);
    return { ...add(vec(t), rotate(t.q, v3(0, DICE_TRAY.thickness, 0))), q: t.q };
  }

  /** Take the cup off the tray into its own body (kinematic for a scripted lift, dynamic for a hand). */
  private split(rec: SetRec, kinematic: boolean) {
    if (!rec.closed) return;
    const pose = this.cupPose(rec);
    for (const c of rec.cupColliders) this.world.removeCollider(c, true);
    rec.cup = this.makeCupBody(pose, kinematic);
    const v = rec.tray.linvel();
    if (!kinematic) rec.cup.setLinvel(v, true);
    rec.cupColliders = this.makeCupColliders(rec.cup, 0, rec.cupGroups);
    rec.closed = false;
    for (const d of rec.dice) d.body.wakeUp();
    rec.tray.wakeUp();
    rec.dirty = true;
  }

  /** Put the cup back on the tray: its colliders become part of the tray's body. */
  private merge(rec: SetRec) {
    if (rec.closed || !rec.cup) return;
    this.world.removeRigidBody(rec.cup);
    rec.cup = null;
    rec.cupGrab = null;
    // A hand that just let go of the cup keeps passing through the closed set until it is clear of it.
    for (const side of ["left", "right"] as const) rec.ignore.until[side] = Math.max(rec.ignore.until[side], rec.cupIgnore.until[side]);
    rec.cupIgnore = noIgnore();
    rec.cupColliders = this.makeCupColliders(rec.tray, DICE_TRAY.thickness, rec.groups);
    rec.cupGroups = rec.groups;
    rec.closed = true;
    rec.tray.wakeUp();
    for (const d of rec.dice) d.body.wakeUp();
    this.contain(rec);
    rec.dirty = true;
  }

  private syncSetHolds(rec: SetRec, s: DiceSet) {
    // The whole closed set.
    const wantSet = s.held ?? null;
    if (wantSet !== (rec.grab?.side ?? null)) {
      if (rec.grab) this.releaseSet(rec);
      if (wantSet && rec.closed) {
        this.startGrab(rec.tray, rec, wantSet);
        if (rec.job?.kind === "drop") rec.job = null;
      }
    }
    // The cup.
    const wantCup = s.cup.held ?? null;
    if (wantCup !== (rec.cupGrab?.side ?? null)) {
      if (rec.cupGrab) this.releaseCup(rec);
      if (wantCup) {
        if (rec.closed) {
          if (rec.grab) this.release(rec.tray, rec, false, 1, false);
          rec.job = null;
          this.split(rec, false);
        }
        if (rec.cup) this.startGrab(rec.cup, cupOwner(rec), wantCup);
      }
    }
    // Single dice.
    for (const d of rec.dice) {
      const want = s.dice.find((x) => x.id === d.id)?.held ?? null;
      if (want === (d.grab?.side ?? null)) continue;
      if (d.grab) this.release(d.body, d, false, 1);
      if (want && !rec.closed) {
        d.travel = null;
        this.startGrab(d.body, d, want);
      }
    }
  }

  private releaseSet(rec: SetRec) {
    // Let go of the closed set: it comes down upright onto whatever is below, not thrown.
    this.release(rec.tray, rec, false, 1, false);
    rec.job = { kind: "drop", t: 0, still: 0 };
    rec.dirty = true;
  }

  private releaseCup(rec: SetRec) {
    if (!rec.cup) return;
    const owner = cupOwner(rec);
    const pose = this.cupPose(rec);
    const tray = this.trayPose(rec);
    const trayTop = add(vec(tray), rotate(tray.q, v3(0, DICE_TRAY.thickness, 0)));
    const axis = rotate(pose.q, v3(0, 1, 0));
    const trayUp = rotate(tray.q, v3(0, 1, 0));
    const rel = sub(vec(pose), trayTop);
    const along = dot(rel, trayUp);
    const across = len(sub(rel, mul(trayUp, along)));
    if (across < SEAT_DISTANCE && along > -0.01 && along < 0.12 && dot(axis, trayUp) > SEAT_COS) {
      // Put down over the tray: it seats and covers the dice.
      this.release(rec.cup, owner, false, 1, false);
      this.startJob(rec, "seat");
      return;
    }
    this.release(rec.cup, owner, false, 1);
  }

  // ---------- Scripted actions ----------

  private setAction(rec: SetRec): DiceAction | null {
    const j = rec.job;
    if (!j) return null;
    if (j.kind === "cover") return j.action;
    return j.kind;
  }

  private startJob(rec: SetRec, action: "shake" | "lift" | "cover" | "seat") {
    rec.dirty = true;
    if (action === "shake") {
      if (!rec.closed) return;
      const r = this.rand;
      rec.job = { kind: "shake", t: 0, home: this.trayPose(rec), dir: r() * 2 * Math.PI, ph: [r() * 6.28, r() * 6.28, r() * 6.28, 0.85 + r() * 0.3] };
      rec.tray.setGravityScale(0, true);
      for (const d of rec.dice) d.body.wakeUp();
      return;
    }
    if (action === "lift") {
      if (!rec.closed) return;
      this.split(rec, true);
      for (const c of rec.cupColliders) c.setEnabled(false);
      const from = this.cupPose(rec);
      const tray = this.trayPose(rec);
      const trayTopY = tray.y + DICE_TRAY.thickness;
      const spot = this.besideSpot(rec);
      rec.job = { kind: "lift", travel: this.travel(from, from.q, v3(spot.x, tray.y + 0.001, spot.z), uprightOf(from.q), trayTopY + 0.06, CUP_TRAVEL_SPEED) };
      return;
    }
    // cover / seat: gather strayed dice onto the tray first, then the cup.
    if (rec.closed) return;
    if (rec.cup && rec.cupGrab) return;
    this.gather(rec);
    rec.job = { kind: "cover", action: action === "seat" ? "seat" : "cover", stage: "gather", travel: null };
  }

  private travel(from: Vec3, q0: Quat, to: Vec3, q1: Quat, cruise: number, speed: number): Travel {
    const c = Math.max(cruise, from.y, to.y);
    const total = Math.max(1e-6, c - from.y + Math.hypot(to.x - from.x, to.z - from.z) + c - to.y);
    // Long ways (a die that rolled across the room) go faster, so no scripted move takes much over TRAVEL_MAX_TIME.
    return { pos: { ...from }, q0, q1, to, cruise: c, leg: "up", speed: Math.max(speed, total / TRAVEL_MAX_TIME), total };
  }

  /** Advance a travel one step; returns the pose and whether it arrived. */
  private stepTravel(t: Travel): { pos: Vec3; q: Quat; done: boolean } {
    const goal = t.leg === "up" ? v3(t.pos.x, t.cruise, t.pos.z) : t.leg === "over" ? v3(t.to.x, t.cruise, t.to.z) : t.to;
    t.pos = approach(t.pos, goal, t.speed * this.dt);
    if (t.pos.x === goal.x && t.pos.y === goal.y && t.pos.z === goal.z) {
      if (t.leg === "up") t.leg = "over";
      else if (t.leg === "over") t.leg = "down";
      else return { pos: t.pos, q: t.q1, done: true };
    }
    const left = (t.leg === "up" ? t.cruise - t.pos.y : 0) + (t.leg !== "down" ? Math.hypot(t.to.x - t.pos.x, t.to.z - t.pos.z) : 0) + (t.pos.y - t.to.y);
    return { pos: t.pos, q: slerp(t.q0, t.q1, smooth(1 - left / t.total)), done: false };
  }

  /** A free spot beside the tray for the lifted cup: to the user's right if possible, inside the room and on the same surface. */
  private besideSpot(rec: SetRec): Vec3 {
    const t = this.trayPose(rec);
    const dist = DICE_TRAY.radius + DICE_CUP.rimOuterRadius + 0.025;
    let pref = 0;
    if (this.head) {
      const f = norm(v3(this.head.forward.x, 0, this.head.forward.z));
      pref = Math.atan2(-f.x, f.z); // the user's right: (fz, 0, −fx)
    }
    const m = DICE_CUP.rimOuterRadius + 0.01;
    const level = (x: number, z: number) => {
      const s = surfaceAt(this.landmarks, x, z);
      return s ? surfaceTop(s) : 0;
    };
    const here = level(t.x, t.z);
    let fallback: Vec3 | null = null;
    for (const k of [0, 1, -1, 2, -2, 3, -3, 4]) {
      const a = pref + (k * Math.PI) / 4;
      const p = v3(t.x + Math.cos(a) * dist, t.y, t.z + Math.sin(a) * dist);
      if (p.x < m || p.z < m || p.x > this.room.width - m || p.z > this.room.depth - m) continue;
      fallback ??= p;
      if (Math.abs(level(p.x, p.z) - here) < 0.01) return p;
    }
    return fallback ?? v3(t.x, t.y, t.z);
  }

  /** Dice off the tray (or lying badly) are carried onto free spots on it. */
  private gather(rec: SetRec) {
    const tray = this.trayPose(rec);
    const top = DICE_TRAY.thickness + DIE.size / 2 + 0.0005;
    const slots = diceSlots(rec.dice.length).map((s) => v3(s.x, top, s.z));
    const local = (p: Vec3) => rotate(conj(tray.q), sub(p, vec(tray)));
    const onTray = (d: DieRec) => {
      const l = local(vec(d.body.translation()));
      return Math.hypot(l.x, l.z) < 0.03 && l.y > DICE_TRAY.thickness + 0.004 && l.y < DICE_TRAY.thickness + 0.013 && !d.grab;
    };
    const staying = rec.dice.filter(onTray);
    const free = slots.filter((s) => staying.every((d) => Math.hypot(local(vec(d.body.translation())).x - s.x, local(vec(d.body.translation())).z - s.z) > 0.024));
    let moving = rec.dice.filter((d) => !onTray(d));
    if (moving.length > free.length) {
      // No room between the ones that stayed: lay them all out again.
      moving = rec.dice;
      free.splice(0, free.length, ...slots);
    }
    const trayTopY = tray.y + DICE_TRAY.thickness;
    moving.forEach((d, i) => {
      const slot = free[i]!;
      const to = add(vec(tray), rotate(tray.q, slot));
      const q = quat(d.body.rotation());
      // Lie it flat on the face nearest up, keeping its yaw.
      const value = nearestFace(q);
      const flat = qmul(tray.q, dieRotationFor(value, yawOfDie(q)));
      d.body.setBodyType(RAPIER.RigidBodyType.KinematicPositionBased, true);
      d.collider.setEnabled(false);
      d.travel = this.travel(vec(d.body.translation()), q, to, flat, trayTopY + 0.06, DIE_TRAVEL_SPEED);
    });
  }

  private stepSetBefore(rec: SetRec) {
    const tray = this.trayPose(rec);
    const trayBound = { c: add(vec(tray), rotate(tray.q, v3(0, 0.05, 0))), r: rec.closed ? 0.08 : 0.065 };
    this.refreshGroups(rec.trayCollider, rec, this.diceGroups(rec.ignore, false, trayBound));
    // The cup's colliders: while on the tray they share its groups (and so ignore the hand holding the set).
    let cg = rec.groups;
    if (!rec.closed) {
      const cup = this.cupPose(rec);
      cg = this.diceGroups(rec.cupIgnore, false, { c: add(vec(cup), rotate(cup.q, v3(0, 0.045, 0))), r: 0.07 });
    }
    if (cg !== rec.cupGroups) {
      rec.cupGroups = cg;
      for (const c of rec.cupColliders) c.setCollisionGroups(cg);
    }
    for (const d of rec.dice) this.refreshGroups(d.collider, d, this.diceGroups(d.ignore, rec.closed, { c: vec(d.body.translation()), r: 0.012 }));

    // Hands.
    if (rec.grab && !this.drive(rec.tray, rec.grab, HOLD_MAX_ACCEL_SET)) {
      this.releaseSet(rec);
      rec.dirty = true;
    }
    if (rec.cupGrab && rec.cup) {
      if (!this.drive(rec.cup, rec.cupGrab)) {
        this.release(rec.cup, cupOwner(rec), true, 1);
        rec.dirty = true;
      }
    }
    for (const d of rec.dice) {
      if (d.grab && !this.drive(d.body, d.grab)) {
        this.release(d.body, d, true, 1);
        rec.dirty = true;
      }
      if (d.travel) {
        const s = this.stepTravel(d.travel);
        d.body.setNextKinematicTranslation(s.pos);
        d.body.setNextKinematicRotation(s.q);
        if (s.done) {
          d.travel = null;
          d.body.setBodyType(RAPIER.RigidBodyType.Dynamic, true);
          d.body.setTranslation(s.pos, true);
          d.body.setRotation(s.q, true);
          d.body.setLinvel(v3(0, 0, 0), true);
          d.body.setAngvel(v3(0, 0, 0), true);
          d.collider.setEnabled(true);
        }
      }
    }

    const j = rec.job;
    if (!j) return;
    if (j.kind === "shake") {
      j.t += this.dt;
      const now = this.shakePose(j, j.t);
      const next = this.shakePose(j, j.t + this.dt);
      const p = vec(rec.tray.translation());
      const ff = mul(sub(vec(next), vec(now)), 1 / this.dt);
      rec.tray.setLinvel(capLen(add(ff, mul(sub(vec(now), p), 1 / (HOLD_GAIN_STEPS * this.dt))), HOLD_MAX_SPEED), true);
      const q = quat(rec.tray.rotation());
      const wff = mul(rotVec(qmul(next.q, conj(now.q))), 1 / this.dt);
      rec.tray.setAngvel(capLen(add(wff, mul(rotVec(qmul(now.q, conj(q))), 1 / (HOLD_GAIN_STEPS * this.dt))), HOLD_MAX_SPIN), true);
      if (j.t >= SHAKE_TIME) {
        rec.tray.setTranslation(vec(j.home), true);
        rec.tray.setRotation(j.home.q, true);
        rec.tray.setLinvel(v3(0, 0, 0), true);
        rec.tray.setAngvel(v3(0, 0, 0), true);
        rec.tray.setGravityScale(1, true);
        rec.job = null;
        rec.dirty = true;
      }
    } else if (j.kind === "lift" && rec.cup) {
      const s = this.stepTravel(j.travel);
      rec.cup.setNextKinematicTranslation(s.pos);
      rec.cup.setNextKinematicRotation(s.q);
      if (s.done) {
        rec.cup.setBodyType(RAPIER.RigidBodyType.Dynamic, true);
        rec.cup.setTranslation(s.pos, true);
        rec.cup.setRotation(s.q, true);
        rec.cup.setLinvel(v3(0, 0, 0), true);
        rec.cup.setAngvel(v3(0, 0, 0), true);
        for (const c of rec.cupColliders) c.setEnabled(true);
        rec.job = null;
        rec.dirty = true;
      }
    } else if (j.kind === "cover") {
      if (j.stage === "gather") {
        if (rec.dice.some((d) => d.travel)) return;
        if (!rec.cup) {
          rec.job = null;
          return;
        }
        const tray = this.trayPose(rec);
        const seat = add(vec(tray), rotate(tray.q, v3(0, DICE_TRAY.thickness, 0)));
        const from = this.cupPose(rec);
        rec.cup.setBodyType(RAPIER.RigidBodyType.KinematicPositionBased, true);
        for (const c of rec.cupColliders) c.setEnabled(false);
        j.stage = "cup";
        j.travel = this.travel(vec(from), from.q, seat, tray.q, tray.y + DICE_TRAY.thickness + 0.05, CUP_TRAVEL_SPEED);
        return;
      }
      if (!rec.cup || !j.travel) {
        rec.job = null;
        return;
      }
      const s = this.stepTravel(j.travel);
      rec.cup.setNextKinematicTranslation(s.pos);
      rec.cup.setNextKinematicRotation(s.q);
      if (s.done) {
        rec.job = null;
        this.merge(rec);
      }
    } else if (j.kind === "drop") {
      j.t += this.dt;
      const b = rec.tray;
      const lv = vec(b.linvel());
      b.setLinvel(v3(lv.x * 0.8, lv.y, lv.z * 0.8), true);
      const q = quat(b.rotation());
      const fix = rotVec(qmul(uprightOf(q), conj(q)));
      b.setAngvel(capLen(mul(fix, 1 / 0.1), 10), true);
      const still = len(lv) < 0.03 && len(fix) < 0.035;
      j.still = still ? j.still + this.dt : 0;
      if (j.still > 0.25 || j.t > 3) {
        rec.job = null;
        rec.dirty = true;
      }
    }
  }

  /** The scripted shake's target pose of the tray at time t. */
  private shakePose(j: Extract<SetJob, { kind: "shake" }>, t: number): Pose {
    const home = j.home;
    const rise = smooth(t / SHAKE_RISE) * (1 - smooth((t - (SHAKE_TIME - SHAKE_DOWN)) / SHAKE_DOWN));
    const tau = t - SHAKE_RISE;
    const env = smooth(tau / 0.1) * (1 - smooth((t - (SHAKE_TIME - SHAKE_DOWN - 0.1)) / 0.1));
    const s = j.ph[3];
    const dir = v3(Math.cos(j.dir), 0, Math.sin(j.dir));
    const perp = v3(-dir.z, 0, dir.x);
    const a = 0.03 * Math.sin(2 * Math.PI * 4.0 * s * tau + j.ph[0]);
    const b = 0.015 * Math.sin(2 * Math.PI * 2.7 * s * tau + j.ph[1]);
    const c = 0.015 * Math.sin(2 * Math.PI * 5.5 * s * tau + j.ph[2]);
    const off = add(add(mul(dir, a * env), mul(perp, b * env)), v3(0, SHAKE_HEIGHT * rise + c * env, 0));
    const tilt = 0.15 * env * Math.sin(2 * Math.PI * 4.0 * s * tau + j.ph[0] + Math.PI / 2);
    const tq = { x: perp.x * Math.sin(tilt / 2), y: 0, z: perp.z * Math.sin(tilt / 2), w: Math.cos(tilt / 2) };
    return { ...add(vec(home), off), q: qmul(tq, home.q) };
  }

  private stepSetAfter(rec: SetRec) {
    if (rec.closed) this.contain(rec);
    const trayV = vec(rec.tray.linvel());
    let rattling = false;
    for (const d of rec.dice) {
      const v = vec(d.body.linvel());
      const w = vec(d.body.angvel());
      if (d.grab || d.travel) {
        d.rest = 0;
        continue;
      }
      if (d.body.isSleeping() || (len(v) < DIE_REST_SPEED && len(w) < DIE_REST_SPIN)) d.rest += this.dt;
      else d.rest = 0;
      if (rec.closed && len(sub(v, trayV)) > RATTLE_SPEED) rattling = true;
      // Cocked (leaning on another die or the wall) and still: a little nudge, as a hand tapping the table would.
      if (d.rest > DIE_COCKED_TIME && dieValue(quat(d.body.rotation())) === null && !(rec.job?.kind === "cover")) {
        const r = this.rand;
        const a = r() * 2 * Math.PI;
        d.body.setLinvel(add(trayV, v3(Math.cos(a) * 0.08, 0.35, Math.sin(a) * 0.08)), true);
        d.body.setAngvel(v3((r() - 0.5) * 16, (r() - 0.5) * 4, (r() - 0.5) * 16), true);
        d.rest = 0;
      }
    }
    if (rattling && rec.grab) rec.rattleUntil = this.clock + RATTLE_HOLD;
  }

  /** While the cup is on the tray, no die may be outside it: one that got out (tunnelled) is put back inside. */
  private contain(rec: SetRec) {
    const tray = this.trayPose(rec);
    const inv = conj(tray.q);
    const floor = DICE_TRAY.thickness;
    const ceil = DICE_TRAY.thickness + DICE_CUP.height - DICE_CUP.topThickness;
    const half = DIE.size / 2;
    for (const d of rec.dice) {
      if (d.grab || d.travel) continue;
      const p = vec(d.body.translation());
      const l = rotate(inv, sub(p, vec(tray)));
      const h = l.y - floor;
      const r = Math.hypot(l.x, l.z);
      if (r <= cupInnerRadius(h) + 0.003 && l.y >= floor - 0.003 && l.y <= ceil + 0.003) continue;
      const y = Math.min(Math.max(l.y, floor + half + 0.0005), ceil - half - 0.0005);
      const rMax = Math.max(0, cupInnerRadius(y - floor) - half * Math.SQRT2 - 0.001);
      const s = r > rMax && r > 1e-9 ? rMax / r : 1;
      const back = add(vec(tray), rotate(tray.q, v3(l.x * s, y, l.z * s)));
      d.body.setTranslation(back, true);
      d.body.setLinvel(vec(rec.tray.linvel()), true);
      d.body.setAngvel(v3(0, 0, 0), true);
      this.containmentFixes += 1;
    }
  }

  /** Whether the cup is clear of the dice: open and either well above the tray or beside it. */
  private cupOff(rec: SetRec): boolean {
    if (rec.closed || !rec.cup) return false;
    const tray = this.trayPose(rec);
    const cup = this.cupPose(rec);
    const up = rotate(tray.q, v3(0, 1, 0));
    const rel = sub(vec(cup), add(vec(tray), mul(up, DICE_TRAY.thickness)));
    const along = dot(rel, up);
    const across = len(sub(rel, mul(up, along)));
    return across > DICE_TRAY.radius + DICE_CUP.rimOuterRadius - 0.01 || along > 0.05;
  }

  /** Dice sets with poses, holds, values and actions read from the simulation; the same array when nothing changed. */
  readDice(sets: DiceSet[]): DiceSet[] {
    let changed = false;
    const out = sets.map((s) => {
      const rec = this.sets.get(s.id);
      if (!rec) return s;
      const n = this.readSet(rec, s);
      rec.dirty = false;
      if (n === s) return s;
      changed = true;
      rec.obj = n;
      return n;
    });
    return changed ? out : sets;
  }

  private readSet(rec: SetRec, s: DiceSet): DiceSet {
    const pose = (b: Pose) => ({ x: round(b.x), y: round(b.y), z: round(b.z), q: roundQ(b.q) });
    const off = this.cupOff(rec);
    const idle = !rec.job;
    const dice: DieState[] = rec.dice.map((d) => {
      if (rec.closed) return { id: d.id };
      const t = d.body.translation();
      const q = quat(d.body.rotation());
      const o: DieState = { id: d.id, ...pose({ ...vec(t), q }) };
      if (d.grab) o.held = d.grab.side;
      const v = dieValue(q);
      if (off && idle && !d.grab && !d.travel && d.rest >= DIE_REST_TIME && v !== null) o.value = v;
      return o;
    });
    const cup = { id: s.cup.id, ...pose(this.cupPose(rec)) } as DiceSet["cup"];
    if (rec.cupGrab) cup.held = rec.cupGrab.side;
    const n: DiceSet = {
      id: s.id,
      name: s.name,
      base: pose(this.trayPose(rec)),
      cup,
      dice,
      covered: rec.closed,
      shaking: rec.job?.kind === "shake" || (rec.grab !== null && this.clock < rec.rattleUntil),
      action: this.setAction(rec),
    };
    if (rec.grab) n.held = rec.grab.side;
    if (!rec.closed && dice.length > 0 && dice.every((d) => d.value !== undefined)) n.total = dice.reduce((a, d) => a + d.value!, 0);
    return JSON.stringify(n) === JSON.stringify(s) ? s : n;
  }

  /** Bodies of a dice set (tests). */
  diceBodies(id: string): { tray: RAPIER.RigidBody; cup: RAPIER.RigidBody | null; dice: RAPIER.RigidBody[]; closed: boolean } | null {
    const r = this.sets.get(id);
    return r ? { tray: r.tray, cup: r.cup, dice: r.dice.map((d) => d.body), closed: r.closed } : null;
  }

  /** The body of a prop (tests). */
  propBody(id: string): RAPIER.RigidBody | undefined {
    return this.props.get(id)?.body;
  }
}

/** The cup's hold as the { grab, ignore } owner the holding helpers take. */
function cupOwner(rec: SetRec): { grab: Grab | null; ignore: Ignore } {
  return {
    get grab() {
      return rec.cupGrab;
    },
    set grab(g) {
      rec.cupGrab = g;
    },
    ignore: rec.cupIgnore,
  };
}

/** The face nearest to up (whether or not the die lies flat). */
function nearestFace(q: Quat): number {
  return dieValue(q, -2) ?? 1;
}

/** Yaw of a die about +y: of whichever of its local x / z axes lies flattest. */
function yawOfDie(q: Quat): number {
  const ax = rotate(q, v3(1, 0, 0));
  const az = rotate(q, v3(0, 0, 1));
  const a = Math.abs(ax.y) < Math.abs(az.y) ? ax : az;
  return Math.atan2(-a.z, a.x);
}
