// The browser mirror: the headset's web view is the only browser. The headset sends pictures of its page
// (binary WebSocket frames, below) that the server relays to consoles, and consoles send input for the page
// (browser.click / wheel / type / key / history) that the server relays to headsets. Neither is part of the
// state, neither is saved or logged. Swift side: RoomCore BrowserMirror.swift. See docs/protocol.md, "浏览器镜像".

// ---------- Frames (headset -> server -> consoles), binary ----------
//
//   bytes 0..3   "RBF1" (ASCII)
//   bytes 4..7   N, the header length, unsigned 32-bit big-endian
//   bytes 8..    N bytes of UTF-8 JSON: { "seq": state.browser.seq the page belongs to,
//                                        "w": page viewport width, "h": its height (CSS pixels) }
//   then         the JPEG picture of the viewport (starts FF D8)

export const FRAME_MAGIC = "RBF1";
/** A frame (header and JPEG) may be at most this big; bigger ones are dropped. */
export const MAX_FRAME_BYTES = 2 * 1024 * 1024;
/** The JSON header may be at most this long. */
export const MAX_FRAME_HEADER_BYTES = 1024;

export interface FrameHeader {
  seq: number;
  w: number;
  h: number;
}

export interface Frame {
  header: FrameHeader;
  jpeg: Uint8Array;
}

export function encodeFrame(header: FrameHeader, jpeg: Uint8Array): Uint8Array {
  const json = new TextEncoder().encode(JSON.stringify(header));
  const out = new Uint8Array(8 + json.length + jpeg.length);
  out.set(new TextEncoder().encode(FRAME_MAGIC), 0);
  new DataView(out.buffer).setUint32(4, json.length, false);
  out.set(json, 8);
  out.set(jpeg, 8 + json.length);
  return out;
}

/** A well-formed frame, or null (wrong magic, header too long or not JSON, no JPEG, too big). */
export function decodeFrame(data: Uint8Array): Frame | null {
  if (data.length < 8 || data.length > MAX_FRAME_BYTES) return null;
  for (let i = 0; i < 4; i++) if (data[i] !== FRAME_MAGIC.charCodeAt(i)) return null;
  const n = new DataView(data.buffer, data.byteOffset, data.byteLength).getUint32(4, false);
  if (n > MAX_FRAME_HEADER_BYTES || 8 + n + 2 > data.length) return null;
  let h: unknown;
  try {
    h = JSON.parse(new TextDecoder().decode(data.subarray(8, 8 + n)));
  } catch {
    return null;
  }
  if (typeof h !== "object" || h === null) return null;
  const { seq, w, h: height } = h as Record<string, unknown>;
  const pos = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v) && v > 0;
  if (typeof seq !== "number" || !Number.isInteger(seq) || !pos(w) || !pos(height)) return null;
  const jpeg = data.subarray(8 + n);
  if (jpeg[0] !== 0xff || jpeg[1] !== 0xd8) return null;
  return { header: { seq, w, h: height }, jpeg };
}

// ---------- Input (console -> server -> headsets), JSON text ----------

/** Keys the console can press in the page (the headset types them with RoomCore BrowserKeyboardScript). */
export const BROWSER_KEYS = ["return", "backspace", "left", "right"] as const;
export type BrowserKey = (typeof BROWSER_KEYS)[number];
export const BROWSER_HISTORY_ACTIONS = ["back", "forward", "reload"] as const;
export type BrowserHistoryAction = (typeof BROWSER_HISTORY_ACTIONS)[number];
/** browser.type text is cut to this many characters. */
export const MAX_TYPE_LENGTH = 500;
/** browser.wheel deltas are clamped to this many viewports. */
export const MAX_WHEEL = 5;

/**
 * u, v: a point in the page's viewport as fractions (0,0 top left, 1,1 bottom right). dx, dy: how far to scroll,
 * in viewport widths / heights (dy 1 = one screenful down).
 */
export type BrowserInput =
  | { type: "browser.click"; u: number; v: number }
  | { type: "browser.wheel"; u: number; v: number; dx: number; dy: number }
  | { type: "browser.type"; text: string }
  | { type: "browser.key"; key: BrowserKey }
  | { type: "browser.history"; action: BrowserHistoryAction };

export const BROWSER_INPUT_TYPES: readonly BrowserInput["type"][] = [
  "browser.click",
  "browser.wheel",
  "browser.type",
  "browser.key",
  "browser.history",
];

const isNum = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v);
const unit = (v: unknown): v is number => isNum(v) && v >= 0 && v <= 1;
const clampWheel = (v: number) => Math.min(MAX_WHEEL, Math.max(-MAX_WHEEL, v));

/** One input message (a JSON string or a parsed value), or null when it is not one or is malformed. */
export function parseBrowserInput(raw: unknown): BrowserInput | null {
  let m: unknown = raw;
  if (typeof raw === "string") {
    try {
      m = JSON.parse(raw);
    } catch {
      return null;
    }
  }
  if (typeof m !== "object" || m === null || Array.isArray(m)) return null;
  const o = m as Record<string, unknown>;
  switch (o.type) {
    case "browser.click":
      return unit(o.u) && unit(o.v) ? { type: "browser.click", u: o.u, v: o.v } : null;
    case "browser.wheel":
      if (!unit(o.u) || !unit(o.v) || !isNum(o.dx) || !isNum(o.dy)) return null;
      return { type: "browser.wheel", u: o.u, v: o.v, dx: clampWheel(o.dx), dy: clampWheel(o.dy) };
    case "browser.type":
      return typeof o.text === "string" && o.text !== "" ? { type: "browser.type", text: [...o.text].slice(0, MAX_TYPE_LENGTH).join("") } : null;
    case "browser.key":
      return (BROWSER_KEYS as readonly unknown[]).includes(o.key) ? { type: "browser.key", key: o.key as BrowserKey } : null;
    case "browser.history":
      return (BROWSER_HISTORY_ACTIONS as readonly unknown[]).includes(o.action)
        ? { type: "browser.history", action: o.action as BrowserHistoryAction }
        : null;
    default:
      return null;
  }
}
