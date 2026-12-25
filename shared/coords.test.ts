import { describe, expect, test } from "bun:test";
import {
  CURSOR_MIN_Y,
  NUDGE_MIN_HEAD_DISTANCE,
  STEP_DISTANCE,
  nudge,
  nudgeVector,
  type Vec3,
  CURSOR_SURFACE_CLEARANCE,
  DEFAULT_ROOM,
  isSurface,
  liftAboveSurfaces,
  placeCursor,
  pointingHit,
  surfaceAt,
  surfaceTop,
  clampLayerCount,
  clampToRoom,
  facingLabel,
  isInView,
  layerCenterZ,
  layerSpan,
  pointInFront,
  rayBoxHit,
  uvToXY,
  xyToUV,
  zToLayer,
} from "./coords";

const room = DEFAULT_ROOM; // 4 x 2.5 x 4

describe("layers", () => {
  test("layer centre follows (i - 0.5) * depth / N", () => {
    expect(layerCenterZ(1, room, 32)).toBeCloseTo(0.0625);
    expect(layerCenterZ(32, room, 32)).toBeCloseTo(3.9375);
    expect(layerCenterZ(21, room, 32)).toBeCloseTo(2.5625);
    expect(layerCenterZ(1, room, 1)).toBeCloseTo(2);
  });

  test("out-of-range layers clamp", () => {
    expect(layerCenterZ(0, room, 32)).toBeCloseTo(layerCenterZ(1, room, 32));
    expect(layerCenterZ(99, room, 32)).toBeCloseTo(layerCenterZ(32, room, 32));
  });

  test("zToLayer inverts layerCenterZ for every layer", () => {
    for (const n of [1, 6, 32, 64]) {
      for (let i = 1; i <= n; i++) {
        expect(zToLayer(layerCenterZ(i, room, n), room, n)).toBe(i);
      }
    }
  });

  test("zToLayer boundaries and outside points", () => {
    expect(zToLayer(0, room, 32)).toBe(1);
    expect(zToLayer(0.125, room, 32)).toBe(2); // slab boundary belongs to the deeper layer
    expect(zToLayer(4, room, 32)).toBe(32);
    expect(zToLayer(-1, room, 32)).toBe(1);
    expect(zToLayer(10, room, 32)).toBe(32);
  });

  test("layer count clamps to 1..64", () => {
    expect(clampLayerCount(0)).toBe(1);
    expect(clampLayerCount(100)).toBe(64);
    expect(clampLayerCount(12.4)).toBe(12);
  });
});

describe("grid uv", () => {
  test("corners", () => {
    expect(uvToXY(0, 0, room)).toEqual({ x: 0, y: 2.5 });
    expect(uvToXY(1, 1, room)).toEqual({ x: 4, y: 0 });
    expect(uvToXY(0.5, 0.5, room)).toEqual({ x: 2, y: 1.25 });
  });

  test("uv is clamped and round-trips", () => {
    expect(uvToXY(-1, 2, room)).toEqual({ x: 0, y: 0 });
    const { u, v } = xyToUV(1, 2, room);
    const back = uvToXY(u, v, room);
    expect(back.x).toBeCloseTo(1);
    expect(back.y).toBeCloseTo(2);
  });
});

describe("head relations", () => {
  const head = { x: 2, y: 1.6, z: 0.5 };
  const intoRoom = { x: 0, y: 0, z: 1 };

  test("facing label: eight horizon sectors plus up/down; front is -z", () => {
    expect(facingLabel({ x: -1, y: 0, z: -1 })).toBe("front left");
    expect(facingLabel({ x: 1, y: 0, z: -1 })).toBe("front right");
    expect(facingLabel({ x: 1, y: -0.3, z: 1 })).toBe("back right");
    expect(facingLabel({ x: -1, y: 0, z: 1 })).toBe("back left");
    // 20° off front is still front; 25° is front right (sector edges at 22.5°).
    expect(facingLabel({ x: Math.sin(0.349), y: 0, z: -Math.cos(0.349) })).toBe("front");
    expect(facingLabel({ x: Math.sin(0.436), y: 0, z: -Math.cos(0.436) })).toBe("front right");
    expect(facingLabel({ x: 0, y: 0.8, z: 0.5 })).toBe("up");
    expect(facingLabel({ x: 0, y: 0, z: -1 })).toBe("front");
    expect(facingLabel(intoRoom)).toBe("back");
    expect(facingLabel({ x: 0.9, y: 0, z: 0.3 })).toBe("right");
    expect(facingLabel({ x: -0.9, y: 0.1, z: 0.3 })).toBe("left");
    expect(facingLabel({ x: 0, y: -1, z: 0.2 })).toBe("down");
  });

  test("in view within 45 degrees", () => {
    expect(isInView(head, intoRoom, { x: 2, y: 1.6, z: 2 })).toBe(true);
    expect(isInView(head, intoRoom, { x: 2.9, y: 1.6, z: 1.5 })).toBe(true); // ~42 deg
    expect(isInView(head, intoRoom, { x: 3.5, y: 1.6, z: 1 })).toBe(false); // ~72 deg
    expect(isInView(head, intoRoom, { x: 2, y: 1.6, z: 0.1 })).toBe(false); // behind
  });

  test("point in front is 0.6 m ahead and clamped", () => {
    const p = pointInFront(head, intoRoom, room);
    expect(p.z).toBeCloseTo(1.1);
    expect(p.x).toBeCloseTo(2);
    const clamped = pointInFront({ x: 2, y: 1.6, z: 0.2 }, { x: 0, y: 0, z: -1 }, room);
    expect(clamped.z).toBe(0);
  });

  test("clampToRoom", () => {
    expect(clampToRoom({ x: -1, y: 9, z: 2 }, room)).toEqual({ x: 0, y: 2.5, z: 2 });
  });
});

describe("rayBoxHit", () => {
  test("from inside, hits the wall it points at", () => {
    const hit = rayBoxHit({ x: 2, y: 1, z: 1 }, { x: 0, y: 0, z: 1 }, room)!;
    expect(hit.z).toBeCloseTo(4);
    expect(hit.x).toBeCloseTo(2);
  });

  test("from inside, pointing down hits the floor", () => {
    const hit = rayBoxHit({ x: 2, y: 1.5, z: 2 }, { x: 0, y: -1, z: 1 }, room)!;
    expect(hit.y).toBeCloseTo(0);
    expect(hit.z).toBeCloseTo(3.5);
  });

  test("from outside, hits the entry face", () => {
    const hit = rayBoxHit({ x: 2, y: 1, z: -2 }, { x: 0, y: 0, z: 1 }, room)!;
    expect(hit.z).toBeCloseTo(0);
  });

  test("misses return null", () => {
    expect(rayBoxHit({ x: 2, y: 1, z: -2 }, { x: 0, y: 0, z: -1 }, room)).toBeNull();
    expect(rayBoxHit({ x: 9, y: 1, z: 1 }, { x: 0, y: 0, z: 1 }, room)).toBeNull();
  });
});

describe("layerSpan", () => {
  test("flat box is just the layer containing z", () => {
    expect(layerSpan(2.5625, 0, room, 32)).toEqual({ first: 21, last: 21 });
  });
  test("a box spans every layer its depth overlaps", () => {
    // 2.1625 .. 2.9625 with 0.125 m layers: layers 18..24.
    expect(layerSpan(2.5625, 0.8, room, 32)).toEqual({ first: 18, last: 24 });
  });
  test("faces on a boundary do not reach the next layer", () => {
    // 1.0 .. 1.5 exactly: layers 9..12.
    expect(layerSpan(1.25, 0.5, room, 32)).toEqual({ first: 9, last: 12 });
  });
  test("clamped to the room", () => {
    expect(layerSpan(2, 5, room, 32)).toEqual({ first: 1, last: 32 });
  });
});

describe("surfaces", () => {
  const table = { name: "Desk", kind: "table", x: 1, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6 };
  const seat = { name: "Seat 1", x: 1.2, y: 0.25, z: 2, w: 0.4, h: 0.5, d: 0.4 };
  const island = { name: "Island", x: 3, y: 0.45, z: 1, w: 1, h: 0.9, d: 1 };

  test("tables and seats by kind, or by the scan's auto names when there is no kind", () => {
    expect(isSurface(table)).toBe(true);
    expect(isSurface({ ...table, kind: "seat" })).toBe(true);
    expect(isSurface({ ...table, kind: "door" })).toBe(false);
    expect(isSurface({ ...table, kind: undefined, name: "Table 3" })).toBe(true);
    expect(isSurface(seat)).toBe(true);
    expect(isSurface({ ...seat, name: "Door 1" })).toBe(false);
    expect(isSurface({ ...seat, name: "Table 0" })).toBe(false);
    expect(isSurface(island)).toBe(false);
    // A kind wins over the name.
    expect(isSurface({ ...seat, kind: "window" })).toBe(false);
  });

  test("surfaceTop and surfaceAt pick the highest top under a point", () => {
    expect(surfaceTop(table)).toBeCloseTo(0.75);
    const lms = [seat, table, island];
    expect(surfaceAt(lms, 1.2, 2)).toBe(table);
    expect(surfaceAt(lms, 0.5, 2.3)).toBe(table); // on the edge
    expect(surfaceAt(lms, 1, 2.5)).toBeNull();
    expect(surfaceAt(lms, 3, 1)).toBeNull(); // the island is not a surface
  });

  test("liftAboveSurfaces raises points inside, under or just above a surface", () => {
    const top = 0.75 + CURSOR_SURFACE_CLEARANCE;
    expect(liftAboveSurfaces({ x: 1, y: 0.3, z: 2 }, [table])).toEqual({ x: 1, y: top, z: 2 });
    expect(liftAboveSurfaces({ x: 1, y: 0.8, z: 2 }, [table]).y).toBeCloseTo(top);
    expect(liftAboveSurfaces({ x: 1, y: 1.2, z: 2 }, [table]).y).toBe(1.2);
    expect(liftAboveSurfaces({ x: 2, y: 0.3, z: 2 }, [table]).y).toBe(0.3);
  });

  test("placeCursor clamps, keeps off the floor, lifts, and stays under the ceiling", () => {
    expect(placeCursor({ x: -1, y: -1, z: 9 }, room, [])).toEqual({ x: 0, y: CURSOR_MIN_Y, z: 4 });
    expect(placeCursor({ x: 1, y: 0, z: 2 }, room, [table]).y).toBeCloseTo(0.75 + CURSOR_SURFACE_CLEARANCE);
    const tall = { ...table, y: 1.25, h: 2.5 };
    expect(placeCursor({ x: 1, y: 0, z: 2 }, room, [tall]).y).toBe(room.height);
  });
});

describe("pointingHit", () => {
  // Desk top at 0.75 m, front edge at z = 1.7, left edge at x = 0.5.
  const desk = { id: "lm-desk", name: "Table 2", kind: "table", x: 1, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6 };
  const door = { id: "lm-door", name: "Door 1", kind: "door", x: 1, y: 1, z: 3, w: 1, h: 2, d: 0.1 };

  test("a ray down onto the desk top lands on the desk, not the floor", () => {
    const h = pointingHit({ x: 0.6, y: 1.3, z: 1.2 }, { x: 0, y: -1, z: 1 }, room, [desk])!;
    expect(h.landmark).toBe(desk);
    expect(h.target.y).toBeCloseTo(0.75);
    expect(h.target.z).toBeCloseTo(1.75);
  });

  test("a ray at the desk's front face lands on that face", () => {
    const h = pointingHit({ x: 1, y: 0.5, z: 0.5 }, { x: 0, y: 0, z: 1 }, room, [desk])!;
    expect(h.landmark?.id).toBe("lm-desk");
    expect(h.target.z).toBeCloseTo(1.7);
  });

  test("the nearest surface wins; misses and non-surfaces fall back to the room box", () => {
    const far = { ...desk, id: "lm-far", z: 3, d: 0.4 };
    expect(pointingHit({ x: 1, y: 0.5, z: 0.5 }, { x: 0, y: 0, z: 1 }, room, [far, desk])!.landmark).toBe(desk);
    const miss = pointingHit({ x: 3, y: 0.5, z: 0.5 }, { x: 0, y: 0, z: 1 }, room, [desk])!;
    expect(miss.landmark).toBeNull();
    expect(miss.target).toEqual({ x: 3, y: 0.5, z: 4 });
    expect(pointingHit({ x: 1, y: 1, z: 0.5 }, { x: 0, y: 0, z: 1 }, room, [door])!.landmark).toBeNull();
    expect(pointingHit({ x: 2, y: 1, z: -2 }, { x: 0, y: 0, z: -1 }, room, [desk])).toBeNull();
    // Behind the fingertip does not count.
    expect(pointingHit({ x: 1, y: 0.5, z: 3 }, { x: 0, y: 0, z: 1 }, room, [desk])!.landmark).toBeNull();
  });
});

describe("nudge", () => {
  const head = { pos: { x: 2, y: 1.6, z: 0.3 }, forward: { x: 0, y: -0.2, z: 1 } };
  const c = { x: 2, y: 1, z: 2 };
  const close = (a: Vec3, b: Vec3) => {
    expect(a.x).toBeCloseTo(b.x);
    expect(a.y).toBeCloseTo(b.y);
    expect(a.z).toBeCloseTo(b.z);
  };

  test("left and right are as the headset wearer sees them", () => {
    close(nudge("right", c, head, room), { x: 2.3, y: 1, z: 2 });
    close(nudge("left", c, head, room), { x: 1.7, y: 1, z: 2 });
    close(nudge("right", c, { pos: { x: 2, y: 1.6, z: 3 }, forward: { x: 0, y: 0, z: -1 } }, room), { x: 1.7, y: 1, z: 2 });
    close(nudge("right", c, { pos: { x: 0.5, y: 1.6, z: 2 }, forward: { x: 1, y: 0, z: 0 } }, room), { x: 2, y: 1, z: 1.7 });
    // Looking straight down falls back to +z forward.
    close(nudge("right", c, { pos: { x: 2, y: 1.6, z: 2 }, forward: { x: 0.01, y: -1, z: 0.02 } }, room), { x: 2.3, y: 1, z: 2 });
    close(nudge("up", c, head, room), { x: 2, y: 1.3, z: 2 });
    close(nudge("down", c, head, room), { x: 2, y: 0.7, z: 2 });
  });

  test("closer and further run along the horizontal head-to-cursor line; closer stops at 0.30 m", () => {
    const p = { x: 2.6, y: 1, z: 1.1 };
    close(nudge("further", p, head, room), { x: 2.78, y: 1, z: 1.34 });
    close(nudge("closer", p, head, room), { x: 2.42, y: 1, z: 0.86 });
    close(nudge("closer", { x: 2, y: 1, z: 0.7 }, head, room), { x: 2, y: 1, z: 0.6 });
    expect(nudgeVector("closer", { x: 2, y: 1, z: 0.6 }, head).length).toBeCloseTo(0);
    expect(nudgeVector("closer", { x: 2, y: 1, z: 0.4 }, head).length).toBe(0);
    close(nudge("further", { x: 2, y: 2, z: 0.31 }, head, room), { x: 2, y: 2, z: 0.61 });
  });

  test("room axes without a headset, clamped into the room", () => {
    close(nudge("left", c, null, room), { x: 1.7, y: 1, z: 2 });
    close(nudge("closer", c, null, room), { x: 2, y: 1, z: 1.7 });
    close(nudge("further", c, null, room), { x: 2, y: 1, z: 2.3 });
    expect(nudge("right", { x: 3.9, y: 1, z: 2 }, null, room).x).toBe(4);
    expect(nudge("up", { x: 2, y: 2.4, z: 2 }, head, room).y).toBe(2.5);
    expect(STEP_DISTANCE).toBe(0.3);
    expect(NUDGE_MIN_HEAD_DISTANCE).toBe(0.3);
  });
});
