import { describe, expect, test } from "bun:test";
import { parseClientMessage, type ClientMessage, type RoomState } from "../shared/protocol";
import { MAX_DECOR, type FrameDecor } from "../shared/decor";
import { applyMessage, createInitialState, reduce } from "./state";
import type { ImageLookup } from "./decor";

const IMG = "0123456789abcdef01234567";
const WIDE = "abcdefabcdefabcdefabcdef";
const images: ImageLookup = (id) => (id === IMG ? { width: 3000, height: 2000 } : id === WIDE ? { width: 4000, height: 500 } : null);

/** Apply raw messages (through parseClientMessage) from the console with the test picture store. */
function run(state: RoomState, ...raws: unknown[]) {
  let s = state;
  // decor-1, decor-2, ...: the smallest number no item in the current state has.
  const makeId = (prefix: string) => {
    let n = 1;
    while (s.decor.some((d) => d.id === `${prefix}${n}`)) n += 1;
    return `${prefix}${n}`;
  };
  let last: ReturnType<typeof applyMessage> = { state };
  for (const raw of raws) {
    const msg = parseClientMessage(raw) as ClientMessage;
    expect(msg).not.toBeNull();
    last = applyMessage(s, msg, "console", makeId, images);
    s = last.state;
  }
  return last;
}

const room = { width: 4, height: 2.5, depth: 5 };
const fresh = (): RoomState => ({ ...createInitialState(), room });
const near = (a: number, b: number) => expect(Math.abs(a - b)).toBeLessThan(1e-9);

describe("decor.add", () => {
  test("snaps to the nearest wall, takes u from x or z, clamps onto the wall, names per kind", () => {
    const r = run(
      fresh(),
      { type: "decor.add", kind: "frame", x: 1.2, y: 1.5, z: 4.8 },
      { type: "decor.add", kind: "wreath", x: 0.1, y: 1.6, z: 2.5 },
      { type: "decor.add", kind: "frame", x: 3.9, y: 2.45, z: 4, size: "large", style: "gold", mat: true },
      { type: "decor.add", kind: "clock", x: 2, y: 1.8, z: 2.5, wall: "front" },
    );
    expect(r.error).toBeUndefined();
    const [a, b, c, d] = r.state.decor;
    expect(a).toEqual({ id: "decor-1", name: "Frame 1", kind: "frame", wall: "back", u: 1.2, y: 1.5, w: a!.w, h: 0.5, d: 0.025, size: "medium", style: "wood", mat: false, image: null, aspect: 0.75 });
    near(a!.w, 0.39);
    expect(b).toMatchObject({ name: "Wreath 1", kind: "wreath", wall: "left", u: 2.5, y: 1.6, w: 0.45, h: 0.45, d: 0.1 });
    // On the right wall (x = 3.9 is closest), u = z; a large portrait mat frame is 0.8 tall so y is clamped to 2.1.
    expect(c).toMatchObject({ name: "Frame 2", wall: "right", u: 4, size: "large", style: "gold", mat: true });
    near(c!.y, 2.5 - 0.4);
    expect(d).toMatchObject({ name: "Clock 1", wall: "front", u: 2, y: 1.8 });
    expect(r.state.placements).toEqual([1, 2, 3, 4].map((i) => ({ kind: "decor", id: `decor-${i}` })));
  });

  test("a frame added with a picture takes its aspect", () => {
    const r = run(fresh(), { type: "decor.add", kind: "frame", x: 2, y: 1.5, z: 5, image: IMG });
    const f = r.state.decor[0] as FrameDecor;
    expect(f.image).toBe(IMG);
    near(f.aspect, 1.5);
    near(f.w, 0.5);
    near(f.h, 0.44 / 1.5 + 0.06);
  });

  test("refusals", () => {
    const one = run(fresh(), { type: "decor.add", kind: "frame", x: 2, y: 1.5, z: 5 }).state;
    expect(run(one, { type: "decor.add", kind: "clock", x: 2.1, y: 1.5, z: 5 })).toMatchObject({
      error: "Overlaps Frame 1 on the back wall: decorations may not overlap",
      code: "decor_overlap",
    });
    // Same spot on another wall is fine.
    expect(run(one, { type: "decor.add", kind: "clock", x: 2, y: 1.5, z: 5, wall: "front" }).error).toBeUndefined();
    expect(run(one, { type: "decor.add", kind: "clock", x: 2, y: 1.5, z: 5, mat: true })).toMatchObject({ code: "not_a_frame" });
    expect(run(one, { type: "decor.add", kind: "frame", x: 1, y: 1, z: 5, image: "ffffffffffffffffffffffff" })).toMatchObject({
      error: "No such picture: upload it to /images first",
      code: "no_image",
    });
    const narrow: RoomState = { ...fresh(), room: { width: 2.5, height: 2.5, depth: 5 } };
    expect(run(narrow, { type: "decor.add", kind: "bunting", x: 1, y: 2, z: 5, size: "large" })).toMatchObject({
      error: "Too big for the back wall: 3.00 m wide, the wall is 2.50 m",
      code: "decor_too_big",
    });
    expect(run(narrow, { type: "decor.add", kind: "bunting", x: 0, y: 2, z: 2.5, size: "large" }).error).toBeUndefined(); // left wall is 5 m
    let full = fresh();
    full = { ...full, decor: Array.from({ length: MAX_DECOR }, (_, i) => ({ ...one.decor[0]!, id: `d${i}`, wall: "front" as const })) };
    expect(run(full, { type: "decor.add", kind: "fu", x: 2, y: 1, z: 5 })).toMatchObject({ error: "Too many decorations: 60 is the most", code: "too_many_decor" });
  });
});

describe("changing one", () => {
  const two = () =>
    run(
      fresh(),
      { type: "decor.add", kind: "frame", x: 1, y: 1.5, z: 5 },
      { type: "decor.add", kind: "knot", x: 3, y: 1.5, z: 5 },
    ).state;

  test("move to another wall, refused onto another item, unknown id", () => {
    const s = two();
    const moved = run(s, { type: "decor.move", id: "decor-1", x: 3.95, y: 1.2, z: 1 });
    expect(moved.state.decor[0]).toMatchObject({ wall: "right", u: 1, y: 1.2 });
    expect(moved.state.placements.length).toBe(2);
    expect(run(s, { type: "decor.move", id: "decor-1", x: 3, y: 1.5, z: 5 })).toMatchObject({ code: "decor_overlap" });
    expect(run(s, { type: "decor.move", id: "nope", x: 3, y: 1.5, z: 5 })).toMatchObject({ error: "No such decoration", code: "no_decor" });
    // Moving onto itself (overlapping its old place) is fine; the same spot changes nothing.
    expect(run(s, { type: "decor.move", id: "decor-1", x: 1.05, y: 1.5, z: 5 }).error).toBeUndefined();
    expect(run(s, { type: "decor.move", id: "decor-1", x: 1, y: 1.5, z: 5 }).state).toBe(s);
  });

  test("resize keeps the centre (clamped) and checks overlap", () => {
    const s = two();
    const r = run(s, { type: "decor.resize", id: "decor-1", size: "small" });
    expect(r.state.decor[0]).toMatchObject({ size: "small", u: 1, y: 1.5, h: 0.3 });
    expect(run(s, { type: "decor.resize", id: "decor-1", size: "medium" }).state).toBe(s);
    // A large knot is 0.85 tall and still clear of the frame 2 m away.
    expect(run(s, { type: "decor.resize", id: "decor-2", size: "large" }).state.decor[1]).toMatchObject({ h: 0.85 });
  });

  test("style and image are for frames only; a picture refits the frame", () => {
    const s = two();
    const st = run(s, { type: "decor.style", id: "decor-1", style: "black", mat: true });
    expect(st.state.decor[0]).toMatchObject({ style: "black", mat: true, h: 0.5 });
    near((st.state.decor[0] as FrameDecor).w, (0.5 - 0.16) * 0.75 + 0.16); // b = 0.03 + 0.05
    expect(run(s, { type: "decor.style", id: "decor-1", style: "wood" }).state).toBe(s);
    expect(run(s, { type: "decor.style", id: "decor-2", style: "gold" })).toMatchObject({ code: "not_a_frame" });
    expect(run(s, { type: "decor.image", id: "decor-2", image: IMG })).toMatchObject({ code: "not_a_frame" });
    expect(run(s, { type: "decor.image", id: "decor-1", image: "ffffffffffffffffffffffff" })).toMatchObject({ code: "no_image" });
    const im = run(s, { type: "decor.image", id: "decor-1", image: WIDE });
    const f = im.state.decor[0] as FrameDecor;
    expect(f.image).toBe(WIDE);
    near(f.aspect, 4); // 8 : 1 is clamped to 4
    near(f.w, 0.5);
    near(f.h, 0.44 / 4 + 0.06);
    // Emptying keeps the shape.
    const empty = run(im.state, { type: "decor.image", id: "decor-1", image: null });
    expect(empty.state.decor[0]).toMatchObject({ image: null, aspect: 4, w: f.w, h: f.h });
  });

  test("a landscape picture that would run into a neighbour is refused", () => {
    const s = run(
      fresh(),
      { type: "decor.add", kind: "frame", x: 1, y: 1.5, z: 5 },
      { type: "decor.add", kind: "frame", x: 1.4, y: 1.5, z: 5 },
    ).state;
    expect(s.decor.length).toBe(2);
    expect(run(s, { type: "decor.image", id: "decor-1", image: IMG })).toMatchObject({ code: "decor_overlap", error: "Overlaps Frame 2 on the back wall: decorations may not overlap" });
  });

  test("remove, clear and placement.undo", () => {
    const s = two();
    const rm = run(s, { type: "decor.remove", id: "decor-1" });
    expect(rm.state.decor.map((d) => d.id)).toEqual(["decor-2"]);
    expect(rm.state.placements).toEqual([{ kind: "decor", id: "decor-2" }]);
    expect(run(s, { type: "decor.remove", id: "decor-1" }, { type: "decor.remove", id: "decor-1" })).toMatchObject({ code: "no_decor" });
    const cl = run(s, { type: "decor.clear" });
    expect(cl.state.decor).toEqual([]);
    expect(cl.state.placements).toEqual([]);
    expect(run(cl.state, { type: "decor.clear" }).state).toBe(cl.state);
    const undone = run(s, { type: "placement.undo" });
    expect(undone.state.decor.map((d) => d.id)).toEqual(["decor-1"]);
    expect(undone.state.placements).toEqual([{ kind: "decor", id: "decor-1" }]);
    // The name freed by the undo is used again.
    expect(run(s, { type: "decor.remove", id: "decor-1" }, { type: "decor.add", kind: "frame", x: 1, y: 1.5, z: 5 }).state.decor[1]!.name).toBe("Frame 1");
  });
});

test("room.set puts decorations back on their walls; reduce() works without a picture store", () => {
  let s = run(
    fresh(),
    { type: "decor.add", kind: "clock", x: 3.8, y: 1.5, z: 5 },
    { type: "decor.add", kind: "stocking", x: 4, y: 1.5, z: 4.5, wall: "right" },
  ).state;
  s = reduce(s, { type: "room.set", width: 3, height: 1.2, depth: 4 });
  expect(s.decor[0]).toMatchObject({ wall: "back", u: 3 - 0.15, y: 1.2 - 0.15 });
  expect(s.decor[1]).toMatchObject({ wall: "right", u: 4 - 0.125, y: 1.2 - 0.225 });
  const t = reduce(s, { type: "decor.add", kind: "frame", x: 1, y: 0.6, z: 0, image: IMG } as ClientMessage);
  expect(t).toBe(s); // no store: no_image, dropped by reduce()
  expect(reduce(s, { type: "decor.add", kind: "fu", x: 1, y: 0.6, z: 0 }).decor.length).toBe(3);
});

test("parseClientMessage routes decor.* through the decor parser", () => {
  expect(parseClientMessage(JSON.stringify({ type: "decor.add", kind: "fu", x: 1, y: 1, z: 1, junk: true }))).toEqual({ type: "decor.add", kind: "fu", x: 1, y: 1, z: 1 });
  expect(parseClientMessage({ type: "decor.add", kind: "vase", x: 1, y: 1, z: 1 })).toBeNull();
  expect(parseClientMessage({ type: "decor.bogus" })).toBeNull();
  expect(createInitialState().decor).toEqual([]);
});
