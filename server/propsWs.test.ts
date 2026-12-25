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
  const until = (pred: (s: RoomState) => boolean, ms = 4000) =>
    new Promise<RoomState>((resolve, reject) => {
      const hit = states.findLast(pred);
      if (hit) return resolve(hit);
      const t = setTimeout(() => reject(new Error("timed out waiting for state")), ms);
      waiters.push({ pred, resolve: (s) => (clearTimeout(t), resolve(s)) });
    });
  const opened = new Promise<void>((resolve) => (ws.onopen = () => resolve()));
  const send = (m: object) => ws.send(JSON.stringify(m));
  return { ws, states, errors, until, opened, send };
}

const page = async () => (await fetch(`http://localhost:${app.server.port}/`)).text();
const untracked = { indexTip: null, palm: null, pointing: false, target: null };

test("props and dice over the socket: a ball falls, a toss reaches the user, grabs are headset only, dice values show once lifted", async () => {
  const con = client("console");
  const hs = client("headset");
  await Promise.all([con.opened, hs.opened]);
  await con.until((s) => s.headset.connected);
  expect(con.states[0]!.props).toEqual([]);
  expect(con.states[0]!.dice).toEqual([]);
  expect(await page()).toContain("Props: none\nDice: none\n");

  con.send({ type: "prop.add", kind: "ball", x: 3.5, y: 1.5, z: 3.5 });
  const landed = await con.until((s) => s.props.length === 1 && Math.abs(s.props[0]!.y - 0.11) < 0.005 && s.props[0]!.x === 3.5);
  const id = landed.props[0]!.id;
  con.send({ type: "prop.toss", id });
  con.send({ type: "prop.grab", id, hand: "right" });
  await Bun.sleep(100);
  expect(con.errors).toEqual(["No headset pose to toss it to", "Only the headset can grab props"]);

  hs.send({ type: "headset.pose", head: { pos: { x: 1, y: 1.6, z: 1 }, forward: { x: 0, y: 0, z: 1 } }, hands: { left: untracked, right: untracked } });
  await con.until((s) => s.headset.head !== null);
  con.send({ type: "prop.toss", id });
  const arrived = await con.until((s) => s.props.length === 1 && Math.hypot(s.props[0]!.x - 1, s.props[0]!.y - 1.25, s.props[0]!.z - 1.45) < 0.2, 4000);
  expect(arrived.props[0]!.held).toBeUndefined();
  hs.send({ type: "prop.grab", id, hand: "right" });
  await Bun.sleep(100);
  expect(hs.errors).toEqual(["The right hand is not tracked"]);

  con.send({ type: "dice.place", x: 2, y: 0, z: 2, count: 3 });
  const placed = await con.until((s) => s.dice.length === 1);
  const set = placed.dice[0]!.id;
  expect(placed.dice[0]!.dice).toEqual([{ id: `${set}.d1` }, { id: `${set}.d2` }, { id: `${set}.d3` }]);
  expect(await page()).toContain("Dice 1: covered, 3 dice");
  con.send({ type: "dice.lift", set });
  const open = await con.until((s) => s.dice.length === 1 && s.dice[0]!.action === null && s.dice[0]!.total !== undefined, 5000);
  expect(open.dice[0]!.covered).toBe(false);
  const values = open.dice[0]!.dice.map((d) => d.value!);
  expect(await page()).toContain(`Dice 1: open, ${values.join(" + ")} = ${open.dice[0]!.total}`);
  expect(await page()).toContain("Props: 1 ball (soccer)");

  con.send({ type: "placement.undo" });
  await con.until((s) => s.dice.length === 0);
  con.send({ type: "placement.undo" });
  await con.until((s) => s.props.length === 0);
  con.ws.close();
  hs.ws.close();
});
