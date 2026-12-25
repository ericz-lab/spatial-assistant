// Saving the room layout (room size, layer count, landmarks) to disk so a
// server restart does not lose what the headset's room scan sent. The wall decorations are saved too: they are
// part of how the user arranged their real room. What was put in the room (cubes, trees, props, dice, chess, the
// tower, the undo history) is saved in a file of its own (server/scene.ts).

import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import { MAX_ROOM_SIZE, MIN_ROOM_SIZE, clamp, clampLayerCount, clampToRoom, layerCenterZ, type Room } from "../shared/coords";
import { MAX_LANDMARKS, isLandmarkKind, type Landmark, type RoomState } from "../shared/protocol";
import { MAX_DECOR, normalizeDecor, type Decor } from "../shared/decor";

export const LAYOUT_VERSION = 1;

export interface SavedLayout {
  room: Room;
  layerCount: number;
  landmarks: Landmark[];
  /** Wall decorations (missing in older files: none). */
  decor: Decor[];
}

const isFiniteNumber = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v);
const isObject = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);

function parseLandmark(v: unknown): Landmark | null {
  if (!isObject(v)) return null;
  const { id, name, x, y, z, w, h, d, kind } = v;
  if (typeof id !== "string" || id === "") return null;
  if (typeof name !== "string" || name === "") return null;
  if (![x, y, z, w, h, d].every(isFiniteNumber)) return null;
  if ((w as number) < 0 || (h as number) < 0 || (d as number) < 0) return null;
  // kind is optional (older files have none); an unknown kind is dropped, not an error.
  const lm: Landmark = { id, name, x: x as number, y: y as number, z: z as number, w: w as number, h: h as number, d: d as number };
  if (isLandmarkKind(kind)) lm.kind = kind;
  return lm;
}

/** Validate a parsed JSON value as a saved layout; null when anything is off. */
export function parseLayout(v: unknown): SavedLayout | null {
  if (!isObject(v) || v.version !== LAYOUT_VERSION) return null;
  const r = v.room;
  if (!isObject(r)) return null;
  const { width, height, depth } = r;
  if (![width, height, depth].every((s) => isFiniteNumber(s) && s > 0)) return null;
  // Same limits as room.set.
  const room: Room = {
    width: clamp(width as number, MIN_ROOM_SIZE, MAX_ROOM_SIZE),
    height: clamp(height as number, MIN_ROOM_SIZE, MAX_ROOM_SIZE),
    depth: clamp(depth as number, MIN_ROOM_SIZE, MAX_ROOM_SIZE),
  };
  if (!isFiniteNumber(v.layerCount)) return null;
  const layerCount = clampLayerCount(v.layerCount);
  if (!Array.isArray(v.landmarks) || v.landmarks.length > MAX_LANDMARKS) return null;
  const landmarks: Landmark[] = [];
  for (const raw of v.landmarks) {
    const lm = parseLandmark(raw);
    if (!lm) return null;
    landmarks.push({ ...lm, ...clampToRoom(lm, room) });
  }
  // decor is optional (older files have none); an entry that is not valid (or repeats an id) is dropped on its
  // own, and the rest are refitted onto their walls in this room.
  const decor: Decor[] = [];
  if (Array.isArray(v.decor)) {
    for (const raw of v.decor.slice(0, MAX_DECOR)) {
      const d = normalizeDecor(raw, room);
      if (d && !decor.some((x) => x.id === d.id)) decor.push(d);
    }
  }
  return { room, layerCount, landmarks, decor };
}

/** Read and validate the layout file; null if it is missing, unreadable or invalid. Never throws. */
export function loadLayout(path: string): SavedLayout | null {
  try {
    return parseLayout(JSON.parse(readFileSync(path, "utf8")));
  } catch {
    return null;
  }
}

/** Write the layout as JSON (temp file + rename, so a crash never leaves half a file). Throws on failure. */
export function saveLayout(path: string, layout: SavedLayout): void {
  mkdirSync(dirname(path), { recursive: true });
  const body = JSON.stringify(
    { version: LAYOUT_VERSION, room: layout.room, layerCount: layout.layerCount, landmarks: layout.landmarks, decor: layout.decor },
    null,
    2,
  );
  const tmp = `${path}.${process.pid}.tmp`;
  writeFileSync(tmp, body + "\n");
  renameSync(tmp, path);
}

/** The saved fields of a state. */
export function layoutOf(state: RoomState): SavedLayout {
  return { room: state.room, layerCount: state.layerCount, landmarks: state.landmarks, decor: state.decor };
}

/** Whether any of the saved fields changed (the reducer makes new objects only when they change). */
export function layoutChanged(a: RoomState, b: RoomState): boolean {
  return a.room !== b.room || a.layerCount !== b.layerCount || a.landmarks !== b.landmarks || a.decor !== b.decor;
}

/** Put a loaded layout onto a (fresh) state; the cursor goes where createInitialState puts it for that room. */
export function applyLayout(state: RoomState, layout: SavedLayout): RoomState {
  const { room, layerCount } = layout;
  const z = layerCenterZ(9, room, layerCount); // clamped to the last layer when there are fewer
  return {
    ...state,
    room: { ...room },
    layerCount,
    landmarks: layout.landmarks.map((l) => ({ ...l })),
    decor: layout.decor.map((d) => ({ ...d })),
    cursor: clampToRoom({ x: room.width / 2, y: room.height / 2, z }, room),
  };
}
