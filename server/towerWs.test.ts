import { afterAll, beforeAll, expect, test } from "bun:test";
import type { RoomState, ServerMessage } from "../shared/protocol";
import { startApp, type App } from "./app";

let app: App;
let base: string;

beforeAll(() => {
  app = startApp({ port: 0 });
  base = `ws://localhost:${app.server.port}/ws`;
});

afterAll(async () => {
  await app.stop();
});

function client(role: string) {
  const ws = new WebSocket(`${base}?role=${role}`);
  const states: RoomState[] = [];
  const errors: string[] = [];
  const waiters: Array<{ pred: (s: RoomState) => boolean; resolve: (s: RoomState) => void }> = [];
  ws.onmessage = (ev) => {
    const msg = JSON.parse(String(ev.data)) as ServerMessage;
    if (msg.type === "error") errors.push(msg.reason);
    if (msg.type !== "state") return;
    states.push(msg.state);
    for (const w of [...waiters]) {
      if (w.pred(msg.state)) {
        waiters.splice(waiters.indexOf(w), 1);
        w.resolve(msg.state);
      }
    }
  };
  const until = (pred: (s: RoomState) => boolean, ms = 3000) =>
    new Promise<RoomState>((resolve, reject) => {
      const hit = states.find(pred);
      if (hit) return resolve(hit);
      const t = setTimeout(() => reject(new Error("timed out waiting for state")), ms);
      waiters.push({ pred, resolve: (s) => (clearTimeout(t), resolve(s)) });
    });
  const opened = new Promise<void>((resolve) => (ws.onopen = () => resolve()));
  const send = (m: object) => ws.send(JSON.stringify(m));
  return { ws, states, errors, until, opened, send };
}

const page = async () => (await fetch(`http://localhost:${app.server.port}/`)).text();

test("tower over the socket: errors to the sender, a headset pull, the / line", async () => {
  const con = client("console");
  const hs = client("headset");
  await Promise.all([con.opened, hs.opened]);
  await con.until((s) => s.headset.connected);
  expect(con.states[0]!.tower).toBeNull();
  expect(await page()).toContain("Tower: none");

  con.send({ type: "tower.start", x: 2, y: 0.8, z: 2, levels: 6 });
  await hs.until((s) => s.tower !== null);
  con.send({ type: "tower.pull", id: "tb-1-1" });
  con.send({ type: "tower.grab", id: "tb-1-1" });
  hs.send({ type: "tower.pull", id: "tb-1-1" });
  await con.until((s) => s.tower?.phase === "moving");
  expect(await page()).toContain("Tower: playing, human to move (moving)");
  hs.send({ type: "tower.pull", id: "tb-2-1" });
  const done = await con.until((s) => s.tower?.moves === 1 && s.tower.phase === "idle", 8000);
  expect(done.tower!.turn).toBe("ai");
  expect(done.tower!.lastMove).toMatchObject({ by: "human", id: "tb-1-1", put: "pile" });
  expect(con.errors).toEqual(["Not your turn: it is the human's turn", "Only the headset can grab blocks"]);
  expect(hs.errors).toEqual(["A block is already moving"]);
  expect(await page()).toContain("Tower: playing, ai to move");

  // The human grabs out of turn; then the AI's move, then the human holds a block and the headset goes away.
  hs.send({ type: "tower.grab", id: "tb-2-1" });
  con.send({ type: "tower.pull", id: "tb-2-1" });
  await con.until((s) => s.tower?.moves === 2 && s.tower.phase === "idle", 8000);
  expect(hs.errors).toContain("Not your turn: it is the AI's turn");
  hs.send({ type: "tower.drag", dx: 0, dy: 0, dz: 0.01 }); // nothing held: ignored
  hs.send({ type: "tower.grab", id: "tb-3-1" });
  await con.until((s) => s.tower?.phase === "held");
  hs.ws.close();
  const released = await con.until((s) => !s.headset.connected && s.tower?.phase === "idle");
  expect(released.tower).toMatchObject({ turn: "human", moves: 2, active: null, status: "playing" });

  con.send({ type: "tower.end" });
  await con.until((s) => s.tower === null);
  con.send({ type: "tower.end" });
  const deadline = Date.now() + 2000;
  while (!con.errors.includes("No tower") && Date.now() < deadline) await Bun.sleep(10);
  expect(con.errors).toContain("No tower");
  con.ws.close();
}, 30000);
