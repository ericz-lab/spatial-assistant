import { afterAll, beforeAll, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { RoomState, ServerMessage, TowerState } from "../shared/protocol";
import { SCENE_SAVE_DELAY_MS, startApp } from "./app";
import { EMPTY_SCENE, SCENE_VERSION, applyScene, loadScene, parseScene, sceneOf } from "./scene";
import { applyMessage, createInitialState, reduce } from "./state";

let dir: string;
beforeAll(() => {
  dir = mkdtempSync(join(tmpdir(), "room-scene-"));
});
afterAll(() => {
  rmSync(dir, { recursive: true, force: true });
});

function connect(url: string, role = "console") {
  const ws = new WebSocket(`${url}?role=${role}`);
  const states: RoomState[] = [];
  ws.onmessage = (ev) => {
    const msg = JSON.parse(String(ev.data)) as ServerMessage;
    if (msg.type === "state") states.push(msg.state);
  };
  const opened = new Promise<void>((resolve, reject) => {
    ws.onopen = () => resolve();
    ws.onerror = () => reject(new Error("ws error"));
  });
  const send = (m: object) => ws.send(JSON.stringify(m));
  return { ws, states, opened, send };
}

async function waitFor(pred: () => boolean, ms = 4000) {
  const end = performance.now() + ms;
  while (!pred()) {
    if (performance.now() > end) throw new Error("timed out");
    await Bun.sleep(10);
  }
}

const TABLE = { type: "landmark.add", name: "Table 1", kind: "table", x: 2, y: 0.375, z: 2, w: 1.2, h: 0.75, d: 0.8 } as const;

test("cubes, trees, props, dice, chess, the tower and the undo history survive a restart, at rest", async () => {
  const layoutFile = join(dir, "rt", "room-layout.json");
  const sceneFile = join(dir, "rt", "room-scene.json");
  const a = startApp({ port: 0, layoutFile, sceneFile });
  const c = connect(`ws://localhost:${a.server.port}/ws`);
  await c.opened;
  c.send(TABLE);
  await waitFor(() => a.getState().landmarks.length === 1);
  c.send({ type: "object.add", x: 2.2, y: 1.0, z: 2.1, size: 0.15, color: "#ff8800" });
  c.send({ type: "tree.place", x: 0.8, y: 0, z: 3.2 });
  await waitFor(() => a.getState().trees.length === 1);
  const tree = a.getState().trees[0]!.id;
  c.send({ type: "tree.ornament.add", tree, angle: 1, t: 0.4, kind: "ball", color: "gold" });
  c.send({ type: "tree.ornament.add", tree, angle: 2, t: 0.6, kind: "light", color: "warm" });
  c.send({ type: "tree.lights", tree, mode: "twinkle" });
  c.send({ type: "tree.star", tree, on: true });
  c.send({ type: "prop.add", kind: "ball", variant: "tennis", x: 3.4, y: 0.6, z: 0.6 });
  c.send({ type: "prop.add", kind: "balloon", color: "red", gas: "air", x: 3.4, y: 0.6, z: 1.4 });
  c.send({ type: "dice.place", x: 1.7, y: 0.9, z: 1.8, count: 3 });
  c.send({ type: "chess.start", x: 2.8, y: 0, z: 3.2 });
  c.send({ type: "chess.move", from: { file: 7, rank: 2 }, to: { file: 4, rank: 2 } });
  c.send({ type: "tower.start", x: 0.6, y: 0, z: 0.8 });
  await waitFor(() => {
    const s = a.getState();
    return s.trees[0]!.star && s.chess?.moves.length === 1 && s.tower !== null && s.dice.length === 1 && s.props.length === 2;
  });
  // Let the cube land on the table and the ball on the floor.
  await waitFor(() => {
    const s = a.getState();
    return Math.abs(s.objects[0]!.y - (0.75 + 0.075)) < 0.01 && s.props[0]!.y < 0.05;
  }, 6000);
  const before = a.getState();
  c.ws.close();
  await a.stop();
  expect(existsSync(sceneFile)).toBe(true);

  const b = startApp({ port: 0, layoutFile, sceneFile });
  try {
    const s = b.getState();
    expect(s.objects.map(({ id, size, color }) => ({ id, size, color }))).toEqual([{ id: before.objects[0]!.id, size: 0.15, color: "#ff8800" }]);
    expect(s.objects[0]!.y).toBeCloseTo(before.objects[0]!.y, 3);
    expect(s.trees).toEqual(before.trees);
    expect(s.trees[0]).toMatchObject({ lights: "twinkle", star: true });
    expect(s.trees[0]!.ornaments.map((o) => o.kind)).toEqual(["ball", "light"]);
    expect(s.props.map((p) => [p.id, p.name, p.kind])).toEqual(before.props.map((p) => [p.id, p.name, p.kind]));
    expect(s.dice.map((d) => [d.id, d.name, d.covered, d.dice.length])).toEqual([[before.dice[0]!.id, "Dice 1", true, 3]]);
    expect(s.chess!.moves).toEqual(["h2e2"]);
    expect(s.chess!.turn).toBe("black");
    expect(s.chess!.board).toEqual(before.chess!.board);
    expect(s.tower!.blocks.length).toBe(before.tower!.blocks.length);
    expect(s.tower).toMatchObject({ phase: "idle", active: null, turn: before.tower!.turn, status: "playing" });
    expect(s.placements).toEqual(before.placements);
    expect(s.placements.map((p) => p.kind)).toEqual(["landmark", "cube", "tree", "prop", "prop", "dice", "chess", "tower"]);
    const page = await (await fetch(`http://localhost:${b.server.port}/`)).text();
    expect(page).toContain("Cubes: 1\n");
    expect(page).toContain("Tree 1: at (0.80, 0.00, 3.20) on the floor");
    // The restored bodies stay where they were: the cube on the table, the ball on the floor, the tower standing.
    await Bun.sleep(1200);
    const t = b.getState();
    expect(t.objects[0]!.y).toBeCloseTo(0.825, 2);
    expect(t.props[0]!.y).toBeLessThan(0.05);
    expect(t.props[0]!.y).toBeGreaterThan(0.02);
    expect(t.tower!.status).toBe("playing");
    const top = Math.max(...t.tower!.blocks.map((k) => k.y));
    expect(top).toBeCloseTo(Math.max(...before.tower!.blocks.map((k) => k.y)), 2);
    // Undo still works on what came back, newest first.
    const u = connect(`ws://localhost:${b.server.port}/ws`);
    await u.opened;
    u.send({ type: "placement.undo" });
    await waitFor(() => b.getState().tower === null);
    u.ws.close();
  } finally {
    await b.stop();
  }
});

test("writes wait for things to come to rest and are not made on every physics step", async () => {
  const sceneFile = join(dir, "rest", "room-scene.json");
  const a = startApp({ port: 0, sceneFile });
  const c = connect(`ws://localhost:${a.server.port}/ws`);
  await c.opened;
  try {
    c.send({ type: "object.add", x: 1, y: 2, z: 1 });
    await waitFor(() => a.getState().objects.length === 1);
    expect(existsSync(sceneFile)).toBe(false);
    // Written once the cube has landed and gone to sleep.
    await waitFor(() => existsSync(sceneFile), 8000);
    const saved = loadScene(sceneFile)!;
    expect(saved.objects[0]!.y).toBeCloseTo(0.1, 2);
    expect(SCENE_SAVE_DELAY_MS).toBeGreaterThanOrEqual(500);
  } finally {
    c.ws.close();
    await a.stop();
  }
});

test("one corrupt item is dropped and the rest load; placements whose thing is gone are dropped too", () => {
  let s = reduce(createInitialState(), TABLE);
  s = applyMessage(s, { type: "object.add", x: 1, y: 0.1, z: 1 }).state;
  s = applyMessage(s, { type: "object.add", x: 3, y: 0.1, z: 1 }).state;
  s = applyMessage(s, { type: "tree.place", x: 1, y: 0, z: 3 }).state;
  const tree = s.trees[0]!.id;
  s = applyMessage(s, { type: "tree.ornament.add", tree, angle: 1, t: 0.4, kind: "ball", color: "gold" }).state;
  s = applyMessage(s, { type: "tree.ornament.add", tree, angle: 2, t: 0.5, kind: "ball", color: "red" }).state;
  const json = JSON.parse(JSON.stringify({ version: SCENE_VERSION, ...sceneOf(s) }));
  json.objects[1].color = "orange"; // not a hex colour
  json.trees[0].ornaments[0].color = "purple"; // not a ball colour: that ball goes, the tree stays
  json.props = [{ id: "x" }, "junk"];
  json.chess = { board: { x: 1, y: 0, z: 1, yaw: 0, cell: 0.045 }, moves: ["h2e2", "zzzz"] }; // an illegal move
  json.tower = { base: { x: 1 } };
  json.placements.push({ kind: "cube", id: "nope" }, { kind: "sofa" }, 7);
  const file = join(dir, "corrupt.json");
  writeFileSync(file, JSON.stringify(json));
  const loaded = loadScene(file)!;
  expect(loaded.objects.map((o) => o.id)).toEqual([s.objects[0]!.id]);
  expect(loaded.trees[0]!.ornaments.map((o) => o.color)).toEqual(["red"]);
  expect(loaded.props).toEqual([]);
  expect(loaded.chess).toBeNull();
  expect(loaded.tower).toBeNull();
  const a = startApp({ port: 0, sceneFile: file });
  try {
    // The table's record (a landmark, from the layout file) and the missing cube are gone; the rest is kept in order.
    expect(a.getState().placements).toEqual([
      { kind: "cube", id: s.objects[0]!.id },
      { kind: "tree", id: tree },
    ]);
  } finally {
    a.stop();
  }
});

test("an older file without scene fields, a missing file, junk and another version load as an empty room", () => {
  expect(parseScene({ version: SCENE_VERSION })).toEqual(EMPTY_SCENE);
  expect(parseScene({ version: 99, objects: [] })).toBeNull();
  expect(parseScene([])).toBeNull();
  expect(loadScene(join(dir, "missing.json"))).toBeNull();
  const junk = join(dir, "junk.json");
  writeFileSync(junk, "{not json");
  expect(loadScene(junk)).toBeNull();
  const a = startApp({ port: 0, sceneFile: junk });
  try {
    expect(a.getState().objects).toEqual([]);
    expect(a.getState().trees).toEqual([]);
  } finally {
    a.stop();
  }
});

test("a tower saved while a block is moving is saved as its last settled state", () => {
  let s = applyMessage(createInitialState(), { type: "tower.start", x: 1, y: 0, z: 1 }).state;
  const settled = s.tower!;
  // A block sliding out (the simulation moves it; its pose is mid-way).
  const moving: TowerState = {
    ...settled,
    phase: "moving",
    active: "tb-3-1",
    blocks: settled.blocks.map((b) => (b.id === "tb-3-1" ? { ...b, x: b.x + 0.05 } : b)),
  };
  s = { ...s, tower: moving };
  const saved = sceneOf(s, settled);
  expect(saved.tower).toEqual({ ...settled, phase: "idle", active: null });
  // Without a settled state to fall back on the tower is not saved; a held phase in a file loads as idle.
  expect(sceneOf(s, null).tower).toBeNull();
  const held = parseScene(JSON.parse(JSON.stringify({ version: SCENE_VERSION, tower: { ...moving, phase: "held" } })))!;
  expect(held.tower).toMatchObject({ phase: "idle", active: null });
  expect(held.tower!.blocks).toEqual(moving.blocks);
});

test("a held ball and a held dice set are saved free, where they were, with no scripted action", () => {
  let s = createInitialState();
  s = applyMessage(s, { type: "prop.add", kind: "ball", x: 1, y: 1, z: 1 }).state;
  s = applyMessage(s, { type: "dice.place", x: 2, y: 0, z: 2 }).state;
  s = {
    ...s,
    props: s.props.map((p) => ({ ...p, y: 1.3, held: "right" as const })),
    dice: s.dice.map((d) => ({ ...d, held: "left" as const, action: "drop" as const, shaking: true, cup: { ...d.cup, held: "left" as const } })),
  };
  const saved = JSON.parse(JSON.stringify(sceneOf(s)));
  expect(saved.props[0].held).toBeUndefined();
  expect(saved.props[0].y).toBe(1.3);
  expect(saved.dice[0]).toMatchObject({ action: null, shaking: false, covered: true });
  expect(saved.dice[0].held).toBeUndefined();
  expect(saved.dice[0].cup.held).toBeUndefined();
  // A file that still says held (written by hand) loads free too.
  const loaded = parseScene({ version: SCENE_VERSION, props: [{ ...s.props[0], held: "right" }] })!;
  expect(loaded.props[0]!.held).toBeUndefined();
  // Uncovered dice keep their poses and values; covered ones never have any.
  const open = { ...s.dice[0]!, covered: false, dice: s.dice[0]!.dice.map((d, i) => ({ ...d, x: 2 + i * 0.02, y: 0.02, z: 2, q: { x: 0, y: 0, z: 0, w: 1 }, value: 1 })) };
  const o = parseScene(JSON.parse(JSON.stringify({ version: SCENE_VERSION, dice: [open] })))!.dice[0]!;
  expect(o.dice.every((d) => d.value === 1 && d.x !== undefined)).toBe(true);
  expect(o.total).toBe(o.dice.length);
  const c = parseScene(JSON.parse(JSON.stringify({ version: SCENE_VERSION, dice: [{ ...open, covered: true }] })))!.dice[0]!;
  expect(c.dice.every((d) => d.value === undefined && d.x === undefined)).toBe(true);
  expect(c.total).toBeUndefined();
});

test("a scene is refitted into the room it is loaded into", () => {
  // Saved in a bigger room: a tree and a cube beyond the right wall of the default 4 m room.
  let big = reduce(createInitialState(), { type: "room.set", width: 6, height: 2.5, depth: 4 });
  big = applyMessage(big, { type: "tree.place", x: 5.5, y: 0, z: 2 }).state;
  big = applyMessage(big, { type: "object.add", x: 5.8, y: 0.1, z: 1 }).state;
  big = applyMessage(big, { type: "tower.start", x: 5.5, y: 0, z: 1 }).state;
  const file = join(dir, "bigger.json");
  writeFileSync(file, JSON.stringify({ version: SCENE_VERSION, ...sceneOf(big) }));
  const a = startApp({ port: 0, sceneFile: file });
  try {
    const s = a.getState();
    expect(s.trees[0]!.base.x).toBeLessThanOrEqual(4 - 0.36 * s.trees[0]!.height + 1e-9);
    expect(s.objects[0]!.x).toBeLessThanOrEqual(4);
    // A tower whose plate is outside the room is not brought back, nor its record.
    expect(s.tower).toBeNull();
    expect(s.placements.map((p) => p.kind)).toEqual(["tree", "cube"]);
  } finally {
    a.stop();
  }
  // applyScene itself keeps names unique.
  const t = big.trees[0]!;
  const twice = applyScene(createInitialState(), { ...EMPTY_SCENE, trees: [t, { ...t, id: "tree-other" }] });
  expect(twice.trees.map((x) => x.name)).toEqual(["Tree 1", "Tree 2"]);
  expect(readFileSync(file, "utf8").length).toBeGreaterThan(10);
});
