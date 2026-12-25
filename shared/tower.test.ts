import { describe, expect, test } from "bun:test";
import {
  BLOCK_H,
  BLOCK_L,
  BLOCK_W,
  basePlateSize,
  blockHasFallen,
  blockPose,
  footprintOverlapsColumn,
  isClearOfTower,
  isRemovable,
  longAxis,
  newTower,
  placeName,
  removableIds,
  asideCandidates,
  asideCorners,
  asidePose,
  chooseAside,
  finishMove,
  releaseOutcome,
  takenCounts,
  towerTopY,
  roomToTowerLocal,
  slotLetter,
  towerLevels,
  towerLocalToRoom,
  type TowerBase,
  type TowerState,
} from "./tower";
import { localToRoom } from "./chessboard";

const base: TowerBase = { x: 2, y: 0.8, z: 1.5, yaw: 0 };

/** Rotate a vector by a unit quaternion. */
function rotate(q: { x: number; y: number; z: number; w: number }, p: { x: number; y: number; z: number }) {
  const { x, y, z, w } = q;
  const ix = w * p.x + y * p.z - z * p.y;
  const iy = w * p.y + z * p.x - x * p.z;
  const iz = w * p.z + x * p.y - y * p.x;
  const iw = -x * p.x - y * p.y - z * p.z;
  return {
    x: ix * w + iw * -x + iy * -z - iz * -y,
    y: iy * w + iw * -y + iz * -x - ix * -z,
    z: iz * w + iw * -z + ix * -y - iy * -x,
  };
}

describe("geometry", () => {
  test("sizes", () => {
    expect([BLOCK_L, BLOCK_W, BLOCK_H]).toEqual([0.15, 0.05, 0.03]);
    expect(basePlateSize()).toEqual({ side: 0.21, thickness: 0.02 });
    expect(slotLetter(0) + slotLetter(1) + slotLetter(2)).toBe("ABC");
    expect(placeName({ level: 2, slot: 1 })).toBe("3B");
  });

  test("block centres: even levels along x, odd along z", () => {
    const a = blockPose(base, 0, 0);
    expect(a.x).toBeCloseTo(2);
    expect(a.y).toBeCloseTo(0.815);
    expect(a.z).toBeCloseTo(1.45);
    const b = blockPose(base, 1, 2);
    expect(b.x).toBeCloseTo(2.05);
    expect(b.y).toBeCloseTo(0.845);
    expect(b.z).toBeCloseTo(1.5);
  });

  test("local → room uses the chess board's yaw convention, and round-trips", () => {
    const yb = { ...base, yaw: 0.7 };
    const p = towerLocalToRoom(yb, { x: 0.03, y: 0.1, z: -0.02 });
    const c = localToRoom({ x: yb.x, y: yb.y, z: yb.z, yaw: 0.7, cell: 1 }, 0.03, -0.02);
    expect(p.x).toBeCloseTo(c.x, 12);
    expect(p.z).toBeCloseTo(c.z, 12);
    expect(p.y).toBeCloseTo(0.9, 12);
    const l = roomToTowerLocal(yb, p);
    expect(l.x).toBeCloseTo(0.03, 12);
    expect(l.y).toBeCloseTo(0.1, 12);
    expect(l.z).toBeCloseTo(-0.02, 12);
  });

  for (const yaw of [0, 0.4, 2.5]) {
    test(`the quaternion's local x is the long axis, and the block's ends are where the slots say (yaw ${yaw})`, () => {
      const yb = { ...base, yaw };
      for (const level of [0, 1, 2, 7]) {
        const pose = blockPose(yb, level, 0);
        const axis = rotate(pose.q, { x: 1, y: 0, z: 0 });
        const u = longAxis(yb, level);
        expect(axis.x).toBeCloseTo(u.x, 12);
        expect(axis.y).toBeCloseTo(0, 12);
        expect(axis.z).toBeCloseTo(u.z, 12);
        // The long axis is tower-local x on even levels, z on odd levels.
        const lu = roomToTowerLocal({ ...yb, x: 0, y: 0, z: 0 }, u);
        if (level % 2 === 0) expect(Math.abs(lu.x)).toBeCloseTo(1, 12);
        else expect(Math.abs(lu.z)).toBeCloseTo(1, 12);
        // Width axis (local z) points from slot 0 toward slot 2 or the opposite way: across the slots.
        const across = rotate(pose.q, { x: 0, y: 0, z: 1 });
        const p2 = blockPose(yb, level, 2);
        const d = { x: p2.x - pose.x, z: p2.z - pose.z };
        expect(Math.abs(across.x * d.x + across.z * d.z)).toBeCloseTo(2 * BLOCK_W, 12);
      }
    });
  }

  test("new tower: 3 per level, ids by start place, human first", () => {
    const t = newTower(base, 12);
    expect(t.blocks).toHaveLength(36);
    expect(towerLevels(t)).toBe(12);
    expect(t.blocks[4]).toMatchObject({ id: "tb-1-1", level: 1, slot: 1 });
    expect(t).toMatchObject({ turn: "human", status: "playing", phase: "idle", active: null, moves: 0, lastMove: null, endReason: null });
    expect(t.blocks.every((b) => b.takenBy === null)).toBe(true);
    // Without surroundings the pile goes beside the plate on tower-local +x, on the plate's support.
    expect(t.aside.onFloor).toBe(false);
    expect(t.aside.x).toBeCloseTo(2 + 0.105 + 0.04 + 0.075);
    expect(t.aside.z).toBeCloseTo(1.5);
    expect(t.aside.y).toBeCloseTo(0.78);
    expect(t.size).toEqual({ l: 0.15, w: 0.05, h: 0.03 });
    expect(newTower({ ...base, yaw: -Math.PI / 2 }, 3).base.yaw).toBeCloseTo((3 * Math.PI) / 2);
  });
});

/** Mark blocks as taken (as finishing a move does). */
function take(t: TowerState, by: "human" | "ai", ...ids: string[]): TowerState {
  return { ...t, blocks: t.blocks.map((b) => (ids.includes(b.id) ? { ...b, takenBy: by } : b)) };
}

describe("rules", () => {
  test("any block below the top level may be taken, not the top level's, not the active one", () => {
    const t = newTower(base, 4);
    expect(removableIds(t).length).toBe(9);
    expect(isRemovable(t, "tb-2-2")).toBe(true);
    expect(isRemovable(t, "tb-0-0")).toBe(true);
    expect(isRemovable(t, "tb-3-0")).toBe(false);
    expect(isRemovable(t, "nope")).toBe(false);
    expect(isRemovable({ ...t, active: "tb-1-1" }, "tb-1-1")).toBe(false);
  });

  test("taken blocks and a level's last block cannot be taken; the top level stays the top", () => {
    let t = take(newTower(base, 4), "human", "tb-1-1");
    expect(isRemovable(t, "tb-1-1")).toBe(false);
    expect(isRemovable(t, "tb-1-0")).toBe(true);
    t = take(t, "ai", "tb-1-0");
    // Only C is left on level 2 (index 1): it is the last one.
    expect(isRemovable(t, "tb-1-2")).toBe(false);
    expect(removableIds(t)).toHaveLength(6);
    expect(isRemovable(t, "tb-3-1")).toBe(false);
    expect(takenCounts(t)).toEqual({ human: 1, ai: 1 });
    // Taken blocks do not count for the tower top.
    const lifted = { ...t, blocks: t.blocks.map((b) => (b.id === "tb-1-1" ? { ...b, y: 5 } : b)) };
    expect(towerTopY(lifted)).toBeCloseTo(base.y + 4 * BLOCK_H);
  });

  test("finishing a move: taken, counted, the other player's turn; nothing left to take ends it", () => {
    let t = newTower(base, 3);
    t = { ...t, phase: "settling", active: "tb-0-1" };
    t = finishMove(t, "human", "tb-0-1", "down");
    expect(t).toMatchObject({ phase: "idle", active: null, moves: 1, turn: "ai", status: "playing", endReason: null });
    expect(t.lastMove).toEqual({ by: "human", id: "tb-0-1", from: { level: 0, slot: 1 }, put: "down" });
    expect(t.blocks.find((b) => b.id === "tb-0-1")!.takenBy).toBe("human");
    t = finishMove(t, "ai", "tb-1-0", "pile");
    t = finishMove(t, "human", "tb-0-0", "pile");
    expect(t.status).toBe("playing");
    // Level 1 and 2 now each have one block left (level 3 is the top): the AI cannot move and loses.
    t = finishMove(t, "ai", "tb-1-2", "pile");
    expect(t).toMatchObject({ status: "ai_wins", endReason: "no_moves", turn: "human" });
    expect(removableIds(t)).toEqual([]);
    expect(takenCounts(t)).toEqual({ human: 2, ai: 2 });
  });

  test("release outcome: clear of the column drops, above the top or over the pile goes to the pile, inside goes back", () => {
    const t = newTower({ ...base, yaw: 0.3 }, 6);
    const p = blockPose(t.base, 2, 1);
    const u = longAxis(t.base, 2);
    const out = (d: number) => ({ x: p.x + u.x * d, y: p.y, z: p.z + u.z * d });
    expect(releaseOutcome(t, 2, p, "tb-2-1")).toBe("back");
    expect(releaseOutcome(t, 2, out(-0.07), "tb-2-1")).toBe("back"); // centre still over the column
    expect(releaseOutcome(t, 2, out(-0.08), "tb-2-1")).toBe("down"); // centre out: it would tip off, taken
    expect(releaseOutcome(t, 2, out(-0.151), "tb-2-1")).toBe("down");
    // Toward +x (tower-local) it is over the set-aside pile's square: laid on the pile.
    expect(releaseOutcome(t, 2, out(0.151), "tb-2-1")).toBe("pile");
    expect(releaseOutcome(t, 2, { ...out(0.3), y: 2 }, "tb-2-1")).toBe("pile");
    expect(releaseOutcome(t, 2, out(0.5), "tb-2-1")).toBe("down");
    expect(releaseOutcome(t, 2, { ...p, y: t.base.y + 6 * BLOCK_H + BLOCK_H / 2 + 0.001 }, "tb-2-1")).toBe("pile");
  });
});

describe("set-aside pile", () => {
  const plate = (b: TowerBase) => ({ minX: b.x - 0.105, maxX: b.x + 0.105, minZ: b.z - 0.105, maxZ: b.z + 0.105 });

  test("pile poses: 3 per layer, layers crossing, resting on the support", () => {
    const a = asideCandidates({ ...base, yaw: 0.5 })[0]!;
    const p0 = asidePose(a, 0);
    const p3 = asidePose(a, 3);
    expect(p0.y).toBeCloseTo(a.y + BLOCK_H / 2);
    expect(p3.y).toBeCloseTo(a.y + 1.5 * BLOCK_H);
    expect(Math.hypot(asidePose(a, 1).x - a.x, asidePose(a, 1).z - a.z)).toBeCloseTo(0);
    // Every candidate spot leaves a gap to the plate.
    for (const c of asideCandidates(base)) {
      const cs = asideCorners(c);
      const pl = plate(base);
      expect(cs.every((k) => k.x <= pl.minX - 0.039 || k.x >= pl.maxX + 0.039 || k.z <= pl.minZ - 0.039 || k.z >= pl.maxZ + 0.039)).toBe(true);
    }
  });

  test("chooses a side that fits the table top and keeps clear of other things", () => {
    // Table top x 1.8..2.5, z 1.0..2.0: +x fits (centre 2.22, half 0.075 → 2.295 < 2.49).
    const support = { minX: 1.8, maxX: 2.5, minZ: 1.0, maxZ: 2.0, top: 0.78 };
    const env = { room: { width: 4, depth: 4 }, support, obstacles: [] };
    const a = chooseAside(base, { l: 0.15, w: 0.05, h: 0.03 }, env);
    expect(a.onFloor).toBe(false);
    expect(a.x).toBeCloseTo(2.22);
    // A tree (box) on the +x side: the next one that fits (−x needs x ≥ 1.81: 1.78 − 0.075 no; +z: z 1.72+0.075 ok).
    const tree = { minX: 2.15, maxX: 2.5, minY: 0.78, maxY: 1.5, minZ: 1.2, maxZ: 1.8 };
    const b = chooseAside(base, { l: 0.15, w: 0.05, h: 0.03 }, { ...env, obstacles: [tree] });
    expect(b.onFloor).toBe(false);
    expect(b.x).toBeCloseTo(2);
    expect(b.z).toBeCloseTo(1.72);
  });

  test("a full table sends the pile to the floor beside the nearest edge; on the floor it stays in the room", () => {
    const size = { l: 0.15, w: 0.05, h: 0.03 };
    // A table just big enough for the plate.
    const support = { minX: 1.88, maxX: 2.12, minZ: 1.38, maxZ: 1.62, top: 0.78 };
    const a = chooseAside(base, size, { room: { width: 4, depth: 4 }, support, obstacles: [] });
    expect(a.onFloor).toBe(true);
    expect(a.y).toBe(0);
    const cs = asideCorners(a);
    expect(cs.every((c) => c.x < 1.88 || c.x > 2.12 || c.z < 1.38 || c.z > 1.62)).toBe(true);
    // A floor tower against the right wall: the pile is not put through the wall.
    const fb = { x: 3.85, y: 0.02, z: 2, yaw: 0 };
    const f = chooseAside(fb, size, { room: { width: 4, depth: 4 }, support: null, obstacles: [] });
    expect(f.x).toBeCloseTo(3.85 - 0.22);
  });
});

describe("fall and clearance", () => {
  test("fall detection: 1.5 block heights below the level centre", () => {
    const t = newTower(base, 3);
    const b = t.blocks[7]!; // level 2
    expect(blockHasFallen(t, b)).toBe(false);
    expect(blockHasFallen(t, { ...b, y: b.y - 1.4 * BLOCK_H })).toBe(false);
    expect(blockHasFallen(t, { ...b, y: b.y - 1.6 * BLOCK_H })).toBe(true);
  });

  test("clear of the column: no XZ overlap, or above the top", () => {
    const t = newTower({ ...base, yaw: 0.3 }, 6);
    const p = blockPose(t.base, 2, 1);
    expect(footprintOverlapsColumn(t, 2, p)).toBe(true);
    const u = longAxis(t.base, 2);
    const out = (d: number) => ({ x: p.x + u.x * d, y: p.y, z: p.z + u.z * d });
    expect(footprintOverlapsColumn(t, 2, out(0.14))).toBe(true);
    expect(footprintOverlapsColumn(t, 2, out(0.151))).toBe(false);
    expect(isClearOfTower(t, 2, out(0.151), "tb-2-1")).toBe(true);
    expect(isClearOfTower(t, 2, p, "tb-2-1")).toBe(false);
    expect(isClearOfTower(t, 2, { ...p, y: t.base.y + 6 * BLOCK_H + BLOCK_H / 2 + 0.001 }, "tb-2-1")).toBe(true);
  });
});
