// Wall decoration messages (pure reducer). Geometry and sizes are in shared/decor.ts; the contract is
// docs/protocol.md "decor". Decorations are not physical.

import {
  DEFAULT_DECOR_SIZE,
  DEFAULT_FRAME_ASPECT,
  DEFAULT_FRAME_STYLE,
  MAX_DECOR,
  WALL_LABELS,
  clampFrameAspect,
  clampOnWall,
  decorName,
  dimsOf,
  fitsOnWall,
  nearestWall,
  overlappingDecor,
  refitDecor,
  wallCoords,
  type Decor,
  type DecorMessage,
  type DecorWall,
} from "../shared/decor";
import type { Room } from "../shared/coords";
import type { ClientMessage, ErrorCode, Placement, RoomState } from "../shared/protocol";

/** What the picture store knows of a picture: its upright size in pixels, or null when it has no such picture. */
export type ImageLookup = (id: string) => { width: number; height: number } | null;
/** A lookup that knows no picture (tests, and reduce() which has no store). */
export const noImages: ImageLookup = () => null;

export const isDecorMessage = (msg: ClientMessage): msg is DecorMessage => msg.type.startsWith("decor.");

interface Result {
  state: RoomState;
  error?: string;
  code?: ErrorCode;
}

const refuse = (state: RoomState, error: string, code: ErrorCode): Result => ({ state, error, code });

const dropDecorPlacement = (ps: Placement[], id: string) => ps.filter((p) => !(p.kind === "decor" && p.id === id));

/** Every decor item, put back onto its wall in a (new) room; a item too big for the shrunken wall is centred. */
export function refitAllDecor(decor: readonly Decor[], room: Room): Decor[] {
  return decor.map((d) => refitDecor(d, room));
}

/**
 * The item with its size recomputed (from kind, size, aspect and mat) and its centre at (u, y) on `wall`, moved
 * onto the wall; or the refusal when it is too big for that wall or overlaps another item there.
 */
function settle(state: RoomState, item: Decor, wall: DecorWall, u: number, y: number): Decor | Result {
  const dims = dimsOf(item);
  if (!fitsOnWall(wall, dims.w, dims.h, state.room)) {
    const len = wall === "back" || wall === "front" ? state.room.width : state.room.depth;
    const what = dims.w > len + 1e-9 ? `${dims.w.toFixed(2)} m wide, the wall is ${len.toFixed(2)} m` : `${dims.h.toFixed(2)} m tall, the room is ${state.room.height.toFixed(2)} m`;
    return refuse(state, `Too big for the ${WALL_LABELS[wall]}: ${what}`, "decor_too_big");
  }
  const placed = { ...item, ...dims, wall, ...clampOnWall(wall, u, y, dims.w, dims.h, state.room) } as Decor;
  const other = overlappingDecor(placed, state.decor.filter((d) => d.id !== item.id));
  if (other) return refuse(state, `Overlaps ${other.name} on the ${WALL_LABELS[wall]}: decorations may not overlap`, "decor_overlap");
  return placed;
}

const isResult = (v: Decor | Result): v is Result => "state" in v;

const sameDecor = (a: Decor, b: Decor) => JSON.stringify(a) === JSON.stringify(b);

/** A picture's aspect (width / height, upright) for a frame, or the refusal when the store has no such picture. */
function pictureAspect(state: RoomState, id: string, images: ImageLookup): number | Result {
  const info = images(id);
  if (!info || !(info.width > 0) || !(info.height > 0)) return refuse(state, "No such picture: upload it to /images first", "no_image");
  return clampFrameAspect(info.width / info.height);
}

/**
 * decor.* messages. decor.add hangs a new item (a placement record) on the wall nearest to the point unless
 * `wall` is given; decor.move / resize / style / image change one (no new record); remove and clear take them
 * down. Refusals: too_many_decor, not_a_frame, no_image, decor_too_big, decor_overlap, no_decor.
 */
export function reduceDecor(
  state: RoomState,
  msg: DecorMessage,
  makeId: (prefix: string) => string,
  images: ImageLookup = noImages,
): Result {
  const set = (d: Decor): Result => ({ state: { ...state, decor: state.decor.map((x) => (x.id === d.id ? d : x)) } });
  if (msg.type === "decor.add") {
    if (state.decor.length >= MAX_DECOR) return refuse(state, `Too many decorations: ${MAX_DECOR} is the most`, "too_many_decor");
    if (msg.kind !== "frame" && (msg.style !== undefined || msg.mat !== undefined || msg.image !== undefined)) {
      return refuse(state, "Only picture frames have a style, a mat or a picture", "not_a_frame");
    }
    const wall = msg.wall ?? nearestWall(msg, state.room);
    const { u, y } = wallCoords(wall, msg, state.room);
    const common = { id: makeId("decor-"), name: decorName(msg.kind, state.decor), wall, u, y, w: 0, h: 0, d: 0, size: msg.size ?? DEFAULT_DECOR_SIZE };
    let item: Decor;
    if (msg.kind === "frame") {
      let aspect = DEFAULT_FRAME_ASPECT;
      if (msg.image !== undefined) {
        const a = pictureAspect(state, msg.image, images);
        if (typeof a !== "number") return a;
        aspect = a;
      }
      item = { ...common, kind: "frame", style: msg.style ?? DEFAULT_FRAME_STYLE, mat: msg.mat ?? false, image: msg.image ?? null, aspect };
    } else {
      item = { ...common, kind: msg.kind };
    }
    const placed = settle(state, item, wall, u, y);
    if (isResult(placed)) return placed;
    return { state: { ...state, decor: [...state.decor, placed], placements: [...state.placements, { kind: "decor", id: placed.id }] } };
  }
  if (msg.type === "decor.clear") {
    if (state.decor.length === 0) return { state };
    return { state: { ...state, decor: [], placements: state.placements.filter((p) => p.kind !== "decor") } };
  }
  const item = state.decor.find((d) => d.id === msg.id);
  if (!item) return refuse(state, "No such decoration", "no_decor");
  const apply = (next: Decor, wall: DecorWall, u: number, y: number): Result => {
    const placed = settle(state, next, wall, u, y);
    if (isResult(placed)) return placed;
    return sameDecor(placed, item) ? { state } : set(placed);
  };
  switch (msg.type) {
    case "decor.move": {
      const wall = msg.wall ?? nearestWall(msg, state.room);
      const { u, y } = wallCoords(wall, msg, state.room);
      return apply(item, wall, u, y);
    }
    case "decor.resize":
      return item.size === msg.size ? { state } : apply({ ...item, size: msg.size }, item.wall, item.u, item.y);
    case "decor.style": {
      if (item.kind !== "frame") return refuse(state, "Only picture frames have a style or a mat", "not_a_frame");
      return apply({ ...item, style: msg.style ?? item.style, mat: msg.mat ?? item.mat }, item.wall, item.u, item.y);
    }
    case "decor.image": {
      if (item.kind !== "frame") return refuse(state, "Only picture frames can show a picture", "not_a_frame");
      // Emptying a frame keeps its shape.
      if (msg.image === null) return item.image === null ? { state } : set({ ...item, image: null });
      const a = pictureAspect(state, msg.image, images);
      if (typeof a !== "number") return a;
      return apply({ ...item, image: msg.image, aspect: a }, item.wall, item.u, item.y);
    }
    case "decor.remove":
      return {
        state: { ...state, decor: state.decor.filter((d) => d.id !== item.id), placements: dropDecorPlacement(state.placements, item.id) },
      };
  }
}
