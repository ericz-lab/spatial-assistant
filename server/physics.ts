// Authoritative rigid-body physics (Rapier), run only on the server so the console
// and every headset see the same pile of cubes. See docs/protocol.md, "物理".
//
// The world is kept in room coordinates as they are (x right, y up, z into the
// room). Rigid-body dynamics do not care about handedness, so quaternions read
// back from Rapier are the cubes' rotations in the room frame.
//
// Static colliders: floor (y = 0), the four walls, every table and seat landmark (its
// whole box, shared/coords.ts isSurface) and the chess board slab while a game exists. Dynamic bodies: cubes, and the tower blocks with their base plate
// (server/towerSim.ts). Hands: kinematic spheres at each reported indexTip (r 0.04)
// and palm (r 0.06), moved by velocity toward the latest report; they push cubes but
// pass through tower blocks (collision groups). Tower blocks feel only a separate small
// fingertip per hand (r 0.012): a light dynamic ball pulled toward the tracked tip by a
// force-limited velocity motor, so what it can do to a block is bounded (see TIP_* below).

import RAPIER from "@dimforge/rapier3d-compat";
import { boardSlabSize } from "../shared/chessboard";
import type { Vec3 } from "../shared/coords";
import { clampToRoom, isSurface } from "../shared/coords";
import type { CubeObject, RoomState, TowerState } from "../shared/protocol";
import { TOWER_CURSOR_HEIGHT } from "../shared/tower";
import { TOWER_TIP_COLLISION_GROUPS, TowerSim } from "./towerSim";
import { CUBE_COLLISION_GROUPS, PropsSim, handCollisionGroups, type Hands } from "./propsSim";

await RAPIER.init();

export const PHYSICS_HZ = 60;
export const PHYSICS_DT = 1 / PHYSICS_HZ;
export const TIP_RADIUS = 0.04;
export const PALM_RADIUS = 0.06;
/** Hand reports arrive at about this interval; kinematic spheres spread each jump over it. */
const HAND_REPORT_INTERVAL = 0.05;
/** A hand jump longer than this is treated as a teleport (e.g. tracking reacquired). */
const HAND_TELEPORT = 0.5;
const WALL = 0.5;
/**
 * Contact stiffness (Rapier's contact natural frequency, Hz; Rapier's default is 30).
 * At 30 a tower of 0.03 m blocks sags ~1.7 mm per level under its own weight and
 * leans; 240 keeps an 18-level tower within ~2.5 mm of its ideal height. Much higher
 * (480+) starts to jitter at 60 Hz steps.
 */
export const CONTACT_NATURAL_FREQUENCY = 240; // thickness of the static walls and floor, outside the box

// ---- The soft fingertip that touches tower blocks ----
// Each step the tip asks for the velocity that would close the gap to the tracked fingertip in
// TIP_TRACK_TIME (minus a small dead band, capped at TIP_MAX_SPEED) and gets the impulse that
// reaches it, capped at TIP_MAX_FORCE·dt. Free in the air it follows the hand within a few
// centimetres; pressed against a block that does not give, the push settles at
// k·(depth − dead band) with k = TIP_MASS / (TIP_TRACK_TIME·dt) ≈ 240 N/m, never above
// TIP_MAX_FORCE. A block weighs about 1.3 N and a loaded one needs roughly 5–15 N to slide, so
// resting a finger on the tower or tracking jitter (a few mm, inside the dead band) moves
// nothing, a 1–2 cm press nudges only unloaded blocks, and a hand driven through the tower
// (≈ 15 N plus the tip's momentum) knocks it over.
/** Radius of the fingertip ball tower blocks feel (m); a block is 0.03 m tall. */
export const TOWER_TIP_RADIUS = 0.012;
/** Its mass (kg): about a fingertip and hand moving together. */
export const TIP_MASS = 0.2;
/** Time to close the gap to the tracked tip (s). */
export const TIP_TRACK_TIME = 0.05;
/** Gaps smaller than this are ignored (m): tracking noise and a finger resting on a block push nothing. */
export const TIP_DEAD_BAND = 0.004;
/** Most force the tip can apply (N) and fastest it may move (m/s). */
export const TIP_MAX_FORCE = 15;
export const TIP_MAX_SPEED = 1.5;
/** When the tracked tip is this far from the ball (stuck behind blocks, a tracking jump), the ball lets go and passes through until clear. */
export const TIP_BREAKAWAY = 0.1;

type HandKey = "left.tip" | "left.palm" | "right.tip" | "right.palm";

interface HandBody {
  body: RAPIER.RigidBody;
  pos: Vec3; // where the kinematic body is heading this step
  target: Vec3;
  vel: Vec3;
}

/** The soft fingertip of one hand, felt only by tower blocks. */
interface TowerTip {
  body: RAPIER.RigidBody;
  collider: RAPIER.Collider;
  /** Collisions off (just created, a breakaway, a grab): it follows the hand exactly until clear of every block. */
  ghost: boolean;
}

interface CubeBody {
  body: RAPIER.RigidBody;
  /** The state object last written for (or read from) this body; a different object means "teleport". */
  obj: CubeObject;
  size: number;
}

const round = (v: number, k = 1e4) => Math.round(v * k) / k;

export class Physics {
  readonly world: RAPIER.World;
  private statics: RAPIER.Collider[] = [];
  private staticKey = "";
  private cubes = new Map<string, CubeBody>();
  private hands = new Map<HandKey, HandBody>();
  private tips = new Map<"left" | "right", TowerTip>();
  private wasAwake = false;
  readonly tower: TowerSim;
  /** Balls, balloons, dice sets and the legs (server/propsSim.ts). */
  readonly props: PropsSim;

  constructor() {
    this.world = new RAPIER.World({ x: 0, y: -9.81, z: 0 });
    this.world.timestep = PHYSICS_DT;
    this.world.integrationParameters.contact_natural_frequency = CONTACT_NATURAL_FREQUENCY;
    this.tower = new TowerSim(this.world, PHYSICS_DT);
    this.props = new PropsSim(this.world, PHYSICS_DT);
  }

  /** Mirror the state into the world: static colliders, cube bodies, tower, hand spheres. */
  sync(state: RoomState) {
    this.syncStatics(state);
    this.syncCubes(state.objects);
    this.tower.sync(state.tower ?? null);
    this.syncHands(state);
    this.props.sync(state, this.handPoints());
  }

  /** Where each hand's kinematic tip and palm spheres are now (the interpolated hand track). */
  private handPoints(): Hands {
    const at = (k: HandKey) => {
      const h = this.hands.get(k);
      return h ? { ...h.pos } : null;
    };
    return { left: { tip: at("left.tip"), palm: at("left.palm") }, right: { tip: at("right.tip"), palm: at("right.palm") } };
  }

  private syncStatics(state: RoomState) {
    const { width: w, height: h, depth: d } = state.room;
    const b = state.chess?.board ?? null;
    const surfaces = state.landmarks.filter(isSurface);
    const key = JSON.stringify([w, h, d, b && [b.x, b.y, b.z, b.yaw, b.cell], surfaces.map((l) => [l.x, l.y, l.z, l.w, l.h, l.d])]);
    if (key === this.staticKey) return;
    this.staticKey = key;
    for (const c of this.statics) this.world.removeCollider(c, false);
    this.statics = [];
    const add = (desc: RAPIER.ColliderDesc) => this.statics.push(this.world.createCollider(desc.setFriction(0.8)));
    const H = h + 2; // walls a bit taller than the room
    add(RAPIER.ColliderDesc.cuboid(w / 2 + WALL, WALL / 2, d / 2 + WALL).setTranslation(w / 2, -WALL / 2, d / 2));
    add(RAPIER.ColliderDesc.cuboid(WALL / 2, H / 2, d / 2 + WALL).setTranslation(-WALL / 2, H / 2, d / 2));
    add(RAPIER.ColliderDesc.cuboid(WALL / 2, H / 2, d / 2 + WALL).setTranslation(w + WALL / 2, H / 2, d / 2));
    add(RAPIER.ColliderDesc.cuboid(w / 2 + WALL, H / 2, WALL / 2).setTranslation(w / 2, H / 2, -WALL / 2));
    add(RAPIER.ColliderDesc.cuboid(w / 2 + WALL, H / 2, WALL / 2).setTranslation(w / 2, H / 2, d + WALL / 2));
    // The ceiling (helium balloons rest against it).
    add(RAPIER.ColliderDesc.cuboid(w / 2 + WALL, WALL / 2, d / 2 + WALL).setTranslation(w / 2, h + WALL / 2, d / 2));
    // Tables and seats are solid: cubes and fallen tower blocks land on them, not on the floor.
    for (const l of surfaces) {
      if (!(l.w > 0 && l.h > 0 && l.d > 0)) continue;
      add(RAPIER.ColliderDesc.cuboid(l.w / 2, l.h / 2, l.d / 2).setTranslation(l.x, l.y, l.z));
    }
    if (b) {
      const s = boardSlabSize(b.cell);
      add(
        RAPIER.ColliderDesc.cuboid(s.width / 2, s.thickness / 2, s.depth / 2)
          .setTranslation(b.x, b.y - s.thickness / 2, b.z)
          .setRotation({ x: 0, y: Math.sin(b.yaw / 2), z: 0, w: Math.cos(b.yaw / 2) }),
      );
    }
    // Something moved under the cubes and tower blocks: let them notice.
    for (const c of this.cubes.values()) c.body.wakeUp();
    this.tower.wakeAll();
    this.props.wakeAll();
  }

  private syncCubes(objects: CubeObject[]) {
    const seen = new Set<string>();
    for (const o of objects) {
      seen.add(o.id);
      const cur = this.cubes.get(o.id);
      if (cur && cur.obj === o) continue;
      if (cur && cur.size === o.size) {
        // Changed from outside the physics (e.g. clamped by room.set): teleport.
        cur.body.setTranslation(o, true);
        cur.body.setRotation(o.q, true);
        cur.body.setLinvel({ x: 0, y: 0, z: 0 }, true);
        cur.body.setAngvel({ x: 0, y: 0, z: 0 }, true);
        cur.obj = o;
        continue;
      }
      if (cur) this.world.removeRigidBody(cur.body);
      const body = this.world.createRigidBody(
        RAPIER.RigidBodyDesc.dynamic().setTranslation(o.x, o.y, o.z).setRotation(o.q).setCcdEnabled(true),
      );
      const half = o.size / 2;
      this.world.createCollider(
        RAPIER.ColliderDesc.cuboid(half, half, half).setDensity(500).setFriction(0.7).setCollisionGroups(CUBE_COLLISION_GROUPS),
        body,
      );
      this.cubes.set(o.id, { body, obj: o, size: o.size });
    }
    for (const [id, c] of this.cubes) {
      if (seen.has(id)) continue;
      this.world.removeRigidBody(c.body);
      this.cubes.delete(id);
    }
  }

  private syncHands(state: RoomState) {
    const hs = state.headset;
    const want: Record<HandKey, Vec3 | null> = {
      "left.tip": hs.connected ? hs.hands.left.indexTip : null,
      "left.palm": hs.connected ? hs.hands.left.palm : null,
      "right.tip": hs.connected ? hs.hands.right.indexTip : null,
      "right.palm": hs.connected ? hs.hands.right.palm : null,
    };
    for (const key of Object.keys(want) as HandKey[]) {
      const p = want[key];
      const cur = this.hands.get(key);
      if (!p) {
        if (cur) {
          this.world.removeRigidBody(cur.body);
          this.hands.delete(key);
        }
        continue;
      }
      if (!cur) {
        const body = this.world.createRigidBody(RAPIER.RigidBodyDesc.kinematicPositionBased().setTranslation(p.x, p.y, p.z));
        const r = key.endsWith("tip") ? TIP_RADIUS : PALM_RADIUS;
        const side = key.startsWith("left") ? "left" : "right";
        this.world.createCollider(RAPIER.ColliderDesc.ball(r).setFriction(0.8).setCollisionGroups(handCollisionGroups(side)), body);
        this.hands.set(key, { body, pos: { ...p }, target: { ...p }, vel: { x: 0, y: 0, z: 0 } });
        continue;
      }
      if (cur.target.x === p.x && cur.target.y === p.y && cur.target.z === p.z) continue;
      const dx = p.x - cur.pos.x;
      const dy = p.y - cur.pos.y;
      const dz = p.z - cur.pos.z;
      cur.target = { ...p };
      if (Math.hypot(dx, dy, dz) > HAND_TELEPORT) {
        cur.pos = { ...p };
        cur.vel = { x: 0, y: 0, z: 0 };
        cur.body.setTranslation(p, true);
      } else {
        cur.vel = { x: dx / HAND_REPORT_INTERVAL, y: dy / HAND_REPORT_INTERVAL, z: dz / HAND_REPORT_INTERVAL };
      }
    }
  }

  /** True when there is anything to simulate. */
  hasBodies(): boolean {
    return this.cubes.size > 0 || this.tower.hasBodies() || this.props.hasBodies();
  }

  /** Advance one fixed step. Returns true while any cube or tower block is awake (or a tower move runs). */
  step(): boolean {
    for (const h of this.hands.values()) {
      // Move toward the latest report at the velocity it implies, without overshooting.
      const next = { ...h.pos };
      for (const ax of ["x", "y", "z"] as const) {
        const v = h.vel[ax] * PHYSICS_DT;
        const left = h.target[ax] - h.pos[ax];
        next[ax] = Math.abs(v) >= Math.abs(left) || Math.sign(v) !== Math.sign(left) ? h.target[ax] : h.pos[ax] + v;
      }
      h.pos = next;
      h.body.setNextKinematicTranslation(next);
    }
    this.stepTips();
    this.tower.beforeStep();
    this.props.beforeStep(this.handPoints());
    this.world.step();
    this.tower.afterStep();
    this.props.afterStep();
    return this.anyAwake();
  }

  /** Drive each hand's soft tower fingertip toward its tracked (interpolated) index tip. */
  private stepTips() {
    const sides = ["left", "right"] as const;
    const wanted = this.tower.hasBodies();
    for (const side of sides) {
      const hand = this.hands.get(`${side}.tip`);
      let tip = this.tips.get(side);
      if (!hand || !wanted) {
        if (tip) {
          this.world.removeRigidBody(tip.body);
          this.tips.delete(side);
        }
        continue;
      }
      const target = hand.pos;
      if (!tip) {
        const body = this.world.createRigidBody(
          RAPIER.RigidBodyDesc.dynamic()
            .setTranslation(target.x, target.y, target.z)
            .setGravityScale(0)
            .lockRotations()
            .setCanSleep(false)
            .setCcdEnabled(true),
        );
        const collider = this.world.createCollider(
          RAPIER.ColliderDesc.ball(TOWER_TIP_RADIUS).setMass(TIP_MASS).setFriction(0.5).setCollisionGroups(TOWER_TIP_COLLISION_GROUPS),
          body,
        );
        collider.setEnabled(false);
        tip = { body, collider, ghost: true };
        this.tips.set(side, tip);
      }
      const p = tip.body.translation();
      const gap = { x: target.x - p.x, y: target.y - p.y, z: target.z - p.z };
      const dist = Math.hypot(gap.x, gap.y, gap.z);
      const allowed = this.tower.handContactAllowed();
      if (!tip.ghost && (!allowed || dist > TIP_BREAKAWAY)) {
        tip.ghost = true;
        tip.collider.setEnabled(false);
      }
      if (tip.ghost) {
        tip.body.setTranslation(target, true);
        tip.body.setLinvel({ x: 0, y: 0, z: 0 }, true);
        if (allowed && !this.tower.nearAnyBlock(target, TOWER_TIP_RADIUS + 0.002)) {
          tip.ghost = false;
          tip.collider.setEnabled(true);
        }
        continue;
      }
      // Force-limited velocity motor toward the tracked tip.
      const reach = Math.max(0, dist - TIP_DEAD_BAND);
      const speed = Math.min(TIP_MAX_SPEED, reach / TIP_TRACK_TIME);
      const want = dist > 1e-9 ? { x: (gap.x / dist) * speed, y: (gap.y / dist) * speed, z: (gap.z / dist) * speed } : { x: 0, y: 0, z: 0 };
      const v = tip.body.linvel();
      const j = { x: TIP_MASS * (want.x - v.x), y: TIP_MASS * (want.y - v.y), z: TIP_MASS * (want.z - v.z) };
      const jn = Math.hypot(j.x, j.y, j.z);
      const jmax = TIP_MAX_FORCE * PHYSICS_DT;
      const k = jn > jmax ? jmax / jn : 1;
      tip.body.applyImpulse({ x: j.x * k, y: j.y * k, z: j.z * k }, true);
      if (this.tower.touchesTower(p, TOWER_TIP_RADIUS + 0.002)) this.tower.noteHumanTouch();
    }
  }

  /** Where a hand's soft tower fingertip is and whether it is solid (tests). */
  towerTip(side: "left" | "right"): { pos: Vec3; solid: boolean } | null {
    const t = this.tips.get(side);
    if (!t) return null;
    const p = t.body.translation();
    return { pos: { x: p.x, y: p.y, z: p.z }, solid: !t.ghost };
  }

  anyAwake(): boolean {
    for (const c of this.cubes.values()) if (!c.body.isSleeping()) return true;
    return this.tower.awake() || this.props.awake();
  }

  /**
   * The state with everything the physics owns read back: cube poses, the tower (block
   * poses, phase, turn, status), and the cursor while it follows the AI's moving block.
   * Returns the same object when nothing changed.
   */
  readState(state: RoomState): RoomState {
    let next = state;
    const objects = this.read(state.objects);
    if (objects !== state.objects) next = { ...next, objects };
    const tower: TowerState | null = this.tower.state;
    if (tower !== (state.tower ?? null)) next = { ...next, tower };
    const props = this.props.readProps(state.props ?? []);
    if (props !== state.props) next = { ...next, props };
    const dice = this.props.readDice(state.dice ?? []);
    if (dice !== state.dice) next = { ...next, dice };
    const c = this.tower.cursorTarget(TOWER_CURSOR_HEIGHT);
    if (c) {
      const cursor = clampToRoom(c, state.room);
      const r = (x: number) => Math.round(x * 1e4) / 1e4;
      const rc = { x: r(cursor.x), y: r(cursor.y), z: r(cursor.z) };
      if (rc.x !== state.cursor.x || rc.y !== state.cursor.y || rc.z !== state.cursor.z || state.follow !== "off") {
        next = { ...next, cursor: rc, follow: "off" };
      }
    }
    return next;
  }

  /**
   * Objects with positions and rotations read from the bodies. Returns the same
   * array when nothing moved. Remembers the objects it returns, so sync() can
   * tell them apart from outside edits.
   */
  read(objects: CubeObject[]): CubeObject[] {
    let changed = false;
    const out = objects.map((o) => {
      const c = this.cubes.get(o.id);
      if (!c || (c.body.isSleeping() && c.obj === o)) return o;
      const t = c.body.translation();
      const r = c.body.rotation();
      const n: CubeObject = {
        ...o,
        x: round(t.x),
        y: round(t.y),
        z: round(t.z),
        q: { x: round(r.x, 1e5), y: round(r.y, 1e5), z: round(r.z, 1e5), w: round(r.w, 1e5) },
      };
      if (n.x === o.x && n.y === o.y && n.z === o.z && n.q.x === o.q.x && n.q.y === o.q.y && n.q.z === o.q.z && n.q.w === o.q.w) {
        c.obj = o;
        return o;
      }
      changed = true;
      c.obj = n;
      return n;
    });
    return changed ? out : objects;
  }

  /** True once per transition from awake to all asleep (for one last broadcast). */
  justSlept(awake: boolean): boolean {
    const r = this.wasAwake && !awake;
    this.wasAwake = awake;
    return r;
  }

  free() {
    this.world.free();
  }
}
