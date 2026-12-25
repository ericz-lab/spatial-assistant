import { describe, expect, test } from "bun:test";
import type { ClientMessage } from "../shared/protocol";
import { POSE_SOURCE_SILENCE_MS, PoseSourcePicker, poseHasHands } from "./poseSource";

const none = { indexTip: null, palm: null, pointing: false, target: null };
const pose = (hands: boolean): Extract<ClientMessage, { type: "headset.pose" }> => ({
  type: "headset.pose",
  head: { pos: { x: 2, y: 1.2, z: 0 }, forward: { x: 0, y: 0, z: 1 } },
  hands: { left: none, right: hands ? { ...none, indexTip: { x: 1, y: 1, z: 1 } } : none },
});

describe("pose source", () => {
  test("a pose has hands when any indexTip or palm is tracked", () => {
    expect(poseHasHands(pose(false))).toBe(false);
    expect(poseHasHands(pose(true))).toBe(true);
    const palmOnly = pose(false);
    palmOnly.hands.left = { ...none, palm: { x: 1, y: 1, z: 1 } };
    expect(poseHasHands(palmOnly)).toBe(true);
  });

  test("the first sender becomes active; others are ignored while it keeps sending", () => {
    const p = new PoseSourcePicker<string>();
    expect(p.current).toBeNull();
    expect(p.accept("sim", false, 0)).toBe(true);
    expect(p.current).toBe("sim");
    expect(p.accept("other", false, 500)).toBe(false);
    expect(p.accept("sim", false, 1900)).toBe(true);
    expect(p.accept("other", false, 3800)).toBe(false); // sim last sent 1.9 s ago
    expect(p.currentHasHands).toBe(false);
  });

  test("a pose with a tracked hand takes over at once, and keeps it while it sends", () => {
    const p = new PoseSourcePicker<string>();
    p.accept("sim", false, 0);
    expect(p.accept("vp", true, 100)).toBe(true);
    expect(p.current).toBe("vp");
    expect(p.currentHasHands).toBe(true);
    expect(p.accept("sim", false, 200)).toBe(false);
    // Hands leave view: the device stays the source while it keeps sending.
    expect(p.accept("vp", false, 1500)).toBe(true);
    expect(p.accept("sim", false, 1600)).toBe(false);
    expect(p.currentHasHands).toBe(true);
  });

  test("a silent source loses its place after 2 s; a closed one at once", () => {
    const p = new PoseSourcePicker<string>();
    p.accept("vp", true, 0);
    expect(p.accept("sim", false, POSE_SOURCE_SILENCE_MS - 1)).toBe(false);
    expect(p.accept("sim", false, POSE_SOURCE_SILENCE_MS)).toBe(true);
    expect(p.current).toBe("sim");
    expect(p.currentHasHands).toBe(false);
    expect(p.remove("vp")).toBe(false);
    expect(p.remove("sim")).toBe(true);
    expect(p.current).toBeNull();
    expect(p.accept("vp", false, POSE_SOURCE_SILENCE_MS + 10)).toBe(true);
  });
});
