import { expect, test } from "bun:test";
import type { ClientMessage, HandState, RoomState, Vec3 } from "../shared/protocol";
import { MAX_DICE_SETS, MAX_PROPS } from "../shared/props";
import { diceLines, propsLine } from "./props";
import { applyMessage, createInitialState } from "./state";

let n = 0;
const ids = (p: string) => `${p}${++n}`;

function apply(s: RoomState, m: ClientMessage, role: "console" | "headset" = "console") {
  return applyMessage(s, m, role, ids);
}
const ok = (s: RoomState, m: ClientMessage, role: "console" | "headset" = "console") => {
  const r = apply(s, m, role);
  expect(r.error).toBeUndefined();
  return r.state;
};

const hand = (tip: Vec3 | null): HandState => ({ indexTip: tip, palm: null, pointing: false, target: null });
const withHands = (s: RoomState, right: Vec3 | null, left: Vec3 | null = null) =>
  ok(s, { type: "headset.pose", head: { pos: { x: 2, y: 1.6, z: 1 }, forward: { x: 0, y: 0, z: 1 } }, hands: { left: hand(left), right: hand(right) } }, "headset");

const table = { type: "landmark.add", name: "Table 1", kind: "table", x: 2, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6 } as const;

test("prop.add makes a ball or balloon with defaults, a name and a placement; remove, clear and undo take them away", () => {
  let s = createInitialState();
  expect(s.props).toEqual([]);
  expect(s.dice).toEqual([]);
  s = ok(s, { type: "prop.add", kind: "ball", x: 1, y: 1, z: 1 });
  s = ok(s, { type: "prop.add", kind: "ball", variant: "basketball", x: 1, y: -5, z: 1 });
  s = ok(s, { type: "prop.add", kind: "balloon", x: 2, y: 9, z: 2 });
  const [a, b, c] = s.props;
  expect(a).toMatchObject({ kind: "ball", variant: "soccer", name: "Ball 1", radius: 0.11, x: 1, y: 1, z: 1, q: { x: 0, y: 0, z: 0, w: 1 } });
  expect(b).toMatchObject({ kind: "ball", variant: "basketball", name: "Ball 2", y: 0.119 });
  expect(c).toMatchObject({ kind: "balloon", color: "red", shape: "round", gas: "helium", name: "Balloon 1", y: 2.5 - 0.14 });
  expect(a!.held).toBeUndefined();
  expect(s.placements.slice(-3)).toEqual([
    { kind: "prop", id: a!.id },
    { kind: "prop", id: b!.id },
    { kind: "prop", id: c!.id },
  ]);
  s = ok(s, { type: "prop.remove", id: b!.id });
  expect(s.props.map((p) => p.id)).toEqual([a!.id, c!.id]);
  expect(s.placements.some((p) => p.kind === "prop" && p.id === b!.id)).toBe(false);
  expect(apply(s, { type: "prop.remove", id: "nope" })).toMatchObject({ error: "No such prop", code: "no_prop" });
  s = ok(s, { type: "placement.undo" });
  expect(s.props.map((p) => p.id)).toEqual([a!.id]);
  s = ok(s, { type: "props.clear" });
  expect(s.props).toEqual([]);
  expect(s.placements.some((p) => p.kind === "prop")).toBe(false);
  expect(ok(s, { type: "props.clear" })).toBe(s);
});

test("at most MAX_PROPS props", () => {
  let s = createInitialState();
  for (let i = 0; i < MAX_PROPS; i++) s = ok(s, { type: "prop.add", kind: "ball", variant: "tennis", x: 1, y: 1, z: 1 });
  expect(apply(s, { type: "prop.add", kind: "ball", x: 1, y: 1, z: 1 })).toMatchObject({ code: "too_many_props", error: "Too many props: 60 is the most" });
});

test("prop.grab: headset only, a tracked hand near the prop's surface; one thing per hand; prop.release lets go", () => {
  let s = createInitialState();
  s = ok(s, { type: "prop.add", kind: "ball", x: 1, y: 1, z: 1 });
  s = ok(s, { type: "prop.add", kind: "ball", variant: "tennis", x: 3, y: 1, z: 1 });
  const [a, b] = s.props.map((p) => p.id);
  expect(apply(s, { type: "prop.grab", id: a!, hand: "right" })).toMatchObject({ code: "only_headset_grabs" });
  expect(apply(s, { type: "prop.grab", id: a!, hand: "right" }, "headset")).toMatchObject({ code: "hand_not_tracked" });
  // 0.11 radius + 0.12 reach: 0.23 from the centre is the limit.
  s = withHands(s, { x: 1, y: 1.24, z: 1 });
  expect(apply(s, { type: "prop.grab", id: a!, hand: "right" }, "headset")).toMatchObject({ code: "too_far", error: "Too far away to grab" });
  expect(apply(s, { type: "prop.grab", id: "nope", hand: "right" }, "headset")).toMatchObject({ code: "no_prop" });
  s = withHands(s, { x: 1, y: 1.2, z: 1 }, { x: 3, y: 1.1, z: 1 });
  s = ok(s, { type: "prop.grab", id: a!, hand: "right" }, "headset");
  expect(s.props[0]!.held).toBe("right");
  // The left hand takes it over; then the left hand grabs the other ball and drops this one.
  s = withHands(s, { x: 1, y: 1.2, z: 1 }, { x: 1, y: 0.85, z: 1 });
  s = ok(s, { type: "prop.grab", id: a!, hand: "left" }, "headset");
  expect(s.props[0]!.held).toBe("left");
  s = withHands(s, null, { x: 3, y: 1.1, z: 1 });
  s = ok(s, { type: "prop.grab", id: b!, hand: "left" }, "headset");
  expect(s.props.map((p) => p.held)).toEqual([undefined, "left"]);
  expect(apply(s, { type: "prop.toss", id: b! })).toMatchObject({ code: "prop_held" });
  expect(apply(s, { type: "prop.release", hand: "left" })).toMatchObject({ code: "only_headset_grabs" });
  s = ok(s, { type: "prop.release", hand: "left" }, "headset");
  expect(s.props.every((p) => p.held === undefined)).toBe(true);
  // Releasing an empty hand changes nothing.
  expect(ok(s, { type: "prop.release", hand: "left" }, "headset")).toBe(s);
});

test("prop.toss needs the headset's head pose", () => {
  let s = createInitialState();
  s = ok(s, { type: "prop.add", kind: "ball", x: 1, y: 1, z: 1 });
  const id = s.props[0]!.id;
  expect(apply(s, { type: "prop.toss", id })).toMatchObject({ code: "no_headset", error: "No headset pose to toss it to" });
  expect(apply(s, { type: "prop.toss", id: "nope" })).toMatchObject({ code: "no_prop" });
  s = withHands(s, null);
  const r = apply(s, { type: "prop.toss", id });
  expect(r.error).toBeUndefined();
  expect(r.state).toBe(s);
});

test("dice.place: on the table top or the floor, covered, dice without poses, at most MAX_DICE_SETS", () => {
  let s = ok(createInitialState(), table);
  s = ok(s, { type: "dice.place", x: 2.1, y: 0.2, z: 2 });
  const d = s.dice[0]!;
  expect(d).toMatchObject({ name: "Dice 1", covered: true, shaking: false, action: null, base: { x: 2.1, y: 0.75, z: 2 } });
  expect(d.cup).toMatchObject({ id: `${d.id}.cup`, x: 2.1, y: 0.762, z: 2 });
  expect(d.dice).toEqual([1, 2, 3, 4, 5].map((i) => ({ id: `${d.id}.d${i}` })));
  expect(d.total).toBeUndefined();
  expect(s.placements.at(-1)).toEqual({ kind: "dice", id: d.id });
  s = ok(s, { type: "dice.place", x: 0, y: 1, z: 0.5, count: 2 });
  expect(s.dice[1]!).toMatchObject({ name: "Dice 2", base: { x: 0.072, y: 0, z: 0.5 } });
  expect(s.dice[1]!.dice.length).toBe(2);
  for (let i = 2; i < MAX_DICE_SETS; i++) s = ok(s, { type: "dice.place", x: 1, y: 0, z: 1 });
  expect(apply(s, { type: "dice.place", x: 1, y: 0, z: 1 })).toMatchObject({ code: "too_many_dice" });
  s = ok(s, { type: "dice.remove", set: d.id });
  expect(s.dice.some((x) => x.id === d.id)).toBe(false);
  expect(s.placements.some((p) => p.kind === "dice" && p.id === d.id)).toBe(false);
  expect(apply(s, { type: "dice.remove", set: d.id })).toMatchObject({ code: "no_dice" });
  s = ok(s, { type: "placement.undo" });
  expect(s.dice.length).toBe(MAX_DICE_SETS - 2);
});

test("dice actions: shake and lift need the cup on, cover is a no-op when it is, anything is refused while busy", () => {
  let s = ok(createInitialState(), table);
  s = ok(s, { type: "dice.place", x: 2, y: 0, z: 2 });
  const id = s.dice[0]!.id;
  expect(apply(s, { type: "dice.shake", set: "nope" })).toMatchObject({ code: "no_dice" });
  expect(ok(s, { type: "dice.cover", set: id })).toBe(s);
  s = ok(s, { type: "dice.shake", set: id });
  expect(s.dice[0]!.action).toBe("shake");
  expect(apply(s, { type: "dice.lift", set: id })).toMatchObject({ code: "dice_busy", error: "Dice 1 is busy" });
  s = { ...s, dice: [{ ...s.dice[0]!, action: null }] };
  s = ok(s, { type: "dice.lift", set: id }, "headset");
  expect(s.dice[0]).toMatchObject({ action: "lift", covered: false });
  s = { ...s, dice: [{ ...s.dice[0]!, action: null }] };
  expect(apply(s, { type: "dice.shake", set: id })).toMatchObject({ code: "dice_not_covered", error: "Cover the dice first" });
  expect(apply(s, { type: "dice.lift", set: id })).toMatchObject({ code: "dice_not_covered", error: "The cup is already off" });
  s = ok(s, { type: "dice.cover", set: id });
  expect(s.dice[0]!.action).toBe("cover");
});

test("grabbing dice parts: the whole set only while covered, the cup uncovers it, a die only while open", () => {
  let s = ok(createInitialState(), table);
  s = ok(s, { type: "dice.place", x: 2, y: 0, z: 2 });
  const id = s.dice[0]!.id;
  s = withHands(s, { x: 2.08, y: 0.8, z: 2 });
  expect(apply(s, { type: "prop.grab", id: `${id}.d1`, hand: "right" }, "headset")).toMatchObject({ code: "dice_covered" });
  expect(apply(s, { type: "prop.grab", id: `${id}.d9`, hand: "right" }, "headset")).toMatchObject({ code: "no_prop" });
  let held = ok(s, { type: "prop.grab", id, hand: "right" }, "headset");
  expect(held.dice[0]!.held).toBe("right");
  expect(apply(held, { type: "dice.shake", set: id })).toMatchObject({ code: "dice_busy" });
  // Taking the cup out of the hand holding the whole set: uncovered, the set no longer held.
  held = ok(held, { type: "prop.grab", id: `${id}.cup`, hand: "right" }, "headset");
  expect(held.dice[0]).toMatchObject({ covered: false, cup: { held: "right" } });
  expect(held.dice[0]!.held).toBeUndefined();
  expect(apply(held, { type: "dice.cover", set: id })).toMatchObject({ code: "dice_busy" });
  expect(apply(held, { type: "prop.grab", id, hand: "left" }, "headset")).toMatchObject({ code: "hand_not_tracked" });
  held = ok(held, { type: "prop.release", hand: "right" }, "headset");
  expect(held.dice[0]!.cup.held).toBeUndefined();
  expect(apply(held, { type: "prop.grab", id, hand: "right" }, "headset")).toMatchObject({ code: "dice_not_covered" });
  // A die with a pose (as the simulation reports it once the cup is off) can be grabbed.
  const open = { ...held, dice: [{ ...held.dice[0]!, dice: held.dice[0]!.dice.map((d, i) => ({ ...d, x: 2 + i * 0.02, y: 0.77, z: 2, q: { x: 0, y: 0, z: 0, w: 1 } })) }] };
  const g = ok(open, { type: "prop.grab", id: `${id}.d2`, hand: "right" }, "headset");
  expect(g.dice[0]!.dice[1]!.held).toBe("right");
  // Scripted actions refuse grabs.
  const busy = { ...s, dice: [{ ...s.dice[0]!, action: "shake" as const }] };
  expect(apply(busy, { type: "prop.grab", id, hand: "right" }, "headset")).toMatchObject({ code: "dice_busy" });
  // Too far from the set.
  const far = withHands(s, { x: 2.3, y: 0.8, z: 2 });
  expect(apply(far, { type: "prop.grab", id, hand: "right" }, "headset")).toMatchObject({ code: "too_far" });
});

test("room.set puts props back inside and rebuilds dice sets that had to move", () => {
  let s = createInitialState();
  s = ok(s, { type: "prop.add", kind: "ball", x: 3.8, y: 1, z: 3.8 });
  s = ok(s, { type: "dice.place", x: 3.8, y: 0, z: 3.8 });
  s = ok(s, { type: "room.set", width: 3, height: 2.5, depth: 3 });
  expect(s.props[0]).toMatchObject({ x: 3 - 0.11, z: 3 - 0.11 });
  expect(s.dice[0]!.base).toMatchObject({ x: 3 - 0.072, z: 3 - 0.072 });
  expect(s.dice[0]!.covered).toBe(true);
});

test("the / page lines", () => {
  let s = createInitialState();
  expect(propsLine(s)).toBe("Props: none");
  expect(diceLines(s)).toEqual(["Dice: none"]);
  s = ok(s, { type: "prop.add", kind: "ball", variant: "tennis", x: 1, y: 1, z: 1 });
  s = ok(s, { type: "prop.add", kind: "balloon", color: "gold", shape: "heart", x: 1, y: 1, z: 1 });
  s = ok(s, { type: "dice.place", x: 2, y: 0, z: 2 });
  expect(propsLine(s)).toBe("Props: 1 ball (tennis), 1 balloon (gold helium heart)");
  expect(diceLines(s)).toEqual(["Dice 1: covered, 5 dice"]);
  const d = s.dice[0]!;
  const open = {
    ...s,
    props: [{ ...s.props[0]!, held: "left" as const }, s.props[1]!],
    dice: [{ ...d, covered: false, total: 9, dice: d.dice.map((x, i) => ({ ...x, value: [1, 2, 3, 1, 2][i] })) }],
  };
  expect(propsLine(open)).toBe("Props: 1 ball (tennis), 1 balloon (gold helium heart); Ball 1 in the left hand");
  expect(diceLines(open)).toEqual(["Dice 1: open, 1 + 2 + 3 + 1 + 2 = 9"]);
  expect(diceLines({ ...s, dice: [{ ...d, covered: false, action: "lift" }] })).toEqual(["Dice 1: open, rolling (lift)"]);
});
