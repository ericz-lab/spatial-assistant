import { describe, expect, test } from "bun:test";
import type { HandState, RoomState, Vec3 } from "../shared/protocol";
import { FOLLOW_SNAP, initialFollowFilter, stepFollow, type FollowFilter } from "./follow";
import { createInitialState } from "./state";
import { CURSOR_SURFACE_CLEARANCE } from "../shared/coords";

const hand = (tip: Vec3 | null): HandState => ({ indexTip: tip, palm: null, pointing: false, target: null });
const p = (x: number, y = 1, z = 1): Vec3 => ({ x, y, z });

/** A follow session driven by hand-made poses and a fake clock (50 ms per pose by default). */
function session(mode: RoomState["follow"]) {
  let state: RoomState = { ...createInitialState(), follow: mode };
  state.headset = { ...state.headset, connected: true, count: 1 };
  let filter: FollowFilter = initialFollowFilter();
  let now = 0;
  const step = (poseTick: boolean) => {
    const r = stepFollow(filter, state, now, poseTick);
    filter = r.filter;
    state = r.state;
    return state;
  };
  return {
    get state() {
      return state;
    },
    set(patch: Partial<RoomState>) {
      state = { ...state, ...patch };
      return step(false);
    },
    /** One pose: right and left fingertips (null = untracked), then dt ms pass. */
    pose(right: Vec3 | null, left: Vec3 | null = null, dt = 50, head = { pos: p(2, 1.6, 0.5), forward: p(0, 0, 1) }) {
      now += dt;
      state = { ...state, headset: { ...state.headset, head, hands: { left: hand(left), right: hand(right) } } };
      return step(true);
    },
    /** Same pose until the cursor stops moving (smoothing converges). */
    settle(right: Vec3 | null, left: Vec3 | null = null) {
      for (let i = 0; i < 40; i++) this.pose(right, left);
      return state;
    },
  };
}

describe("follow filter", () => {
  test("the first target snaps; later moves are smoothed 0.6 of the way, snapping within 2 mm", () => {
    const s = session("hand");
    s.pose(p(1));
    expect(s.state.cursor).toEqual({ x: 1, y: 1.08, z: 1 });
    expect(s.state.followHand).toBe("right");
    s.pose(p(1.2));
    expect(s.state.cursor.x).toBeCloseTo(1.12);
    s.pose(p(1.2));
    expect(s.state.cursor.x).toBeCloseTo(1.168);
    const end = s.settle(p(1.2));
    expect(end.cursor).toEqual({ x: 1.2, y: 1.08, z: 1 }); // exactly on target, not creeping
    expect(FOLLOW_SNAP).toBe(0.002);
  });

  test("starts on the right hand if tracked, else the left; clamps into the room", () => {
    const s = session("hand");
    s.pose(null, p(3, 0.5, 2));
    expect(s.state.followHand).toBe("left");
    expect(s.state.cursor).toEqual({ x: 3, y: 0.58, z: 2 });
    const t = session("hand");
    t.pose(p(2, 2.49, 1));
    expect(t.state.cursor.y).toBe(2.5);
  });

  test("sticks to one hand; switches only after it has been out of view for 0.5 s", () => {
    const s = session("hand");
    s.settle(p(1));
    // The left hand appears: still the right.
    s.pose(p(1), p(1.3));
    expect(s.state.followHand).toBe("right");
    // The right hand drops out: the cursor waits for it for 0.5 s...
    const waiting = s.state.cursor;
    for (let i = 0; i < 9; i++) s.pose(null, p(1.3)); // 450 ms
    expect(s.state.followHand).toBe("right");
    expect(s.state.cursor).toEqual(waiting);
    // ...then follows the left hand (smoothly, no jump check against the other hand's spot).
    s.pose(null, p(1.3)); // 500 ms
    expect(s.state.followHand).toBe("left");
    expect(s.state.cursor.x).toBeCloseTo(1 + 0.6 * 0.3);
    // The right hand comes back: stays on the left.
    s.pose(p(1), p(1.3));
    expect(s.state.followHand).toBe("left");
  });

  test("a one-tick jump of more than 0.5 m is ignored", () => {
    const s = session("hand");
    s.settle(p(1));
    const before = s.state.cursor;
    s.pose(p(3));
    expect(s.state.cursor).toEqual(before);
    s.pose(p(1.01));
    expect(s.state.cursor.x).toBeCloseTo(1.006);
  });

  test("a jump is accepted once 3 consecutive poses agree (each within 0.15 m)", () => {
    const s = session("hand");
    s.settle(p(1));
    const before = s.state.cursor;
    s.pose(p(3));
    s.pose(p(3.1));
    expect(s.state.cursor).toEqual(before);
    s.pose(p(3.2));
    expect(s.state.cursor.x).toBeCloseTo(1 + 0.6 * 2.2);
    // Disagreeing poses restart the count.
    const t = session("hand");
    t.settle(p(1));
    t.pose(p(3));
    t.pose(p(3.5));
    t.pose(p(3.6));
    expect(t.state.cursor.x).toBe(1);
    t.pose(p(3.7));
    expect(t.state.cursor.x).toBeGreaterThan(2);
  });

  test("a hand back in view after 0.5 s away is picked up where it is, smoothly", () => {
    const s = session("hand");
    s.settle(p(1));
    for (let i = 0; i < 10; i++) s.pose(null);
    expect(s.state.followHand).toBe("right");
    s.pose(p(2.5));
    expect(s.state.cursor.x).toBeCloseTo(1 + 0.6 * 1.5);
  });

  test("head mode: 0.6 m in front of the head at once, then steadied the same way", () => {
    const s = session("off");
    s.pose(null);
    s.set({ follow: "head" }); // applied from the last pose, without waiting
    expect(s.state.cursor.z).toBeCloseTo(1.1);
    expect(s.state.cursor.x).toBeCloseTo(2);
    expect(s.state.followHand).toBeNull();
    const head = (x: number) => ({ pos: p(x, 1.6, 0.5), forward: p(0, 0, 1) });
    s.pose(null, null, 50, head(2.1));
    expect(s.state.cursor.x).toBeCloseTo(2.06);
    const held = s.state.cursor;
    s.pose(null, null, 50, head(3.5)); // glitch
    expect(s.state.cursor).toEqual(held);
  });

  test("turning follow off clears the hand; turning it back on starts afresh", () => {
    const s = session("hand");
    s.settle(p(1));
    s.set({ follow: "off" });
    expect(s.state.followHand).toBeNull();
    const parked = s.state.cursor;
    s.pose(p(2));
    expect(s.state.cursor).toEqual(parked);
    s.set({ follow: "hand" });
    expect(s.state.cursor.x).toBe(2); // snaps to the last pose's fingertip
    expect(s.state.followHand).toBe("right");
  });

  test("other messages (not a pose, same mode) do not move the cursor", () => {
    const s = session("hand");
    s.pose(p(1));
    s.pose(p(1.3));
    const c = s.state.cursor;
    s.set({ bubble: "hi" });
    expect(s.state.cursor).toEqual(c);
  });
});

describe("follow and surfaces", () => {
  test("a fingertip under a table puts the cursor on its top, beside it the cursor follows normally", () => {
    const s = session("hand");
    s.set({ landmarks: [{ id: "t", name: "Table 1", kind: "table", x: 1, y: 0.35, z: 1, w: 0.8, h: 0.7, d: 0.8 }] });
    s.pose(p(1, 0.2, 1));
    expect(s.state.cursor.y).toBeCloseTo(0.7 + CURSOR_SURFACE_CLEARANCE);
    const end = s.settle(p(2.5, 0.2, 1));
    expect(end.cursor).toEqual({ x: 2.5, y: 0.28, z: 1 });
  });
});
