import { describe, expect, test } from "bun:test";
import { CURSOR_MIN_Y, CURSOR_SURFACE_CLEARANCE, layerCenterZ, zToLayer } from "../shared/coords";
import { parseClientMessage, type ClientMessage, type RoomState } from "../shared/protocol";
import { CHESS_CURSOR_HEIGHT, applyMessage, createInitialState, reduce, setConsoleCount, setHeadsetCount } from "./state";
import { BOARD_THICKNESS, squareToRoom } from "../shared/chessboard";
import { basePlateSize } from "../shared/tower";

let n = 0;
const ids = (p: string) => `${p}${++n}`;

/** The initial state with two hand-marked landmarks (a block and a flat marker) for tests that need some. */
function withLandmarks(): RoomState {
  const s = createInitialState();
  return {
    ...s,
    landmarks: [
      { id: "lm-island", name: "Island", x: 1.6, y: 0.45, z: layerCenterZ(21, s.room, s.layerCount), w: 1.2, h: 0.9, d: 0.8 },
      { id: "lm-lightswitch", name: "Lightswitch", x: 3.7, y: 1.2, z: layerCenterZ(11, s.room, s.layerCount), w: 0.1, h: 0.12, d: 0 },
    ],
  };
}

describe("initial state", () => {
  test("default room, 32 layers, no landmarks and nothing placed", () => {
    const s = createInitialState();
    expect(s.room).toEqual({ width: 4, height: 2.5, depth: 4 });
    expect(s.layerCount).toBe(32);
    expect(s.landmarks).toEqual([]);
    expect(s.placements).toEqual([]);
    expect(s.headset.connected).toBe(false);
    const t = withLandmarks();
    expect(zToLayer(t.landmarks[0]!.z, t.room, t.layerCount)).toBe(21);
    expect(zToLayer(t.landmarks[1]!.z, t.room, t.layerCount)).toBe(11);
  });
});

describe("reduce", () => {
  test("cursor.set clamps into the room and keeps the cursor off the floor", () => {
    const s = reduce(createInitialState(), { type: "cursor.set", x: 9, y: -1, z: 2 });
    expect(s.cursor).toEqual({ x: 4, y: CURSOR_MIN_Y, z: 2 });
  });

  test("cursor.set into or under a table comes out on its top; outside the footprint it stays", () => {
    const table = { id: "t", name: "Desk", kind: "table" as const, x: 1, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6 };
    const s0 = { ...createInitialState(), landmarks: [table] };
    const top = 0.75 + CURSOR_SURFACE_CLEARANCE;
    expect(reduce(s0, { type: "cursor.set", x: 1.2, y: 0.4, z: 2.1 }).cursor).toEqual({ x: 1.2, y: top, z: 2.1 });
    expect(reduce(s0, { type: "cursor.set", x: 1.2, y: 0, z: 2.1 }).cursor.y).toBeCloseTo(top);
    expect(reduce(s0, { type: "cursor.set", x: 1.2, y: 1.5, z: 2.1 }).cursor.y).toBe(1.5); // already above
    expect(reduce(s0, { type: "cursor.set", x: 2, y: 0.4, z: 2.1 }).cursor).toEqual({ x: 2, y: 0.4, z: 2.1 });
    // An auto-named scan landmark without kind (older saved layout) counts too.
    const s1 = { ...createInitialState(), landmarks: [{ ...table, kind: undefined, name: "Table 1" }] };
    expect(reduce(s1, { type: "cursor.set", x: 1, y: 0.2, z: 2 }).cursor.y).toBeCloseTo(top);
    // A hand-marked island is not a surface.
    expect(reduce(createInitialState(), { type: "cursor.set", x: 1.6, y: 0.3, z: 2.6 }).cursor.y).toBe(0.3);
  });

  test("landmark.add keeps a valid kind", () => {
    const m = parseClientMessage({ type: "landmark.add", name: "Table 1", x: 1, y: 0.4, z: 1, w: 1, h: 0.8, d: 0.5, kind: "table" })!;
    expect(m).toMatchObject({ kind: "table" });
    const s = reduce(createInitialState(), m, ids);
    expect(s.landmarks.at(-1)!.kind).toBe("table");
    expect(parseClientMessage({ type: "landmark.add", name: "X", x: 1, y: 0.4, z: 1, w: 1, h: 0.8, kind: "sofa" })).toBeNull();
    const plain = reduce(createInitialState(), { type: "landmark.add", name: "X", x: 1, y: 1, z: 1, w: 0.1, h: 0.1 }, ids);
    expect("kind" in plain.landmarks.at(-1)!).toBe(false);
  });

  test("landmark.update validation: id required, name non-empty, sizes not negative, numbers finite", () => {
    expect(parseClientMessage({ type: "landmark.update", id: "lm-1", x: 1, h: 0.7, name: "  Desk " })).toEqual({
      type: "landmark.update",
      id: "lm-1",
      x: 1,
      h: 0.7,
      name: "Desk",
    });
    expect(parseClientMessage({ type: "landmark.update", id: "lm-1" })).toEqual({ type: "landmark.update", id: "lm-1" });
    expect(parseClientMessage({ type: "landmark.update", x: 1 })).toBeNull();
    expect(parseClientMessage({ type: "landmark.update", id: "", x: 1 })).toBeNull();
    expect(parseClientMessage({ type: "landmark.update", id: "a", name: " " })).toBeNull();
    expect(parseClientMessage({ type: "landmark.update", id: "a", w: -0.1 })).toBeNull();
    expect(parseClientMessage({ type: "landmark.update", id: "a", y: "1" })).toBeNull();
    expect(parseClientMessage({ type: "landmark.update", id: "a", d: Number.NaN })).toBeNull();
    // The extra field is ignored, as for landmark.add (kind cannot be changed).
    expect(parseClientMessage({ type: "landmark.update", id: "a", kind: "seat" })).toEqual({ type: "landmark.update", id: "a" });
  });

  test("landmark.update changes the box in place, clamps the centre into the room, keeps id and kind", () => {
    const table = { id: "t1", name: "Table 1", kind: "table" as const, x: 1, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6 };
    const s0 = { ...createInitialState(), landmarks: [table] };
    const s = reduce(s0, { type: "landmark.update", id: "t1", x: 1.2, y: 0.34, h: 0.68, w: 1.1 });
    expect(s.landmarks).toEqual([{ ...table, x: 1.2, y: 0.34, h: 0.68, w: 1.1 }]);
    expect(s.placements).toEqual([{ kind: "landmarkUpdate", id: "t1", prev: { name: "Table 1", x: 1, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6 } }]);
    const out = reduce(s0, { type: "landmark.update", id: "t1", x: 9, z: -1, name: "Desk" });
    expect(out.landmarks[0]).toMatchObject({ x: 4, z: 0, name: "Desk", kind: "table" });
    // Unknown id and a change to the same values: nothing happens (same object, no record).
    expect(reduce(s0, { type: "landmark.update", id: "nope", x: 2 })).toBe(s0);
    expect(reduce(s0, { type: "landmark.update", id: "t1", x: 1, h: 0.75 })).toBe(s0);
    expect(applyMessage(s0, { type: "landmark.update", id: "nope", x: 2 }).error).toBeUndefined();
  });

  test("a split part (Seat 1 B, kind seat) is a surface like its original: the cursor and a chess board rest on it", () => {
    let s = reduce(createInitialState(), { type: "landmark.add", name: "Seat 1 B", kind: "seat", x: 3, y: 0.2, z: 1, w: 0.9, h: 0.4, d: 0.7 }, ids);
    expect(reduce(s, { type: "cursor.set", x: 3.1, y: 0.1, z: 1.1 }).cursor.y).toBeCloseTo(0.4 + CURSOR_SURFACE_CLEARANCE);
    s = applyMessage(s, { type: "chess.start", x: 3, y: 1.5, z: 1 }, "console", ids).state;
    expect(s.chess!.board.y).toBeCloseTo(0.4 + BOARD_THICKNESS);
  });

  test("layer is derived from cursor.z", () => {
    const s0 = createInitialState();
    const s = reduce(s0, { type: "cursor.set", x: 1, y: 1, z: layerCenterZ(13, s0.room, s0.layerCount) });
    expect(zToLayer(s.cursor.z, s.room, s.layerCount)).toBe(13);
  });

  test("bubble.set and no-op returns same object", () => {
    const s = reduce(createInitialState(), { type: "bubble.set", text: "Hi!" });
    expect(s.bubble).toBe("Hi!");
    expect(reduce(s, { type: "bubble.set", text: "Hi!" })).toBe(s);
  });

  test("layers.set clamps 1..64", () => {
    const s = createInitialState();
    expect(reduce(s, { type: "layers.set", count: 0 }).layerCount).toBe(1);
    expect(reduce(s, { type: "layers.set", count: 200 }).layerCount).toBe(64);
    expect(reduce(s, { type: "layers.set", count: 6 }).layerCount).toBe(6);
    expect(reduce(s, { type: "layers.set", count: 32 })).toBe(s);
  });

  test("room.set clamps cursor and objects into the new box", () => {
    let s = createInitialState();
    s = reduce(s, { type: "object.add", x: 3.5, y: 0.1, z: 3.5 }, ids);
    s = reduce(s, { type: "cursor.set", x: 3.9, y: 2.4, z: 3.9 });
    s = reduce(s, { type: "room.set", width: 2, height: 2, depth: 2 });
    expect(s.room).toEqual({ width: 2, height: 2, depth: 2 });
    expect(s.cursor).toEqual({ x: 2, y: 2, z: 2 });
    expect(s.objects[0]).toMatchObject({ x: 2, z: 2 });
  });

  test("objects add / remove / clear", () => {
    let s = createInitialState();
    s = reduce(s, { type: "object.add", x: 1, y: 0.1, z: 1 }, ids);
    s = reduce(s, { type: "object.add", x: 2, y: 0.1, z: 1, size: 0.3, color: "#ff0000" }, ids);
    expect(s.objects).toHaveLength(2);
    expect(s.objects[0]).toMatchObject({ kind: "cube", size: 0.2, color: "#2f6fec", q: { x: 0, y: 0, z: 0, w: 1 } });
    expect(s.objects[1]).toMatchObject({ size: 0.3, color: "#ff0000" });
    const id = s.objects[0]!.id;
    s = reduce(s, { type: "object.remove", id });
    expect(s.objects.map((o) => o.id)).not.toContain(id);
    expect(reduce(s, { type: "object.remove", id: "nope" })).toBe(s);
    s = reduce(s, { type: "objects.clear" });
    expect(s.objects).toHaveLength(0);
  });

  test("landmarks add / remove", () => {
    let s = withLandmarks();
    s = reduce(s, { type: "landmark.add", name: "Desk", x: 1, y: 0.7, z: 3, w: 1, h: 0.05 }, ids);
    expect(s.landmarks.map((l) => l.name)).toContain("Desk");
    s = reduce(s, { type: "landmark.remove", id: "lm-island" });
    expect(s.landmarks.map((l) => l.name)).toEqual(["Lightswitch", "Desk"]);
  });

  test("landmarks are boxes: d defaults to 0, can be given", () => {
    let s = withLandmarks();
    expect(s.landmarks.find((l) => l.id === "lm-island")).toMatchObject({ w: 1.2, h: 0.9, d: 0.8 });
    expect(s.landmarks.find((l) => l.id === "lm-lightswitch")!.d).toBe(0);
    s = reduce(s, { type: "landmark.add", name: "Flat", x: 1, y: 1, z: 1, w: 0.2, h: 0.2 }, ids);
    s = reduce(s, { type: "landmark.add", name: "Sofa", x: 2, y: 0.4, z: 3, w: 2, h: 0.8, d: 0.9 }, ids);
    expect(s.landmarks.find((l) => l.name === "Flat")!.d).toBe(0);
    expect(s.landmarks.find((l) => l.name === "Sofa")).toMatchObject({ x: 2, y: 0.4, z: 3, w: 2, h: 0.8, d: 0.9 });
  });

  test("landmark.add parses an optional non-negative d", () => {
    const base = { type: "landmark.add", name: "Box", x: 1, y: 1, z: 1, w: 1, h: 1 };
    expect(parseClientMessage({ ...base })).toEqual({ ...base } as ClientMessage);
    expect(parseClientMessage({ ...base, d: 0.5 })).toEqual({ ...base, d: 0.5 } as ClientMessage);
    expect(parseClientMessage({ ...base, d: -1 })).toBeNull();
    expect(parseClientMessage({ ...base, d: "1" })).toBeNull();
  });

  test("headset.pose marks the headset connected; disconnect resets it", () => {
    const pose: ClientMessage = {
      type: "headset.pose",
      head: { pos: { x: 2, y: 1.6, z: 0.5 }, forward: { x: 0, y: 0, z: 1 } },
      hands: {
        left: { indexTip: null, palm: null, pointing: false, target: null },
        right: { indexTip: { x: 2.2, y: 1.4, z: 0.8 }, palm: { x: 2.2, y: 1.35, z: 0.7 }, pointing: true, target: { x: 2, y: 1, z: 4 } },
      },
    };
    let s = reduce(createInitialState(), pose);
    expect(s.headset.connected).toBe(true);
    expect(s.headset.hands.right.pointing).toBe(true);
    s = setHeadsetCount(s, 0);
    expect(s.headset).toEqual({
      connected: false,
      count: 0,
      head: null,
      hands: {
        left: { indexTip: null, palm: null, pointing: false, target: null },
        right: { indexTip: null, palm: null, pointing: false, target: null },
      },
    });
  });
});

describe("parseClientMessage", () => {
  test("accepts valid messages from JSON strings", () => {
    expect(parseClientMessage('{"type":"cursor.set","x":1,"y":2,"z":3,"extra":true}')).toEqual({
      type: "cursor.set",
      x: 1,
      y: 2,
      z: 3,
    });
    expect(parseClientMessage({ type: "objects.clear" })).toEqual({ type: "objects.clear" });
  });

  test("rejects malformed messages", () => {
    const bad: unknown[] = [
      "not json",
      "[]",
      null,
      { type: "nope" },
      { type: "cursor.set", x: 1, y: 2 },
      { type: "cursor.set", x: "1", y: 2, z: 3 },
      { type: "cursor.set", x: 1, y: 2, z: Number.NaN },
      { type: "bubble.set" },
      { type: "layers.set", count: "4" },
      { type: "object.add", x: 1, y: 1, z: 1, color: "red" },
      { type: "object.add", x: 1, y: 1, z: 1, size: -1 },
      { type: "object.remove" },
      { type: "landmark.add", name: "  ", x: 1, y: 1, z: 1, w: 1, h: 1 },
      { type: "headset.pose", head: { pos: { x: 0, y: 0, z: 0 } }, hands: {} },
      {
        type: "headset.pose",
        head: { pos: { x: 0, y: 0, z: 0 }, forward: { x: 0, y: 0, z: 1 } },
        hands: { left: { pointing: false, indexTip: null, target: null }, right: { pointing: "yes" } },
      },
    ];
    for (const b of bad) expect(parseClientMessage(b)).toBeNull();
  });

  test("hand palm is optional and defaults to null", () => {
    const head = { pos: { x: 0, y: 0, z: 0 }, forward: { x: 0, y: 0, z: 1 } };
    const m = parseClientMessage({
      type: "headset.pose",
      head,
      hands: {
        left: { indexTip: null, pointing: false, target: null },
        right: { indexTip: null, palm: { x: 1, y: 1, z: 1 }, pointing: false, target: null },
      },
    });
    expect(m?.type === "headset.pose" && m.hands.left.palm).toBeNull();
    expect(m?.type === "headset.pose" && m.hands.right.palm).toEqual({ x: 1, y: 1, z: 1 });
    const bad = { indexTip: null, palm: { x: 1 }, pointing: false, target: null };
    expect(parseClientMessage({ type: "headset.pose", head, hands: { left: bad, right: bad } })).toBeNull();
  });

  test("hand targetLandmark is optional and must be a non-empty string", () => {
    const head = { pos: { x: 0, y: 0, z: 0 }, forward: { x: 0, y: 0, z: 1 } };
    const t = { x: 1, y: 0.75, z: 2 };
    const pose = (right: unknown) =>
      parseClientMessage({ type: "headset.pose", head, hands: { left: { indexTip: null, pointing: false, target: null }, right } });
    const m = pose({ indexTip: t, pointing: true, target: t, targetLandmark: "lm-desk" });
    expect(m?.type === "headset.pose" && m.hands.right.targetLandmark).toBe("lm-desk");
    const n = pose({ indexTip: t, pointing: true, target: t, targetLandmark: null });
    expect(n?.type === "headset.pose" && "targetLandmark" in n.hands.right).toBe(false);
    expect(pose({ indexTip: t, pointing: true, target: t, targetLandmark: 3 })).toBeNull();
    expect(pose({ indexTip: t, pointing: true, target: t, targetLandmark: "" })).toBeNull();
  });

  test("truncates long bubble text", () => {
    const m = parseClientMessage({ type: "bubble.set", text: "x".repeat(2000) });
    expect(m?.type === "bubble.set" && m.text.length).toBe(500);
  });
});

describe("chess", () => {
  const start: ClientMessage = { type: "chess.start", x: 2, y: 0.75, z: 1.2 };
  const mv = (ff: number, fr: number, tf: number, tr: number): ClientMessage => ({
    type: "chess.move",
    from: { file: ff, rank: fr },
    to: { file: tf, rank: tr },
  });

  test("start, place, reset, end", () => {
    let s = applyMessage(createInitialState(), start).state;
    expect(s.chess?.board).toEqual({ x: 2, y: 0.75, z: 1.2, yaw: 0, cell: 0.045 });
    expect(s.chess?.pieces).toHaveLength(32);
    expect(s.chess?.turn).toBe("red");
    s = applyMessage(s, { type: "chess.place", x: 9, y: 1, z: 1, yaw: -Math.PI / 2 }).state;
    expect(s.chess?.board.x).toBe(4); // clamped into the room
    expect(s.chess?.board.yaw).toBeCloseTo((3 * Math.PI) / 2);
    s = applyMessage(s, mv(7, 2, 4, 2)).state;
    s = applyMessage(s, { type: "chess.reset" }).state;
    expect(s.chess?.moves).toEqual([]);
    expect(s.chess?.board.x).toBe(4);
    s = applyMessage(s, { type: "chess.end" }).state;
    expect(s.chess).toBeNull();
  });

  test("refusals carry a reason and leave the state alone", () => {
    const s0 = createInitialState();
    for (const m of [mv(7, 2, 4, 2), { type: "chess.undo" }, { type: "chess.end" }] as ClientMessage[]) {
      const r = applyMessage(s0, m);
      expect(r.state).toBe(s0);
      expect(r.error).toBe("No game");
    }
    const s = applyMessage(s0, start).state;
    const wrong = applyMessage(s, mv(7, 7, 4, 7));
    expect(wrong.state).toBe(s);
    expect(wrong.error).toBe("Not your turn: it is Red to move");
    const illegal = applyMessage(s, mv(0, 0, 1, 1));
    expect(illegal.state).toBe(s);
    expect(illegal.error).toMatch(/^Illegal move/);
    expect(applyMessage(s, { type: "chess.undo" }).error).toBe("Nothing to undo");
  });

  test("a console move also moves the cursor above the destination; a headset move does not", () => {
    let s = applyMessage(createInitialState(), start).state;
    const cursor0 = s.cursor;
    s = applyMessage(s, mv(7, 2, 4, 2), "headset").state;
    expect(s.cursor).toEqual(cursor0);
    s = applyMessage(s, mv(7, 9, 6, 7), "console").state;
    const p = squareToRoom(s.chess!.board, { file: 6, rank: 7 });
    expect(s.cursor.x).toBeCloseTo(p.x);
    expect(s.cursor.y).toBeCloseTo(p.y + CHESS_CURSOR_HEIGHT);
    expect(s.cursor.z).toBeCloseTo(p.z);
    expect(s.chess?.turn).toBe("red");
    expect(s.chess?.moves).toEqual(["h2e2", "h9g7"]);
    s = applyMessage(s, { type: "chess.undo" }).state;
    expect(s.chess?.moves).toEqual(["h2e2"]);
    expect(s.chess?.turn).toBe("black");
  });

  test("parse chess messages", () => {
    expect(parseClientMessage({ type: "chess.start", x: 1, y: 1, z: 1 })).toEqual({ type: "chess.start", x: 1, y: 1, z: 1 });
    expect(parseClientMessage({ type: "chess.start", x: 1, y: 1, z: 1, yaw: 2 })).toMatchObject({ yaw: 2 });
    expect(parseClientMessage({ type: "chess.move", from: { file: 0, rank: 0 }, to: { file: 0, rank: 1 } })).toEqual(mv(0, 0, 0, 1));
    expect(parseClientMessage({ type: "chess.undo", junk: 1 })).toEqual({ type: "chess.undo" });
    const bad: unknown[] = [
      { type: "chess.start", x: 1, y: 1 },
      { type: "chess.start", x: 1, y: 1, z: 1, yaw: "0" },
      { type: "chess.place", x: 1, y: 1, z: 1 },
      { type: "chess.move", from: { file: 9, rank: 0 }, to: { file: 0, rank: 1 } },
      { type: "chess.move", from: { file: 0.5, rank: 0 }, to: { file: 0, rank: 1 } },
      { type: "chess.move", from: { file: 0, rank: 0 } },
    ];
    for (const b of bad) expect(parseClientMessage(b)).toBeNull();
  });
});

describe("placement.undo", () => {
  const undo = (s: ReturnType<typeof createInitialState>) => applyMessage(s, { type: "placement.undo" }, "console", ids);
  const add = (s: ReturnType<typeof createInitialState>, m: ClientMessage) => applyMessage(s, m, "console", ids).state;

  test("parses", () => {
    expect(parseClientMessage({ type: "placement.undo" })).toEqual({ type: "placement.undo" });
  });

  test("nothing placed -> error, state unchanged", () => {
    const s = createInitialState();
    expect(s.placements).toEqual([]);
    const r = undo(s);
    expect(r.error).toBe("Nothing to undo");
    expect(r.state).toBe(s);
  });

  test("removes the latest cube, then the one before", () => {
    let s = createInitialState();
    s = add(s, { type: "object.add", x: 1, y: 0.1, z: 1 });
    s = add(s, { type: "object.add", x: 2, y: 0.1, z: 1 });
    const [a, b] = s.objects.map((o) => o.id);
    expect(s.placements).toEqual([
      { kind: "cube", id: a! },
      { kind: "cube", id: b! },
    ]);
    s = undo(s).state;
    expect(s.objects.map((o) => o.id)).toEqual([a!]);
    s = undo(s).state;
    expect(s.objects).toEqual([]);
    expect(undo(s).error).toBe("Nothing to undo");
  });

  test("landmark.update is undone step by step: the old box comes back, then the added landmark goes", () => {
    let s = createInitialState();
    s = add(s, { type: "landmark.add", name: "Table 1", kind: "table", x: 1, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6 });
    const id = s.landmarks.at(-1)!.id;
    const added = s.landmarks.at(-1)!;
    s = add(s, { type: "landmark.update", id, y: 0.34, h: 0.68 });
    s = add(s, { type: "landmark.update", id, x: 1.3, name: "Desk" });
    expect(s.landmarks.at(-1)).toEqual({ ...added, x: 1.3, y: 0.34, h: 0.68, name: "Desk" });
    s = undo(s).state;
    expect(s.landmarks.at(-1)).toEqual({ ...added, y: 0.34, h: 0.68 });
    s = undo(s).state;
    expect(s.landmarks.at(-1)).toEqual(added);
    s = undo(s).state;
    expect(s.landmarks.some((l) => l.id === id)).toBe(false);
    expect(undo(s).error).toBe("Nothing to undo");
  });

  test("landmark.remove drops that landmark's update records; undo then skips nothing it cannot restore", () => {
    let s = withLandmarks();
    const island = s.landmarks[0]!;
    s = add(s, { type: "object.add", x: 1, y: 0.1, z: 1 });
    s = add(s, { type: "landmark.update", id: island.id, w: 1.5 });
    expect(s.placements.map((p) => p.kind)).toEqual(["cube", "landmarkUpdate"]);
    s = add(s, { type: "landmark.remove", id: island.id });
    expect(s.placements.map((p) => p.kind)).toEqual(["cube"]);
    // An undo after the room shrank puts the old box back inside the room.
    let t = add(withLandmarks(), { type: "landmark.update", id: island.id, x: 0.5 });
    t = add(t, { type: "room.set", width: 1, height: 2.5, depth: 2 });
    t = undo(t).state;
    expect(t.landmarks[0]).toMatchObject({ x: 1, z: 2, w: island.w });
  });

  test("skips placements that are already gone", () => {
    let s = createInitialState();
    s = add(s, { type: "object.add", x: 1, y: 0.1, z: 1 });
    s = add(s, { type: "object.add", x: 2, y: 0.1, z: 1 });
    const [a, b] = s.objects.map((o) => o.id);
    s = add(s, { type: "object.remove", id: b! });
    expect(s.placements).toEqual([{ kind: "cube", id: a! }]);
    s = undo(s).state;
    expect(s.objects).toEqual([]);
  });

  test("chess start is a placement; undo ends the game", () => {
    let s = createInitialState();
    s = add(s, { type: "object.add", x: 1, y: 0.1, z: 1 });
    s = add(s, { type: "chess.start", x: 2, y: 0.75, z: 1.2 });
    s = add(s, { type: "chess.start", x: 2, y: 0.75, z: 1.5 }); // replaces the game, one record
    expect(s.placements.filter((p) => p.kind === "chess")).toHaveLength(1);
    s = undo(s).state;
    expect(s.chess).toBeNull();
    expect(s.objects).toHaveLength(1);
    s = undo(s).state;
    expect(s.objects).toHaveLength(0);
  });

  test("chess.end and objects.clear drop their records", () => {
    let s = createInitialState();
    s = add(s, { type: "chess.start", x: 2, y: 0.75, z: 1.2 });
    s = add(s, { type: "object.add", x: 1, y: 0.1, z: 1 });
    s = add(s, { type: "chess.end" });
    s = add(s, { type: "objects.clear" });
    expect(s.placements).toEqual([]);
  });

  test("landmark adds are placements too", () => {
    let s = withLandmarks();
    s = add(s, { type: "landmark.add", name: "Desk", x: 1, y: 0.7, z: 3, w: 1, h: 0.05, d: 0.6 });
    expect(s.landmarks).toHaveLength(3);
    s = undo(s).state;
    expect(s.landmarks.map((l) => l.id)).toEqual(["lm-island", "lm-lightswitch"]);
  });
});

describe("follow", () => {
  const hand = (tip: { x: number; y: number; z: number } | null) => ({ indexTip: tip, palm: null, pointing: false, target: null });
  const pose = (right: ReturnType<typeof hand>, left = hand(null)): ClientMessage => ({
    type: "headset.pose",
    head: { pos: { x: 2, y: 1.6, z: 0.5 }, forward: { x: 0, y: 0, z: 1 } },
    hands: { left, right },
  });

  test("starts off; follow.set parses only known modes", () => {
    expect(createInitialState().follow).toBe("off");
    expect(parseClientMessage({ type: "follow.set", mode: "hand" })).toEqual({ type: "follow.set", mode: "hand" });
    expect(parseClientMessage({ type: "follow.set", mode: "head" })).toEqual({ type: "follow.set", mode: "head" });
    expect(parseClientMessage({ type: "follow.set", mode: "off" })).toEqual({ type: "follow.set", mode: "off" });
    expect(parseClientMessage({ type: "follow.set", mode: "feet" })).toBeNull();
    expect(parseClientMessage({ type: "follow.set" })).toBeNull();
  });

  test("follow.set and poses only record the mode and pose; server/follow.ts moves the cursor", () => {
    let s = applyMessage(createInitialState(), { type: "follow.set", mode: "hand" }, "console").state;
    expect(s.follow).toBe("hand");
    expect(s.followHand).toBeNull();
    const before = s.cursor;
    s = applyMessage(s, pose(hand({ x: 1, y: 1, z: 1 })), "headset").state;
    expect(s.cursor).toEqual(before);
  });

  test("a console cursor move turns follow off; a headset push is ignored while following", () => {
    let s = applyMessage(createInitialState(), { type: "follow.set", mode: "hand" }, "headset").state;
    s = applyMessage(s, pose(hand({ x: 1, y: 1, z: 1 })), "headset").state;
    const followed = s.cursor;
    s = applyMessage(s, { type: "cursor.set", x: 3, y: 1, z: 3 }, "headset").state;
    expect(s.cursor).toEqual(followed);
    expect(s.follow).toBe("hand");
    s = applyMessage(s, { type: "cursor.set", x: 3, y: 1, z: 3 }, "console").state;
    expect(s.cursor).toEqual({ x: 3, y: 1, z: 3 });
    expect(s.follow).toBe("off");
    // Off again: poses no longer move it, and the headset may push.
    s = applyMessage(s, pose(hand({ x: 1, y: 1, z: 1 })), "headset").state;
    expect(s.cursor).toEqual({ x: 3, y: 1, z: 3 });
    s = applyMessage(s, { type: "cursor.set", x: 2, y: 1, z: 2 }, "headset").state;
    expect(s.cursor).toEqual({ x: 2, y: 1, z: 2 });
  });

  test("a console chess move turns follow off; a headset chess move does not", () => {
    let s = applyMessage(createInitialState(), { type: "chess.start", x: 2, y: 0.75, z: 1.2 }).state;
    s = applyMessage(s, { type: "follow.set", mode: "head" }, "console").state;
    s = applyMessage(s, { type: "chess.move", from: { file: 7, rank: 2 }, to: { file: 4, rank: 2 } }, "headset").state;
    expect(s.follow).toBe("head");
    s = applyMessage(s, { type: "chess.move", from: { file: 7, rank: 9 }, to: { file: 6, rank: 7 } }, "console").state;
    expect(s.follow).toBe("off");
  });
});

describe("board and tower on table tops", () => {
  const table = { id: "t", name: "Table 1", kind: "table" as const, x: 2, y: 0.36, z: 1.5, w: 1.4, h: 0.72, d: 1 };
  const onTable = () => ({ ...createInitialState(), landmarks: [table] });

  test("chess.start over a table rests the board on its top, whatever y was sent", () => {
    for (const y of [0.2, 1.4]) {
      const s = applyMessage(onTable(), { type: "chess.start", x: 2, y, z: 1.5 }).state;
      expect(s.chess!.board.y).toBeCloseTo(0.72 + BOARD_THICKNESS);
    }
    // Not over a surface: y as sent.
    expect(applyMessage(onTable(), { type: "chess.start", x: 3.5, y: 0.5, z: 3 }).state.chess!.board.y).toBe(0.5);
  });

  test("chess.place snaps by default; snap false keeps the y sent", () => {
    let s = applyMessage(onTable(), { type: "chess.start", x: 3.5, y: 0.5, z: 3 }).state;
    s = applyMessage(s, { type: "chess.place", x: 2.1, y: 1, z: 1.4, yaw: 0 }).state;
    expect(s.chess!.board.y).toBeCloseTo(0.72 + BOARD_THICKNESS);
    s = applyMessage(s, { type: "chess.place", x: 2.1, y: 0.8, z: 1.4, yaw: 0, snap: false }).state;
    expect(s.chess!.board.y).toBe(0.8);
    expect(parseClientMessage({ type: "chess.place", x: 1, y: 1, z: 1, yaw: 0, snap: false })).toMatchObject({ snap: false });
    expect(parseClientMessage({ type: "chess.place", x: 1, y: 1, z: 1, yaw: 0, snap: "no" })).toBeNull();
  });

  test("tower.start over a table rests the base plate on its top", () => {
    const s = applyMessage(onTable(), { type: "tower.start", x: 2, y: 1.1, z: 1.5 }).state;
    expect(s.tower!.base.y).toBeCloseTo(0.72 + basePlateSize(s.tower!.size).thickness);
    expect(applyMessage(onTable(), { type: "tower.start", x: 3.5, y: 0.4, z: 3 }).state.tower!.base.y).toBe(0.4);
  });
});

describe("language", () => {
  test("starts zh; language.set parses only zh / en and only the console may send it", () => {
    const s0 = createInitialState();
    expect(s0.language).toBe("zh");
    expect(parseClientMessage({ type: "language.set", language: "en" })).toEqual({ type: "language.set", language: "en" });
    expect(parseClientMessage({ type: "language.set", language: "fr" })).toBeNull();
    expect(parseClientMessage({ type: "language.set" })).toBeNull();
    const en = applyMessage(s0, { type: "language.set", language: "en" }, "console");
    expect(en.error).toBeUndefined();
    expect(en.state.language).toBe("en");
    expect(reduce(en.state, { type: "language.set", language: "en" })).toBe(en.state);
    const hs = applyMessage(s0, { type: "language.set", language: "en" }, "headset");
    expect(hs.error).toBe("Only the console can set the language");
    expect(hs.state.language).toBe("zh");
  });

  test("tower, chess and undo refusals carry a stable code next to the English reason", () => {
    const s0 = createInitialState();
    expect(applyMessage(s0, { type: "tower.pull", id: "tb-0-0" }, "console")).toMatchObject({ error: "No tower", code: "no_tower" });
    expect(applyMessage(s0, { type: "chess.undo" }, "console")).toMatchObject({ error: "No game", code: "no_game" });
    expect(applyMessage(s0, { type: "placement.undo" })).toMatchObject({ error: "Nothing to undo", code: "nothing_to_undo" });
    const t = applyMessage(s0, { type: "tower.start", x: 2, y: 0, z: 2 }).state;
    expect(applyMessage(t, { type: "tower.pull", id: "tb-0-0" }, "console")).toMatchObject({
      error: "Not your turn: it is the human's turn",
      code: "not_your_turn",
    });
    expect(applyMessage(t, { type: "tower.grab", id: "tb-0-0" }, "console").code).toBe("only_headset_grabs");
    const c = applyMessage(s0, { type: "chess.start", x: 2, y: 0.8, z: 1 }).state;
    const r = applyMessage(c, { type: "chess.move", from: { file: 0, rank: 0 }, to: { file: 1, rank: 1 } }, "headset");
    expect(r.code).toBe("illegal_move");
    expect(r.error).toStartWith("Illegal move:");
  });
});

describe("christmas trees", () => {
  const table = { id: "t", name: "Table 2", kind: "table" as const, x: 1, y: 0.36, z: 1, w: 1.2, h: 0.72, d: 0.8 };
  const s0 = () => ({ ...createInitialState(), landmarks: [table] });
  const place = (s: RoomState, x: number, z: number, y = 0) => applyMessage(s, { type: "tree.place", x, y, z }, "console", ids);
  const placed = () => place(s0(), 3, 3, 1).state;
  const only = (s: RoomState) => s.trees[0]!;
  const T = (s: RoomState) => only(s).id;

  test("headset.pose: a finger pointing at a tree gets targetTree and its target moves onto the foliage", () => {
    const s = placed(); // on the floor at x 3, z 3, 1.5 m
    const id = T(s);
    const y = 0.18 + 0.5 * 1.32;
    const pose = (target: { x: number; y: number; z: number }, extra: object = {}): ClientMessage => ({
      type: "headset.pose",
      head: { pos: { x: 3, y: 1.6, z: 0.5 }, forward: { x: 0, y: 0, z: 1 } },
      hands: {
        left: { indexTip: null, palm: null, pointing: false, target: null },
        right: { indexTip: { x: 3, y, z: 1 }, palm: null, pointing: true, target, ...extra },
      },
    });
    const r = reduce(s, pose({ x: 3, y, z: 4 }, { targetLandmark: "t" })).headset.hands.right;
    expect(r.targetTree).toEqual({ tree: id, angle: 0, t: 0.5 });
    expect(r.target!.z).toBeCloseTo(3 - 0.36 * 1.5 * 0.5, 3);
    expect(r.targetLandmark).toBeUndefined();
    // Not at the tree: no targetTree, the headset's target and landmark are kept.
    const miss = reduce(s, pose({ x: 0.5, y: 0.7, z: 1 }, { targetLandmark: "t" })).headset.hands.right;
    expect(miss.targetTree).toBeUndefined();
    expect(miss.targetLandmark).toBe("t");
    // A targetTree sent by a client is dropped by the parser.
    const sent = parseClientMessage({ ...pose({ x: 0.5, y: 0.7, z: 1 }), hands: { left: { indexTip: null, pointing: false, target: null }, right: { indexTip: null, pointing: false, target: null, targetTree: { tree: id, angle: 1, t: 0.2 } } } });
    expect((sent as { hands: { right: object } }).hands.right).not.toHaveProperty("targetTree");
  });

  test("parses tree messages and rejects malformed ones", () => {
    expect(parseClientMessage({ type: "tree.place", x: 1, y: 0, z: 1 })).toEqual({ type: "tree.place", x: 1, y: 0, z: 1 });
    expect(parseClientMessage({ type: "tree.place", x: 1, y: 0, z: 1, height: 1.2 })).toMatchObject({ height: 1.2 });
    expect(parseClientMessage({ type: "tree.place", x: 1, y: 0, z: 1, height: -1 })).toBeNull();
    expect(parseClientMessage({ type: "tree.place", x: 1, z: 1 })).toBeNull();
    expect(parseClientMessage({ type: "tree.move", tree: "a", x: 1, y: 0, z: 1 })).toEqual({ type: "tree.move", tree: "a", x: 1, y: 0, z: 1 });
    expect(parseClientMessage({ type: "tree.move", tree: "a", x: 1, y: 0, z: 1, height: 1 })).toMatchObject({ height: 1 });
    expect(parseClientMessage({ type: "tree.move", x: 1, y: 0, z: 1 })).toBeNull();
    // No kind: a ball (older clients).
    expect(parseClientMessage({ type: "tree.ornament.add", tree: "a", color: "gold", angle: 1, t: 0.5 })).toEqual({
      type: "tree.ornament.add",
      tree: "a",
      kind: "ball",
      color: "gold",
      angle: 1,
      t: 0.5,
    });
    expect(parseClientMessage({ type: "tree.ornament.add", tree: "a", kind: "light", color: "warm", angle: 1, t: 0.5 })).toEqual({
      type: "tree.ornament.add",
      tree: "a",
      kind: "light",
      color: "warm",
      angle: 1,
      t: 0.5,
    });
    // Each kind has its own palette.
    expect(parseClientMessage({ type: "tree.ornament.add", tree: "a", color: "pink", angle: 1, t: 0.5 })).toBeNull();
    expect(parseClientMessage({ type: "tree.ornament.add", tree: "a", kind: "light", color: "gold", angle: 1, t: 0.5 })).toBeNull();
    expect(parseClientMessage({ type: "tree.ornament.add", tree: "a", kind: "star", color: "red", angle: 1, t: 0.5 })).toBeNull();
    expect(parseClientMessage({ type: "tree.ornament.add", tree: "a", color: "red", angle: "x", t: 0.5 })).toBeNull();
    expect(parseClientMessage({ type: "tree.ornament.remove", tree: "a", id: "" })).toBeNull();
    expect(parseClientMessage({ type: "tree.ornament.remove", tree: "a", id: "o" })).toEqual({ type: "tree.ornament.remove", tree: "a", id: "o" });
    expect(parseClientMessage({ type: "tree.lights", tree: "a", mode: "twinkle" })).toEqual({ type: "tree.lights", tree: "a", mode: "twinkle" });
    expect(parseClientMessage({ type: "tree.lights", tree: "a", mode: "warm" })).toBeNull();
    expect(parseClientMessage({ type: "tree.ornaments.clear", tree: "a", kind: "light" })).toEqual({ type: "tree.ornaments.clear", tree: "a", kind: "light" });
    expect(parseClientMessage({ type: "tree.ornaments.clear", tree: "a", kind: "bulb" })).toBeNull();
    expect(parseClientMessage({ type: "tree.star", tree: "a", on: true })).toEqual({ type: "tree.star", tree: "a", on: true });
    expect(parseClientMessage({ type: "tree.star", tree: "a", on: 1 })).toBeNull();
    for (const type of ["tree.remove", "tree.ornaments.clear"]) {
      expect(parseClientMessage({ type, tree: "a" })).toEqual({ type, tree: "a" } as ClientMessage);
    }
    // Every message but tree.place must name its tree (a non-empty string).
    for (const m of [
      { type: "tree.remove" },
      { type: "tree.remove", tree: "" },
      { type: "tree.remove", tree: 3 },
      { type: "tree.ornament.add", color: "gold", angle: 1, t: 0.5 },
      { type: "tree.ornament.remove", id: "o" },
      { type: "tree.ornaments.clear" },
      { type: "tree.lights", mode: "on" },
      { type: "tree.star", on: true },
    ]) {
      expect(parseClientMessage(m)).toBeNull();
    }
  });

  test("place on the floor: y 0, 1.5 m, bare, named Tree 1, one placement record", () => {
    const s = placed();
    expect(s.trees).toEqual([
      { id: s.trees[0]!.id, name: "Tree 1", base: { x: 3, y: 0, z: 3 }, height: 1.5, lights: "off", star: false, ornaments: [] },
    ]);
    expect(s.trees[0]!.id.startsWith("tree-")).toBe(true);
    expect(s.placements).toEqual([{ kind: "tree", id: s.trees[0]!.id }]);
  });

  test("place over a table: on its top, 0.6 m", () => {
    const s = place(s0(), 1, 1, 2).state;
    expect(only(s).base.y).toBeCloseTo(0.72);
    expect(only(s).height).toBe(0.6);
  });

  test("tree.place adds another tree; names take the smallest free number", () => {
    let s = placed();
    s = place(s, 0.6, 3.4).state;
    s = place(s, 3.4, 1.8).state;
    expect(s.trees.map((t) => t.name)).toEqual(["Tree 1", "Tree 2", "Tree 3"]);
    expect(new Set(s.trees.map((t) => t.id)).size).toBe(3);
    expect(s.placements.map((p) => p.kind)).toEqual(["tree", "tree", "tree"]);
    s = applyMessage(s, { type: "tree.remove", tree: s.trees[1]!.id }).state;
    expect(s.trees.map((t) => t.name)).toEqual(["Tree 1", "Tree 3"]);
    s = place(s, 0.6, 3.4).state;
    expect(s.trees.map((t) => t.name)).toEqual(["Tree 1", "Tree 3", "Tree 2"]);
  });

  test("at most 6 trees", () => {
    let s: RoomState = { ...createInitialState(), landmarks: [] };
    for (const [x, z] of [[0.6, 0.6], [2, 0.6], [3.4, 0.6], [0.6, 3.4], [2, 3.4], [3.4, 3.4]] as const) {
      const r = place(s, x, z);
      expect(r.error).toBeUndefined();
      s = r.state;
    }
    expect(s.trees.length).toBe(6);
    const r = place(s, 2, 2);
    expect(r).toMatchObject({ error: "Too many trees: 6 is the most", code: "too_many_trees" });
    expect(r.state).toBe(s);
  });

  test("a tree may not overlap another; one on a table above the floor tree's reach may", () => {
    const s = placed(); // Tree 1: 1.5 m at (3, 0, 3), foliage radius 0.54
    const r = place(s, 2.2, 3); // 0.8 m away: two 1.5 m trees need 1.08
    expect(r).toMatchObject({ error: "Too close to Tree 1: trees may not overlap", code: "tree_overlap" });
    expect(r.state).toBe(s);
    expect(place(s, 1.9, 3).error).toBeUndefined(); // 1.1 m away: fine
    // A small tree right next to a big one overlaps too.
    expect(applyMessage(s, { type: "tree.place", x: 2.5, y: 0, z: 3, height: 0.5 }).code).toBe("tree_overlap");
    // Moving one onto another is refused the same way; moving it onto itself is fine.
    const two = place(s, 1, 3.4).state;
    const second = two.trees[1]!.id;
    const m = applyMessage(two, { type: "tree.move", tree: second, x: 2.8, y: 0, z: 3 });
    expect(m).toMatchObject({ error: "Too close to Tree 1: trees may not overlap", code: "tree_overlap" });
    expect(applyMessage(two, { type: "tree.move", tree: T(two), x: 2.9, y: 0, z: 3 }).error).toBeUndefined();
  });

  test("tree.move keeps the decorations and adds no placement record", () => {
    let s = placed();
    s = applyMessage(s, { type: "tree.ornament.add", tree: T(s), kind: "ball", color: "red", angle: 1, t: 0.4 }, "console", ids).state;
    s = applyMessage(s, { type: "tree.star", tree: T(s), on: true }).state;
    s = applyMessage(s, { type: "tree.move", tree: T(s), x: 2.5, y: 0, z: 2 }).state;
    expect(only(s).base).toEqual({ x: 2.5, y: 0, z: 2 });
    expect(only(s).ornaments.length).toBe(1);
    expect(only(s).star).toBe(true);
    expect(only(s).name).toBe("Tree 1");
    expect(s.placements).toEqual([{ kind: "tree", id: T(s) }]);
  });

  test("decorating one tree leaves the others alone (same object)", () => {
    let s = place(placed(), 0.6, 3.4).state;
    const [a, b] = s.trees;
    s = applyMessage(s, { type: "tree.ornament.add", tree: b!.id, kind: "light", color: "red", angle: 1, t: 0.4 }, "console", ids).state;
    s = applyMessage(s, { type: "tree.lights", tree: b!.id, mode: "twinkle" }).state;
    s = applyMessage(s, { type: "tree.star", tree: a!.id, on: true }).state;
    expect(s.trees[0]!.ornaments).toEqual([]);
    expect(s.trees[0]!.lights).toBe("off");
    expect(s.trees[0]!.star).toBe(true);
    expect(s.trees[1]!.ornaments.map((o) => o.color)).toEqual(["red"]);
    expect(s.trees[1]!.lights).toBe("twinkle");
    expect(s.trees[1]!.star).toBe(false);
    const s2 = applyMessage(s, { type: "tree.ornaments.clear", tree: b!.id }).state;
    expect(s2.trees[0]).toBe(s.trees[0]);
    // An ornament id of another tree is not on this one.
    const orn = s.trees[1]!.ornaments[0]!.id;
    expect(applyMessage(s, { type: "tree.ornament.remove", tree: a!.id, id: orn }).code).toBe("no_ornament");
  });

  test("ornaments: add (angle normalised, t clamped), remove, clear", () => {
    let s = placed();
    const tree = T(s);
    s = applyMessage(s, { type: "tree.ornament.add", tree, kind: "ball", color: "gold", angle: -Math.PI / 2, t: 1.4 }, "console", ids).state;
    s = applyMessage(s, { type: "tree.ornament.add", tree, kind: "ball", color: "blue", angle: 7, t: -1 }, "headset", ids).state;
    const [a, b] = only(s).ornaments;
    expect(a!.color).toBe("gold");
    expect(a!.angle).toBeCloseTo(1.5 * Math.PI);
    expect(a!.t).toBe(0.92);
    expect(b!.angle).toBeCloseTo(7 - 2 * Math.PI);
    expect(b!.t).toBe(0);
    s = applyMessage(s, { type: "tree.ornament.remove", tree, id: a!.id }).state;
    expect(only(s).ornaments.map((o) => o.id)).toEqual([b!.id]);
    expect(applyMessage(s, { type: "tree.ornament.remove", tree, id: "nope" })).toMatchObject({
      error: "No such ball or light",
      code: "no_ornament",
    });
    s = applyMessage(s, { type: "tree.ornaments.clear", tree }).state;
    expect(only(s).ornaments).toEqual([]);
    expect(applyMessage(s, { type: "tree.ornaments.clear", tree }).state).toBe(s);
  });

  test("lights are hung one at a time, in order, and cleared apart from the balls", () => {
    let s = placed();
    const tree = T(s);
    s = applyMessage(s, { type: "tree.ornament.add", tree, kind: "light", color: "warm", angle: 0.2, t: 0.3 }, "console", ids).state;
    s = applyMessage(s, { type: "tree.ornament.add", tree, kind: "ball", color: "red", angle: 1, t: 0.4 }, "console", ids).state;
    s = applyMessage(s, { type: "tree.ornament.add", tree, kind: "light", color: "pink", angle: 0.5, t: 1.3 }, "headset", ids).state;
    expect(only(s).ornaments.map((o) => [o.kind, o.color])).toEqual([
      ["light", "warm"],
      ["ball", "red"],
      ["light", "pink"],
    ]);
    expect(only(s).ornaments[0]!.id.startsWith("light-")).toBe(true);
    expect(only(s).ornaments[2]!.t).toBe(0.92);
    const noLights = applyMessage(s, { type: "tree.ornaments.clear", tree, kind: "light" }).state;
    expect(only(noLights).ornaments.map((o) => o.kind)).toEqual(["ball"]);
    expect(applyMessage(noLights, { type: "tree.ornaments.clear", tree, kind: "light" }).state).toBe(noLights);
    const noBalls = applyMessage(s, { type: "tree.ornaments.clear", tree, kind: "ball" }).state;
    expect(only(noBalls).ornaments.map((o) => o.kind)).toEqual(["light", "light"]);
    expect(only(applyMessage(s, { type: "tree.ornaments.clear", tree }).state).ornaments).toEqual([]);
  });

  test("at most 200 balls and lights per tree", () => {
    let s = placed();
    const tree = T(s);
    for (let i = 0; i < 200; i++) {
      const kind = i % 2 ? "ball" : "light";
      s = applyMessage(s, { type: "tree.ornament.add", tree, kind, color: "red", angle: i, t: 0.5 }, "console", ids).state;
    }
    expect(only(s).ornaments.length).toBe(200);
    const r = applyMessage(s, { type: "tree.ornament.add", tree, kind: "light", color: "red", angle: 0, t: 0.5 }, "console", ids);
    expect(r).toMatchObject({ error: "Too many balls and lights: 200 is the most", code: "too_many_ornaments" });
    expect(r.state).toBe(s);
    // Another tree has its own 200.
    const two = place(s, 0.6, 3.4).state;
    const other = two.trees[1]!.id;
    expect(applyMessage(two, { type: "tree.ornament.add", tree: other, kind: "ball", color: "red", angle: 0, t: 0.5 }).error).toBeUndefined();
  });

  test("lights and star", () => {
    let s = placed();
    const tree = T(s);
    s = applyMessage(s, { type: "tree.lights", tree, mode: "on" }).state;
    expect(only(s).lights).toBe("on");
    s = applyMessage(s, { type: "tree.lights", tree, mode: "twinkle" }).state;
    expect(only(s).lights).toBe("twinkle");
    expect(applyMessage(s, { type: "tree.lights", tree, mode: "twinkle" }).state).toBe(s);
    s = applyMessage(s, { type: "tree.star", tree, on: true }).state;
    expect(only(s).star).toBe(true);
    s = applyMessage(s, { type: "tree.star", tree, on: false }).state;
    expect(only(s).star).toBe(false);
  });

  test("remove takes that tree away and drops its record; undo takes the newest tree with its decorations", () => {
    let s = placed();
    s = applyMessage(s, { type: "object.add", x: 1, y: 1, z: 3 }, "console", ids).state;
    s = place(s, 0.6, 3.4).state;
    const [a, b] = s.trees;
    s = applyMessage(s, { type: "tree.ornament.add", tree: b!.id, kind: "ball", color: "gold", angle: 0, t: 0.5 }, "console", ids).state;
    const removed = applyMessage(s, { type: "tree.remove", tree: a!.id }).state;
    expect(removed.trees.map((t) => t.id)).toEqual([b!.id]);
    expect(removed.placements.map((p) => p.kind)).toEqual(["cube", "tree"]);
    // Undo: the newest placement is Tree 2 (with its ball), then the cube, then Tree 1.
    let u = applyMessage(s, { type: "placement.undo" }).state;
    expect(u.trees.map((t) => t.name)).toEqual(["Tree 1"]);
    u = applyMessage(u, { type: "placement.undo" }).state;
    expect(u.objects).toEqual([]);
    expect(u.trees.length).toBe(1);
    u = applyMessage(u, { type: "placement.undo" }).state;
    expect(u.trees).toEqual([]);
    expect(u.placements).toEqual([]);
    // reduce() goes the same way.
    expect(reduce(s, { type: "placement.undo" }).trees.map((t) => t.name)).toEqual(["Tree 1"]);
  });

  test("a message for a tree that is not there is refused", () => {
    for (const s of [s0(), placed()]) {
      for (const msg of [
        { type: "tree.move", tree: "nope", x: 1, y: 0, z: 1 },
        { type: "tree.remove", tree: "nope" },
        { type: "tree.ornament.add", tree: "nope", kind: "ball", color: "red", angle: 0, t: 0 },
        { type: "tree.ornament.remove", tree: "nope", id: "x" },
        { type: "tree.ornaments.clear", tree: "nope" },
        { type: "tree.lights", tree: "nope", mode: "on" },
        { type: "tree.star", tree: "nope", on: true },
      ] as ClientMessage[]) {
        const r = applyMessage(s, msg);
        expect(r).toMatchObject({ error: "No such tree", code: "no_tree" });
        expect(r.state).toBe(s);
      }
    }
  });

  test("room.set keeps every tree inside the new room", () => {
    const s = applyMessage(place(placed(), 0.6, 3.4).state, { type: "room.set", width: 2, height: 2.5, depth: 2 }).state;
    expect(s.trees.length).toBe(2);
    for (const t of s.trees) {
      const r = 0.36 * t.height;
      expect(t.base.x).toBeLessThanOrEqual(2 - r + 1e-9);
      expect(t.base.z).toBeLessThanOrEqual(2 - r + 1e-9);
    }
  });
});

describe("browser", () => {
  const head = { pos: { x: 2, y: 1.6, z: 0.5 }, forward: { x: 0, y: 0, z: 1 } };
  const hands = { left: { indexTip: null, palm: null, pointing: false, target: null }, right: { indexTip: null, palm: null, pointing: false, target: null } };
  const withHead = () => applyMessage(createInitialState(), { type: "headset.pose", head, hands }, "headset").state;
  const opened = () => applyMessage(withHead(), { type: "browser.open" }, "console").state;

  test("parses browser messages and rejects malformed ones", () => {
    expect(parseClientMessage({ type: "browser.open" })).toEqual({ type: "browser.open" });
    expect(parseClientMessage({ type: "browser.open", url: "https://a.b" })).toEqual({ type: "browser.open", url: "https://a.b" });
    expect(parseClientMessage({ type: "browser.open", x: 1, y: 1, z: 1 })).toEqual({ type: "browser.open", x: 1, y: 1, z: 1 });
    expect(parseClientMessage({ type: "browser.open", x: 1, y: 1 })).toBeNull();
    expect(parseClientMessage({ type: "browser.open", url: 3 })).toBeNull();
    expect(parseClientMessage({ type: "browser.navigate", url: "x" })).toEqual({ type: "browser.navigate", url: "x" });
    expect(parseClientMessage({ type: "browser.navigate" })).toBeNull();
    expect(parseClientMessage({ type: "browser.place", x: 1, y: 1, z: "1" })).toBeNull();
    expect(parseClientMessage({ type: "browser.location", title: "t".repeat(300), url: "u", seq: 2 })).toEqual({ type: "browser.location", title: "t".repeat(200), url: "u", seq: 2 });
    expect(parseClientMessage({ type: "browser.location", title: "t", url: "u" })).toBeNull();
    expect(parseClientMessage({ type: "browser.location", title: "t", url: "u", seq: 1.5 })).toBeNull();
    // The two-web-view messages are gone.
    expect(parseClientMessage({ type: "browser.title", title: "t", url: "u" })).toBeNull();
    expect(parseClientMessage({ type: "browser.scroll", fraction: 0.5, url: "u" })).toBeNull();
    expect(parseClientMessage({ type: "browser.close" })).toEqual({ type: "browser.close" });
  });

  test("open with a head pose: Google, on the user's right, facing them, one placement record", () => {
    const s = opened();
    const b = s.browser!;
    expect(b.url).toBe("https://www.google.com/");
    expect(b).toMatchObject({ width: 1, height: 0.65, title: "", seq: 1 });
    expect(b.pos.x).toBeCloseTo(2.55);
    expect(b.pos.y).toBeCloseTo(1.45);
    expect(b.pos.z).toBeCloseTo(1.3);
    // Faces the head: normal (sin yaw, 0, −cos yaw) points from the panel toward the head.
    const l = Math.hypot(2 - 2.55, 0.5 - 1.3);
    expect(Math.sin(b.yaw)).toBeCloseTo((2 - 2.55) / l);
    expect(-Math.cos(b.yaw)).toBeCloseTo((0.5 - 1.3) / l);
    expect(s.placements).toEqual([{ kind: "browser" }]);
  });

  test("open without a head pose: in front of the cursor, facing the front", () => {
    const s0 = createInitialState();
    const b = applyMessage(s0, { type: "browser.open", url: "http://example.com" }).state.browser!;
    expect(b.url).toBe("http://example.com/");
    expect(b.yaw).toBe(0);
    expect(b.pos).toEqual({ x: s0.cursor.x, y: 1.3, z: s0.cursor.z - 0.3 });
  });

  test("open at a point; open again moves it (and navigates when a url is given) without a new record", () => {
    let s = applyMessage(withHead(), { type: "browser.open", x: 3, y: 1.2, z: 3 }).state;
    expect(s.browser!.pos).toEqual({ x: 3, y: 1.2, z: 3 });
    s = applyMessage(s, { type: "browser.open" }).state;
    expect(s.browser!.pos.x).toBeCloseTo(2.55);
    expect(s.browser!.seq).toBe(1);
    s = applyMessage(s, { type: "browser.open", url: "https://apple.com" }).state;
    expect(s.browser).toMatchObject({ url: "https://apple.com/", seq: 2 });
    expect(s.placements).toEqual([{ kind: "browser" }]);
  });

  test("navigate sets the url, clears the title and always bumps seq; bad addresses are refused", () => {
    let s = opened();
    s = applyMessage(s, { type: "browser.location", title: "Google", url: "https://www.google.com/", seq: 1 }, "headset").state;
    expect(s.browser!.title).toBe("Google");
    s = applyMessage(s, { type: "browser.navigate", url: "https://www.apple.com/mac" }, "headset").state;
    expect(s.browser).toMatchObject({ url: "https://www.apple.com/mac", title: "", seq: 2 });
    const same = applyMessage(s, { type: "browser.navigate", url: "https://www.apple.com/mac" }, "console").state;
    expect(same.browser!.seq).toBe(3);
    for (const url of ["file:///etc/hosts", "javascript:void(0)", "apple.com", "https://x.org/" + "a".repeat(2100)]) {
      const r = applyMessage(s, { type: "browser.navigate", url }, "console");
      expect(r.code).toBe("bad_url");
      expect(r.state).toBe(s);
    }
    expect(applyMessage(s, { type: "browser.open", url: "ftp://x" }).code).toBe("bad_url");
  });

  test("location: only the headset's, only for the current seq, only http(s); moves url and title without a new seq", () => {
    const s = opened();
    const loc = (url: string, title: string, seq = 1) => ({ type: "browser.location" as const, url, title, seq });
    expect(applyMessage(s, loc("https://www.google.com/", "Google"), "console").state).toBe(s);
    // A report for an older seq (the console navigated meanwhile) is dropped.
    expect(applyMessage(s, loc("https://old.example/", "Old", 0), "headset").state).toBe(s);
    for (const url of ["about:blank", "data:text/html,x", "not a url"]) {
      const r = applyMessage(s, loc(url, "x"), "headset");
      expect(r.state).toBe(s);
      expect(r.error).toBeUndefined();
    }
    const t = applyMessage(s, loc("https://www.google.com/", "  Google "), "headset").state;
    expect(t.browser).toMatchObject({ url: "https://www.google.com/", title: "Google", seq: 1 });
    expect(applyMessage(t, loc("https://www.google.com/", "Google"), "headset").state).toBe(t);
    // A link tapped in the page (or a redirect): the url follows the page, seq stays.
    const moved = applyMessage(t, loc("https://en.wikipedia.org/wiki/Fir", "Fir - Wikipedia"), "headset").state;
    expect(moved.browser).toMatchObject({ url: "https://en.wikipedia.org/wiki/Fir", title: "Fir - Wikipedia", seq: 1 });
    expect(moved.placements).toEqual(t.placements);
    // No panel: dropped silently (a late report after close).
    const none = applyMessage(createInitialState(), loc("https://www.google.com/", "Google"), "headset");
    expect(none.error).toBeUndefined();
    expect(none.state.browser).toBeNull();
  });

  test("console count", () => {
    const s = createInitialState();
    expect(s.consoles).toBe(0);
    expect(setConsoleCount(s, 0)).toBe(s);
    expect(setConsoleCount(s, 2).consoles).toBe(2);
    expect(setConsoleCount(s, -1).consoles).toBe(0);
  });

  test("place faces the head and is nudged off walls and tables", () => {
    const table = { id: "t", name: "Table 2", kind: "table" as const, x: 1, y: 0.36, z: 2, w: 1.2, h: 0.72, d: 0.8 };
    let s: RoomState = { ...opened(), landmarks: [table] };
    s = applyMessage(s, { type: "browser.place", x: 1, y: 0.72, z: 2 }, "console").state;
    expect(s.browser!.pos.y - 0.325).toBeCloseTo(0.74);
    s = applyMessage(s, { type: "browser.place", x: 2, y: 1.4, z: 4 }, "console").state;
    expect(s.browser!.pos.z).toBeCloseTo(4 - 0.05);
    expect(-Math.cos(s.browser!.yaw)).toBeCloseTo(-1);
  });

  test("needs a browser; close and undo remove it", () => {
    const s0 = createInitialState();
    for (const m of [
      { type: "browser.navigate", url: "https://a.b" },
      { type: "browser.place", x: 1, y: 1, z: 1 },
      { type: "browser.close" },
    ] as ClientMessage[]) {
      expect(applyMessage(s0, m)).toMatchObject({ error: "No browser", code: "no_browser" });
    }
    const s = opened();
    const closed = applyMessage(s, { type: "browser.close" }).state;
    expect(closed.browser).toBeNull();
    expect(closed.placements).toEqual([]);
    const undone = applyMessage(s, { type: "placement.undo" });
    expect(undone.state.browser).toBeNull();
    expect(applyMessage(undone.state, { type: "placement.undo" }).code).toBe("nothing_to_undo");
  });

  test("room.set keeps the panel inside the new room", () => {
    let s = applyMessage(withHead(), { type: "browser.open", x: 3.4, y: 1.4, z: 3.4 }).state;
    s = reduce(s, { type: "room.set", width: 2, height: 2, depth: 2 });
    const b = s.browser!;
    expect(b.pos.x).toBeLessThanOrEqual(2);
    expect(b.pos.z).toBeLessThanOrEqual(2);
    expect(b.pos.y + b.height / 2).toBeLessThanOrEqual(2);
  });
});
