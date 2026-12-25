import { afterAll, beforeAll, expect, test } from "bun:test";
import type { RoomState, ServerMessage } from "../shared/protocol";
import { decodeFrame, encodeFrame } from "../shared/browserMirror";
import { startApp, type App } from "./app";
import { POSE_SOURCE_SILENCE_MS } from "./poseSource";

let app: App;
let base: string;

beforeAll(() => {
  app = startApp({ port: 0 });
  base = `ws://localhost:${app.server.port}/ws`;
});

afterAll(async () => {
  await app.stop();
});

/** Connect and collect state snapshots. */
function client(role: string, url = base) {
  const ws = new WebSocket(`${url}?role=${role}`);
  const states: RoomState[] = [];
  const errors: string[] = [];
  const codes: Array<string | undefined> = [];
  /** Binary frames (the headset's browser pictures) and relayed browser input (other JSON types), as received. */
  const frames: Uint8Array[] = [];
  const inputs: Array<Record<string, unknown>> = [];
  const waiters: Array<{ pred: (s: RoomState) => boolean; resolve: (s: RoomState) => void }> = [];
  ws.binaryType = "arraybuffer";
  ws.onmessage = (ev) => {
    if (ev.data instanceof ArrayBuffer) {
      frames.push(new Uint8Array(ev.data));
      return;
    }
    const msg = JSON.parse(String(ev.data)) as ServerMessage;
    if (msg.type !== "state" && msg.type !== "error") inputs.push(msg as Record<string, unknown>);
    if (msg.type === "error") {
      errors.push(msg.reason);
      codes.push(msg.code);
    }
    if (msg.type !== "state") return;
    states.push(msg.state);
    for (const w of [...waiters]) {
      if (w.pred(msg.state)) {
        waiters.splice(waiters.indexOf(w), 1);
        w.resolve(msg.state);
      }
    }
  };
  const until = (pred: (s: RoomState) => boolean, ms = 2000) =>
    new Promise<RoomState>((resolve, reject) => {
      const hit = states.find(pred);
      if (hit) return resolve(hit);
      const t = setTimeout(() => reject(new Error("timed out waiting for state")), ms);
      waiters.push({ pred, resolve: (s) => (clearTimeout(t), resolve(s)) });
    });
  const opened = new Promise<void>((resolve, reject) => {
    ws.onopen = () => resolve();
    ws.onerror = () => reject(new Error("ws error"));
  });
  return { ws, states, errors, codes, frames, inputs, until, opened };
}

test("cursor.set from one client shows up in the other's state", async () => {
  const consoleClient = client("console");
  const headset = client("headset");
  await Promise.all([consoleClient.opened, headset.opened]);

  // Both get a snapshot on connect; the console then sees the headset connect.
  await consoleClient.until((s) => s.headset.connected);
  await headset.until(() => true);

  // Garbage is ignored and does not break the connection.
  consoleClient.ws.send("not json");
  consoleClient.ws.send(JSON.stringify({ type: "cursor.set", x: "bad" }));

  consoleClient.ws.send(JSON.stringify({ type: "cursor.set", x: 1.25, y: 0.75, z: 3 }));
  const s = await headset.until((s) => s.cursor.x === 1.25);
  expect(s.cursor).toEqual({ x: 1.25, y: 0.75, z: 3 });

  // And the other direction: the headset pushes the cursor, the console follows.
  headset.ws.send(JSON.stringify({ type: "cursor.set", x: 0.5, y: 0.5, z: 0.5 }));
  const c = await consoleClient.until((s) => s.cursor.x === 0.5);
  expect(c.cursor).toEqual({ x: 0.5, y: 0.5, z: 0.5 });

  headset.ws.close();
  await consoleClient.until((s) => !s.headset.connected && s.cursor.x === 0.5);
  consoleClient.ws.close();
});

test("bad role is rejected", async () => {
  const res = await fetch(`http://localhost:${app.server.port}/ws?role=nobody`);
  expect(res.status).toBe(400);
});

test("trees: a refusal goes to the sender only; balls hung from the headset reach the console; malformed ones are dropped; the / page lists each tree", async () => {
  const con = client("console");
  const hs = client("headset");
  await Promise.all([con.opened, hs.opened]);
  await con.until((s) => s.headset.connected);
  const send = (c: { ws: WebSocket }, m: object) => c.ws.send(JSON.stringify(m));

  send(hs, { type: "tree.ornament.add", tree: "nope", color: "red", angle: 0, t: 0.5 });
  send(con, { type: "tree.place", x: 2, y: 1, z: 2 });
  const placed = await hs.until((s) => s.trees.length === 1);
  expect(hs.errors).toEqual(["No such tree"]);
  expect(hs.codes).toEqual(["no_tree"]);
  expect(con.errors).toEqual([]);
  const tree = placed.trees[0]!.id;

  send(con, { type: "tree.place", x: 2.3, y: 0, z: 2 }); // overlaps Tree 1
  send(con, { type: "tree.place", x: 0.6, y: 0, z: 3.4 });
  await con.until((s) => s.trees.length === 2);
  expect(con.errors).toEqual(["Too close to Tree 1: trees may not overlap"]);
  expect(con.codes).toEqual(["tree_overlap"]);

  send(hs, { type: "tree.ornament.add", tree, color: "pink", angle: 0, t: 0.5 }); // malformed: ignored
  send(hs, { type: "tree.ornament.add", color: "gold", angle: 1, t: 0.5 }); // no tree: malformed, ignored
  send(hs, { type: "tree.ornament.add", tree, color: "gold", angle: 1, t: 0.5 });
  send(hs, { type: "tree.ornament.add", tree, kind: "light", color: "warm", angle: 1.2, t: 0.5 });
  send(con, { type: "tree.lights", tree, mode: "twinkle" });
  const s = await con.until((s) => s.trees[0]?.lights === "twinkle" && s.trees[0].ornaments.length === 2);
  expect(s.trees[0]!.ornaments[1]).toMatchObject({ kind: "light", color: "warm" });
  expect(s.trees[0]!.ornaments[0]!.color).toBe("gold");
  expect(s.trees[0]!.base.y).toBe(0);
  expect(s.trees[1]!.ornaments).toEqual([]);

  const page = await (await fetch(`http://localhost:${app.server.port}/`)).text();
  expect(page).toContain("Trees: 2\n");
  expect(page).toContain("Tree 1: at (2.00, 0.00, 2.00) on the floor, 1.50 m, 1 ball, 1 light, lights twinkle, star off\n");
  expect(page).toContain("Tree 2: at (0.60, 0.00, 3.40) on the floor, 1.50 m, 0 balls, 0 lights, lights off, star off\n");

  send(con, { type: "tree.remove", tree });
  await hs.until((s) => s.trees.length === 1 && s.trees[0]!.name === "Tree 2");
  expect(hs.errors).toEqual(["No such tree"]);
  send(con, { type: "placement.undo" }); // Tree 2 (the shared app is used by the tests below)
  await hs.until((s) => s.trees.length === 0 && s.placements.length === 0);
  hs.ws.close();
  con.ws.close();
});

test("chess: an illegal move errors to the sender only; a legal console move flips the turn", async () => {
  const con = client("console");
  const hs = client("headset");
  await Promise.all([con.opened, hs.opened]);
  await con.until((s) => s.headset.connected);
  const send = (c: { ws: WebSocket }, m: object) => c.ws.send(JSON.stringify(m));

  send(con, { type: "chess.start", x: 2, y: 0.8, z: 1 });
  await hs.until((s) => s.chess !== null);

  // Black tries to move first: refused.
  send(con, { type: "chess.move", from: { file: 7, rank: 7 }, to: { file: 4, rank: 7 } });
  // Red (headset) opens with h2e2.
  send(hs, { type: "chess.move", from: { file: 7, rank: 2 }, to: { file: 4, rank: 2 } });
  await con.until((s) => s.chess?.turn === "black");
  expect(con.errors).toEqual(["Not your turn: it is Red to move"]);
  expect(con.codes).toEqual(["not_your_turn"]);
  expect(hs.errors).toEqual([]);

  send(con, { type: "chess.move", from: { file: 7, rank: 9 }, to: { file: 6, rank: 7 } });
  const s = await hs.until((s) => s.chess?.turn === "red" && s.chess.moves.length === 2);
  expect(s.chess?.lastMove).toEqual({ from: { file: 7, rank: 9 }, to: { file: 6, rank: 7 } });
  expect(s.cursor.y).toBeCloseTo(0.88);

  send(con, { type: "chess.end" });
  await hs.until((s) => s.chess === null);
  hs.ws.close();
  con.ws.close();
});

test("physics: an added cube falls and the resting pose is broadcast", async () => {
  const con = client("console");
  await con.opened;
  con.ws.send(JSON.stringify({ type: "object.add", x: 1, y: 1.5, z: 1 }));
  const mid = await con.until((s) => s.objects.length === 1 && s.objects[0]!.y < 1.4 && s.objects[0]!.y > 0.2);
  expect(mid.objects[0]!.q).toBeDefined();
  const rest = await con.until((s) => s.objects.length === 1 && Math.abs(s.objects[0]!.y - 0.1) < 0.005, 5000);
  expect(rest.objects[0]!.x).toBeCloseTo(1, 1);
  con.ws.send(JSON.stringify({ type: "objects.clear" }));
  const seen = con.states.length;
  await con.until((s) => con.states.indexOf(s) >= seen && s.objects.length === 0);
  con.ws.close();
});

test("/ answers with a plain-text status and /health with ok", async () => {
  const root = await fetch(`http://localhost:${app.server.port}/`);
  expect(root.headers.get("content-type")).toContain("text/plain");
  expect(await root.text()).toContain("3D-AI state server");
  const health = await fetch(`http://localhost:${app.server.port}/health`);
  expect(await health.json()).toEqual({ ok: true });
});

test("placement.undo removes the newest cube, and errors to the sender when empty", async () => {
  const con = client("console");
  await con.opened;
  await con.until(() => true);
  con.ws.send(JSON.stringify({ type: "placement.undo" }));
  const deadline = Date.now() + 2000;
  while (con.errors.length === 0 && Date.now() < deadline) await Bun.sleep(10);
  expect(con.errors).toEqual(["Nothing to undo"]);
  con.ws.send(JSON.stringify({ type: "object.add", x: 1, y: 0.1, z: 1 }));
  await con.until((s) => s.objects.length === 1 && s.placements.length === 1);
  con.ws.send(JSON.stringify({ type: "placement.undo" }));
  await con.until((s) => s.objects.length === 0 && s.placements.length === 0);
  con.ws.close();
});

test("follow: the cursor follows the reported fingertip until the console moves it", async () => {
  const con = client("console");
  const hs = client("headset");
  await Promise.all([con.opened, hs.opened]);
  await con.until((s) => s.headset.connected);
  const send = (c: { ws: WebSocket }, m: object) => c.ws.send(JSON.stringify(m));
  const pose = (x: number) => ({
    type: "headset.pose",
    head: { pos: { x: 2, y: 1.6, z: 0.3 }, forward: { x: 0, y: 0, z: 1 } },
    hands: {
      left: { indexTip: null, pointing: false, target: null },
      right: { indexTip: { x, y: 1.2, z: 1.5 }, pointing: false, target: null },
    },
  });

  send(con, { type: "follow.set", mode: "hand" });
  await hs.until((s) => s.follow === "hand");
  send(hs, pose(1.3));
  const a = await con.until((s) => s.cursor.x === 1.3);
  expect(a.cursor.y).toBeCloseTo(1.28);
  expect(a.cursor.z).toBe(1.5);
  expect(a.followHand).toBe("right");
  // Later moves are smoothed: the cursor gets there over a few poses.
  for (let i = 0; i < 20; i++) send(hs, pose(1.7));
  await con.until((s) => s.cursor.x === 1.7);

  // The AI clicks the grid: control goes back to it.
  send(con, { type: "cursor.set", x: 0.4, y: 0.4, z: 0.4 });
  const b = await hs.until((s) => s.cursor.x === 0.4);
  expect(b.follow).toBe("off");

  hs.ws.close();
  await con.until((s) => !s.headset.connected);
  con.ws.close();
});

test("two headsets: only the pose source's poses are applied", async () => {
  let clock = 0;
  const app2 = startApp({ port: 0, now: () => clock });
  const url = `ws://localhost:${app2.server.port}/ws`;
  const con = client("console", url);
  const sim = client("headset", url);
  await Promise.all([con.opened, sim.opened]);
  await con.until((s) => s.headset.count === 1);
  const vp = client("headset", url);
  await vp.opened;
  await con.until((s) => s.headset.count === 2 && s.headset.connected);
  const send = (c: { ws: WebSocket }, m: object) => c.ws.send(JSON.stringify(m));
  const none = { indexTip: null, pointing: false, target: null };
  const pose = (x: number, hand: boolean) => ({
    type: "headset.pose",
    head: { pos: { x, y: 1.2, z: 0.1 }, forward: { x: 0, y: 0, z: 1 } },
    hands: { left: none, right: hand ? { indexTip: { x, y: 1, z: 1 }, pointing: false, target: null } : none },
  });

  // The simulator (no hands) speaks first and becomes the source.
  send(sim, pose(2, false));
  await con.until((s) => s.headset.head?.pos.x === 2);
  // The real device shows a hand: it takes over at once.
  send(vp, pose(1.1, true));
  await con.until((s) => s.headset.head?.pos.x === 1.1);
  const page = await (await fetch(`http://localhost:${app2.server.port}/`)).text();
  expect(page).toContain("Headsets connected: 2");
  expect(page).toContain("Pose source: headset 2 of 2 (has hand tracking)");
  // The simulator's poses are now ignored, even without the device's hands in view...
  send(sim, pose(2, false));
  clock = 1000;
  send(vp, pose(1.2, false));
  await con.until((s) => s.headset.head?.pos.x === 1.2);
  send(sim, pose(2.5, false));
  // Other messages from it still count; this one also proves the pose above was handled first.
  send(sim, { type: "cursor.set", x: 0.7, y: 0.7, z: 0.7 });
  await con.until((s) => s.cursor.x === 0.7);
  // ...until the device has been silent for 2 s.
  clock = 1000 + POSE_SOURCE_SILENCE_MS;
  send(sim, pose(2.6, false));
  await con.until((s) => s.headset.head?.pos.x === 2.6);
  expect(con.states.some((s) => s.headset.head?.pos.x === 2.5)).toBe(false);

  // The source closes: its pose is cleared and the other one takes over with its next pose.
  sim.ws.close();
  const cleared = await con.until((s) => s.headset.count === 1);
  expect(cleared.headset.connected).toBe(true);
  expect(cleared.headset.head).toBeNull();
  send(vp, pose(1.3, false));
  await con.until((s) => s.headset.head?.pos.x === 1.3);

  vp.ws.close();
  await con.until((s) => s.headset.count === 0 && !s.headset.connected);
  con.ws.close();
  await app2.stop();
});

test("the bubble clears itself, and saying something again restarts the countdown", async () => {
  const bubbleMs = 300;
  const own = startApp({ port: 0, bubbleMs });
  try {
    const url = `ws://localhost:${own.server.port}/ws`;
    const con = client("console", url);
    const hs = client("headset", url);
    await Promise.all([con.opened, hs.opened]);
    const say = (text: string) => con.ws.send(JSON.stringify({ type: "bubble.set", text }));

    say("Hi!");
    await hs.until((s) => s.bubble === "Hi!");
    await Bun.sleep(bubbleMs / 2);
    const again = performance.now();
    say("Hi!"); // the same text: no state change, but the countdown restarts
    hs.states.length = 0;
    await hs.until((s) => s.bubble === "");
    expect(performance.now() - again).toBeGreaterThanOrEqual(bubbleMs - 10);
    expect(own.getState().bubble).toBe("");
    con.ws.close();
    hs.ws.close();
  } finally {
    await own.stop();
  }
});

/** Waits up to `ms` for `pred`. */
async function eventually(pred: () => boolean, ms = 2000) {
  for (let t = 0; t < ms && !pred(); t += 10) await Bun.sleep(10);
  expect(pred()).toBe(true);
}

test("browser: navigations from either side, refusals go to the sender, location only counts from the headset for the current seq", async () => {
  const con = client("console");
  const hs = client("headset");
  await Promise.all([con.opened, hs.opened]);
  await con.until((s) => s.headset.connected && s.consoles >= 1);
  const send = (c: { ws: WebSocket }, m: object) => c.ws.send(JSON.stringify(m));

  send(hs, { type: "browser.navigate", url: "https://example.com/" });
  await eventually(() => hs.codes.length > 0);
  send(con, { type: "browser.open" });
  await hs.until((s) => s.browser !== null);
  expect(hs.codes).toEqual(["no_browser"]);

  send(hs, { type: "browser.navigate", url: "file:///etc/hosts" });
  send(con, { type: "browser.navigate", url: "https://example.com/a" });
  const s = await hs.until((s) => s.browser?.url === "https://example.com/a");
  expect(s.browser!.seq).toBe(2);
  expect(hs.codes).toEqual(["no_browser", "bad_url"]);
  expect(con.errors).toEqual([]);

  send(con, { type: "browser.location", title: "From console", url: "https://example.com/a", seq: 2 });
  send(hs, { type: "browser.location", title: "Stale", url: "https://example.com/old", seq: 1 });
  send(hs, { type: "browser.location", title: "Example", url: "https://example.com/b", seq: 2 });
  const t = await con.until((s) => s.browser?.title === "Example");
  expect(t.browser).toMatchObject({ url: "https://example.com/b", seq: 2 });
  expect(con.states.some((s) => s.browser?.title === "From console" || s.browser?.title === "Stale")).toBe(false);

  const page = await (await fetch(`http://localhost:${app.server.port}/`)).text();
  expect(page).toContain("Browser: Example — https://example.com/b (panel 1.00 x 0.65 m, seq 2)");

  send(con, { type: "browser.close" });
  await hs.until((s) => s.browser === null);
  hs.ws.close();
  con.ws.close();
});

test("browser mirror: frames go headset -> consoles (latest kept for late consoles, dropped on close), input goes console -> headsets", async () => {
  const own = startApp({ port: 0 });
  const url = `ws://localhost:${own.server.port}/ws`;
  try {
    const con = client("console", url);
    const hs = client("headset", url);
    await Promise.all([con.opened, hs.opened]);
    await hs.until((s) => s.consoles === 1 && s.headset.connected);
    const send = (c: { ws: WebSocket }, m: object) => c.ws.send(JSON.stringify(m));
    const jpeg = new Uint8Array([0xff, 0xd8, 1, 2, 3, 0xff, 0xd9]);
    const frame = (seq: number) => encodeFrame({ seq, w: 1280, h: 720 }, jpeg);

    // No browser: frames are dropped, input is refused.
    hs.ws.send(frame(1));
    send(con, { type: "browser.click", u: 0.5, v: 0.5 });
    await eventually(() => con.errors.length === 1);
    expect(con.codes).toEqual(["no_browser"]);
    expect(con.frames).toHaveLength(0);

    send(con, { type: "browser.open" });
    await hs.until((s) => s.browser !== null);
    hs.ws.send(frame(1));
    hs.ws.send(new Uint8Array([1, 2, 3])); // malformed: dropped
    con.ws.send(frame(1)); // only the headset's pictures count
    await eventually(() => con.frames.length === 1);
    expect(decodeFrame(con.frames[0]!)?.header).toEqual({ seq: 1, w: 1280, h: 720 });
    expect(hs.frames).toHaveLength(0);

    // A console that connects later gets the latest picture right after the state.
    const late = client("console", url);
    await late.opened;
    await eventually(() => late.frames.length === 1);
    await hs.until((s) => s.consoles === 2);

    // Input: relayed to the headset only, malformed and headset-sent input dropped, extra fields removed.
    send(con, { type: "browser.click", u: 0.25, v: 0.75, extra: "x" });
    send(con, { type: "browser.click", u: 2, v: 0.5 });
    send(con, { type: "browser.wheel", u: 0.5, v: 0.5, dx: 0, dy: 99 });
    send(con, { type: "browser.type", text: "hello" });
    send(con, { type: "browser.key", key: "return" });
    send(con, { type: "browser.key", key: "f13" });
    send(con, { type: "browser.history", action: "back" });
    send(hs, { type: "browser.type", text: "from headset" });
    await eventually(() => hs.inputs.length === 5);
    await Bun.sleep(50);
    expect(hs.inputs).toEqual([
      { type: "browser.click", u: 0.25, v: 0.75 },
      { type: "browser.wheel", u: 0.5, v: 0.5, dx: 0, dy: 5 },
      { type: "browser.type", text: "hello" },
      { type: "browser.key", key: "return" },
      { type: "browser.history", action: "back" },
    ]);
    expect(con.inputs).toEqual([]);
    // Input is never part of the state.
    expect(JSON.stringify(own.getState())).not.toContain("hello");

    // Closing the browser drops the picture: a console connecting now gets none.
    send(con, { type: "browser.close" });
    await con.until((s) => s.browser === null);
    const after = client("console", url);
    await after.opened;
    await after.until(() => true);
    await Bun.sleep(50);
    expect(after.frames).toHaveLength(0);

    // Without a headset, input is refused with a reason the console shows.
    send(con, { type: "browser.open" });
    await con.until((s) => s.browser !== null);
    hs.ws.close();
    await con.until((s) => !s.headset.connected);
    send(con, { type: "browser.type", text: "x" });
    await eventually(() => con.errors.length === 2);
    expect(con.errors[1]).toBe("Headset not connected");
    for (const c of [con, late, after]) c.ws.close();
    await con.until(() => true);
  } finally {
    await own.stop();
  }
});
