// Pure reducers for balls, balloons and dice sets (shared/props.ts). They validate and record intent: adding,
// removing, who holds what, which scripted dice action is asked for. Everything that moves runs in the physics
// loop (server/propsSim.ts), which reads these fields in Physics.sync and writes poses, values and the end of
// actions back. prop.toss is validated here and carried out by the simulation (server/app.ts hands it over).

import { clamp, surfaceAt, surfaceTop } from "../shared/coords";
import {
  BALLOON_RADIUS,
  BALLS,
  DEFAULT_BALL_VARIANT,
  DEFAULT_DICE,
  DICE_TRAY,
  DIE,
  MAX_DICE,
  MAX_DICE_SETS,
  MAX_PROPS,
  MIN_DICE,
  distanceToCup,
  distanceToSet,
  grabTarget,
  nameFor,
  propRadius,
  spawnPoint,
  type DiceSet,
  type Prop,
  type PropErrorCode,
  type PropMessage,
} from "../shared/props";
import type { ErrorCode, HandSide, Placement, Role, RoomState } from "../shared/protocol";

/** How far (m) a pinching index tip may be from a prop's surface for prop.grab. */
export const GRAB_REACH = 0.12;

export interface PropResult {
  state: RoomState;
  error?: string;
  code?: ErrorCode;
}

const refuse = (state: RoomState, error: string, code: PropErrorCode | "only_headset_grabs"): PropResult => ({ state, error, code });

const ID = { x: 0, y: 0, z: 0, w: 1 };

/**
 * A new covered dice set resting at (x, y, z) (y: bottom of the tray). The dice carry only their ids: while
 * covered nobody is told how they lie; the simulation lays them out on the tray with random faces up.
 */
export function newDiceSet(id: string, name: string, at: { x: number; y: number; z: number }, count: number): DiceSet {
  const top = at.y + DICE_TRAY.thickness;
  return {
    id,
    name,
    base: { ...at, q: { ...ID } },
    cup: { id: `${id}.cup`, x: at.x, y: top, z: at.z, q: { ...ID } },
    dice: Array.from({ length: clamp(Math.round(count), MIN_DICE, MAX_DICE) }, (_, i) => ({ id: `${id}.d${i + 1}` })),
    covered: true,
    shaking: false,
    action: null,
  };
}

/** Where a dice set goes: on the table or seat top under (x, z), else on the floor; the tray kept off the walls. */
export function placeDiceBase(state: RoomState, p: { x: number; z: number }) {
  const r = DICE_TRAY.radius + 0.01;
  const c = (v: number, size: number) => (size > 2 * r ? clamp(v, r, size - r) : size / 2);
  const x = c(p.x, state.room.width);
  const z = c(p.z, state.room.depth);
  const s = surfaceAt(state.landmarks, x, z);
  return { x, y: s ? Math.min(surfaceTop(s), state.room.height - 0.2) : 0, z };
}

/** Every prop and dice part that hand holds, let go of (the simulation gives each its release). */
export function releaseHand(state: RoomState, hand: HandSide): RoomState {
  let changed = false;
  const props = state.props.map((p) => {
    if (p.held !== hand) return p;
    changed = true;
    const { held: _h, ...rest } = p;
    return rest as Prop;
  });
  const dice = state.dice.map((s) => {
    let n = s;
    if (s.held === hand) {
      const { held: _h, ...rest } = n;
      n = rest;
    }
    if (s.cup.held === hand) {
      const { held: _h, ...cup } = s.cup;
      n = { ...n, cup };
    }
    if (s.dice.some((d) => d.held === hand)) {
      n = {
        ...n,
        dice: s.dice.map((d) => {
          if (d.held !== hand) return d;
          const { held: _h, ...rest } = d;
          return rest;
        }),
      };
    }
    if (n !== s) changed = true;
    return n;
  });
  return changed ? { ...state, props, dice } : state;
}

const setDice = (state: RoomState, s: DiceSet): RoomState => ({ ...state, dice: state.dice.map((x) => (x.id === s.id ? s : x)) });
const setProp = (state: RoomState, p: Prop): RoomState => ({ ...state, props: state.props.map((x) => (x.id === p.id ? p : x)) });
const isBusy = (s: DiceSet) => s.action !== null || s.held !== undefined || s.cup.held !== undefined || s.dice.some((d) => d.held !== undefined);

/** prop.* and dice.* messages. */
export function reduceProps(state: RoomState, msg: PropMessage, role: Role | undefined, makeId: (prefix: string) => string): PropResult {
  switch (msg.type) {
    case "prop.add": {
      if (state.props.length >= MAX_PROPS) return refuse(state, `Too many props: ${MAX_PROPS} is the most`, "too_many_props");
      const radius = msg.kind === "ball" ? BALLS[msg.variant ?? DEFAULT_BALL_VARIANT].radius : BALLOON_RADIUS;
      const at = spawnPoint(msg, radius, state.room, state.landmarks);
      const id = makeId("prop-");
      const word = msg.kind === "ball" ? "Ball" : "Balloon";
      const name = nameFor(word, state.props.filter((p) => p.kind === msg.kind));
      const prop: Prop =
        msg.kind === "ball"
          ? { id, name, kind: "ball", variant: msg.variant ?? DEFAULT_BALL_VARIANT, ...at, q: { ...ID }, radius }
          : { id, name, kind: "balloon", color: msg.color ?? "red", shape: msg.shape ?? "round", gas: msg.gas ?? "helium", ...at, q: { ...ID }, radius };
      return { state: { ...state, props: [...state.props, prop], placements: [...state.placements, { kind: "prop", id }] } };
    }
    case "prop.remove": {
      const props = state.props.filter((p) => p.id !== msg.id);
      if (props.length === state.props.length) return refuse(state, "No such prop", "no_prop");
      return { state: { ...state, props, placements: state.placements.filter((p) => !(p.kind === "prop" && p.id === msg.id)) } };
    }
    case "props.clear":
      if (state.props.length === 0) return { state };
      return { state: { ...state, props: [], placements: state.placements.filter((p) => p.kind !== "prop") } };
    case "prop.toss": {
      const p = state.props.find((x) => x.id === msg.id);
      if (!p) return refuse(state, "No such prop", "no_prop");
      if (p.held) return refuse(state, `${p.name} is being held`, "prop_held");
      if (!state.headset.connected || !state.headset.head) return refuse(state, "No headset pose to toss it to", "no_headset");
      return { state };
    }
    case "prop.grab":
      return grab(state, msg.id, msg.hand, role);
    case "prop.release":
      if (role !== undefined && role !== "headset") return refuse(state, "Only the headset can grab props", "only_headset_grabs");
      return { state: releaseHand(state, msg.hand) };
    case "dice.place": {
      if (state.dice.length >= MAX_DICE_SETS) return refuse(state, `Too many dice sets: ${MAX_DICE_SETS} is the most`, "too_many_dice");
      const id = makeId("dice-");
      const set = newDiceSet(id, nameFor("Dice", state.dice), placeDiceBase(state, msg), msg.count ?? DEFAULT_DICE);
      return { state: { ...state, dice: [...state.dice, set], placements: [...state.placements, { kind: "dice", id }] } };
    }
    default: {
      const set = state.dice.find((s) => s.id === msg.set);
      if (!set) return refuse(state, "No such dice set", "no_dice");
      if (msg.type === "dice.remove") {
        return {
          state: {
            ...state,
            dice: state.dice.filter((s) => s.id !== set.id),
            placements: state.placements.filter((p) => !(p.kind === "dice" && p.id === set.id)),
          },
        };
      }
      if (msg.type === "dice.cover" && set.covered) return { state };
      if (isBusy(set)) return refuse(state, `${set.name} is busy`, "dice_busy");
      if ((msg.type === "dice.shake" || msg.type === "dice.lift") && !set.covered) {
        return refuse(state, msg.type === "dice.lift" ? "The cup is already off" : "Cover the dice first", "dice_not_covered");
      }
      const action = msg.type === "dice.shake" ? "shake" : msg.type === "dice.lift" ? "lift" : "cover";
      return { state: setDice(state, { ...set, action, ...(action === "lift" ? { covered: false } : {}) }) };
    }
  }
}

function grab(state: RoomState, id: string, hand: HandSide, role: Role | undefined): PropResult {
  if (role !== undefined && role !== "headset") return refuse(state, "Only the headset can grab props", "only_headset_grabs");
  const target = grabTarget(id, state.props, state.dice);
  if (!target) return refuse(state, "No such prop", "no_prop");
  const tip = state.headset.connected ? state.headset.hands[hand].indexTip : null;
  if (!tip) return refuse(state, `The ${hand} hand is not tracked`, "hand_not_tracked");
  const far = () => refuse(state, "Too far away to grab", "too_far");
  if (target.kind === "prop") {
    const p = target.prop;
    if (Math.hypot(tip.x - p.x, tip.y - p.y, tip.z - p.z) - p.radius > GRAB_REACH) return far();
    if (p.held === hand) return { state };
    const s = releaseHand(state, hand);
    return { state: setProp(s, { ...s.props.find((x) => x.id === p.id)!, held: hand }) };
  }
  const set = target.set;
  if (set.action !== null) return refuse(state, `${set.name} is busy`, "dice_busy");
  if (target.kind === "set") {
    if (!set.covered) return refuse(state, "Only a covered set can be picked up whole", "dice_not_covered");
    if (distanceToSet(set.base, tip) > GRAB_REACH) return far();
    if (set.held === hand) return { state };
    const s = releaseHand(state, hand);
    const cur = s.dice.find((x) => x.id === set.id)!;
    return { state: setDice(s, { ...cur, held: hand }) };
  }
  if (target.kind === "cup") {
    if (distanceToCup(set.cup, tip) > GRAB_REACH) return far();
    if (set.cup.held === hand) return { state };
    const s = releaseHand(state, hand);
    const cur = s.dice.find((x) => x.id === set.id)!;
    // Taking the cup off a covered set (also out of the hand holding the whole set) uncovers it.
    const { held: _h, ...rest } = cur;
    return { state: setDice(s, { ...rest, covered: false, cup: { ...cur.cup, held: hand } }) };
  }
  if (set.covered) return refuse(state, "The dice are under the cup", "dice_covered");
  const d = target.die;
  if (d.x === undefined || d.y === undefined || d.z === undefined) return far();
  if (Math.hypot(tip.x - d.x, tip.y - d.y, tip.z - d.z) - DIE.size / 2 > GRAB_REACH) return far();
  if (d.held === hand) return { state };
  const s = releaseHand(state, hand);
  const cur = s.dice.find((x) => x.id === set.id)!;
  return { state: setDice(s, { ...cur, dice: cur.dice.map((x) => (x.id === d.id ? { ...x, held: hand } : x)) }) };
}

/** Whether a placement record of a prop or dice set still points at something. */
export function propPlacementPresent(state: RoomState, p: Placement): boolean | undefined {
  if (p.kind === "prop") return state.props.some((x) => x.id === p.id);
  if (p.kind === "dice") return state.dice.some((x) => x.id === p.id);
  return undefined;
}

/** placement.undo of a prop or dice set: the state without it (placements already trimmed by the caller). */
export function undoPropPlacement(state: RoomState, p: Placement): RoomState | undefined {
  if (p.kind === "prop") return { ...state, props: state.props.filter((x) => x.id !== p.id) };
  if (p.kind === "dice") return { ...state, dice: state.dice.filter((x) => x.id !== p.id) };
  return undefined;
}

/** room.set: props and dice put back inside the new room (the simulation teleports them). */
export function clampPropsToRoom(state: RoomState): RoomState {
  const props = state.props.map((p) => {
    const at = spawnPoint(p, propRadius(p), state.room, []);
    return at.x === p.x && at.y === p.y && at.z === p.z ? p : { ...p, ...at };
  });
  const dice = state.dice.map((s) => {
    const b = placeDiceBase(state, s.base);
    if (b.x === s.base.x && b.z === s.base.z) return s;
    // Rebuilt where it now is: covered, dice on the tray.
    const n = newDiceSet(s.id, s.name, { x: b.x, y: s.base.y > state.room.height - 0.2 ? b.y : s.base.y, z: b.z }, s.dice.length);
    return n;
  });
  return { ...state, props, dice };
}

/** The props line of the / page, e.g. "Props: none" or "Props: 2 balls (soccer, tennis), 1 balloon (red helium)". */
export function propsLine(state: RoomState): string {
  if (state.props.length === 0) return "Props: none";
  const balls = state.props.filter((p) => p.kind === "ball");
  const balloons = state.props.filter((p) => p.kind === "balloon");
  const part = (n: number, w: string, what: string[]) => (n === 0 ? null : `${n} ${w}${n === 1 ? "" : "s"} (${what.join(", ")})`);
  const parts = [
    part(balls.length, "ball", balls.map((b) => b.variant)),
    part(balloons.length, "balloon", balloons.map((b) => `${b.color} ${b.gas}${b.shape === "heart" ? " heart" : ""}`)),
  ].filter((x) => x !== null);
  const held = state.props.filter((p) => p.held).map((p) => `${p.name} in the ${p.held} hand`);
  return `Props: ${parts.join(", ")}${held.length ? `; ${held.join(", ")}` : ""}`;
}

/**
 * The dice lines of the / page: "Dice: none", or one line per set, e.g. "Dice 1: covered, 5 dice",
 * "Dice 1: open, 3 + 5 + 1 + 6 + 2 = 17", "Dice 1: open, rolling", "Dice 1: covered, 5 dice (shake)".
 */
export function diceLines(state: RoomState): string[] {
  if (state.dice.length === 0) return ["Dice: none"];
  return state.dice.map((s) => {
    const busy = s.action ? ` (${s.action})` : s.held ? ` (held in the ${s.held} hand)` : s.cup.held ? ` (cup in the ${s.cup.held} hand)` : "";
    if (s.covered) return `${s.name}: covered, ${s.dice.length} dice${busy}`;
    const shown = s.total !== undefined ? `${s.dice.map((d) => d.value).join(" + ")} = ${s.total}` : "rolling";
    return `${s.name}: open, ${shown}${busy}`;
  });
}
