import { afterEach, expect, test } from "bun:test";
import type { ClientMessage, RoomState, Vec3 } from "../shared/protocol";
import { DICE_CUP, DICE_TRAY, DIE, cupInnerRadius, dieValue, rotate, type DiceSet } from "../shared/props";
import { PHYSICS_HZ, Physics } from "./physics";
import { applyMessage, createInitialState } from "./state";

let physics: Physics | null = null;
afterEach(() => {
  physics?.free();
  physics = null;
});

let n = 0;
const ids = (p: string) => `${p}${++n}`;

/** A seeded random source, so shakes and starting faces are the same every run. */
function seeded(seed: number) {
  let x = seed;
  return () => {
    x = (x * 1664525 + 1013904223) % 4294967296;
    return x / 4294967296;
  };
}

function world(s0?: RoomState): { p: Physics; s: RoomState } {
  physics = new Physics();
  physics.props.rand = seeded(7);
  const s = s0 ?? createInitialState();
  physics.sync(s);
  return { p: physics, s };
}

/** Apply a message as the server does (applyMessage, then Physics.sync); fails the test on a refusal. */
function send(p: Physics, s: RoomState, m: ClientMessage, role: "console" | "headset" = "console"): RoomState {
  const r = applyMessage(s, m, role, ids);
  expect(r.error).toBeUndefined();
  p.sync(r.state);
  return r.state;
}

/** Step for `seconds`, reading the state back after every step; `each` may return a new state (synced first). */
function run(p: Physics, s: RoomState, seconds: number, each?: (s: RoomState, i: number) => RoomState | void): RoomState {
  for (let i = 0; i < Math.round(seconds * PHYSICS_HZ); i++) {
    if (each) {
      const r = each(s, i);
      if (r) {
        s = r;
        p.sync(s);
      }
    }
    p.step();
    s = p.readState(s);
  }
  return s;
}

const untracked = { indexTip: null, palm: null, pointing: false, target: null };
function pose(head: Vec3, right: Vec3 | null, palm: Vec3 | null = null, forward: Vec3 = { x: 0, y: 0, z: 1 }): ClientMessage {
  return { type: "headset.pose", head: { pos: head, forward }, hands: { left: untracked, right: { indexTip: right, palm, pointing: false, target: null } } };
}
const posed = (s: RoomState, m: ClientMessage) => applyMessage(s, m, "headset").state;
const HEAD = { x: 2, y: 1.6, z: 1.2 };

const addBall = (p: Physics, s: RoomState, variant: "soccer" | "basketball" | "beach" | "tennis" | "bouncy", at: Vec3) =>
  send(p, s, { type: "prop.add", kind: "ball", variant, ...at });

// ---------- Balls ----------

/** Drop a ball so its bottom starts at h and return the height of its bottom at the top of the first bounce. */
function bounce(variant: "soccer" | "basketball" | "beach" | "tennis" | "bouncy", h: number): number {
  const { p, s: s0 } = world();
  let s = addBall(p, s0, variant, { x: 1, y: 2, z: 1 });
  const r = s.props[0]!.radius;
  s = { ...s, props: [{ ...s.props[0]!, y: h + r }] };
  p.sync(s);
  let prev = h;
  let up = false;
  let peak = 0;
  run(p, s, 3, (st) => {
    const y = st.props[0]!.y - r;
    if (!up && y > prev + 1e-4) up = true;
    if (up) peak = Math.max(peak, y);
    prev = y;
  });
  p.free();
  physics = null;
  return peak;
}

test("balls bounce like the real thing: basketball ~1.3 m from 1.8 m, soccer ~60 %, tennis ~55 %, rubber ball high, beach ball low", () => {
  const b = bounce("basketball", 1.8);
  expect(b).toBeGreaterThan(1.2);
  expect(b).toBeLessThan(1.4);
  const s = bounce("soccer", 1.8) / 1.8;
  expect(s).toBeGreaterThan(0.55);
  expect(s).toBeLessThan(0.65);
  // ITF: from 2.54 m a tennis ball rebounds 1.35–1.47 m.
  const t = bounce("tennis", 2.2);
  expect(t / 2.2).toBeGreaterThan(0.5);
  expect(t / 2.2).toBeLessThan(0.6);
  expect(bounce("bouncy", 1.5) / 1.5).toBeGreaterThan(0.8);
  expect(bounce("beach", 1.8) / 1.8).toBeLessThan(0.4);
});

test("a rolling ball slows down, stops and sleeps", () => {
  const { p, s: s0 } = world();
  let s = addBall(p, s0, "soccer", { x: 0.6, y: 0.11, z: 1 });
  s = run(p, s, 0.5);
  p.props.propBody(s.props[0]!.id)!.setLinvel({ x: 1.5, y: 0, z: 0 }, true);
  s = run(p, s, 1);
  const x1 = s.props[0]!.x;
  expect(x1).toBeGreaterThan(1.5);
  s = run(p, s, 7);
  expect(s.props[0]!.x).toBeLessThan(3.5);
  expect(s.props[0]!.y).toBeCloseTo(0.11, 2);
  expect(p.anyAwake()).toBe(false);
});

test("the ceiling stops a ball thrown up", () => {
  const { p, s: s0 } = world();
  let s = addBall(p, s0, "tennis", { x: 2, y: 1, z: 2 });
  p.props.propBody(s.props[0]!.id)!.setLinvel({ x: 0, y: 12, z: 0 }, true);
  let top = 0;
  s = run(p, s, 1, (st) => {
    top = Math.max(top, st.props[0]!.y);
  });
  expect(top).toBeLessThanOrEqual(2.5 - 0.0335 + 0.005);
  expect(top).toBeGreaterThan(2.4);
});

// ---------- Balloons ----------

test("a helium balloon rises at about 0.5 m/s, rests against the ceiling and sleeps; an air balloon sinks at about 1 m/s", () => {
  const { p, s: s0 } = world();
  let s = send(p, s0, { type: "prop.add", kind: "balloon", x: 1, y: 1.0, z: 1 });
  s = send(p, s, { type: "prop.add", kind: "balloon", gas: "air", color: "blue", x: 3, y: 2.3, z: 3 });
  s = run(p, s, 1);
  const h1 = s.props[0]!.y;
  const a1 = s.props[1]!.y;
  s = run(p, s, 1);
  expect(s.props[0]!.y - h1).toBeGreaterThan(0.4);
  expect(s.props[0]!.y - h1).toBeLessThan(0.6);
  expect(a1 - s.props[1]!.y).toBeGreaterThan(0.8);
  expect(a1 - s.props[1]!.y).toBeLessThan(1.3);
  s = run(p, s, 6);
  expect(s.props[0]!.y).toBeCloseTo(2.5 - 0.14, 2);
  expect(s.props[1]!.y).toBeCloseTo(0.14, 2);
  // Upright: knot (local −y) down.
  expect(rotate(s.props[0]!.q, { x: 0, y: 1, z: 0 }).y).toBeGreaterThan(0.99);
  expect(p.anyAwake()).toBe(false);
});

test("a hand swiped through a balloon sends it drifting, not shooting off; the same swipe knocks a ball away hard", () => {
  const { p, s: s0 } = world();
  let s = send(p, s0, { type: "prop.add", kind: "balloon", gas: "air", x: 2, y: 0.14, z: 2 });
  s = addBall(p, s, "tennis", { x: 1, y: 0.0335, z: 2 });
  s = run(p, s, 1.5);
  // The palm sweeps along +z at 1.2 m/s through both, 4 cm above the floor.
  let z = 1.6;
  let peakBalloon = 0;
  let peakBall = 0;
  s = run(p, s, 1, (st, i) => {
    peakBalloon = Math.max(peakBalloon, Math.hypot(...Object.values(p.props.propBody(st.props[0]!.id)!.linvel())));
    peakBall = Math.max(peakBall, Math.hypot(...Object.values(p.props.propBody(st.props[1]!.id)!.linvel())));
    if (i % 3 !== 0) return;
    z += 0.06;
    const m: ClientMessage = {
      type: "headset.pose",
      head: { pos: HEAD, forward: { x: 0, y: 0, z: 1 } },
      hands: { left: { indexTip: { x: 1, y: 0.04, z }, palm: null, pointing: false, target: null }, right: { indexTip: { x: 2, y: 0.14, z }, palm: null, pointing: false, target: null } },
    };
    return posed(st, m);
  });
  expect(peakBalloon).toBeGreaterThan(0.5);
  expect(peakBalloon).toBeLessThan(2.5);
  expect(peakBall).toBeGreaterThan(1.8);
});

// ---------- The legs ----------

test("walking into a ball kicks it away; the legs do not push cubes and are off while the head is low", () => {
  const { p, s: s0 } = world();
  let s = addBall(p, s0, "soccer", { x: 2, y: 0.11, z: 2 });
  s = send(p, s, { type: "object.add", x: 1, y: 0.1, z: 2 });
  s = send(p, s, pose({ x: 2, y: 1.6, z: 1 }, null), "headset");
  expect(p.props.legsState()).toMatchObject({ on: true, pos: { y: 0.25 } });
  s = run(p, s, 0.5);
  // Walk forward (+z) at 1.2 m/s, through where the ball is.
  let z = 1;
  s = run(p, s, 1.5, (st, i) => {
    if (i % 3 !== 0) return;
    z = Math.min(2.6, z + 0.06);
    return posed(st, pose({ x: 2.03, y: 1.6, z }, null));
  });
  expect(s.props[0]!.z).toBeGreaterThan(2.4);
  // Now walk sideways through the cube: it stays.
  s = send(p, s, pose({ x: 1, y: 1.6, z: 1.6 }, null), "headset");
  s = run(p, s, 0.3);
  let zc = 1.6;
  s = run(p, s, 1, (st, i) => {
    if (i % 3 !== 0) return;
    zc = Math.min(2.4, zc + 0.06);
    return posed(st, pose({ x: 1, y: 1.6, z: zc }, null));
  });
  expect(Math.abs(s.objects[0]!.z - 2)).toBeLessThan(0.01);
  // Crouching (head below 1 m) over a ball: no kick.
  s = addBall(p, s, "tennis", { x: 3, y: 0.0335, z: 3 });
  s = run(p, s, 0.5);
  s = send(p, s, pose({ x: 3, y: 0.8, z: 3.08 }, null), "headset");
  expect(p.props.legsState()!.on).toBe(false);
  s = run(p, s, 0.5);
  expect(Math.hypot(s.props[1]!.x - 3, s.props[1]!.z - 3)).toBeLessThan(0.01);
});

// ---------- Holding and throwing ----------

/** A tennis ball held in the right hand, whose tip is 3 cm above the ball's centre. */
function holding() {
  const { p, s: s0 } = world();
  let s = addBall(p, s0, "tennis", { x: 2, y: 0.0335, z: 2 });
  s = run(p, s, 0.5);
  let tip = { x: 2, y: 0.0635, z: 2 };
  s = send(p, s, pose(HEAD, tip), "headset");
  s = send(p, s, { type: "prop.grab", id: s.props[0]!.id, hand: "right" }, "headset");
  // Lift it to 1 m.
  s = run(p, s, 1, (st, i) => {
    if (i % 3 !== 0) return;
    tip = { ...tip, y: Math.min(1.03, tip.y + 0.06) };
    return posed(st, pose(HEAD, tip));
  });
  return { p, s, tip };
}

test("a held ball follows the hand (passing through the holding hand), a moving hand throws it, a still hand drops it", () => {
  let { p, s, tip } = holding();
  expect(s.props[0]!.held).toBe("right");
  expect(s.props[0]!.y).toBeCloseTo(1.0, 2);
  expect(s.props[0]!.x).toBeCloseTo(2, 2);
  // Swing toward +z at 3 m/s and let go.
  s = run(p, s, 0.25, (st, i) => {
    if (i % 3 !== 0) return;
    tip = { ...tip, z: tip.z + 0.15 };
    return posed(st, pose(HEAD, tip));
  });
  s = send(p, s, { type: "prop.release", hand: "right" }, "headset");
  p.step();
  s = p.readState(s);
  expect(s.props[0]!.held).toBeUndefined();
  const v = p.props.propBody(s.props[0]!.id)!.linvel();
  expect(v.z).toBeGreaterThan(2.5);
  expect(v.z).toBeLessThan(3.5);
  expect(Math.abs(v.x)).toBeLessThan(0.3);

  // Again with a still hand: it just drops.
  ({ p, s, tip } = holding());
  s = run(p, s, 0.3, (st, i) => (i % 3 === 0 ? posed(st, pose(HEAD, tip)) : undefined));
  s = send(p, s, { type: "prop.release", hand: "right" }, "headset");
  const z0 = s.props[0]!.z;
  s = run(p, s, 4);
  expect(s.props[0]!.y).toBeCloseTo(0.0335, 2);
  expect(Math.abs(s.props[0]!.z - z0)).toBeLessThan(0.15);
});

test("a hand that loses tracking lets go of what it holds", () => {
  let { p, s } = holding();
  s = send(p, s, pose(HEAD, null), "headset");
  p.step();
  s = p.readState(s);
  expect(s.props[0]!.held).toBeUndefined();
  s = run(p, s, 4);
  expect(s.props[0]!.y).toBeCloseTo(0.0335, 2);
});

test("held things cannot pass through a table", () => {
  const { p, s: s0 } = world();
  let s = send(p, s0, { type: "landmark.add", name: "Table 1", kind: "table", x: 2, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6 });
  s = addBall(p, s, "soccer", { x: 2, y: 1, z: 2 });
  s = run(p, s, 1);
  let tip = { x: 2, y: 0.75 + 0.11 + 0.05, z: 2 };
  s = send(p, s, pose(HEAD, tip), "headset");
  s = send(p, s, { type: "prop.grab", id: s.props[0]!.id, hand: "right" }, "headset");
  // Push the hand down through the table top.
  s = run(p, s, 1, (st, i) => {
    if (i % 3 !== 0) return;
    tip = { ...tip, y: Math.max(0.3, tip.y - 0.05) };
    return posed(st, pose(HEAD, tip));
  });
  expect(s.props[0]!.y).toBeGreaterThan(0.75 + 0.11 - 0.01);
});

test("prop.toss throws a ball so it arrives at chest height in front of the head", () => {
  const { p, s: s0 } = world();
  let s = addBall(p, s0, "soccer", { x: 3.5, y: 0.11, z: 3.5 });
  s = send(p, s, pose({ x: 1, y: 1.6, z: 1 }, null), "headset");
  s = run(p, s, 0.5);
  s = send(p, s, { type: "prop.toss", id: s.props[0]!.id });
  p.props.toss(s.props[0]!.id, s.headset.head!);
  const chest = { x: 1, y: 1.25, z: 1.45 };
  let best = Infinity;
  s = run(p, s, 2, (st) => {
    const b = st.props[0]!;
    best = Math.min(best, Math.hypot(b.x - chest.x, b.y - chest.y, b.z - chest.z));
  });
  expect(best).toBeLessThan(0.15);
});

// ---------- Dice ----------

const table: ClientMessage = { type: "landmark.add", name: "Table 1", kind: "table", x: 2, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6 };

function diceWorld(count?: number) {
  const { p, s: s0 } = world();
  let s = send(p, s0, table);
  s = send(p, s, { type: "dice.place", x: 2, y: 0, z: 2, ...(count ? { count } : {}) });
  s = run(p, s, 1);
  return { p, s, id: s.dice[0]!.id };
}

/** Every die of a closed set is inside its cup (in the tray's frame). */
function allInside(p: Physics, id: string): boolean {
  const b = p.props.diceBodies(id)!;
  const t = b.tray.translation();
  const q = b.tray.rotation();
  const inv = { x: -q.x, y: -q.y, z: -q.z, w: q.w };
  return b.dice.every((d) => {
    const w = d.translation();
    const l = rotate(inv, { x: w.x - t.x, y: w.y - t.y, z: w.z - t.z });
    const h = l.y - DICE_TRAY.thickness;
    return h > 0 && h < DICE_CUP.height - DICE_CUP.topThickness && Math.hypot(l.x, l.z) < cupInnerRadius(h) + 0.001;
  });
}

/** Values are given exactly when the cup is off and the dice are at rest, and they are the faces up. */
function expectRevealed(set: DiceSet) {
  expect(set.covered).toBe(false);
  expect(set.dice.every((d) => d.value !== undefined && d.q !== undefined)).toBe(true);
  for (const d of set.dice) expect(d.value).toBe(dieValue(d.q!)!);
  expect(set.total).toBe(set.dice.reduce((a, d) => a + d.value!, 0));
}

test("a dice set is placed covered and at rest; shake rattles it (dice hidden), lift reveals values that change from shake to shake", () => {
  let { p, s, id } = diceWorld();
  expect(s.dice[0]).toMatchObject({ covered: true, action: null, shaking: false });
  expect(s.dice[0]!.base.y).toBeCloseTo(0.75, 3);
  expect(s.dice[0]!.dice.every((d) => d.x === undefined && d.value === undefined)).toBe(true);
  expect(p.anyAwake()).toBe(false);
  const outcomes = new Set<string>();
  for (let k = 0; k < 4; k++) {
    s = send(p, s, { type: "dice.shake", set: id });
    let shook = false;
    let maxUp = 0;
    s = run(p, s, 2.5, (st) => {
      if (st.dice[0]!.shaking) shook = true;
      maxUp = Math.max(maxUp, st.dice[0]!.base.y - 0.75);
      expect(st.dice[0]!.total).toBeUndefined();
      expect(st.dice[0]!.dice.every((d) => d.value === undefined && d.q === undefined)).toBe(true);
      expect(allInside(p, id)).toBe(true);
    });
    expect(shook).toBe(true);
    expect(maxUp).toBeGreaterThan(0.08);
    expect(s.dice[0]).toMatchObject({ covered: true, action: null, shaking: false });
    expect(s.dice[0]!.base.y).toBeCloseTo(0.75, 3);
    s = send(p, s, { type: "dice.lift", set: id });
    expect(s.dice[0]!.action).toBe("lift");
    s = run(p, s, 2.5);
    const d = s.dice[0]!;
    expect(d.action).toBeNull();
    expectRevealed(d);
    // The cup was set down beside the tray, upright, on the table.
    expect(Math.hypot(d.cup.x - d.base.x, d.cup.z - d.base.z)).toBeGreaterThan(DICE_TRAY.radius + DICE_CUP.rimOuterRadius);
    expect(d.cup.y).toBeCloseTo(0.75, 2);
    outcomes.add(d.dice.map((x) => x.value).join(","));
    s = send(p, s, { type: "dice.cover", set: id });
    s = run(p, s, 2.5);
    expect(s.dice[0]).toMatchObject({ covered: true, action: null });
    expect(s.dice[0]!.total).toBeUndefined();
    expect(allInside(p, id)).toBe(true);
  }
  expect(outcomes.size).toBeGreaterThan(2);
  expect(p.props.containmentFixes).toBe(0);
  expect(p.anyAwake()).toBe(false);
});

test("dice.cover gathers dice that rolled off the tray before the cup goes back", () => {
  let { p, s, id } = diceWorld(3);
  s = send(p, s, { type: "dice.lift", set: id });
  s = run(p, s, 2.5);
  const die = p.props.diceBodies(id)!.dice[0]!;
  die.setTranslation({ x: 0.5, y: 0.2, z: 0.5 }, true);
  s = run(p, s, 1.5);
  expect(s.dice[0]!.dice[0]!.y).toBeCloseTo(DIE.size / 2, 2);
  s = send(p, s, { type: "dice.cover", set: id });
  s = run(p, s, 3);
  expect(s.dice[0]!.covered).toBe(true);
  expect(allInside(p, id)).toBe(true);
});

test("the closed set shaken hard by hand keeps every die inside and rattles; let go tilted, it lands upright", () => {
  let { p, s, id } = diceWorld();
  let tip = { x: 2.07, y: 0.8, z: 2 };
  const palmOf = (t: Vec3) => ({ x: t.x + 0.05, y: t.y - 0.02, z: t.z });
  s = send(p, s, pose(HEAD, tip, palmOf(tip)), "headset");
  s = send(p, s, { type: "prop.grab", id, hand: "right" }, "headset");
  let t = 0;
  let rattled = false;
  // 3 Hz, ±15 cm sideways and ±8 cm up and down: up to about 3 m/s.
  s = run(p, s, 2.5, (st, i) => {
    t += 1 / PHYSICS_HZ;
    if (st.dice[0]!.shaking) rattled = true;
    expect(allInside(p, id)).toBe(true);
    expect(st.dice[0]!.dice.every((d) => d.q === undefined)).toBe(true);
    if (i % 3 !== 0) return;
    tip = { x: 2.07 + 0.15 * Math.sin(2 * Math.PI * 3 * t), y: 1.1 + 0.08 * Math.sin(2 * Math.PI * 4 * t), z: 2 };
    return posed(st, pose(HEAD, tip, palmOf(tip)));
  });
  expect(rattled).toBe(true);
  expect(s.dice[0]!.held).toBe("right");
  // Turn the wrist (palm below the tip: the set tilts ~40°), hold it 30 cm above the table and let go.
  tip = { x: 2.07, y: 1.1, z: 2.05 };
  const tilted = { x: tip.x + 0.03, y: tip.y - 0.045, z: tip.z };
  s = run(p, s, 0.6, (st, i) => (i % 3 === 0 ? posed(st, pose(HEAD, tip, tilted)) : undefined));
  const up = rotate(s.dice[0]!.base.q, { x: 0, y: 1, z: 0 });
  expect(up.y).toBeLessThan(0.95);
  s = send(p, s, { type: "prop.release", hand: "right" }, "headset");
  expect(s.dice[0]!.held).toBeUndefined();
  p.step();
  s = p.readState(s);
  expect(s.dice[0]!.action).toBe("drop");
  // Move the hand away and wait.
  s = send(p, s, pose(HEAD, { x: 3, y: 1.4, z: 1.5 }), "headset");
  s = run(p, s, 3, () => expect(allInside(p, id)).toBe(true) as undefined);
  const d = s.dice[0]!;
  expect(d.action).toBeNull();
  expect(d.covered).toBe(true);
  expect(rotate(d.base.q, { x: 0, y: 1, z: 0 }).y).toBeGreaterThan(0.999);
  expect(d.base.y).toBeCloseTo(0.75, 2);
  expect(Math.hypot(d.base.x - 2.07, d.base.z - 2.05)).toBeLessThan(0.1);
});

test("taking the cup off by hand uncovers the dice and shows their values; set back over the tray it seats and covers them", () => {
  let { p, s, id } = diceWorld();
  const c = s.dice[0]!.cup;
  let tip = { x: c.x, y: c.y + 0.1, z: c.z };
  s = send(p, s, pose(HEAD, tip), "headset");
  s = send(p, s, { type: "prop.grab", id: `${id}.cup`, hand: "right" }, "headset");
  expect(s.dice[0]).toMatchObject({ covered: false, cup: { held: "right" } });
  const y0 = tip.y;
  s = run(p, s, 1.2, (st, i) => {
    if (i % 3 !== 0) return;
    tip = { ...tip, y: Math.min(y0 + 0.25, tip.y + 0.03) };
    return posed(st, pose(HEAD, tip));
  });
  expect(s.dice[0]!.cup.y).toBeGreaterThan(c.y + 0.2);
  expectRevealed(s.dice[0]!);
  // Lower it back onto the tray and let go just above it.
  s = run(p, s, 1.2, (st, i) => {
    if (i % 3 !== 0) return;
    tip = { ...tip, y: Math.max(y0 + 0.01, tip.y - 0.03) };
    return posed(st, pose(HEAD, tip));
  });
  s = send(p, s, { type: "prop.release", hand: "right" }, "headset");
  p.step();
  s = p.readState(s);
  expect(s.dice[0]!.action).toBe("seat");
  s = run(p, s, 2);
  expect(s.dice[0]).toMatchObject({ covered: true, action: null });
  expect(s.dice[0]!.base.y).toBeCloseTo(0.75, 2);
  expect(allInside(p, id)).toBe(true);
});

test("a die picked up and thrown rolls and then shows its value; a die left balanced on an edge is nudged flat", () => {
  let { p, s, id } = diceWorld(2);
  s = send(p, s, { type: "dice.lift", set: id });
  s = run(p, s, 2.5);
  const d0 = s.dice[0]!.dice[0]!;
  let tip = { x: d0.x!, y: d0.y! + 0.03, z: d0.z! };
  s = send(p, s, pose(HEAD, tip), "headset");
  s = send(p, s, { type: "prop.grab", id: d0.id, hand: "right" }, "headset");
  s = run(p, s, 0.5, (st, i) => {
    if (i % 3 !== 0) return;
    tip = { ...tip, y: Math.min(d0.y! + 0.2, tip.y + 0.03) };
    return posed(st, pose(HEAD, tip));
  });
  expect(s.dice[0]!.dice[0]!.held).toBe("right");
  expect(s.dice[0]!.dice[0]!.value).toBeUndefined();
  expect(s.dice[0]!.total).toBeUndefined();
  s = run(p, s, 0.2, (st, i) => {
    if (i % 3 !== 0) return;
    tip = { ...tip, z: tip.z - 0.06 };
    return posed(st, pose(HEAD, tip));
  });
  s = send(p, s, { type: "prop.release", hand: "right" }, "headset");
  s = send(p, s, pose(HEAD, null), "headset");
  s = run(p, s, 4);
  expectRevealed(s.dice[0]!);
  expect(s.dice[0]!.dice[0]!.z!).toBeLessThan(2 - 0.05);

  // Balance the other die on an edge (45° about x), still, on the tray.
  const b = p.props.diceBodies(id)!.dice[1]!;
  const t = b.translation();
  const half = DIE.size / 2;
  b.setTranslation({ x: t.x, y: 0.762 + half * Math.SQRT2 - 0.0005, z: t.z }, true);
  b.setRotation({ x: Math.sin(Math.PI / 8), y: 0, z: 0, w: Math.cos(Math.PI / 8) }, true);
  b.setLinvel({ x: 0, y: 0, z: 0 }, true);
  b.setAngvel({ x: 0, y: 0, z: 0 }, true);
  s = run(p, s, 3);
  expect(dieValue(b.rotation())).not.toBeNull();
  expectRevealed(s.dice[0]!);
});
