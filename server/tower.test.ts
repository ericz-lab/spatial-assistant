import { afterEach, describe, expect, test } from "bun:test";
import { asidePose, blockPose, longAxis, newTower, takenCounts, type TowerState } from "../shared/tower";
import { parseClientMessage, type ClientMessage, type Role, type RoomState } from "../shared/protocol";
import { PHYSICS_HZ, Physics } from "./physics";
import { TOWER_RAIL_MAX_SIDE, TOWER_RAIL_MAX_UP } from "./towerSim";
import { TOWER_CURSOR_HEIGHT, applyMessage, createInitialState, reduce } from "./state";

const START = { type: "tower.start", x: 2, y: 0.8, z: 2, yaw: 0.4 } as const;

function started(levels?: number): RoomState {
  return applyMessage(createInitialState(), levels ? { ...START, levels } : START).state;
}

// ---------- Messages and the reducer ----------

describe("parse", () => {
  test("tower messages", () => {
    expect(parseClientMessage({ type: "tower.start", x: 1, y: 0, z: 1 })).toEqual({ type: "tower.start", x: 1, y: 0, z: 1 });
    expect(parseClientMessage({ type: "tower.start", x: 1, y: 0, z: 1, yaw: 1, levels: 18 })).toEqual({
      type: "tower.start",
      x: 1,
      y: 0,
      z: 1,
      yaw: 1,
      levels: 18,
    });
    expect(parseClientMessage({ type: "tower.pull", id: "tb-1-1", x: 3 })).toEqual({ type: "tower.pull", id: "tb-1-1" });
    expect(parseClientMessage({ type: "tower.grab", id: "tb-1-1" })).toEqual({ type: "tower.grab", id: "tb-1-1" });
    expect(parseClientMessage({ type: "tower.drag", dx: 0.1, dy: 0, dz: -0.2 })).toEqual({ type: "tower.drag", dx: 0.1, dy: 0, dz: -0.2 });
    for (const t of ["tower.release", "tower.reset", "tower.end"]) expect(parseClientMessage({ type: t })).toEqual({ type: t } as ClientMessage);
  });

  test("malformed tower messages are null", () => {
    const bad: unknown[] = [
      { type: "tower.start", x: 1, y: 0 },
      { type: "tower.start", x: 1, y: 0, z: 1, yaw: "0" },
      { type: "tower.start", x: 1, y: 0, z: 1, levels: 2 },
      { type: "tower.start", x: 1, y: 0, z: 1, levels: 19 },
      { type: "tower.start", x: 1, y: 0, z: 1, levels: 12.5 },
      { type: "tower.pull" },
      { type: "tower.pull", id: 3 },
      { type: "tower.grab", id: "" },
      { type: "tower.drag", dx: 0, dy: 0 },
      { type: "tower.drag", dx: 0, dy: Infinity, dz: 0 },
    ];
    for (const m of bad) expect(parseClientMessage(m)).toBeNull();
  });
});

describe("reducer", () => {
  test("tower.start builds 12 levels by default, records a placement, replaces an old tower", () => {
    let s = started();
    expect(s.tower!.blocks).toHaveLength(36);
    expect(s.tower!.base).toMatchObject({ x: 2, y: 0.8, z: 2 });
    expect(s.tower!.base.yaw).toBeCloseTo(0.4);
    expect(s.placements).toEqual([{ kind: "tower" }]);
    s = applyMessage(s, { ...START, levels: 5 }).state;
    expect(s.tower!.blocks).toHaveLength(15);
    expect(s.placements).toEqual([{ kind: "tower" }]);
    // Clamped into the room, with the plate kept off the walls.
    const c = applyMessage(s, { type: "tower.start", x: -3, y: 9, z: 9 }).state.tower!.base;
    expect(c.x).toBeGreaterThan(0.1);
    expect(c.y).toBe(2.5);
    expect(c.z).toBeLessThan(3.9);
  });

  test("the set-aside pile is put on the tower's table, clear of a chess board and a tree, and recomputed on reset", () => {
    const table = { type: "landmark.add", name: "Table 1", kind: "table", x: 2, y: 0.39, z: 2, w: 1.2, h: 0.78, d: 1.2 } as const;
    // A hand-marked block on the +z side, taller than the table and reaching over it.
    const block = { type: "landmark.add", name: "Island", x: 1.6, y: 0.45, z: 2.5625, w: 1.2, h: 0.9, d: 0.8 } as const;
    let s = reduce(reduce(createInitialState(), table), block);
    s = applyMessage(s, { type: "tower.start", x: 2, y: 0.5, z: 2, yaw: 0 }).state;
    expect(s.tower!.aside).toMatchObject({ onFloor: false });
    expect(s.tower!.aside.x).toBeCloseTo(2.22);
    expect(s.tower!.aside.y).toBeCloseTo(0.78);
    // A chess board on the +x side and a tree on the −x side; +z is the block above: the pile
    // moves to −z.
    s = applyMessage(s, { type: "chess.start", x: 2.45, y: 0.8, z: 2 }).state;
    s = applyMessage(s, { type: "tree.place", x: 1.55, y: 0.8, z: 2, height: 0.5 } as ClientMessage).state;
    s = applyMessage(s, { type: "tower.reset" }).state;
    expect(s.tower!.aside.x).toBeCloseTo(2);
    expect(s.tower!.aside.z).toBeCloseTo(1.78);
    expect(s.tower!.aside.onFloor).toBe(false);
  });

  test("errors", () => {
    const none = createInitialState();
    for (const m of [{ type: "tower.pull", id: "tb-0-0" }, { type: "tower.reset" }, { type: "tower.end" }] as ClientMessage[]) {
      expect(applyMessage(none, m, "console").error).toBe("No tower");
    }
    expect(applyMessage(none, { type: "tower.grab", id: "tb-0-0" }, "headset").error).toBe("No tower");
    const s = started();
    expect(applyMessage(s, { type: "tower.grab", id: "tb-1-1" }, "console").error).toBe("Only the headset can grab blocks");
    expect(applyMessage(s, { type: "tower.pull", id: "tb-1-1" }, "console").error).toBe("Not your turn: it is the human's turn");
    expect(applyMessage(s, { type: "tower.pull", id: "tb-11-1" }, "headset").error).toBe("That block cannot be taken");
    expect(applyMessage(s, { type: "tower.grab", id: "nope" }, "headset").error).toBe("That block cannot be taken");
    const aiTurn: RoomState = { ...s, tower: { ...s.tower!, turn: "ai" } };
    expect(applyMessage(aiTurn, { type: "tower.pull", id: "tb-1-1" }, "headset").error).toBe("Not your turn: it is the AI's turn");
    expect(applyMessage(aiTurn, { type: "tower.grab", id: "tb-1-1" }, "headset").error).toBe("Not your turn: it is the AI's turn");
    const moving = applyMessage(s, { type: "tower.pull", id: "tb-1-1" }, "headset").state;
    expect(moving.tower).toMatchObject({ phase: "moving", active: "tb-1-1" });
    expect(applyMessage(moving, { type: "tower.pull", id: "tb-2-1" }, "headset").error).toBe("A block is already moving");
    expect(applyMessage(moving, { type: "tower.grab", id: "tb-2-1" }, "headset").error).toBe("A block is already moving");
    const over: RoomState = { ...s, tower: { ...s.tower!, status: "ai_wins" } };
    expect(applyMessage(over, { type: "tower.pull", id: "tb-1-1" }, "headset").error).toBe("Game over");
    expect(applyMessage(over, { type: "tower.grab", id: "tb-1-1" }, "headset").error).toBe("Game over");
    // drag / release with nothing held: ignored, no error, same state.
    for (const m of [{ type: "tower.drag", dx: 1, dy: 0, dz: 0 }, { type: "tower.release" }] as ClientMessage[]) {
      const r = applyMessage(s, m, "headset");
      expect(r.error).toBeUndefined();
      expect(r.state).toBe(s);
    }
  });

  test("a console pull moves the cursor above the block and turns follow off", () => {
    let s = started();
    s = { ...s, follow: "hand", tower: { ...s.tower!, turn: "ai" } };
    const r = applyMessage(s, { type: "tower.pull", id: "tb-2-0" }, "console");
    const b = s.tower!.blocks.find((x) => x.id === "tb-2-0")!;
    expect(r.state.cursor.x).toBeCloseTo(b.x);
    expect(r.state.cursor.y).toBeCloseTo(b.y + TOWER_CURSOR_HEIGHT);
    expect(r.state.follow).toBe("off");
  });

  test("reset keeps base and levels; end and placement.undo remove the tower", () => {
    let s = started(7);
    s = { ...s, tower: { ...s.tower!, turn: "ai", moves: 3, status: "human_wins" } };
    const r = applyMessage(s, { type: "tower.reset" }).state.tower!;
    expect(r.blocks).toHaveLength(21);
    expect(r).toMatchObject({ turn: "human", moves: 0, status: "playing", base: s.tower!.base });
    const e = applyMessage(s, { type: "tower.end" }).state;
    expect(e.tower).toBeNull();
    expect(e.placements).toEqual([]);
    let u = reduce(s, { type: "object.add", x: 1, y: 0.1, z: 1 }, (p) => `${p}1`);
    u = applyMessage(u, { type: "placement.undo" }).state;
    expect(u.objects).toHaveLength(0);
    expect(u.tower).not.toBeNull();
    u = applyMessage(u, { type: "placement.undo" }).state;
    expect(u.tower).toBeNull();
    expect(applyMessage(u, { type: "placement.undo" }).error).toBe("Nothing to undo");
  });
});

// ---------- Physics and the timed parts ----------

let physics: Physics | null = null;
afterEach(() => {
  physics?.free();
  physics = null;
});

/** One server tick's worth of work per physics step: step, read everything back. */
function run(s: RoomState, seconds: number, until?: (s: RoomState) => boolean): RoomState {
  for (let i = 0; i < seconds * PHYSICS_HZ; i++) {
    physics!.step();
    s = physics!.readState(s);
    if (until?.(s)) break;
  }
  return s;
}

/** Apply a message as the server does (applyMessage, then sync the physics). */
function send(s: RoomState, msg: ClientMessage, role?: Role): { state: RoomState; error?: string } {
  const r = applyMessage(s, msg, role);
  physics!.sync(r.state);
  return r;
}

function world(levels?: number): RoomState {
  physics = new Physics();
  const s = started(levels);
  physics.sync(s);
  return run(s, 3);
}

const idle = (s: RoomState) => s.tower!.phase === "idle";
const block = (t: TowerState, id: string) => t.blocks.find((b) => b.id === id)!;

/** Largest distance of any block from its ideal pose. */
function worstDrift(t: TowerState): number {
  let w = 0;
  for (const b of t.blocks) {
    const p = blockPose(t.base, b.level, b.slot, t.size);
    w = Math.max(w, Math.hypot(b.x - p.x, b.y - p.y, b.z - p.z));
  }
  return w;
}

describe("physics", () => {
  test("block colliders agree with shared/tower.ts poses and long axis", () => {
    world(4);
    const t = newTower({ x: 2, y: 0.8, z: 2, yaw: 0.4 }, 4);
    for (const id of ["tb-0-0", "tb-1-2", "tb-2-1", "tb-3-0"]) {
      const b = block(t, id);
      const { body, collider } = physics!.tower.bodyOf(id)!;
      const p = body.translation();
      expect(Math.hypot(p.x - b.x, p.y - b.y, p.z - b.z)).toBeLessThan(0.003);
      // The collider's longest half extent is along its local x; that axis in the room is longAxis().
      const he = collider.halfExtents()!;
      expect(he.x).toBeGreaterThan(he.y);
      expect(he.x).toBeGreaterThan(he.z);
      const q = body.rotation();
      const ax = { x: 1 - 2 * (q.y * q.y + q.z * q.z), z: 2 * (q.x * q.z - q.w * q.y) };
      const u = longAxis(t.base, b.level);
      expect(Math.abs(ax.x * u.x + ax.z * u.z)).toBeGreaterThan(0.999);
    }
  });

  for (const levels of [12, 18]) {
    test(`a fresh ${levels}-level tower stands, does not drift and falls asleep`, () => {
      let s = world(levels);
      s = run(s, 3);
      expect(physics!.anyAwake()).toBe(false);
      expect(s.tower!.status).toBe("playing");
      expect(s.tower!.phase).toBe("idle");
      expect(worstDrift(s.tower!)).toBeLessThan(0.005);
    });
  }

  test("tower.pull by the human then by the console: each block is set aside on the pile, turns alternate, cursor follows the AI's block", () => {
    let s = world(12);
    const aside = s.tower!.aside;
    s = send(s, { type: "tower.pull", id: "tb-3-1" }, "headset").state;
    expect(s.tower!.phase).toBe("moving");
    s = run(s, 10, idle);
    let t = s.tower!;
    expect(t).toMatchObject({ status: "playing", phase: "idle", active: null, turn: "ai", moves: 1 });
    expect(t.lastMove).toEqual({ by: "human", id: "tb-3-1", from: { level: 3, slot: 1 }, put: "pile" });
    // Level and slot stay where it came from; it is marked as taken and lies on the pile.
    expect(block(t, "tb-3-1")).toMatchObject({ level: 3, slot: 1, takenBy: "human" });
    const p0 = asidePose(aside, 0);
    expect(Math.hypot(block(t, "tb-3-1").x - p0.x, block(t, "tb-3-1").y - p0.y, block(t, "tb-3-1").z - p0.z)).toBeLessThan(0.006);
    // Nothing went on top.
    expect(Math.max(...t.blocks.filter((b) => !b.takenBy).map((b) => b.y))).toBeCloseTo(blockPose(t.base, 11, 0).y, 2);

    const cursorBefore = s.cursor;
    s = send(s, { type: "tower.pull", id: "tb-5-0" }, "console").state;
    // Mid-move the cursor sits 0.08 m above the moving block.
    s = run(s, 0.8);
    const mid = block(s.tower!, "tb-5-0");
    expect(s.tower!.phase).toBe("moving");
    expect(s.cursor.y).toBeCloseTo(mid.y + TOWER_CURSOR_HEIGHT, 2);
    expect(Math.hypot(s.cursor.x - mid.x, s.cursor.z - mid.z)).toBeLessThan(0.02);
    expect(s.cursor).not.toEqual(cursorBefore);
    expect(s.follow).toBe("off");
    s = run(s, 10, idle);
    t = s.tower!;
    expect(t).toMatchObject({ status: "playing", turn: "human", moves: 2 });
    expect(t.lastMove).toEqual({ by: "ai", id: "tb-5-0", from: { level: 5, slot: 0 }, put: "pile" });
    expect(block(t, "tb-5-0")).toMatchObject({ level: 5, slot: 0, takenBy: "ai" });
    const p1 = asidePose(aside, 1);
    expect(Math.hypot(block(t, "tb-5-0").x - p1.x, block(t, "tb-5-0").z - p1.z)).toBeLessThan(0.006);
    expect(takenCounts(t)).toEqual({ human: 1, ai: 1 });
    // The cursor ended above where the block was laid.
    expect(Math.hypot(s.cursor.x - block(t, "tb-5-0").x, s.cursor.z - block(t, "tb-5-0").z)).toBeLessThan(0.03);
    expect(physics!.anyAwake()).toBe(false);
  });

  test("a pile on a table: four set-aside blocks lie in a tidy pile on the table top, clear of the tower", () => {
    const table = { type: "landmark.add", name: "Table 1", kind: "table", x: 2, y: 0.39, z: 2, w: 1.2, h: 0.78, d: 1.2 } as const;
    let s = reduce(createInitialState(), table);
    s = applyMessage(s, { ...START, levels: 12 }).state;
    physics = new Physics();
    physics.sync(s);
    s = run(s, 3);
    const aside = s.tower!.aside;
    expect(aside).toMatchObject({ onFloor: false });
    expect(aside.y).toBeCloseTo(0.78);
    let role: Role = "headset";
    const ids = ["tb-2-1", "tb-5-1", "tb-7-0", "tb-4-2"];
    for (const id of ids) {
      s = run(send(s, { type: "tower.pull", id }, role).state, 10, idle);
      expect(s.tower!.status).toBe("playing");
      role = role === "headset" ? "console" : "headset";
    }
    const t = s.tower!;
    ids.forEach((id, k) => {
      const b = block(t, id);
      const p = asidePose(aside, k);
      expect(Math.hypot(b.x - p.x, b.y - p.y, b.z - p.z)).toBeLessThan(0.008);
      expect(b.y).toBeGreaterThan(0.78);
    });
    expect(worstDrift({ ...t, blocks: t.blocks.filter((b) => !b.takenBy) })).toBeLessThan(0.006);
  });

  test("a pull right after tower.start (before any step) waits for contacts and is safe", () => {
    physics = new Physics();
    let s = started(6);
    s = send(s, { type: "tower.pull", id: "tb-1-1" }, "headset").state;
    s = run(s, 10, idle);
    expect(s.tower).toMatchObject({ status: "playing", moves: 1, turn: "ai" });
  });

  test("a long sound game keeps standing", () => {
    let s = world(12);
    const seq = ["tb-2-1", "tb-4-1", "tb-6-1", "tb-1-0", "tb-3-2", "tb-5-0", "tb-8-1", "tb-7-2"];
    let role: Role = "headset";
    for (const id of seq) {
      const r = send(s, { type: "tower.pull", id }, role);
      expect(r.error).toBeUndefined();
      s = run(r.state, 10, idle);
      expect(s.tower!.status).toBe("playing");
      role = role === "headset" ? "console" : "headset";
    }
    expect(s.tower!.moves).toBe(8);
  });

  test("taking B then A from a low level makes it fall: the player who took A loses", () => {
    let s = world(12);
    s = run(send(s, { type: "tower.pull", id: "tb-2-1" }, "headset").state, 10, idle);
    expect(s.tower!.status).toBe("playing");
    s = run(send(s, { type: "tower.pull", id: "tb-2-0" }, "console").state, 10, (x) => x.tower!.status !== "playing");
    expect(s.tower).toMatchObject({ status: "human_wins", phase: "idle", active: null, turn: "ai", moves: 1 });
    expect(send(s, { type: "tower.pull", id: "tb-1-1" }, "console").error).toBe("Game over");
    expect(send(s, { type: "tower.grab", id: "tb-1-1" }, "headset").error).toBe("Game over");
    // The blocks stay where physics leaves them; reset builds a fresh tower.
    s = run(s, 3);
    s = send(s, { type: "tower.reset" }).state;
    expect(s.tower).toMatchObject({ status: "playing", turn: "human", moves: 0 });
    s = run(s, 3);
    expect(worstDrift(s.tower!)).toBeLessThan(0.005);
  });

  test("a tower knocked over on a table spills onto the table top, not through it to the floor", () => {
    const table = { type: "landmark.add", name: "Table 1", kind: "table", x: 2, y: 0.39, z: 2, w: 2.4, h: 0.78, d: 2.4 } as const;
    let s = reduce(createInitialState(), table);
    s = applyMessage(s, { ...START, y: 0.2, levels: 12 }).state;
    physics = new Physics();
    physics.sync(s);
    s = run(s, 3);
    s = run(send(s, { type: "tower.pull", id: "tb-2-1" }, "headset").state, 10, idle);
    s = run(send(s, { type: "tower.pull", id: "tb-2-0" }, "console").state, 10, (x) => x.tower!.status !== "playing");
    expect(s.tower!.status).toBe("human_wins");
    s = run(s, 3);
    const lowest = Math.min(...s.tower!.blocks.map((b) => b.y));
    expect(lowest).toBeGreaterThan(0.78);
  });

  test("grab, drag out along the long axis in small steps, release clear of the tower: it drops where it is, turn switches", () => {
    let s = world(12);
    s = send(s, { type: "tower.grab", id: "tb-4-1" }, "headset").state;
    expect(s.tower).toMatchObject({ phase: "held", active: "tb-4-1" });
    // Out the far end from the set-aside pile (that end would lay it on the pile).
    const u0 = longAxis(s.tower!.base, 4);
    const u = { x: -u0.x, y: 0, z: -u0.z };
    for (let i = 1; i <= 25; i++) {
      const d = 0.008 * i;
      physics!.tower.drag({ x: u.x * d, y: 0.002 * i, z: u.z * d }); // a little upward wobble, damped by the rail
      s = run(s, 0.05);
    }
    s = run(s, 0.3);
    expect(s.tower!.phase).toBe("held");
    const held = block(s.tower!, "tb-4-1");
    physics!.tower.release();
    expect(s.tower!.phase).toBe("held"); // read back on the next step
    s = run(s, 10, idle);
    expect(s.tower).toMatchObject({ status: "playing", turn: "ai", moves: 1 });
    expect(s.tower!.lastMove).toEqual({ by: "human", id: "tb-4-1", from: { level: 4, slot: 1 }, put: "down" });
    // No table under it: it fell straight down to the floor beside the tower.
    const b = block(s.tower!, "tb-4-1");
    expect(b.takenBy).toBe("human");
    expect(b.y).toBeLessThan(0.05);
    expect(Math.hypot(b.x - held.x, b.z - held.z)).toBeLessThan(0.15);
    expect(worstDrift({ ...s.tower!, blocks: s.tower!.blocks.filter((x) => !x.takenBy) })).toBeLessThan(0.006);
  });

  test("grab, pull out, lift over the tower, release above it: the server sets it aside on the pile", () => {
    let s = world(12);
    s = send(s, { type: "tower.grab", id: "tb-4-1" }, "headset").state;
    const u = longAxis(s.tower!.base, 4);
    for (let i = 1; i <= 25; i++) {
      physics!.tower.drag({ x: u.x * 0.008 * i, y: 0, z: u.z * 0.008 * i });
      s = run(s, 0.05);
    }
    // Up 0.3 m, then back over the middle of the tower.
    physics!.tower.drag({ x: u.x * 0.2, y: 0.3, z: u.z * 0.2 });
    s = run(s, 0.6);
    physics!.tower.drag({ x: 0, y: 0.3, z: 0 });
    s = run(s, 0.6);
    physics!.tower.release();
    s = run(s, 10, idle);
    const t = s.tower!;
    expect(t).toMatchObject({ status: "playing", turn: "ai", moves: 1 });
    expect(t.lastMove).toMatchObject({ by: "human", id: "tb-4-1", put: "pile" });
    const p = asidePose(t.aside, 0);
    const b = block(t, "tb-4-1");
    expect(Math.hypot(b.x - p.x, b.y - p.y, b.z - p.z)).toBeLessThan(0.006);
  });

  test("pulling a block out of the far end with a slight lift does not fling the top of the tower", () => {
    let s = world(12);
    s = send(s, { type: "tower.grab", id: "tb-4-1" }, "headset").state;
    const u = longAxis(s.tower!.base, 4);
    for (let i = 1; i <= 40; i++) {
      const d = -0.008 * i;
      physics!.tower.drag({ x: u.x * d, y: 0.002 * i, z: u.z * d });
      s = run(s, 0.05);
      expect(s.tower!.status).toBe("playing");
    }
    const t = s.tower!;
    expect(worstDrift({ ...t, blocks: t.blocks.filter((b) => b.id !== "tb-4-1") })).toBeLessThan(0.006);
  });

  test("grab, small drag, release while still inside: back to idle, same turn", () => {
    let s = world(12);
    const before = block(s.tower!, "tb-4-1");
    s = send(s, { type: "tower.grab", id: "tb-4-1" }, "headset").state;
    const u = longAxis(s.tower!.base, 4);
    physics!.tower.drag({ x: u.x * 0.03, y: 0, z: u.z * 0.03 });
    s = run(s, 0.5);
    const held = block(s.tower!, "tb-4-1");
    expect(Math.hypot(held.x - before.x, held.z - before.z)).toBeGreaterThan(0.025);
    physics!.tower.release();
    s = run(s, 3);
    expect(s.tower).toMatchObject({ status: "playing", phase: "idle", active: null, turn: "human", moves: 0 });
    expect(block(s.tower!, "tb-4-1")).toMatchObject({ level: 4, slot: 1 });
  });

  test("sideways hand motion is damped while the held block is in the column", () => {
    let s = world(12);
    const before = block(s.tower!, "tb-4-1");
    s = send(s, { type: "tower.grab", id: "tb-4-1" }, "headset").state;
    const u = longAxis(s.tower!.base, 4);
    const side = { x: -u.z, y: 0, z: u.x };
    physics!.tower.drag({ x: side.x * 0.012, y: 0.05, z: side.z * 0.012 });
    s = run(s, 0.3);
    let held = block(s.tower!, "tb-4-1");
    let moved = (held.x - before.x) * side.x + (held.z - before.z) * side.z;
    expect(moved).toBeCloseTo(0.003, 3); // ×0.25
    expect(held.y - before.y).toBeCloseTo(TOWER_RAIL_MAX_UP, 3); // clamped
    physics!.tower.drag({ x: side.x * 0.1, y: 0, z: side.z * 0.1 });
    s = run(s, 0.3);
    held = block(s.tower!, "tb-4-1");
    moved = (held.x - before.x) * side.x + (held.z - before.z) * side.z;
    expect(moved).toBeCloseTo(TOWER_RAIL_MAX_SIDE, 3); // clamped
    physics!.tower.release();
    s = run(s, 3);
    expect(s.tower!.status).toBe("playing");
  });

  // ---- The soft fingertip (server/physics.ts TIP_*) ----

  const tipPose = (p: { x: number; y: number; z: number } | null): ClientMessage => ({
    type: "headset.pose",
    head: { pos: { x: 2, y: 1.6, z: 0.5 }, forward: { x: 0, y: 0, z: 1 } },
    hands: {
      left: { indexTip: null, palm: null, pointing: false, target: null },
      right: { indexTip: p, palm: p && { x: p.x, y: p.y + 0.08, z: p.z }, pointing: false, target: null },
    },
  });

  /** Run `seconds` with the right index tip at path(t), reported at 20 Hz like the headset. */
  function finger(s: RoomState, seconds: number, path: (t: number) => { x: number; y: number; z: number } | null): RoomState {
    const steps = Math.round(seconds * PHYSICS_HZ);
    for (let i = 0; i < steps; i++) {
      if (i % 3 === 0) {
        s = reduce(s, tipPose(path(i / PHYSICS_HZ)));
        physics!.sync(s);
      }
      s = run(s, 1 / PHYSICS_HZ);
    }
    return s;
  }

  /** Deterministic noise in [-1, 1). */
  function noise(seed: number) {
    let x = seed;
    return () => {
      x = (x * 1103515245 + 12345) % 2147483648;
      return (x / 2147483648) * 2 - 1;
    };
  }

  const at = (b: { x: number; y: number; z: number }, u: { x: number; z: number }, d: number) => ({ x: b.x + u.x * d, y: b.y, z: b.z + u.z * d });

  test("a slow fingertip press on the end of a loaded middle block barely moves it; the tower stands", () => {
    let s = world(12);
    const b0 = block(s.tower!, "tb-5-1");
    const u = longAxis(s.tower!.base, 5);
    // From 4 cm outside the end face in at 3 cm/s until the finger is 1.5 cm "into" the wood, hold 1 s, back out.
    const face = s.tower!.size.l / 2 + 0.012;
    const deepest = face - 0.015;
    const inward = (t: number) => Math.max(deepest, face + 0.04 - 0.03 * t);
    s = finger(s, 2.5, (t) => at(b0, u, inward(t)));
    s = finger(s, 1, () => at(b0, u, deepest));
    s = finger(s, 1, (t) => at(b0, u, deepest + 0.1 * t));
    s = finger(s, 0.5, () => null);
    s = run(s, 3);
    expect(s.tower!.status).toBe("playing");
    const b1 = block(s.tower!, "tb-5-1");
    expect(Math.hypot(b1.x - b0.x, b1.y - b0.y, b1.z - b0.z)).toBeLessThan(0.005);
    expect(worstDrift(s.tower!)).toBeLessThan(0.006);
    expect(physics!.anyAwake()).toBe(false);
  });

  test("a jittering fingertip resting against the tower for 5 s does not shake it down", () => {
    let s = world(12);
    const b0 = block(s.tower!, "tb-6-0");
    const t0 = s.tower!;
    // Side face of an outer block on an even level: across its long axis, 2 mm in, ±4 mm noise.
    const u = longAxis(t0.base, 6);
    const side = { x: -u.z, z: u.x };
    const sign = Math.sign((b0.x - t0.base.x) * side.x + (b0.z - t0.base.z) * side.z) || 1;
    const face = t0.size.w / 2 + 0.012 - 0.002;
    const rnd = noise(7);
    s = finger(s, 5, () => {
      const p = at(b0, { x: side.x * sign, z: side.z * sign }, face);
      return { x: p.x + 0.004 * rnd(), y: p.y + 0.004 * rnd(), z: p.z + 0.004 * rnd() };
    });
    s = finger(s, 0.5, () => null);
    s = run(s, 3);
    expect(s.tower!.status).toBe("playing");
    expect(worstDrift(s.tower!)).toBeLessThan(0.006);
  });

  test("a fast shove through the tower knocks it down, and on the AI's turn the human still loses", () => {
    let s = world(12);
    s = run(send(s, { type: "tower.pull", id: "tb-2-1" }, "headset").state, 10, idle);
    expect(s.tower).toMatchObject({ status: "playing", turn: "ai" });
    const t = s.tower!;
    const y = t.base.y + 9.5 * t.size.h;
    // Straight through the column along tower-local x at 0.6 m/s.
    const ax = { x: Math.cos(t.base.yaw), z: -Math.sin(t.base.yaw) };
    s = finger(s, 1, (tt) => ({ x: t.base.x + ax.x * (-0.3 + 0.6 * tt), y, z: t.base.z + ax.z * (-0.3 + 0.6 * tt) }));
    s = finger(s, 0.2, () => null);
    s = run(s, 3, (x) => x.tower!.status !== "playing");
    expect(s.tower!.status).toBe("ai_wins");
  });

  test("while a block is held the fingertips pass through the tower", () => {
    let s = world(12);
    s = send(s, { type: "tower.grab", id: "tb-4-1" }, "headset").state;
    const t = s.tower!;
    const y = t.base.y + 6.5 * t.size.h;
    const ax = { x: Math.cos(t.base.yaw), z: -Math.sin(t.base.yaw) };
    s = finger(s, 1, (tt) => ({ x: t.base.x + ax.x * (-0.3 + 0.6 * tt), y, z: t.base.z + ax.z * (-0.3 + 0.6 * tt) }));
    expect(physics!.towerTip("right")!.solid).toBe(false);
    s = finger(s, 0.2, () => null);
    physics!.tower.release();
    s = run(s, 3);
    expect(s.tower!.status).toBe("playing");
    expect(worstDrift(s.tower!)).toBeLessThan(0.006);
  });

  test("the big hand spheres still pass through tower blocks", () => {
    let s = world(6);
    // Palm only (no index tip, so no soft fingertip): swept through the tower.
    const pose = (x: number): ClientMessage => ({
      type: "headset.pose",
      head: { pos: { x: 2, y: 1.6, z: 0.5 }, forward: { x: 0, y: 0, z: 1 } },
      hands: {
        left: { indexTip: null, palm: null, pointing: false, target: null },
        right: { indexTip: null, palm: { x, y: 0.85, z: 2 }, pointing: false, target: null },
      },
    });
    for (let i = 0; i < 60; i++) {
      if (i % 3 === 0) {
        s = reduce(s, pose(1.7 + i * 0.01));
        physics!.sync(s);
      }
      s = run(s, 1 / PHYSICS_HZ);
    }
    expect(worstDrift(s.tower!)).toBeLessThan(0.005);
  });

  test("tower.end removes the bodies; undo during a move stops it", () => {
    let s = world(5);
    expect(physics!.hasBodies()).toBe(true);
    s = send(s, { type: "tower.pull", id: "tb-1-1" }, "headset").state;
    s = run(s, 0.3);
    s = send(s, { type: "placement.undo" }).state;
    expect(s.tower).toBeNull();
    s = run(s, 0.1);
    expect(s.tower).toBeNull();
    expect(physics!.hasBodies()).toBe(false);
    expect(physics!.anyAwake()).toBe(false);
  });
});
