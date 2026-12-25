// The timed, physical part of the block tower game. Owned by Physics (server/physics.ts)
// and stepped inside its 60 Hz loop; see docs/protocol.md, "tower" and "物理".
//
// The pure reducer (server/state.ts reduceTower) validates tower.pull / tower.grab and
// sets phase + active; sync() notices that and starts a job here. Jobs:
//   hold   – the human holds the block: kinematic, follows grab pose + hand displacement
//   slide  – tower.pull: kinematic, slides out along its long axis (toward the pile's side)
//   travel – set aside: no collisions, rise, move over, descend onto the set-aside pile
//   settle – the block is dynamic again (on the pile, or dropping where the human let go);
//            wait until everything sleeps, then finish the move (shared/tower.ts finishMove)
// After every step the sim rebuilds its TowerState (block poses read back from the
// bodies plus phase / turn / status); Physics.readState() copies it into the room state.

import RAPIER from "@dimforge/rapier3d-compat";
import { clamp, type Vec3 } from "../shared/coords";
import {
  ASIDE_DROP_GAP,
  asidePose,
  basePlateSize,
  blockHasFallen,
  finishMove,
  footprintOverlapsColumn,
  inTower,
  longAxis,
  releaseOutcome,
  towerTopY,
  type TowerBlock,
  type TowerPlace,
  type TowerPlayer,
  type TowerPut,
  type TowerState,
} from "../shared/tower";
import type { Quat } from "../shared/protocol";

// ---------- Tuning ----------

/** Wood-ish density, kg/m³ (a block weighs about 0.135 kg). */
export const TOWER_DENSITY = 600;
/** Block–block and block–plate friction. */
export const TOWER_FRICTION = 0.6;
/** Friction of the held / sliding block against its neighbours (combined with Min). */
export const TOWER_HELD_FRICTION = 0.02;
/** The colliders are this much narrower / shorter than the nominal block, so side neighbours do not rub. */
export const TOWER_SIDE_GAP = 0.001;
export const TOWER_END_GAP = 0.002;
/** Extra solver iterations for tower bodies (on top of the world's default 4). */
export const TOWER_EXTRA_SOLVER_ITERATIONS = 8;
export const TOWER_LINEAR_DAMPING = 0.1;
export const TOWER_ANGULAR_DAMPING = 0.5;
/** Hand target speed cap while held, m/s. */
export const TOWER_HOLD_SPEED = 1;
/** Sideways / vertical hand motion is scaled by this while the held block is still in the column. */
export const TOWER_RAIL_FACTOR = 0.25;
/**
 * ...and then clamped to this much sideways / vertically, so a kinematic (infinitely
 * strong) block cannot lift the tower above it or shove its neighbours out.
 */
export const TOWER_RAIL_MAX_SIDE = 0.004;
export const TOWER_RAIL_MAX_UP = 0.001;
/**
 * The rail lets go only once the held block's footprint is this far clear of the column (m).
 * 1 cm was not enough: when the rail let go, the block's top face was still level with the
 * bottom of the level above and Rapier kept a contact between them, so the block's jump up to
 * the hand flung the top of the tower into the air (seen pulling toward −x with a slight lift).
 */
export const TOWER_RAIL_CLEARANCE = 0.03;
/** tower.pull slides the block out at this speed for l + TOWER_SLIDE_EXTRA. */
export const TOWER_SLIDE_SPEED = 0.15;
export const TOWER_SLIDE_EXTRA = 0.03;
/** Setting a block aside travels at this speed; when its way passes the tower it goes this high above the top, else this high above its start / the pile. */
export const TOWER_TRAVEL_SPEED = 0.6;
export const TOWER_TRAVEL_CLEARANCE = 0.06;
export const TOWER_TRAVEL_LOW_CLEARANCE = 0.03;
/** A block the human lets go of clear of the tower drops from where it is; if the hand pushed it into a table it is lifted onto it first. */
export const TOWER_RELEASE_CLEARANCE = 0.01;
/** Settling lasts at least / at most this long (s). */
export const TOWER_SETTLE_MIN = 0.5;
export const TOWER_SETTLE_MAX = 3;
/**
 * A move asked for right after the tower was built waits until it has been stepped this
 * often: before Rapier has its contacts, a kinematic block drags the levels above it along.
 */
export const TOWER_WARMUP_STEPS = 10;

/** Hand contact with the tower is off while a block is held and this long after (s), so the pinching hand does not knock it. */
export const TOWER_GRAB_NO_TOUCH = 0.3;
/** If the tower falls within this long (s) of a human fingertip touching a block, the human caused it. */
export const TOWER_TOUCH_BLAME = 1.0;

// Collision groups: (membership << 16) | filter. The kinematic hand spheres collide with the
// world and cubes only; the soft tower fingertips (server/physics.ts) with tower blocks only.
const G_WORLD = 0x0001;
const G_HAND = 0x0002;
const G_TOWER = 0x0004;
const G_TIP = 0x0008;
export const HAND_COLLISION_GROUPS = (G_HAND << 16) | G_WORLD;
export const TOWER_TIP_COLLISION_GROUPS = (G_TIP << 16) | G_TOWER;
// Balls, balloons and dice (server/propsSim.ts: 0x10, 0x20) knock tower blocks too.
const TOWER_COLLISION_GROUPS = (G_TOWER << 16) | (G_WORLD | G_TOWER | G_TIP | 0x0010 | 0x0020);
/** The base plate is world (so the fingertips pass through it) and collides with everything. */
const PLATE_COLLISION_GROUPS = (G_WORLD << 16) | 0xffff;

// ---------- Small vector / quaternion helpers ----------

const v = (x: number, y: number, z: number): Vec3 => ({ x, y, z });
const vadd = (a: Vec3, b: Vec3) => v(a.x + b.x, a.y + b.y, a.z + b.z);
const vsub = (a: Vec3, b: Vec3) => v(a.x - b.x, a.y - b.y, a.z - b.z);
const vscale = (a: Vec3, s: number) => v(a.x * s, a.y * s, a.z * s);
const vdot = (a: Vec3, b: Vec3) => a.x * b.x + a.y * b.y + a.z * b.z;
const vlen = (a: Vec3) => Math.hypot(a.x, a.y, a.z);
const round = (x: number, k = 1e4) => Math.round(x * k) / k;

/** Move `from` toward `to` by at most `step`. */
function approach(from: Vec3, to: Vec3, step: number): Vec3 {
  const d = vsub(to, from);
  const n = vlen(d);
  return n <= step ? { ...to } : vadd(from, vscale(d, step / n));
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

// ---------- Jobs ----------

interface JobBase {
  id: string;
  by: TowerPlayer;
  /** The console made this move: the cursor follows the block while it moves. */
  follow: boolean;
  from: TowerPlace;
}
type Job =
  | (JobBase & { kind: "hold"; grab: Vec3; q: Quat; disp: Vec3; pos: Vec3 })
  | (JobBase & { kind: "slide"; start: Vec3; dir: Vec3; dist: number; done: number; q: Quat })
  | (JobBase & { kind: "travel"; leg: "up" | "over" | "down"; pos: Vec3; q0: Quat; q: Quat; target: Vec3 & { q: Quat }; cruise: number; path0Len: number })
  | (JobBase & { kind: "settle"; t: number; put: TowerPut });

interface BlockBody {
  body: RAPIER.RigidBody;
  collider: RAPIER.Collider;
  /** Last block object written for / read from this body. */
  block: TowerBlock;
}

export class TowerSim {
  private bodies = new Map<string, BlockBody>();
  private plate: RAPIER.Collider | null = null;
  private job: Job | null = null;
  /** The sim's current view of the game; null = no tower. */
  private cur: TowerState | null = null;
  /** Block arrays this sim produced; an array not in here came from outside (start / reset). */
  private own = new WeakSet<TowerBlock[]>();
  /** Tower states this sim produced. */
  private ownStates = new WeakSet<TowerState>();
  private dt: number;
  /** Steps since the bodies were built; a job waits for TOWER_WARMUP_STEPS. */
  private stepsSinceBuild = 0;
  private pendingJob = false;
  /** Seconds simulated (never reset). */
  private clock = 0;
  /** Hand contact stays off until this time (a block was held). */
  private noTouchUntil = -Infinity;
  /** When a human fingertip last touched a block of the tower. */
  private lastHumanTouch = -Infinity;
  /** Blocks the server has laid on the set-aside pile this game (the next one is pile block k). */
  private pileCount = 0;

  constructor(private world: RAPIER.World, dt: number) {
    this.dt = dt;
  }

  get state(): TowerState | null {
    return this.cur;
  }

  hasBodies(): boolean {
    return this.bodies.size > 0;
  }

  /** True while a job runs (or waits) or any block is awake. */
  awake(): boolean {
    if (this.job || this.pendingJob) return true;
    for (const b of this.bodies.values()) if (!b.body.isSleeping()) return true;
    return false;
  }

  /** The point the console's cursor should be at while it follows the AI's block, or null. */
  cursorTarget(height: number): Vec3 | null {
    const j = this.job;
    if (!j || !j.follow || (j.kind !== "slide" && j.kind !== "travel")) return null;
    const b = this.bodies.get(j.id);
    if (!b) return null;
    const t = b.body.translation();
    return v(t.x, t.y + height, t.z);
  }

  /** Mirror the room state's tower: rebuild on a new game, start a job on a reducer's pull / grab. */
  sync(t: TowerState | null) {
    if (t === this.cur) return;
    if (!t) {
      this.clear();
      this.cur = null;
      return;
    }
    if (!this.cur || !this.own.has(t.blocks)) {
      this.rebuild(t);
      this.setCur(t);
      this.startJobFor(t);
      return;
    }
    // An older state the sim produced itself (the room state not read back yet): nothing new.
    if (this.ownStates.has(t)) return;
    // A reducer edit of a state the sim produced (possibly one tick old): take only phase / active.
    if (this.cur.phase === "idle" && !this.job && t.phase !== "idle" && t.active) {
      // Usually t is the sim's latest state plus the reducer's change: adopt it as it is.
      this.cur = t.blocks === this.cur.blocks ? t : { ...this.cur, phase: t.phase, active: t.active };
      this.ownStates.add(this.cur);
      this.startJobFor(this.cur);
    }
  }

  private startJobFor(t: TowerState) {
    if (!t.active || t.status !== "playing") return;
    if (this.stepsSinceBuild < TOWER_WARMUP_STEPS) {
      this.pendingJob = true;
      return;
    }
    this.pendingJob = false;
    const rec = this.bodies.get(t.active);
    if (!rec) return;
    const blk = rec.block;
    const from = { level: blk.level, slot: blk.slot };
    const p = rec.body.translation();
    const r = rec.body.rotation();
    const pos = v(p.x, p.y, p.z);
    const q = { x: r.x, y: r.y, z: r.z, w: r.w };
    this.makeKinematic(rec, true);
    this.wakeAll();
    if (t.phase === "held") {
      this.job = { kind: "hold", id: t.active, by: "human", follow: false, from, grab: pos, q, disp: v(0, 0, 0), pos };
    } else if (t.phase === "moving") {
      const by = t.turn;
      // Slide out on the pile's side of the tower when the long axis allows either way.
      const u = longAxis(t.base, blk.level);
      const toPile = (t.aside.x - t.base.x) * u.x + (t.aside.z - t.base.z) * u.z;
      const dir = toPile < -1e-6 ? vscale(u, -1) : u;
      this.job = {
        kind: "slide",
        id: t.active,
        by,
        follow: by === "ai",
        from,
        start: pos,
        dir,
        dist: t.size.l + TOWER_SLIDE_EXTRA,
        done: 0,
        q,
      };
    }
  }

  /** tower.drag: hand displacement since the grab. Ignored unless a block is held. */
  drag(d: Vec3) {
    if (this.job?.kind === "hold") this.job.disp = { ...d };
  }

  /** tower.release (or the holding headset went away). Ignored unless a block is held. */
  release() {
    const j = this.job;
    const t = this.cur;
    if (!j || j.kind !== "hold" || !t) return;
    const rec = this.bodies.get(j.id)!;
    const outcome = releaseOutcome(t, rec.block.level, j.pos, j.id);
    if (outcome === "pile") {
      this.startTravel(j, j.pos);
      return;
    }
    if (outcome === "down") {
      // Let go where it is: it drops onto the table or floor under physics; the move is done once all is still.
      this.makeDynamic(rec, this.liftedOutOfStatics(j.pos), j.q);
      this.job = { kind: "settle", id: j.id, by: j.by, follow: false, from: j.from, t: 0, put: "down" };
      this.setCur({ ...t, blocks: t.blocks.map((b) => (b.id === j.id ? { ...b, takenBy: j.by } : b)), phase: "settling" });
      return;
    }
    this.makeDynamic(rec);
    this.job = null;
    this.setCur({ ...t, phase: "idle", active: null });
  }

  /** `p`, raised so a block centred there is not sunk into a table, seat, the floor or the plate (ray down from above). */
  private liftedOutOfStatics(p: Vec3): Vec3 {
    const h = this.cur?.size.h ?? 0.03;
    const from = p.y + 0.2;
    const hit = this.world.castRay(new RAPIER.Ray({ x: p.x, y: from, z: p.z }, { x: 0, y: -1, z: 0 }), 0.2 + h, true, undefined, undefined, undefined, undefined, (c) => {
      const b = c.parent();
      return !b || b.isFixed();
    });
    if (!hit) return p;
    const top = from - hit.timeOfImpact;
    return top > p.y - h / 2 ? { ...p, y: top + h / 2 + 0.002 } : p;
  }

  /** The rigid body and collider of a block (tests). */
  bodyOf(id: string): { body: RAPIER.RigidBody; collider: RAPIER.Collider } | undefined {
    const r = this.bodies.get(id);
    return r && { body: r.body, collider: r.collider };
  }

  isHolding(): boolean {
    return this.job?.kind === "hold";
  }

  /** Whether the soft fingertips may touch blocks now: not while a block is held, nor TOWER_GRAB_NO_TOUCH after. */
  handContactAllowed(): boolean {
    if (this.job?.kind === "hold" || this.cur?.phase === "held") {
      this.noTouchUntil = this.clock + TOWER_GRAB_NO_TOUCH;
      return false;
    }
    return this.clock >= this.noTouchUntil;
  }

  /** A human fingertip touched the tower now (for who caused a fall). */
  noteHumanTouch() {
    this.lastHumanTouch = this.clock;
  }

  /** Whether a ball of radius r at p overlaps any block (the active one included). */
  nearAnyBlock(p: Vec3, r: number): boolean {
    for (const rec of this.bodies.values()) if (this.ballHitsBlock(rec, p, r)) return true;
    return false;
  }

  /** Whether a ball of radius r at p overlaps a block still standing in the tower (not the active one). */
  touchesTower(p: Vec3, r: number): boolean {
    for (const [id, rec] of this.bodies) {
      if (id === this.cur?.active || !inTower(rec.block)) continue;
      if (this.ballHitsBlock(rec, p, r)) return true;
    }
    return false;
  }

  private ballHitsBlock(rec: BlockBody, p: Vec3, r: number): boolean {
    const t = rec.body.translation();
    const q = rec.body.rotation();
    // Point into the block's frame: rotate (p − t) by the inverse of q.
    const d = v(p.x - t.x, p.y - t.y, p.z - t.z);
    const ix = -q.x, iy = -q.y, iz = -q.z, w = q.w;
    const cx = iy * d.z - iz * d.y + w * d.x;
    const cy = iz * d.x - ix * d.z + w * d.y;
    const cz = ix * d.y - iy * d.x + w * d.z;
    const l = v(d.x + 2 * (iy * cz - iz * cy), d.y + 2 * (iz * cx - ix * cz), d.z + 2 * (ix * cy - iy * cx));
    const he = rec.collider.halfExtents();
    if (!he) return false;
    const ex = Math.max(0, Math.abs(l.x) - he.x);
    const ey = Math.max(0, Math.abs(l.y) - he.y);
    const ez = Math.max(0, Math.abs(l.z) - he.z);
    return ex * ex + ey * ey + ez * ez < r * r;
  }

  // ---------- Bodies ----------

  private clear() {
    this.stepsSinceBuild = 0;
    this.lastHumanTouch = -Infinity;
    this.pileCount = 0;
    this.pendingJob = false;
    for (const b of this.bodies.values()) this.world.removeRigidBody(b.body);
    this.bodies.clear();
    if (this.plate) this.world.removeCollider(this.plate, false);
    this.plate = null;
    this.job = null;
  }

  private rebuild(t: TowerState) {
    this.clear();
    const { side, thickness } = basePlateSize(t.size);
    const yq = { x: 0, y: Math.sin(t.base.yaw / 2), z: 0, w: Math.cos(t.base.yaw / 2) };
    this.plate = this.world.createCollider(
      RAPIER.ColliderDesc.cuboid(side / 2, thickness / 2, side / 2)
        .setTranslation(t.base.x, t.base.y - thickness / 2, t.base.z)
        .setRotation(yq)
        .setFriction(TOWER_FRICTION)
        .setCollisionGroups(PLATE_COLLISION_GROUPS),
    );
    const { l, w, h } = t.size;
    for (const b of t.blocks) {
      const body = this.world.createRigidBody(
        RAPIER.RigidBodyDesc.dynamic()
          .setTranslation(b.x, b.y, b.z)
          .setRotation(b.q)
          .setLinearDamping(TOWER_LINEAR_DAMPING)
          .setAngularDamping(TOWER_ANGULAR_DAMPING)
          .setAdditionalSolverIterations(TOWER_EXTRA_SOLVER_ITERATIONS)
          .setCcdEnabled(true),
      );
      const collider = this.world.createCollider(
        RAPIER.ColliderDesc.cuboid(l / 2 - TOWER_END_GAP / 2, h / 2, w / 2 - TOWER_SIDE_GAP / 2)
          .setDensity(TOWER_DENSITY)
          .setFriction(TOWER_FRICTION)
          .setCollisionGroups(TOWER_COLLISION_GROUPS),
        body,
      );
      this.bodies.set(b.id, { body, collider, block: b });
    }
  }

  wakeAll() {
    for (const b of this.bodies.values()) b.body.wakeUp();
  }

  private makeKinematic(rec: BlockBody, collide: boolean) {
    rec.body.setBodyType(RAPIER.RigidBodyType.KinematicPositionBased, true);
    rec.collider.setFriction(TOWER_HELD_FRICTION);
    rec.collider.setFrictionCombineRule(RAPIER.CoefficientCombineRule.Min);
    rec.collider.setEnabled(collide);
  }

  private makeDynamic(rec: BlockBody, pos?: Vec3, q?: Quat) {
    rec.body.setBodyType(RAPIER.RigidBodyType.Dynamic, true);
    if (pos) rec.body.setTranslation(pos, true);
    if (q) rec.body.setRotation(q, true);
    rec.body.setLinvel(v(0, 0, 0), true);
    rec.body.setAngvel(v(0, 0, 0), true);
    rec.collider.setFriction(TOWER_FRICTION);
    rec.collider.setFrictionCombineRule(RAPIER.CoefficientCombineRule.Average);
    rec.collider.setEnabled(true);
    this.wakeAll();
  }

  // ---------- Stepping ----------

  /** Before world.step(): move the kinematic block. */
  beforeStep() {
    this.stepsSinceBuild += 1;
    this.clock += this.dt;
    if (this.pendingJob && this.cur && this.stepsSinceBuild > TOWER_WARMUP_STEPS) this.startJobFor(this.cur);
    const j = this.job;
    const t = this.cur;
    if (!j || !t) return;
    const rec = this.bodies.get(j.id);
    if (!rec) {
      this.job = null;
      return;
    }
    const dt = this.dt;
    if (j.kind === "hold") {
      const u = longAxis(t.base, rec.block.level);
      let d = j.disp;
      // The rail holds only while the block is still among the levels (not once lifted above the top).
      const inColumn = footprintOverlapsColumn(t, rec.block.level, j.pos, -TOWER_RAIL_CLEARANCE) && j.pos.y - t.size.h / 2 <= towerTopY(t, j.id);
      if (inColumn) {
        const along = vdot(d, u);
        const side = v(-u.z, 0, u.x);
        const across = clamp(vdot(d, side) * TOWER_RAIL_FACTOR, -TOWER_RAIL_MAX_SIDE, TOWER_RAIL_MAX_SIDE);
        const up = clamp(d.y * TOWER_RAIL_FACTOR, -TOWER_RAIL_MAX_UP, TOWER_RAIL_MAX_UP);
        d = vadd(vadd(vscale(u, along), vscale(side, across)), v(0, up, 0));
      }
      j.pos = approach(j.pos, vadd(j.grab, d), TOWER_HOLD_SPEED * dt);
      rec.body.setNextKinematicTranslation(j.pos);
      rec.body.setNextKinematicRotation(j.q);
    } else if (j.kind === "slide") {
      j.done = Math.min(j.dist, j.done + TOWER_SLIDE_SPEED * dt);
      const p = vadd(j.start, vscale(j.dir, j.done));
      rec.body.setNextKinematicTranslation(p);
      rec.body.setNextKinematicRotation(j.q);
      if (j.done >= j.dist) this.startTravel(j, p);
    } else if (j.kind === "travel") {
      const target = j.target;
      const cruise = j.cruise;
      const step = TOWER_TRAVEL_SPEED * dt;
      let goal: Vec3;
      if (j.leg === "up") goal = v(j.pos.x, cruise, j.pos.z);
      else if (j.leg === "over") goal = v(target.x, cruise, target.z);
      else goal = target;
      j.pos = approach(j.pos, goal, step);
      if (j.pos.x === goal.x && j.pos.y === goal.y && j.pos.z === goal.z) {
        if (j.leg === "up") j.leg = "over";
        else if (j.leg === "over") j.leg = "down";
        else {
          this.putDown(t, j, rec);
          return;
        }
      }
      // Turn into the new level's orientation during the horizontal leg.
      const total = Math.hypot(target.x - j.pos.x, target.z - j.pos.z);
      const frac = j.leg === "up" ? 0 : j.leg === "down" ? 1 : 1 - Math.min(1, total / Math.max(1e-6, j.path0Len));
      rec.body.setNextKinematicTranslation(j.pos);
      rec.body.setNextKinematicRotation(slerp(j.q0, j.q, frac));
    }
  }

  /** After world.step(): settle timer, fall detection, read poses back. */
  afterStep() {
    let t = this.cur;
    if (!t) return;
    const j = this.job;
    // Read poses.
    let changed = false;
    const blocks = t.blocks.map((b) => {
      const rec = this.bodies.get(b.id);
      if (!rec) return b;
      if (rec.body.isSleeping() && rec.block === b) return b;
      const p = rec.body.translation();
      const r = rec.body.rotation();
      const n: TowerBlock = {
        ...b,
        x: round(p.x),
        y: round(p.y),
        z: round(p.z),
        q: { x: round(r.x, 1e5), y: round(r.y, 1e5), z: round(r.z, 1e5), w: round(r.w, 1e5) },
      };
      if (n.x === b.x && n.y === b.y && n.z === b.z && n.q.x === b.q.x && n.q.y === b.q.y && n.q.z === b.q.z && n.q.w === b.q.w) {
        rec.block = b;
        return b;
      }
      changed = true;
      rec.block = n;
      return n;
    });
    if (changed) t = { ...t, blocks };

    if (t.status === "playing") {
      const fell = t.blocks.some((b) => b.id !== t!.active && inTower(b) && blockHasFallen(t!, b));
      if (fell) {
        if (j && j.kind !== "settle") {
          const rec = this.bodies.get(j.id);
          if (rec) this.makeDynamic(rec);
        }
        this.job = null;
        // The player to move caused it, unless the human's finger was on the tower just now.
        const loser: TowerPlayer = this.clock - this.lastHumanTouch <= TOWER_TOUCH_BLAME ? "human" : t.turn;
        t = { ...t, status: loser === "human" ? "ai_wins" : "human_wins", endReason: "fell", phase: "idle", active: null };
      } else if (j?.kind === "settle") {
        j.t += this.dt;
        const asleep = [...this.bodies.values()].every((b) => b.body.isSleeping());
        if ((j.t >= TOWER_SETTLE_MIN && asleep) || j.t >= TOWER_SETTLE_MAX) {
          this.job = null;
          t = finishMove(t, j.by, j.id, j.put);
        }
      }
    }
    if (t !== this.cur) this.setCur(t);
  }

  private setCur(t: TowerState) {
    this.own.add(t.blocks);
    this.ownStates.add(t);
    this.cur = t;
  }

  /** Where the next pile block goes: its ideal pile pose, raised onto whatever set-aside block already lies there. */
  private pileTarget(t: TowerState, exclude: string): Vec3 & { q: Quat } {
    const ideal = asidePose(t.aside, this.pileCount, t.size);
    let y = ideal.y;
    for (const b of t.blocks) {
      if (b.id === exclude || inTower(b)) continue;
      if (Math.hypot(b.x - ideal.x, b.z - ideal.z) < t.size.l * 0.75) y = Math.max(y, b.y + t.size.h);
    }
    return { ...ideal, y: y + ASIDE_DROP_GAP };
  }

  private startTravel(j: JobBase, from: Vec3) {
    const t = this.cur!;
    const rec = this.bodies.get(j.id)!;
    const target = this.pileTarget(t, j.id);
    const r = rec.body.rotation();
    this.makeKinematic(rec, false);
    // Over the tower if the straight way to the pile passes near it, otherwise just a little up.
    const reach = (basePlateSize(t.size).side / 2) * Math.SQRT2 + t.size.l / 2;
    const near = segmentPointDistance2D(from, target, t.base) < reach;
    const cruise = near
      ? Math.max(from.y, towerTopY(t, j.id) + TOWER_TRAVEL_CLEARANCE + t.size.h / 2, target.y)
      : Math.max(from.y, target.y) + TOWER_TRAVEL_LOW_CLEARANCE;
    const job: Job = {
      kind: "travel",
      id: j.id,
      by: j.by,
      follow: j.follow,
      from: j.from,
      leg: "up",
      pos: { ...from },
      q0: { x: r.x, y: r.y, z: r.z, w: r.w },
      q: target.q,
      target,
      cruise,
      path0Len: Math.max(1e-6, Math.hypot(target.x - from.x, target.z - from.z)),
    };
    this.job = job;
    if (t.phase !== "moving") this.setCur({ ...t, phase: "moving" });
  }

  private putDown(t: TowerState, j: Extract<Job, { kind: "travel" }>, rec: BlockBody) {
    this.makeDynamic(rec, j.target, j.target.q);
    this.pileCount += 1;
    const blocks = t.blocks.map((b) => (b.id === j.id ? { ...b, takenBy: j.by } : b));
    this.job = { kind: "settle", id: j.id, by: j.by, follow: j.follow, from: j.from, t: 0, put: "pile" };
    this.setCur({ ...t, blocks, phase: "settling" });
    // The pose read in afterStep() sees a block object that differs from rec.block and re-reads it.
  }
}

/** Horizontal distance from point p to the segment a–b. */
function segmentPointDistance2D(a: Vec3, b: Vec3, p: { x: number; z: number }): number {
  const dx = b.x - a.x;
  const dz = b.z - a.z;
  const n = dx * dx + dz * dz;
  const k = n > 0 ? clamp(((p.x - a.x) * dx + (p.z - a.z) * dz) / n, 0, 1) : 0;
  return Math.hypot(a.x + dx * k - p.x, a.z + dz * k - p.z);
}
