// The shared web browser panel: where it goes and which addresses it may open (pure).
// See docs/protocol.md, "浏览器面板" and "browser".
//
// `pos` is the centre of the panel (a flat rectangle, `width` × `height` metres, standing upright).
// `yaw` (radians about +y, normalised to [0, 2π)) is the way the page side FACES, with the same
// convention as the tree's angle: 0 faces the front of the room (−z, toward the Front view's
// viewer), π/2 faces +x (right), π faces +z (the far wall), 3π/2 faces −x (left).
//   normal(yaw) = (sin yaw, 0, −cos yaw)      the page faces this way
//   right(yaw)  = (cos yaw, 0, sin yaw)       the page's left-to-right direction, seen by its reader
// A reader standing on the normal side looks along −normal; the page's top edge is at pos.y + height/2.
// A panel turned to face the head has normal = horizontal direction from pos to the head.

import { clamp, surfaceAt, surfaceTop, type Room, type SurfaceBox, type Vec3 } from "./coords";
import { normalizeYaw } from "./chessboard";

export const DEFAULT_BROWSER_URL = "https://www.google.com/";
export const DEFAULT_BROWSER_WIDTH = 1.0;
export const DEFAULT_BROWSER_HEIGHT = 0.65;
export const MAX_URL_LENGTH = 2048;
export const MAX_TITLE_LENGTH = 200;

/** "Beside me": the panel centre goes this far ahead of the head (horizontally) ... */
export const BESIDE_AHEAD = 0.8;
/** ... this far to the head's right ... */
export const BESIDE_RIGHT = 0.55;
/** ... and this far below eye height. */
export const BESIDE_DROP = 0.15;
/** Without a head pose browser.open puts the centre this far in front of the cursor (toward −z) ... */
export const CURSOR_FALLBACK_AHEAD = 0.3;
/** ... at this height, facing the front of the room (yaw 0). */
export const CURSOR_FALLBACK_Y = 1.3;
/** The panel's side edges keep at least this far from the walls (m). */
export const PANEL_WALL_MARGIN = 0.05;
/** Its bottom edge keeps at least this far above the floor or a table / seat top under it, its top edge below the ceiling (m). */
export const PANEL_CLEARANCE = 0.02;

export interface PanelSize {
  width: number;
  height: number;
}

export interface BrowserState {
  /** Centre of the panel, room metres. */
  pos: Vec3;
  /** The way the page faces, radians about +y in [0, 2π); see the top of this file. */
  yaw: number;
  /** Panel size in metres. */
  width: number;
  height: number;
  /** The page the headset's web view shows (http or https): what browser.navigate asked for, then where the page went. */
  url: string;
  /** The page title as the headset's web view reports it (browser.location); "" until it has loaded. */
  title: string;
  /**
   * Bumped by every browser.navigate (and browser.open with a url); 1 for a new panel. A new seq tells the headset
   * to load `url`; its browser.location reports carry the seq they belong to.
   */
  seq: number;
}

export function panelNormal(yaw: number): Vec3 {
  return { x: Math.sin(yaw), y: 0, z: -Math.cos(yaw) };
}

export function panelRight(yaw: number): Vec3 {
  return { x: Math.cos(yaw), y: 0, z: Math.sin(yaw) };
}

/** The yaw that turns a panel at `from` to face `to` (horizontally); null when `to` is straight above or below. */
export function yawFacing(from: Vec3, to: Vec3): number | null {
  const dx = to.x - from.x;
  const dz = to.z - from.z;
  if (Math.hypot(dx, dz) < 1e-6) return null;
  return normalizeYaw(Math.atan2(dx, -dz));
}

/** The panel's corners: bottom-left, bottom-right, top-right, top-left as its reader sees them. */
export function panelCorners(p: { pos: Vec3; yaw: number; width: number; height: number }): Vec3[] {
  const r = panelRight(p.yaw);
  const hw = p.width / 2;
  const hh = p.height / 2;
  const at = (s: number, t: number) => ({ x: p.pos.x + s * hw * r.x, y: p.pos.y + t * hh, z: p.pos.z + s * hw * r.z });
  return [at(-1, -1), at(1, -1), at(1, 1), at(-1, 1)];
}

/**
 * Keep a panel centred near p inside the room: its side edges PANEL_WALL_MARGIN off the walls (centred
 * when the room is narrower than the panel), its bottom edge PANEL_CLEARANCE above the floor and above
 * the highest table / seat top under any part of it, its top edge PANEL_CLEARANCE under the ceiling
 * (the support wins when both cannot hold).
 */
export function fitPanel(p: Vec3, yaw: number, size: PanelSize, room: Room, landmarks: readonly SurfaceBox[]): Vec3 {
  const r = panelRight(yaw);
  const hw = size.width / 2;
  const m = PANEL_WALL_MARGIN;
  const cl = (v: number, half: number, span: number) => (span > 2 * (half + m) ? clamp(v, half + m, span - half - m) : span / 2);
  const x = cl(p.x, Math.abs(r.x) * hw, room.width);
  const z = cl(p.z, Math.abs(r.z) * hw, room.depth);
  let support = 0;
  for (const t of [-1, -0.5, 0, 0.5, 1]) {
    const s = surfaceAt(landmarks, x + t * hw * r.x, z + t * hw * r.z);
    if (s) support = Math.max(support, surfaceTop(s));
  }
  const minY = support + PANEL_CLEARANCE + size.height / 2;
  const maxY = room.height - PANEL_CLEARANCE - size.height / 2;
  const y = minY > maxY ? minY : clamp(p.y, minY, maxY);
  return { x, y, z };
}

/** Fit p, turn it to face `head` (keeping `yaw` when the head is right above), fit again with the final yaw. */
function faceAndFit(p: Vec3, yaw: number, head: Vec3 | null, size: PanelSize, room: Room, landmarks: readonly SurfaceBox[]) {
  let y0 = head ? (yawFacing(p, head) ?? yaw) : yaw;
  let pos = fitPanel(p, y0, size, room, landmarks);
  if (head) {
    y0 = yawFacing(pos, head) ?? y0;
    pos = fitPanel(pos, y0, size, room, landmarks);
  }
  return { pos, yaw: y0 };
}

/**
 * Where browser.open puts the panel. With a head pose: BESIDE_AHEAD ahead of the head (forward flattened
 * to the floor; straight down or up counts as facing +z), BESIDE_RIGHT to its right, BESIDE_DROP below eye
 * height, turned to face the head, then fitted (fitPanel). Without one: CURSOR_FALLBACK_AHEAD in front of the
 * cursor (−z), CURSOR_FALLBACK_Y high, facing the front of the room (yaw 0), fitted.
 */
export function besidePose(
  head: { pos: Vec3; forward: Vec3 } | null,
  cursor: Vec3,
  size: PanelSize,
  room: Room,
  landmarks: readonly SurfaceBox[],
): { pos: Vec3; yaw: number } {
  if (!head) {
    const p = { x: cursor.x, y: CURSOR_FALLBACK_Y, z: cursor.z - CURSOR_FALLBACK_AHEAD };
    return { pos: fitPanel(p, 0, size, room, landmarks), yaw: 0 };
  }
  const f = head.forward;
  const l = Math.hypot(f.x, f.z);
  const fx = l > 0.1 ? f.x / l : 0;
  const fz = l > 0.1 ? f.z / l : 1;
  // The head's right, looking along (fx, fz): (fz, −fx) (looking +z, right is +x).
  const c = {
    x: head.pos.x + BESIDE_AHEAD * fx + BESIDE_RIGHT * fz,
    y: head.pos.y - BESIDE_DROP,
    z: head.pos.z + BESIDE_AHEAD * fz - BESIDE_RIGHT * fx,
  };
  return faceAndFit(c, 0, head.pos, size, room, landmarks);
}

/**
 * Where browser.place (and browser.open with x, y, z) puts the panel: centred near p, turned to face the
 * head (no head pose: `yaw` kept), fitted so it does not sink into a wall, the floor or a table / seat.
 */
export function placePose(
  p: Vec3,
  head: Vec3 | null,
  yaw: number,
  size: PanelSize,
  room: Room,
  landmarks: readonly SurfaceBox[],
): { pos: Vec3; yaw: number } {
  return faceAndFit(p, yaw, head, size, room, landmarks);
}

export type UrlCheck = { ok: true; url: string } | { ok: false; reason: string };

/** An address the browser may open: http or https with a host, at most MAX_URL_LENGTH long. Returns the parsed href. */
export function checkBrowserUrl(raw: string): UrlCheck {
  const s = raw.trim();
  const tooLong: UrlCheck = { ok: false, reason: `Address too long: ${MAX_URL_LENGTH} characters at most` };
  if (s === "") return { ok: false, reason: "Empty address" };
  if (s.length > MAX_URL_LENGTH) return tooLong;
  let u: URL;
  try {
    u = new URL(s);
  } catch {
    return { ok: false, reason: "Not a web address: only http and https addresses can be opened" };
  }
  if (u.protocol !== "http:" && u.protocol !== "https:") return { ok: false, reason: "Only http and https addresses can be opened" };
  if (u.hostname === "") return { ok: false, reason: "Not a web address: only http and https addresses can be opened" };
  if (u.href.length > MAX_URL_LENGTH) return tooLong;
  return { ok: true, url: u.href };
}
