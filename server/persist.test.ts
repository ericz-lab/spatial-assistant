import { afterAll, beforeAll, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { RoomState, ServerMessage } from "../shared/protocol";
import { LAYOUT_SAVE_DEBOUNCE_MS, startApp } from "./app";
import { applyLayout, loadLayout, saveLayout, type SavedLayout } from "./persist";
import { createInitialState } from "./state";

let dir: string;

beforeAll(() => {
  dir = mkdtempSync(join(tmpdir(), "room-layout-"));
});

afterAll(() => {
  rmSync(dir, { recursive: true, force: true });
});

const layout: SavedLayout = {
  room: { width: 3.2, height: 2.4, depth: 5.1 },
  layerCount: 20,
  landmarks: [
    { id: "lm-a", name: "Table 1", x: 1, y: 0.4, z: 2, w: 1.2, h: 0.75, d: 0.8, kind: "table" },
    { id: "lm-b", name: "Door", x: 3.2, y: 1, z: 4, w: 0, h: 2, d: 0.9 },
  ],
  decor: [
    {
      id: "decor-a", name: "Frame 1", kind: "frame", wall: "back", u: 1.2, y: 1.5, w: 0.5, h: 0.44 / 1.5 + 0.06, d: 0.025,
      size: "medium", style: "gold", mat: false, image: "0123456789abcdef01234567", aspect: 1.5,
    },
    { id: "decor-b", name: "Wreath 1", kind: "wreath", wall: "left", u: 2.5, y: 1.6, w: 0.45, h: 0.45, d: 0.1, size: "medium" },
  ],
};

test("save then load gives the same layout", () => {
  const path = join(dir, "nested", "layout.json");
  saveLayout(path, layout);
  expect(loadLayout(path)).toEqual(layout);
  // No temp file is left behind.
  expect(readdirSync(join(dir, "nested"))).toEqual(["layout.json"]);
});

test("landmarks without kind (older files) load as before; an unknown kind is dropped", () => {
  const path = join(dir, "kinds.json");
  const lm = { id: "lm-c", name: "Seat 1", x: 1, y: 0.2, z: 1, w: 0.4, h: 0.4, d: 0.4 };
  writeFileSync(path, JSON.stringify({ version: 1, room: layout.room, layerCount: 8, landmarks: [lm, { ...lm, id: "lm-d", kind: "sofa" }] }));
  const loaded = loadLayout(path)!;
  expect(loaded.landmarks).toEqual([lm, { ...lm, id: "lm-d" }]);
});

test("a file saved with the old built-in Island and Lightswitch keeps them; a fresh server starts with none", async () => {
  const path = join(dir, "old-demo.json");
  const old = [
    { id: "lm-island", name: "Island", x: 1.6, y: 0.45, z: 2.5625, w: 1.2, h: 0.9, d: 0.8 },
    { id: "lm-lightswitch", name: "Lightswitch", x: 3.7, y: 1.2, z: 1.3125, w: 0.1, h: 0.12, d: 0 },
  ];
  writeFileSync(path, JSON.stringify({ version: 1, room: { width: 4, height: 2.5, depth: 4 }, layerCount: 32, landmarks: old }));
  expect(loadLayout(path)!.landmarks).toEqual(old);
  const a = startApp({ port: 0, layoutFile: path });
  const b = startApp({ port: 0 });
  try {
    expect(a.getState().landmarks).toEqual(old);
    expect(b.getState().landmarks).toEqual([]);
  } finally {
    await a.stop();
    await b.stop();
  }
});

test("files without decor (older ones) load with none; bad decor entries are dropped one by one and refitted", () => {
  const path = join(dir, "decor.json");
  writeFileSync(path, JSON.stringify({ version: 1, room: layout.room, layerCount: 8, landmarks: layout.landmarks }));
  expect(loadLayout(path)?.decor).toEqual([]);
  const good = layout.decor[1]!;
  writeFileSync(
    path,
    JSON.stringify({
      version: 1, room: layout.room, layerCount: 8, landmarks: [],
      decor: [good, { ...good, kind: "vase" }, { ...good, name: "dup" }, { ...good, id: "decor-c", wall: "right", u: 99, w: 7 }, "junk"],
    }),
  );
  const loaded = loadLayout(path)!;
  expect(loaded.landmarks).toEqual([]);
  expect(loaded.decor.map((d) => d.id)).toEqual(["decor-b", "decor-c"]);
  expect(loaded.decor[1]).toMatchObject({ wall: "right", u: 5.1 - 0.225, w: 0.45 });
  // Not an array: no decor, the rest of the layout still loads.
  writeFileSync(path, JSON.stringify({ version: 1, room: layout.room, layerCount: 8, landmarks: [], decor: "x" }));
  expect(loadLayout(path)?.decor).toEqual([]);
});

test("missing, garbage or wrongly shaped files load as null", () => {
  expect(loadLayout(join(dir, "nope.json"))).toBeNull();
  const write = (name: string, body: string) => {
    const p = join(dir, name);
    writeFileSync(p, body);
    return p;
  };
  expect(loadLayout(write("garbage.json", "{not json"))).toBeNull();
  const good = { version: 1, ...layout };
  const bad = (name: string, v: unknown) => expect(loadLayout(write(name, JSON.stringify(v)))).toBeNull();
  bad("array.json", [good]);
  bad("noversion.json", { ...layout });
  bad("version2.json", { ...good, version: 2 });
  bad("negative.json", { ...good, room: { ...layout.room, width: -1 } });
  bad("zero.json", { ...good, room: { ...layout.room, depth: 0 } });
  bad("noroom.json", { ...good, room: undefined });
  bad("nolayers.json", { ...good, layerCount: "20" });
  bad("nolandmarks.json", { ...good, landmarks: undefined });
  bad("lmnoname.json", { ...good, landmarks: [{ ...layout.landmarks[0], name: "" }] });
  bad("lmnoid.json", { ...good, landmarks: [{ ...layout.landmarks[0], id: 3 }] });
  bad("lmneg.json", { ...good, landmarks: [{ ...layout.landmarks[0], h: -0.1 }] });
  bad("lmmissing.json", { ...good, landmarks: [{ id: "x", name: "X", x: 1, y: 1, z: 1, w: 1, h: 1 }] });
  // NaN is not valid JSON; JSON.stringify writes it as null.
  bad("nan.json", { ...good, room: { ...layout.room, height: NaN } });
  expect(loadLayout(write("nan-literal.json", '{"version":1,"room":{"width":NaN}}'))).toBeNull();
});

test("loaded values go through the same clamps as room.set and layers.set", () => {
  const p = join(dir, "clamp.json");
  writeFileSync(p, JSON.stringify({ version: 1, room: { width: 0.1, height: 80, depth: 4 }, layerCount: 200, landmarks: [] }));
  expect(loadLayout(p)).toEqual({ room: { width: 0.5, height: 50, depth: 4 }, layerCount: 64, landmarks: [], decor: [] });
});

test("applyLayout replaces room, layers and landmarks and puts the cursor in the new room", () => {
  const s = applyLayout(createInitialState(), layout);
  expect(s.room).toEqual(layout.room);
  expect(s.layerCount).toBe(20);
  expect(s.landmarks).toEqual(layout.landmarks);
  expect(s.cursor.x).toBeCloseTo(1.6);
  expect(s.cursor.y).toBeCloseTo(1.2);
  expect(s.cursor.z).toBeGreaterThan(0);
  expect(s.cursor.z).toBeLessThan(layout.room.depth);
});

function connect(url: string) {
  const ws = new WebSocket(`${url}?role=console`);
  const states: RoomState[] = [];
  ws.onmessage = (ev) => {
    const msg = JSON.parse(String(ev.data)) as ServerMessage;
    if (msg.type === "state") states.push(msg.state);
  };
  const opened = new Promise<void>((resolve, reject) => {
    ws.onopen = () => resolve();
    ws.onerror = () => reject(new Error("ws error"));
  });
  return { ws, states, opened };
}

async function waitFor(pred: () => boolean, ms = 2000) {
  const end = performance.now() + ms;
  while (!pred()) {
    if (performance.now() > end) throw new Error("timed out");
    await Bun.sleep(10);
  }
}

test("the layout survives a server restart; without a scene file cubes and chess do not", async () => {
  const file = join(dir, "server", "room-layout.json");
  const a = startApp({ port: 0, layoutFile: file });
  const c = connect(`ws://localhost:${a.server.port}/ws`);
  await c.opened;
  c.ws.send(JSON.stringify({ type: "room.set", width: 3, height: 2.5, depth: 6 }));
  c.ws.send(JSON.stringify({ type: "landmark.add", name: "Sofa", x: 1, y: 0.4, z: 3, w: 2, h: 0.8, d: 0.9 }));
  c.ws.send(JSON.stringify({ type: "object.add", x: 1, y: 1, z: 1 }));
  c.ws.send(JSON.stringify({ type: "chess.start", x: 1.5, y: 0.8, z: 2 }));
  c.ws.send(JSON.stringify({ type: "decor.add", kind: "clock", x: 1.5, y: 1.8, z: 5.9 }));
  c.ws.send(JSON.stringify({ type: "decor.add", kind: "bunting", x: 0.1, y: 2.1, z: 3, size: "large" }));
  await waitFor(() => a.getState().landmarks.some((l) => l.name === "Sofa") && a.getState().chess !== null && a.getState().decor.length === 2);
  const before = a.getState();
  // Debounced: nothing written yet right after the burst.
  expect(existsSync(file)).toBe(false);
  c.ws.close();
  await a.stop(); // flushes the pending write

  const b = startApp({ port: 0, layoutFile: file });
  try {
    const s = b.getState();
    expect(s.room).toEqual({ width: 3, height: 2.5, depth: 6 });
    expect(s.landmarks).toEqual(before.landmarks);
    expect(s.landmarks.find((l) => l.name === "Sofa")).toBeDefined();
    expect(s.decor).toEqual(before.decor);
    expect(s.decor.map((d) => `${d.name} ${d.wall}`)).toEqual(["Clock 1 back", "Bunting 1 left"]);
    expect(s.objects).toEqual([]);
    expect(s.chess).toBeNull();
    expect(s.placements).toEqual([]);
  } finally {
    await b.stop();
  }
});

test("a debounced write lands on its own while the server keeps running", async () => {
  const file = join(dir, "debounce", "room-layout.json");
  const a = startApp({ port: 0, layoutFile: file });
  try {
    const c = connect(`ws://localhost:${a.server.port}/ws`);
    await c.opened;
    c.ws.send(JSON.stringify({ type: "layers.set", count: 12 }));
    await waitFor(() => a.getState().layerCount === 12);
    await waitFor(() => existsSync(file), LAYOUT_SAVE_DEBOUNCE_MS + 1000);
    expect(loadLayout(file)?.layerCount).toBe(12);
    c.ws.close();
  } finally {
    await a.stop();
  }
});

test("a landmark.update is saved with the layout (its undo record is not)", async () => {
  const file = join(dir, "update", "room-layout.json");
  const a = startApp({ port: 0, layoutFile: file });
  const c = connect(`ws://localhost:${a.server.port}/ws`);
  await c.opened;
  c.ws.send(JSON.stringify({ type: "landmark.add", name: "Island", x: 1.6, y: 0.45, z: 2.5, w: 1.2, h: 0.9, d: 0.8 }));
  await waitFor(() => a.getState().landmarks.length === 1);
  const island = a.getState().landmarks[0]!;
  c.ws.send(JSON.stringify({ type: "landmark.update", id: island.id, x: 1.4, w: 1.1, h: 0.85, y: 0.425 }));
  await waitFor(() => a.getState().landmarks[0]!.w === 1.1);
  c.ws.close();
  await a.stop();
  const b = startApp({ port: 0, layoutFile: file });
  try {
    expect(b.getState().landmarks).toEqual([{ ...island, x: 1.4, w: 1.1, h: 0.85, y: 0.425 }]);
    expect(b.getState().placements).toEqual([]);
  } finally {
    await b.stop();
  }
});

test("an app without layoutFile writes nothing", async () => {
  const sub = mkdtempSync(join(dir, "none-"));
  const cwd = process.cwd();
  process.chdir(sub);
  try {
    const a = startApp({ port: 0 });
    const c = connect(`ws://localhost:${a.server.port}/ws`);
    await c.opened;
    c.ws.send(JSON.stringify({ type: "room.set", width: 3, height: 2.5, depth: 6 }));
    await waitFor(() => a.getState().room.depth === 6);
    await Bun.sleep(LAYOUT_SAVE_DEBOUNCE_MS + 100);
    c.ws.close();
    await a.stop();
    expect(readdirSync(sub)).toEqual([]);
  } finally {
    process.chdir(cwd);
  }
});
