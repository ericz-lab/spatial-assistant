import { expect, test } from "bun:test";
import { parseClientMessage } from "./protocol";
import {
  BALLS,
  DICE_CUP,
  DIE,
  DIE_FACES,
  DIE_PIPS,
  cupInnerRadius,
  diceGrabId,
  diceSlots,
  dieRotationFor,
  dieValue,
  nameFor,
  parsePropMessage,
  qmul,
  rotate,
  spawnPoint,
  type DiceSet,
} from "./props";

const room = { width: 4, height: 2.5, depth: 4 };

test("prop and dice messages parse, with their options checked", () => {
  expect(parseClientMessage({ type: "prop.add", kind: "ball", x: 1, y: 1, z: 1 })).toEqual({ type: "prop.add", kind: "ball", x: 1, y: 1, z: 1 });
  expect(parseClientMessage({ type: "prop.add", kind: "ball", variant: "tennis", x: 1, y: 1, z: 1, extra: 3 })).toEqual({
    type: "prop.add",
    kind: "ball",
    variant: "tennis",
    x: 1,
    y: 1,
    z: 1,
  });
  expect(parseClientMessage({ type: "prop.add", kind: "ball", variant: "rugby", x: 1, y: 1, z: 1 })).toBeNull();
  expect(parseClientMessage({ type: "prop.add", kind: "cube", x: 1, y: 1, z: 1 })).toBeNull();
  expect(parseClientMessage({ type: "prop.add", kind: "balloon", color: "gold", shape: "heart", gas: "air", x: 1, y: 1, z: 1 })).toEqual({
    type: "prop.add",
    kind: "balloon",
    color: "gold",
    shape: "heart",
    gas: "air",
    x: 1,
    y: 1,
    z: 1,
  });
  expect(parseClientMessage({ type: "prop.add", kind: "balloon", color: "black", x: 1, y: 1, z: 1 })).toBeNull();
  expect(parseClientMessage({ type: "prop.add", kind: "balloon", x: 1, y: Infinity, z: 1 })).toBeNull();
  expect(parseClientMessage({ type: "prop.remove", id: "prop-1" })).toEqual({ type: "prop.remove", id: "prop-1" });
  expect(parseClientMessage({ type: "prop.remove", id: "" })).toBeNull();
  expect(parseClientMessage({ type: "props.clear" })).toEqual({ type: "props.clear" });
  expect(parseClientMessage({ type: "prop.toss", id: "prop-1" })).toEqual({ type: "prop.toss", id: "prop-1" });
  expect(parseClientMessage({ type: "prop.grab", id: "dice-1.cup", hand: "left" })).toEqual({ type: "prop.grab", id: "dice-1.cup", hand: "left" });
  expect(parseClientMessage({ type: "prop.grab", id: "prop-1", hand: "both" })).toBeNull();
  expect(parseClientMessage({ type: "prop.release", hand: "right" })).toEqual({ type: "prop.release", hand: "right" });
  expect(parseClientMessage({ type: "prop.release" })).toBeNull();
  expect(parseClientMessage({ type: "dice.place", x: 1, y: 0, z: 1, count: 3 })).toEqual({ type: "dice.place", x: 1, y: 0, z: 1, count: 3 });
  expect(parseClientMessage({ type: "dice.place", x: 1, y: 0, z: 1 })).toEqual({ type: "dice.place", x: 1, y: 0, z: 1 });
  for (const count of [0, 7, 2.5, "3"]) expect(parseClientMessage({ type: "dice.place", x: 1, y: 0, z: 1, count })).toBeNull();
  for (const type of ["dice.shake", "dice.lift", "dice.cover", "dice.remove"]) {
    expect(parseClientMessage({ type, set: "dice-1" })).toEqual({ type, set: "dice-1" } as never);
    expect(parseClientMessage({ type })).toBeNull();
  }
  expect(parsePropMessage({ type: "tree.place", x: 1, y: 1, z: 1 })).toBeNull();
});

test("the die table: opposite faces sum to 7, the 1-2-3 corner runs counterclockwise, pips match their value", () => {
  const byValue = new Map(DIE_FACES.map((f) => [f.value, f]));
  for (const f of DIE_FACES) {
    const o = byValue.get(7 - f.value)!;
    expect(f.normal.x + o.normal.x).toBe(0);
    expect(f.normal.y + o.normal.y).toBe(0);
    expect(f.normal.z + o.normal.z).toBe(0);
    expect(DIE_PIPS[f.value]!.length).toBe(f.value);
  }
  // Room frame: x right, y up, z away from a viewer at the front. Seen from outside the corner shared by 1 (top),
  // 2 (front, −z) and 3 (right, +x), going 1 → 2 → 3 is counterclockwise: a right-handed die.
  expect(byValue.get(1)!.normal).toEqual({ x: 0, y: 1, z: 0 });
  expect(byValue.get(2)!.normal).toEqual({ x: 0, y: 0, z: -1 });
  expect(byValue.get(3)!.normal).toEqual({ x: 1, y: 0, z: 0 });
});

test("dieValue reads the face up from the rotation, and is null when the die is cocked", () => {
  for (let v = 1; v <= 6; v++) {
    for (const yaw of [0, 0.7, 2.5, -1.2]) expect(dieValue(dieRotationFor(v, yaw))).toBe(v);
  }
  expect(dieValue({ x: 0, y: 0, z: 0, w: 1 })).toBe(1);
  // Tipped 10° about x: still 1. Tipped 30°: leaning on something, no value. 45°: no value.
  const tip = (deg: number) => ({ x: Math.sin((deg * Math.PI) / 360), y: 0, z: 0, w: Math.cos((deg * Math.PI) / 360) });
  expect(dieValue(tip(10))).toBe(1);
  expect(dieValue(tip(30))).toBeNull();
  expect(dieValue(tip(45))).toBeNull();
  // Turned 90° about x (+y goes to +z): the −z face (2) comes up.
  expect(dieValue(tip(90))).toBe(2);
  // A quarter turn about z takes +x to +y: the 3 comes up.
  const q = qmul({ x: 0, y: 0, z: Math.SQRT1_2, w: Math.SQRT1_2 }, { x: 0, y: 0, z: 0, w: 1 });
  expect(rotate(q, { x: 1, y: 0, z: 0 }).y).toBeCloseTo(1, 9);
  expect(dieValue(q)).toBe(3);
});

test("dice slots never touch and fit inside the cup", () => {
  const halfDiag = (DIE.size / 2) * Math.SQRT2;
  for (let n = 1; n <= 6; n++) {
    const s = diceSlots(n);
    expect(s.length).toBe(n);
    for (let i = 0; i < n; i++) {
      expect(Math.hypot(s[i]!.x, s[i]!.z) + halfDiag).toBeLessThan(DICE_CUP.rimInnerRadius - 0.004);
      for (let j = i + 1; j < n; j++) expect(Math.hypot(s[i]!.x - s[j]!.x, s[i]!.z - s[j]!.z)).toBeGreaterThan(2 * halfDiag);
    }
  }
  expect(diceSlots(9).length).toBe(6);
  expect(cupInnerRadius(0)).toBe(DICE_CUP.rimInnerRadius);
  expect(cupInnerRadius(1)).toBe(DICE_CUP.topInnerRadius);
});

test("real ball sizes", () => {
  expect(BALLS.soccer.radius * 2 * Math.PI).toBeGreaterThan(0.68);
  expect(BALLS.soccer.radius * 2 * Math.PI).toBeLessThan(0.7);
  expect(BALLS.basketball.radius * 2 * Math.PI).toBeCloseTo(0.75, 2);
  expect(BALLS.tennis.radius * 2).toBeGreaterThan(0.0654);
  expect(BALLS.tennis.mass).toBeLessThan(0.0594);
});

test("a new prop appears inside the room and never inside a table", () => {
  const table = { name: "Table 1", kind: "table" as const, x: 2, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6 };
  expect(spawnPoint({ x: -1, y: -1, z: 9 }, 0.11, room, [])).toEqual({ x: 0.11, y: 0.11, z: 4 - 0.11 });
  expect(spawnPoint({ x: 2, y: 0.4, z: 2 }, 0.11, room, [table]).y).toBeCloseTo(0.86, 9);
  expect(spawnPoint({ x: 2, y: 1.5, z: 2 }, 0.11, room, [table]).y).toBe(1.5);
  expect(spawnPoint({ x: 2, y: 3, z: 2 }, 0.14, room, []).y).toBeCloseTo(2.36, 9);
});

test("names count up per kind and reuse free numbers", () => {
  expect(nameFor("Ball", [])).toBe("Ball 1");
  expect(nameFor("Ball", [{ name: "Ball 1" }, { name: "Ball 3" }])).toBe("Ball 2");
});

test("which id a pinch near a dice set grabs", () => {
  const set: DiceSet = {
    id: "dice-1",
    name: "Dice 1",
    base: { x: 2, y: 0.75, z: 2, q: { x: 0, y: 0, z: 0, w: 1 } },
    cup: { id: "dice-1.cup", x: 2, y: 0.762, z: 2, q: { x: 0, y: 0, z: 0, w: 1 } },
    dice: [{ id: "dice-1.d1" }],
    covered: true,
    shaking: false,
    action: null,
  };
  expect(diceGrabId(set, { x: 2, y: 0.762 + 0.09, z: 2 })).toBe("dice-1.cup");
  expect(diceGrabId(set, { x: 2.05, y: 0.78, z: 2 })).toBe("dice-1");
  const open: DiceSet = {
    ...set,
    covered: false,
    cup: { ...set.cup, x: 2.15, y: 0.75 },
    dice: [{ id: "dice-1.d1", x: 2, y: 0.77, z: 2, q: { x: 0, y: 0, z: 0, w: 1 } }],
  };
  expect(diceGrabId(open, { x: 2, y: 0.79, z: 2 })).toBe("dice-1.d1");
  expect(diceGrabId(open, { x: 2.15, y: 0.85, z: 2 })).toBe("dice-1.cup");
});
