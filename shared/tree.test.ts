import { describe, expect, test } from "bun:test";
import {
  DEFAULT_TREE_HEIGHT_FLOOR,
  DEFAULT_TREE_HEIGHT_SURFACE,
  FOLIAGE_RADIUS,
  MAX_ORNAMENT_T,
  MAX_TREE_HEIGHT,
  MIN_TREE_HEIGHT,
  STAR_LIFT,
  TREE_TOTAL,
  TRUNK_HEIGHT,
  coneSpot,
  pointingTreeHit,
  rayFoliageHit,
  foliageRadius,
  WIRE_MAX_SPAN,
  WIRE_SEGMENTS,
  conePoint,
  lightCounts,
  ornamentCounts,
  treeWires,
  wirePath,
  type TreeOrnament,
  ornamentPosition,
  placeTree,
  starPosition,
  type TreePose,
  treeName,
  treesOverlap,
  overlappingTree,
} from "./tree";

const tree: TreePose = { base: { x: 2, y: 0, z: 2 }, height: 1.5 };
const room = { width: 4, height: 2.5, depth: 4 };
const table = { name: "Table 1", kind: "table", x: 1, y: 0.36, z: 1, w: 1.2, h: 0.72, d: 0.8 };

describe("tree shape", () => {
  test("foliage radius shrinks linearly from the bottom to the tip", () => {
    expect(foliageRadius(1.5, 0)).toBeCloseTo(FOLIAGE_RADIUS * 1.5);
    expect(foliageRadius(1.5, 0.5)).toBeCloseTo(FOLIAGE_RADIUS * 0.75);
    expect(foliageRadius(1.5, 1)).toBe(0);
    expect(foliageRadius(1.5, 2)).toBe(0);
  });

  test("angle 0 faces the front (−z), π/2 the right (+x); t runs from the foliage bottom to the tip", () => {
    const r0 = FOLIAGE_RADIUS * 1.5;
    const front = ornamentPosition(tree, 0, 0);
    expect(front.x).toBeCloseTo(2);
    expect(front.z).toBeCloseTo(2 - r0);
    expect(front.y).toBeCloseTo(TRUNK_HEIGHT * 1.5);
    const right = ornamentPosition(tree, Math.PI / 2, 0.5);
    expect(right.x).toBeCloseTo(2 + r0 / 2);
    expect(right.z).toBeCloseTo(2);
    expect(right.y).toBeCloseTo(TRUNK_HEIGHT * 1.5 + 0.5 * (1.5 - TRUNK_HEIGHT * 1.5));
    const back = ornamentPosition(tree, Math.PI, 0);
    expect(back.z).toBeCloseTo(2 + r0);
    // t is clamped below the star.
    expect(ornamentPosition(tree, 0, 1).y).toBeCloseTo(ornamentPosition(tree, 0, MAX_ORNAMENT_T).y);
  });

  test("coneSpot inverts ornamentPosition", () => {
    for (const [a, t] of [
      [0.3, 0.1],
      [2.5, 0.6],
      [5.9, 0.8],
    ] as const) {
      const s = coneSpot(tree, ornamentPosition(tree, a, t));
      expect(s.angle).toBeCloseTo(a);
      expect(s.t).toBeCloseTo(t);
    }
  });

  test("star above the tip", () => {
    expect(starPosition(tree)).toEqual({ x: 2, y: 1.5 * (1 + STAR_LIFT), z: 2 });
  });

  test("the wire between two lights runs on the cone, the short way round, and sags", () => {
    const a = { angle: 6.1, t: 0.4 };
    const b = { angle: 0.4, t: 0.42 };
    const w = wirePath(tree, a, b)!;
    expect(w.length).toBe(WIRE_SEGMENTS + 1);
    expect(w[0]).toEqual(ornamentPosition(tree, a.angle, a.t));
    expect(w[WIRE_SEGMENTS]).toEqual(ornamentPosition(tree, b.angle, b.t));
    // Every point is on the cone surface.
    for (const p of w) {
      const s = coneSpot(tree, p);
      const q = conePoint(tree, s.angle, s.t);
      expect(Math.hypot(q.x - p.x, q.z - p.z)).toBeLessThan(1e-9);
    }
    // Shortest way round: through angle 0 (the front), not round the back.
    const mid = w[WIRE_SEGMENTS / 2]!;
    expect(mid.z).toBeLessThan(2);
    expect(Math.abs(mid.x - 2)).toBeLessThan(0.1);
    // Sags: the middle is lower than both ends.
    expect(mid.y).toBeLessThan(Math.min(w[0]!.y, w[WIRE_SEGMENTS]!.y));
  });

  test("no wire between lights more than WIRE_MAX_SPAN·h apart; wires follow the hanging order", () => {
    expect(wirePath(tree, { angle: 0, t: 0.1 }, { angle: Math.PI, t: 0.1 })).toBeNull();
    // Just inside the limit: a wire.
    const far = WIRE_MAX_SPAN * 1.5 * 0.99;
    const r = FOLIAGE_RADIUS * 1.5 * 0.8;
    const half = Math.asin(far / 2 / r);
    expect(wirePath(tree, { angle: 0, t: 0.2 }, { angle: 2 * half, t: 0.2 })).not.toBeNull();
    const L = (id: string, angle: number, t: number): TreeOrnament => ({ id, kind: "light", color: "warm", angle, t });
    const ball: TreeOrnament = { id: "b", kind: "ball", color: "red", angle: 0.1, t: 0.3 };
    // l1–l2 close (a wire, the ball between them does not break the string), l2–l3 across the tree (none), l3–l4 close.
    const ornaments = [L("l1", 0, 0.3), ball, L("l2", 0.3, 0.32), L("l3", Math.PI + 0.3, 0.1), L("l4", Math.PI + 0.5, 0.12)];
    const wires = treeWires({ ...tree, ornaments });
    expect(wires.length).toBe(2);
    expect(wires[0]![0]).toEqual(ornamentPosition(tree, 0, 0.3));
    expect(wires[1]![0]).toEqual(ornamentPosition(tree, Math.PI + 0.3, 0.1));
  });

  test("ball and light counts in palette order", () => {
    const o = (color: "red" | "gold" | "blue", id: string): TreeOrnament => ({ id, kind: "ball", color, angle: 0, t: 0 });
    const l = (color: "warm" | "red" | "pink", id: string): TreeOrnament => ({ id, kind: "light", color, angle: 0, t: 0 });
    const all = [o("blue", "1"), o("red", "2"), l("pink", "5"), o("red", "3"), o("gold", "4"), l("red", "6"), l("warm", "7")];
    expect(ornamentCounts(all)).toEqual([
      { color: "red", count: 2 },
      { color: "gold", count: 1 },
      { color: "blue", count: 1 },
    ]);
    expect(lightCounts(all)).toEqual([
      { color: "warm", count: 1 },
      { color: "red", count: 1 },
      { color: "pink", count: 1 },
    ]);
  });
});

describe("placeTree", () => {
  test("on the floor: y 0 and the floor default height, whatever y was sent", () => {
    const p = placeTree({ x: 3, y: 1.2, z: 3 }, room, [table]);
    expect(p).toEqual({ base: { x: 3, y: 0, z: 3 }, height: DEFAULT_TREE_HEIGHT_FLOOR });
  });

  test("over a table: on its top with the table default height", () => {
    const p = placeTree({ x: 1.1, y: 0.1, z: 1 }, room, [table]);
    expect(p.base.y).toBeCloseTo(0.72);
    expect(p.height).toBe(DEFAULT_TREE_HEIGHT_SURFACE);
  });

  test("height clamped to range and under the ceiling; foliage kept off the walls", () => {
    expect(placeTree({ x: 2, y: 0, z: 2, height: 0.05 }, room, []).height).toBe(MIN_TREE_HEIGHT);
    expect(placeTree({ x: 2, y: 0, z: 2, height: 9 }, room, []).height).toBeCloseTo(Math.min(MAX_TREE_HEIGHT, 2.5 / TREE_TOTAL));
    const corner = placeTree({ x: 0, y: 0, z: 3.99 }, room, []);
    const r = FOLIAGE_RADIUS * corner.height;
    expect(corner.base.x).toBeCloseTo(r);
    expect(corner.base.z).toBeCloseTo(4 - r);
    // A room narrower than the tree: centred.
    expect(placeTree({ x: 0.1, y: 0, z: 2 }, { width: 0.8, height: 2.5, depth: 4 }, []).base.x).toBe(0.4);
  });

  test("moving keeps the height on the same kind of support, else takes the new default", () => {
    const cur = { base: { x: 3, y: 0, z: 3 }, height: 1.2 };
    expect(placeTree({ x: 2.5, y: 0, z: 2.5 }, room, [table], cur).height).toBe(1.2);
    expect(placeTree({ x: 1, y: 0, z: 1 }, room, [table], cur).height).toBe(DEFAULT_TREE_HEIGHT_SURFACE);
    expect(placeTree({ x: 1, y: 0, z: 1, height: 0.8 }, room, [table], cur).height).toBe(0.8);
  });
});

describe("several trees", () => {
  test("treeName takes the smallest free number", () => {
    expect(treeName([])).toBe("Tree 1");
    expect(treeName([{ name: "Tree 1" }, { name: "Tree 3" }])).toBe("Tree 2");
    expect(treeName([{ name: "Tree 2" }, { name: "Tree 1" }])).toBe("Tree 3");
  });

  test("trees overlap when their foliage footprints meet and their heights overlap", () => {
    const a: TreePose = { base: { x: 2, y: 0, z: 2 }, height: 1.5 }; // radius 0.54
    const at = (x: number, z: number, y = 0, height = 1.5): TreePose => ({ base: { x, y, z }, height });
    expect(treesOverlap(a, at(3, 2))).toBe(true); // 1.0 < 1.08
    expect(treesOverlap(a, at(3.08, 2))).toBe(false); // touching
    expect(treesOverlap(a, at(2.6, 2.6))).toBe(true); // 0.85 diagonal
    expect(treesOverlap(a, at(2.5, 2, 0, 0.5))).toBe(true); // a small one under the branches
    // Above the big tree's star: no overlap (a tree on a high shelf).
    expect(treesOverlap(a, at(2.5, 2, 1.5 * TREE_TOTAL, 0.5))).toBe(false);
    expect(treesOverlap(a, at(2.5, 2, 1.5 * TREE_TOTAL - 0.1, 0.5))).toBe(true);
    expect(overlappingTree(at(2.2, 2), [{ ...at(0.5, 0.5), name: "Tree 1" }, { ...a, name: "Tree 2" }])?.name).toBe("Tree 2");
    expect(overlappingTree(at(3.5, 3.5), [a])).toBeUndefined();
  });
});

describe("pointing at a tree", () => {
  const tree = { id: "tree-1", base: { x: 2, y: 0, z: 2 }, height: 1.5 };
  const midY = 0.18 + 0.5 * (1.5 - 0.18); // t 0.5

  test("a level ray from the front meets the front of the cone at that height", () => {
    const h = rayFoliageHit({ x: 2, y: midY, z: 0 }, { x: 0, y: 0, z: 1 }, tree)!;
    expect(h).not.toBeNull();
    expect(h.point.z).toBeCloseTo(2 - foliageRadius(1.5, 0.5), 6);
    const sp = coneSpot(tree, h.point);
    expect(sp.angle).toBeCloseTo(0, 6);
    expect(sp.t).toBeCloseTo(0.5, 6);
  });

  test("misses above the tip, beside the cone and from inside the foliage", () => {
    expect(rayFoliageHit({ x: 2, y: 1.6, z: 0 }, { x: 0, y: 0, z: 1 }, tree)).toBeNull();
    expect(rayFoliageHit({ x: 3, y: midY, z: 0 }, { x: 0, y: 0, z: 1 }, tree)).toBeNull();
    expect(rayFoliageHit({ x: 2, y: midY, z: 2 }, { x: 0, y: 0, z: 1 }, tree)).toBeNull();
    // Pointing away from the tree.
    expect(rayFoliageHit({ x: 2, y: midY, z: 0 }, { x: 0, y: 0, z: -1 }, tree)).toBeNull();
  });

  test("a ray from below meets the bottom disc (t 0)", () => {
    const h = rayFoliageHit({ x: 2.1, y: 0.05, z: 2 }, { x: 0, y: 1, z: 0 }, { ...tree, base: { x: 2, y: 0, z: 2 } });
    // The trunk is not counted, the disc at y0 = 0.18 is.
    expect(h!.point.y).toBeCloseTo(0.18, 6);
    expect(coneSpot(tree, h!.point).t).toBe(0);
  });

  test("from the far side (the live case: the user stood behind the tree) the spot is on the user's side", () => {
    const live = { id: "tree-9", base: { x: 3.08, y: 0, z: 7.66 }, height: 1.5 };
    const tip = { x: 2.4, y: 1.2, z: 9.0 };
    const toTrunk = { x: 3.08 - tip.x, y: 0.7 - tip.y, z: 7.66 - tip.z };
    const target = { x: tip.x + toTrunk.x * 3, y: tip.y + toTrunk.y * 3, z: tip.z + toTrunk.z * 3 };
    const hit = pointingTreeHit(tip, target, [live])!;
    expect(hit.tree.id).toBe("tree-9");
    // Angle π faces the far wall (+z), where the user is.
    expect(Math.cos(hit.spot.angle)).toBeLessThan(0);
  });

  test("the nearest tree wins, and a target in front of the tree wins over it", () => {
    const far = { id: "far", base: { x: 2, y: 0, z: 3.5 }, height: 1.5 };
    const tip = { x: 2, y: midY, z: 0.2 };
    const hit = pointingTreeHit(tip, { x: 2, y: midY, z: 4 }, [far, tree])!;
    expect(hit.tree.id).toBe("tree-1");
    expect(pointingTreeHit(tip, { x: 2, y: midY, z: 1 }, [tree])).toBeNull();
    expect(pointingTreeHit(tip, tip, [tree])).toBeNull();
  });
});
