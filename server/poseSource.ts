// Which headset connection's headset.pose is applied when more than one is open
// (e.g. the real Vision Pro and a copy of the app in the visionOS Simulator).
// Pure bookkeeping with the time passed in, so it can be tested with fake time.

import type { HandState, ClientMessage } from "../shared/protocol";

/** The active source keeps its place while it has sent a pose within this long (ms). */
export const POSE_SOURCE_SILENCE_MS = 2000;

type Pose = Extract<ClientMessage, { type: "headset.pose" }>;

const handTracked = (h: HandState) => h.indexTip !== null || (h.palm ?? null) !== null;

/** Whether a pose carries at least one tracked hand (any indexTip or palm), i.e. comes from a real tracked device. */
export function poseHasHands(pose: Pose): boolean {
  return handTracked(pose.hands.left) || handTracked(pose.hands.right);
}

/**
 * Rule: a pose with a tracked hand makes its connection active at once. Otherwise the
 * active connection stays active while it has sent a pose in the last 2 s; with no
 * active connection (none yet, it closed, or it went silent for 2 s) the next
 * connection that sends a pose becomes active. Poses from the others are ignored.
 */
export class PoseSourcePicker<K> {
  private active: K | null = null;
  private lastPoseAt = 0;
  private sawHands = false;

  /** Report a pose from `id` at time `now` (ms); returns whether to apply it. */
  accept(id: K, hasHands: boolean, now: number): boolean {
    const vacant = this.active === null || now - this.lastPoseAt >= POSE_SOURCE_SILENCE_MS;
    if (hasHands || this.active === id || vacant) {
      if (this.active !== id) this.sawHands = false;
      this.active = id;
      this.lastPoseAt = now;
      if (hasHands) this.sawHands = true;
      return true;
    }
    return false;
  }

  /** A connection closed; returns whether it was the active one. */
  remove(id: K): boolean {
    if (this.active !== id) return false;
    this.active = null;
    this.sawHands = false;
    return true;
  }

  /** The active connection, or null. */
  get current(): K | null {
    return this.active;
  }

  /** Whether the active connection has sent a pose with a tracked hand since it became active. */
  get currentHasHands(): boolean {
    return this.sawHands;
  }
}
