import { afterEach, expect, test } from "bun:test";
import type { ClientMessage, CubeObject, RoomState } from "../shared/protocol";
import { PHYSICS_HZ, Physics } from "./physics";
import { createInitialState, reduce } from "./state";

let physics: Physics | null = null;
afterEach(() => {
  physics?.free();
  physics = null;
});

let n = 0;
const ids = (p: string) => `${p}${++n}`;

function world(objects: Array<{ x: number; y: number; z: number; size?: number }>) {
  let s = createInitialState();
  for (const o of objects) s = reduce(s, { type: "object.add", ...o }, ids);
  physics = new Physics();
  physics.sync(s);
  return s;
}

/** Step for `seconds`, reading positions back into the state as the server does. */
function run(p: Physics, s: RoomState, seconds: number, each?: (s: RoomState, i: number) => RoomState): RoomState {
  for (let i = 0; i < seconds * PHYSICS_HZ; i++) {
    if (each) {
      s = each(s, i);
      p.sync(s);
    }
    p.step();
    s = { ...s, objects: p.read(s.objects) };
  }
  return s;
}

const cube = (s: RoomState, i = 0) => s.objects[i] as CubeObject;

test("a cube dropped from 1 m comes to rest on the floor and sleeps", () => {
  let s = world([{ x: 2, y: 1, z: 2 }]);
  s = run(physics!, s, 4);
  expect(cube(s).y).toBeCloseTo(0.1, 2);
  expect(Math.abs(cube(s).x - 2)).toBeLessThan(0.01);
  expect(physics!.anyAwake()).toBe(false);
  // Resting flat: rotation stays (close to) identity.
  expect(Math.abs(cube(s).q.w)).toBeGreaterThan(0.999);
});

test("two stacked cubes stay stacked", () => {
  let s = world([
    { x: 2, y: 0.1, z: 2 },
    { x: 2, y: 0.3, z: 2 },
  ]);
  s = run(physics!, s, 4);
  expect(cube(s, 0).y).toBeCloseTo(0.1, 2);
  expect(cube(s, 1).y).toBeCloseTo(0.3, 2);
  expect(Math.hypot(cube(s, 1).x - 2, cube(s, 1).z - 2)).toBeLessThan(0.01);
  expect(physics!.anyAwake()).toBe(false);
});

test("a kinematic hand sphere swept through a cube moves it", () => {
  let s = world([{ x: 2, y: 0.1, z: 2 }]);
  s = run(physics!, s, 2); // settle
  expect(physics!.anyAwake()).toBe(false);
  const x0 = cube(s).x;
  // Sweep the right index tip along +x through the cube at 1 m/s, reported at 20 Hz.
  const pose = (x: number): ClientMessage => ({
    type: "headset.pose",
    head: { pos: { x: 2, y: 1.6, z: 0.5 }, forward: { x: 0, y: 0, z: 1 } },
    hands: {
      left: { indexTip: null, palm: null, pointing: false, target: null },
      right: { indexTip: { x, y: 0.1, z: 2 }, palm: null, pointing: false, target: null },
    },
  });
  s = run(physics!, s, 1.5, (st, i) => (i % 3 === 0 ? reduce(st, pose(1.6 + (i / PHYSICS_HZ) * 1)) : st));
  expect(cube(s).x - x0).toBeGreaterThan(0.2);
});

test("removing objects removes their bodies; room.set teleports clamped cubes", () => {
  let s = world([{ x: 3.5, y: 0.1, z: 3.5 }]);
  s = run(physics!, s, 1);
  s = reduce(s, { type: "room.set", width: 2, height: 2, depth: 2 });
  physics!.sync(s);
  s = run(physics!, s, 2);
  expect(cube(s).x).toBeLessThanOrEqual(2);
  expect(cube(s).z).toBeLessThanOrEqual(2);
  s = reduce(s, { type: "objects.clear" });
  physics!.sync(s);
  expect(physics!.hasBodies()).toBe(false);
});

test("a cube dropped onto the chess board lands on its surface", () => {
  let s = reduce(createInitialState(), { type: "chess.start", x: 2, y: 0.75, z: 2 });
  s = reduce(s, { type: "object.add", x: 2, y: 1.2, z: 2, size: 0.1 }, ids);
  physics = new Physics();
  physics.sync(s);
  s = run(physics, s, 3);
  expect(cube(s).y).toBeCloseTo(0.75 + 0.05, 2);
});

test("tables and seats are solid: a cube dropped above a table rests on its top, one beside it reaches the floor", () => {
  let s = createInitialState();
  s = reduce(s, { type: "landmark.add", name: "Table 1", kind: "table", x: 1, y: 0.36, z: 2, w: 1, h: 0.72, d: 0.8 }, ids);
  s = reduce(s, { type: "object.add", x: 1, y: 1.2, z: 2 }, ids);
  s = reduce(s, { type: "object.add", x: 2.5, y: 1.2, z: 2 }, ids);
  physics = new Physics();
  physics.sync(s);
  s = run(physics, s, 4);
  expect(cube(s, 0).y).toBeCloseTo(0.72 + 0.1, 2);
  expect(cube(s, 1).y).toBeCloseTo(0.1, 2);
  // Lowering the table with landmark.update rebuilds its collider: the cube settles on the new top.
  s = reduce(s, { type: "landmark.update", id: s.landmarks.at(-1)!.id, y: 0.25, h: 0.5 });
  physics.sync(s);
  s = run(physics, s, 4);
  expect(cube(s, 0).y).toBeCloseTo(0.5 + 0.1, 2);
  // A split part (named "Seat 1 B", kind seat) is solid too.
  s = reduce(s, { type: "landmark.add", name: "Seat 1 B", kind: "seat", x: 3.3, y: 0.2, z: 2, w: 0.6, h: 0.4, d: 0.6 }, ids);
  s = reduce(s, { type: "object.add", x: 3.3, y: 1.2, z: 2 }, ids);
  physics.sync(s);
  s = run(physics, s, 4);
  expect(cube(s, 2).y).toBeCloseTo(0.4 + 0.1, 2);
  // Removing the table lets the cube fall to the floor.
  s = reduce(s, { type: "landmark.remove", id: s.landmarks.find((l) => l.name === "Table 1")!.id });
  physics.sync(s);
  s = run(physics, s, 4);
  expect(cube(s, 0).y).toBeCloseTo(0.1, 2);
});
