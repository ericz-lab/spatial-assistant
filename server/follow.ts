// Follow mode ("Follow my hand" / "Follow me"): where the cursor goes on each pose
// tick, made steady. Hand tracking drops out, swaps hands and glitches for single
// frames; this keeps the cursor on one hand, ignores one-tick jumps and smooths
// jitter. The filter state is explicit and the time is passed in, so stepFollow()
// is pure; the server keeps one FollowFilter next to the room state (app.ts).

import { clampToRoom, placeCursor, pointInFront } from "../shared/coords";
import { FOLLOW_HAND_OFFSET, type FollowMode, type HandSide, type RoomState, type Vec3 } from "../shared/protocol";

/** Switch to the other hand only after the followed one has been untracked this long (ms). */
export const FOLLOW_SWITCH_HAND_MS = 500;
/** After the followed point has been lost this long (ms) it is picked up again wherever it reappears. */
export const FOLLOW_REACQUIRE_MS = 500;
/** A target further than this from the last accepted one (m) within one tick is a suspected glitch. */
export const FOLLOW_GLITCH_JUMP = 0.5;
/** A jump is accepted once this many consecutive poses agree on it... */
export const FOLLOW_CONFIRM_POSES = 3;
/** ...each within this distance (m) of the previous one. */
export const FOLLOW_CONFIRM_RADIUS = 0.15;
/** Each tick the cursor moves this fraction of the way to the target... */
export const FOLLOW_SMOOTHING = 0.6;
/** ...and straight onto it once it is this close (m). */
export const FOLLOW_SNAP = 0.002;

export interface FollowFilter {
  /** The mode this filter was built for; a different state.follow resets it. */
  mode: FollowMode;
  /** The hand being followed in "hand" mode (null before any hand was seen). */
  hand: HandSide | null;
  /** When each hand's fingertip was last tracked (ms), null if never since follow started. */
  lastSeen: { left: number | null; right: number | null };
  /** When the followed point (fingertip or head) last had a target (ms). */
  lastTargetAt: number | null;
  /** The last accepted target; null until the first one (or after a hand switch / loss). */
  ref: Vec3 | null;
  /** Whether the cursor has been put on a target since follow started (the first one snaps). */
  started: boolean;
  /** A suspected jump waiting for confirmation, and how many consecutive poses agreed on it. */
  candidate: Vec3 | null;
  candidateCount: number;
}

export function initialFollowFilter(mode: FollowMode = "off"): FollowFilter {
  return {
    mode,
    hand: null,
    lastSeen: { left: null, right: null },
    lastTargetAt: null,
    ref: null,
    started: false,
    candidate: null,
    candidateCount: 0,
  };
}

const dist = (a: Vec3, b: Vec3) => Math.hypot(a.x - b.x, a.y - b.y, a.z - b.z);
const other = (h: HandSide): HandSide => (h === "right" ? "left" : "right");

function smooth(from: Vec3, to: Vec3): Vec3 {
  if (dist(from, to) <= FOLLOW_SNAP) return to;
  return {
    x: from.x + FOLLOW_SMOOTHING * (to.x - from.x),
    y: from.y + FOLLOW_SMOOTHING * (to.y - from.y),
    z: from.z + FOLLOW_SMOOTHING * (to.z - from.z),
  };
}

function withFollowHand(state: RoomState, hand: HandSide | null): RoomState {
  return state.followHand === hand ? state : { ...state, followHand: hand };
}

/**
 * Advance follow mode by one step. `poseTick` is true when `state` has just taken a
 * new headset.pose; a change of state.follow also runs a step at once (the cursor
 * jumps onto the target from the last pose, as before). Other calls change nothing.
 */
export function stepFollow(
  filter: FollowFilter,
  state: RoomState,
  now: number,
  poseTick: boolean,
): { filter: FollowFilter; state: RoomState } {
  let f = filter;
  const fresh = state.follow !== f.mode;
  if (fresh) f = initialFollowFilter(state.follow);
  if (f.mode === "off") return { filter: f, state: withFollowHand(state, null) };
  if (!poseTick && !fresh) return { filter: f, state };

  f = { ...f, lastSeen: { ...f.lastSeen } };
  const hs = state.headset;
  const tip = (h: HandSide) => (hs.connected ? hs.hands[h].indexTip : null);
  for (const h of ["left", "right"] as const) if (tip(h)) f.lastSeen[h] = now;

  let target: Vec3 | null = null;
  if (f.mode === "hand") {
    if (f.hand === null) {
      f.hand = tip("right") ? "right" : tip("left") ? "left" : null;
    } else if (!tip(f.hand) && tip(other(f.hand))) {
      const seen = f.lastSeen[f.hand];
      if (seen === null || now - seen >= FOLLOW_SWITCH_HAND_MS) {
        f.hand = other(f.hand);
        f.ref = null; // a different hand: take its position without the jump check
        f.candidate = null;
        f.candidateCount = 0;
      }
    }
    const t = f.hand ? tip(f.hand) : null;
    if (t) target = clampToRoom({ x: t.x, y: t.y + FOLLOW_HAND_OFFSET, z: t.z }, state.room);
  } else if (hs.connected && hs.head) {
    target = pointInFront(hs.head.pos, hs.head.forward, state.room);
  }
  // Kept above tables / seats and off the floor, like a cursor.set.
  if (target) target = placeCursor(target, state.room, state.landmarks);
  let next = withFollowHand(state, f.mode === "hand" ? f.hand : null);

  if (!target) {
    // Not in view: the cursor waits. A pending jump is no longer "consecutive".
    f.candidate = null;
    f.candidateCount = 0;
    return { filter: f, state: next };
  }
  if (f.lastTargetAt !== null && now - f.lastTargetAt >= FOLLOW_REACQUIRE_MS) f.ref = null;
  f.lastTargetAt = now;

  let accept = f.ref === null || dist(target, f.ref) <= FOLLOW_GLITCH_JUMP;
  if (!accept) {
    if (f.candidate && dist(target, f.candidate) <= FOLLOW_CONFIRM_RADIUS) f.candidateCount += 1;
    else f.candidateCount = 1;
    f.candidate = target;
    accept = f.candidateCount >= FOLLOW_CONFIRM_POSES;
  }
  if (!accept) return { filter: f, state: next }; // suspected glitch: hold still this tick

  f.ref = target;
  f.candidate = null;
  f.candidateCount = 0;
  // Kept above tables / seats and off the floor; the smoothed step is checked again
  // so a glide from a table top to beside it does not cut through the table.
  const cursor = placeCursor(f.started ? smooth(next.cursor, target) : target, state.room, state.landmarks);
  f.started = true;
  if (cursor.x !== next.cursor.x || cursor.y !== next.cursor.y || cursor.z !== next.cursor.z) next = { ...next, cursor };
  return { filter: f, state: next };
}
