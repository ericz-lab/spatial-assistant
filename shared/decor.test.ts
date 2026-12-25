import { describe, expect, test } from "bun:test";
import {
  BUNTING_CORD_SEGMENTS,
  BUNTING_FLAGS,
  BUNTING_FLAG_H,
  BUNTING_SAG,
  DECOR_DIMS,
  DEFAULT_FRAME_ASPECT,
  buntingCord,
  buntingFlags,
  clampOnWall,
  decorAt,
  decorBox,
  decorCenter,
  decorCorners,
  decorDims,
  decorName,
  decorOverlap,
  fitsOnWall,
  frameGeometry,
  nearestWall,
  normalizeDecor,
  parseDecorMessage,
  rayDecorHit,
  refitDecor,
  wallCoords,
  wallNormal,
  wallPoint,
  wallRight,
  type Decor,
  type FrameDecor,
} from "./decor";

const room = { width: 4, height: 2.5, depth: 5 };
const near = (a: number, b: number, eps = 1e-9) => expect(Math.abs(a - b)).toBeLessThan(eps);
const nearV = (a: { x: number; y: number; z: number }, b: { x: number; y: number; z: number }) => {
  near(a.x, b.x);
  near(a.y, b.y);
  near(a.z, b.z);
};

function frame(over: Partial<FrameDecor> = {}): FrameDecor {
  const g = frameGeometry(over.size ?? "medium", over.aspect ?? DEFAULT_FRAME_ASPECT, over.mat ?? false);
  return {
    id: "decor-1",
    name: "Frame 1",
    kind: "frame",
    wall: "back",
    u: 2,
    y: 1.5,
    w: g.w,
    h: g.h,
    d: g.d,
    size: "medium",
    style: "wood",
    mat: false,
    image: null,
    aspect: DEFAULT_FRAME_ASPECT,
    ...over,
  };
}

describe("walls", () => {
  test("normals point into the room and right is the viewer's right facing the wall", () => {
    expect(wallNormal("back")).toEqual({ x: 0, y: 0, z: -1 });
    expect(wallNormal("front")).toEqual({ x: 0, y: 0, z: 1 });
    expect(wallNormal("left")).toEqual({ x: 1, y: 0, z: 0 });
    expect(wallNormal("right")).toEqual({ x: -1, y: 0, z: 0 });
    expect(wallRight("back")).toEqual({ x: 1, y: 0, z: 0 });
    expect(wallRight("front")).toEqual({ x: -1, y: 0, z: 0 });
    expect(wallRight("left")).toEqual({ x: 0, y: 0, z: 1 });
    expect(wallRight("right")).toEqual({ x: 0, y: 0, z: -1 });
    // For every wall, right = (−n.z, 0, n.x) with n the inward normal.
    for (const w of ["back", "front", "left", "right"] as const) {
      const n = wallNormal(w);
      const r = wallRight(w);
      near(r.x, -n.z);
      near(r.z, n.x);
    }
  });

  test("wall points and wall coordinates are inverse", () => {
    expect(wallPoint("back", 1, 1.2, room)).toEqual({ x: 1, y: 1.2, z: 5 });
    expect(wallPoint("front", 1, 1.2, room, 0.1)).toEqual({ x: 1, y: 1.2, z: 0.1 });
    expect(wallPoint("left", 3, 1.2, room, 0.1)).toEqual({ x: 0.1, y: 1.2, z: 3 });
    expect(wallPoint("right", 3, 1.2, room, 0.1)).toEqual({ x: 3.9, y: 1.2, z: 3 });
    for (const w of ["back", "front", "left", "right"] as const) {
      const c = wallCoords(w, wallPoint(w, 0.7, 1.1, room, 0.05), room);
      near(c.u, 0.7);
      near(c.y, 1.1);
      near(c.out, 0.05);
    }
  });

  test("nearest wall", () => {
    expect(nearestWall({ x: 2, y: 1, z: 4.9 }, room)).toBe("back");
    expect(nearestWall({ x: 2, y: 1, z: 0.2 }, room)).toBe("front");
    expect(nearestWall({ x: 0.1, y: 1, z: 2.5 }, room)).toBe("left");
    expect(nearestWall({ x: 3.95, y: 1, z: 2.5 }, room)).toBe("right");
    // Outside the room counts by distance to the plane as well.
    expect(nearestWall({ x: 4.3, y: 1, z: 2.5 }, room)).toBe("right");
    // A tie goes to the back wall first.
    expect(nearestWall({ x: 2, y: 1, z: 2.5 }, { width: 4, height: 2.5, depth: 4 })).toBe("back");
  });

  test("clamping keeps the whole item on the wall, and centres what does not fit", () => {
    expect(clampOnWall("back", 0.1, 2.4, 0.5, 0.4, room)).toEqual({ u: 0.25, y: 2.3 });
    expect(clampOnWall("left", 4.9, 0.1, 0.5, 0.4, room)).toEqual({ u: 4.75, y: 0.2 });
    expect(clampOnWall("back", 1, 1, 5, 0.4, room)).toEqual({ u: 2, y: 1 });
    expect(fitsOnWall("back", 4, 2.5, room)).toBe(true);
    expect(fitsOnWall("back", 4.01, 1, room)).toBe(false);
    expect(fitsOnWall("left", 4.9, 1, room)).toBe(true);
    expect(fitsOnWall("left", 1, 2.6, room)).toBe(false);
  });
});

describe("sizes", () => {
  test("frames keep the long side of their size class and take the picture's aspect in the opening", () => {
    // Medium portrait default (3:4), no mat: h = 0.5, opening 0.44 high.
    const g = frameGeometry("medium", 0.75, false);
    near(g.h, 0.5);
    near(g.openingH, 0.44);
    near(g.openingW, 0.33);
    near(g.w, 0.39);
    near(g.moulding, 0.03);
    expect(g.mat).toBe(0);
    near(g.d, 0.025);
    // Large landscape 3:2 with a mat: w = 0.8, b = 0.04 + 0.07.
    const l = frameGeometry("large", 1.5, true);
    near(l.w, 0.8);
    near(l.openingW, 0.58);
    near(l.openingH, 0.58 / 1.5);
    near(l.h, 0.58 / 1.5 + 0.22);
    near(l.mat, 0.07);
    // Small square.
    const s = frameGeometry("small", 1, false);
    near(s.w, 0.3);
    near(s.h, 0.3);
    // Extreme aspects are clamped to 4 : 1.
    near(frameGeometry("medium", 20, false).openingH, 0.44 / 4);
    near(frameGeometry("medium", -1, false).w, 0.39); // nonsense: the default
  });

  test("other kinds come from the table", () => {
    expect(decorDims("wreath", "medium")).toEqual({ w: 0.45, h: 0.45, d: 0.1 });
    expect(decorDims("bunting", "large")).toEqual({ w: 3, h: 0.42, d: 0.01 });
    // Bunting height is sag + flag height.
    for (const s of ["small", "medium", "large"] as const) near(DECOR_DIMS.bunting[s].h, BUNTING_SAG[s] + BUNTING_FLAG_H);
    const f = decorDims("frame", "small");
    near(f.w, 0.235);
    near(f.h, 0.3);
    near(f.d, 0.02);
  });
});

describe("items", () => {
  test("centre, corners and box on every wall", () => {
    const f = frame({ w: 0.4, h: 0.6, d: 0.03 });
    nearV(decorCenter(f, room), { x: 2, y: 1.5, z: 5 });
    const [tl, tr, br, bl] = decorCorners(f, room);
    nearV(tl, { x: 1.8, y: 1.8, z: 5 });
    nearV(tr, { x: 2.2, y: 1.8, z: 5 });
    nearV(br, { x: 2.2, y: 1.2, z: 5 });
    nearV(bl, { x: 1.8, y: 1.2, z: 5 });
    expect(decorBox(f, room)).toEqual({ min: { x: 1.8, y: 1.2, z: 4.97 }, max: { x: 2.2, y: 1.8, z: 5 } });
    // Front wall: facing it, the viewer's left is +x.
    const ff = { ...f, wall: "front" as const };
    nearV(decorCorners(ff, room)[0], { x: 2.2, y: 1.8, z: 0 });
    // Left wall: facing it, right is +z.
    const fl = { ...f, wall: "left" as const, u: 3 };
    nearV(decorCorners(fl, room)[1], { x: 0, y: 1.8, z: 3.2 });
    const bl2 = decorBox(fl, room);
    near(bl2.min.x, 0);
    near(bl2.max.x, 0.03);
    near(bl2.min.z, 2.8);
    // Right wall: right is −z.
    const fr = { ...f, wall: "right" as const, u: 3 };
    nearV(decorCorners(fr, room)[1], { x: 4, y: 1.8, z: 2.8 });
  });

  test("overlap is per wall, touching is fine", () => {
    const a = frame({ w: 0.4, h: 0.4 });
    expect(decorOverlap(a, { ...a, u: 2.39 })).toBe(true);
    expect(decorOverlap(a, { ...a, u: 2.4 })).toBe(false);
    expect(decorOverlap(a, { ...a, y: 1.1 })).toBe(false);
    expect(decorOverlap(a, { ...a, wall: "front" })).toBe(false);
  });

  test("hit test: a point on or near the item, newest first", () => {
    const a = frame({ id: "a", w: 0.4, h: 0.4 });
    const b = frame({ id: "b", w: 0.4, h: 0.4, u: 2.3 });
    expect(decorAt([a, b], room, { x: 2.25, y: 1.5, z: 4.99 })?.id).toBe("b");
    expect(decorAt([a, b], room, { x: 1.9, y: 1.5, z: 4.99 })?.id).toBe("a");
    expect(decorAt([a, b], room, { x: 1.9, y: 1.5, z: 4.5 })).toBeNull();
    expect(decorAt([a, b], room, { x: 1.79, y: 1.5, z: 5 })?.id).toBe("a"); // within the 2 cm tolerance
    expect(decorAt([a, b], room, { x: 1.79, y: 1.5, z: 5 }, 0)).toBeNull();
  });

  test("ray hit on the front face", () => {
    const a = frame({ id: "a", w: 0.4, h: 0.4, d: 0.03 });
    const c = frame({ id: "c", wall: "left", u: 2.5, w: 0.4, h: 0.4, d: 0.03 });
    const hit = rayDecorHit({ x: 2, y: 1.5, z: 1 }, { x: 0, y: 0, z: 2 }, [a, c], room)!;
    expect(hit.item.id).toBe("a");
    near(hit.dist, 3.97);
    nearV(hit.point, { x: 2, y: 1.5, z: 4.97 });
    near(hit.u, 2);
    // Toward the left wall.
    const h2 = rayDecorHit({ x: 2, y: 1.5, z: 2.6 }, { x: -1, y: 0, z: 0 }, [a, c], room)!;
    expect(h2.item.id).toBe("c");
    near(h2.dist, 1.97);
    near(h2.u, 2.6);
    // Misses: beside it, going away, parallel.
    expect(rayDecorHit({ x: 3, y: 1.5, z: 1 }, { x: 0, y: 0, z: 1 }, [a], room)).toBeNull();
    expect(rayDecorHit({ x: 2, y: 1.5, z: 1 }, { x: 0, y: 0, z: -1 }, [a], room)).toBeNull();
    expect(rayDecorHit({ x: 2, y: 1.5, z: 1 }, { x: 1, y: 0, z: 0 }, [a], room)).toBeNull();
  });

  test("names count per kind", () => {
    expect(decorName("frame", [])).toBe("Frame 1");
    expect(decorName("frame", [{ name: "Frame 1" }, { name: "Wreath 1" }])).toBe("Frame 2");
    expect(decorName("knot", [{ name: "Frame 1" }])).toBe("Chinese Knot 1");
    expect(decorName("fu", [{ name: "Fu Sign 2" }])).toBe("Fu Sign 1");
  });

  test("bunting cord sags in the middle and the flags hang from it", () => {
    const b: Decor = { id: "b", name: "Bunting 1", kind: "bunting", wall: "back", u: 2, y: 2, size: "medium", ...decorDims("bunting", "medium") };
    const cord = buntingCord(b, room);
    expect(cord.length).toBe(BUNTING_CORD_SEGMENTS + 1);
    nearV(cord[0]!, { x: 1, y: 2.17, z: 5 });
    nearV(cord[BUNTING_CORD_SEGMENTS]!, { x: 3, y: 2.17, z: 5 });
    nearV(cord[BUNTING_CORD_SEGMENTS / 2]!, { x: 2, y: 2.01, z: 5 });
    const flags = buntingFlags(b, room);
    expect(flags.length).toBe(BUNTING_FLAGS.medium);
    expect(flags[0]!.color).toBe("#d62828");
    expect(flags[5]!.color).toBe("#d62828");
    // The first flag is centred at s = −1 + 1/12; its top corners are on the cord, its tip 0.18 below.
    near(flags[0]!.topLeft.x, 1 + 1 / 12 - 0.07);
    near(flags[0]!.topRight.x, 1 + 1 / 12 + 0.07);
    const s = -1 + 1 / 12;
    const cy = 2.17 - 0.16 * (1 - s * s);
    near(flags[0]!.tip.y, cy - 0.18);
    near(flags[0]!.tip.x, 1 + 1 / 12);
    // The lowest point of the bunting is at the bottom of the box.
    const low = Math.min(...flags.map((f) => f.tip.y));
    expect(low).toBeGreaterThanOrEqual(b.y - b.h / 2 - 1e-9);
    // On the front wall the first flag (viewer's left) is at the larger x.
    const fb = buntingFlags({ ...b, wall: "front" }, room);
    expect(fb[0]!.tip.x).toBeGreaterThan(2.5);
  });

  test("refit and normalise recompute the size and clamp onto the wall", () => {
    const f = refitDecor(frame({ u: 0, y: 3, w: 9, h: 9 }), room);
    near(f.w, 0.39);
    near(f.u, 0.195);
    near(f.y, 2.25);
    const raw = { id: "x", name: "Clock 1", kind: "clock", wall: "right", u: 10, y: 1.4, size: "large", w: 1 };
    expect(normalizeDecor(raw, room)).toEqual({ id: "x", name: "Clock 1", kind: "clock", wall: "right", u: 4.8, y: 1.4, w: 0.4, h: 0.4, d: 0.05, size: "large" });
    const fr = normalizeDecor({ id: "f", name: "Frame 1", kind: "frame", wall: "back", u: 2, y: 1.5, style: "neon", image: "../x", aspect: 1.5, mat: true }, room) as FrameDecor;
    expect(fr.style).toBe("wood");
    expect(fr.image).toBeNull();
    expect(fr.mat).toBe(true);
    expect(fr.size).toBe("medium");
    near(fr.w, 0.5);
    for (const bad of [null, [], { id: "", name: "n", kind: "clock", wall: "back", u: 1, y: 1 }, { id: "a", name: "n", kind: "vase", wall: "back", u: 1, y: 1 }, { id: "a", name: "n", kind: "clock", wall: "floor", u: 1, y: 1 }, { id: "a", name: "n", kind: "clock", wall: "back", u: "1", y: 1 }]) {
      expect(normalizeDecor(bad, room)).toBeNull();
    }
  });
});

describe("messages", () => {
  const img = "0123456789abcdef01234567";
  test("well-formed messages parse, extra fields dropped", () => {
    expect(parseDecorMessage({ type: "decor.add", kind: "frame", x: 1, y: 1.5, z: 4.9, size: "large", style: "gold", mat: true, image: img, extra: 1 })).toEqual({
      type: "decor.add", kind: "frame", x: 1, y: 1.5, z: 4.9, size: "large", style: "gold", mat: true, image: img,
    });
    expect(parseDecorMessage({ type: "decor.add", kind: "fu", x: 1, y: 1.5, z: 4.9, wall: "left", image: null })).toEqual({ type: "decor.add", kind: "fu", x: 1, y: 1.5, z: 4.9, wall: "left" });
    expect(parseDecorMessage({ type: "decor.move", id: "d1", x: 1, y: 1, z: 1 })).toEqual({ type: "decor.move", id: "d1", x: 1, y: 1, z: 1 });
    expect(parseDecorMessage({ type: "decor.resize", id: "d1", size: "small" })).toEqual({ type: "decor.resize", id: "d1", size: "small" });
    expect(parseDecorMessage({ type: "decor.style", id: "d1", mat: false })).toEqual({ type: "decor.style", id: "d1", mat: false });
    expect(parseDecorMessage({ type: "decor.image", id: "d1", image: null })).toEqual({ type: "decor.image", id: "d1", image: null });
    expect(parseDecorMessage({ type: "decor.image", id: "d1", image: img })).toEqual({ type: "decor.image", id: "d1", image: img });
    expect(parseDecorMessage({ type: "decor.remove", id: "d1" })).toEqual({ type: "decor.remove", id: "d1" });
    expect(parseDecorMessage({ type: "decor.clear" })).toEqual({ type: "decor.clear" });
  });

  test("malformed ones are null", () => {
    const bad: Record<string, unknown>[] = [
      { type: "decor.add", kind: "vase", x: 1, y: 1, z: 1 },
      { type: "decor.add", kind: "frame", x: 1, y: 1 },
      { type: "decor.add", kind: "frame", x: 1, y: 1, z: 1, wall: "floor" },
      { type: "decor.add", kind: "frame", x: 1, y: 1, z: 1, size: "huge" },
      { type: "decor.add", kind: "frame", x: 1, y: 1, z: 1, style: "neon" },
      { type: "decor.add", kind: "frame", x: 1, y: 1, z: 1, mat: "yes" },
      { type: "decor.add", kind: "frame", x: 1, y: 1, z: 1, image: "../../etc/passwd" },
      { type: "decor.move", id: "", x: 1, y: 1, z: 1 },
      { type: "decor.move", id: "d", x: 1, y: Infinity, z: 1 },
      { type: "decor.resize", id: "d" },
      { type: "decor.style", id: "d" },
      { type: "decor.image", id: "d" },
      { type: "decor.image", id: "d", image: "ABCDEF0123456789abcdef01" },
      { type: "decor.remove" },
      { type: "decor.spin" },
    ];
    for (const m of bad) expect(parseDecorMessage(m)).toBeNull();
  });
});
