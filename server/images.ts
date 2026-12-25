// The picture store behind the frames' pictures: POST /images takes a JPEG or PNG, GET /images/<id> serves it,
// GET /images lists them newest first (docs/protocol.md "图片"). Pictures are kept by content: the id is the
// first 24 hex digits of the SHA-256 of the bytes, so the same picture uploaded twice has the same id. With a
// directory they are files <id>.png / <id>.jpg there (and survive restarts); without one (tests) they stay in
// memory. The bytes are stored and served unchanged.

import { mkdirSync, readFileSync, readdirSync, renameSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isImageId } from "../shared/decor";
import type { ImageLookup } from "./decor";

export const MAX_IMAGE_BYTES = 8 * 1024 * 1024;
/** Pictures wider or taller than this (pixels) are refused: the headset could not make a texture of them. */
export const MAX_IMAGE_SIDE = 16384;

export type ImageType = "png" | "jpeg";
export const IMAGE_MIME: Record<ImageType, string> = { png: "image/png", jpeg: "image/jpeg" };
const EXT: Record<ImageType, string> = { png: "png", jpeg: "jpg" };

export interface PictureInfo {
  type: ImageType;
  /** Upright size in pixels: for a JPEG whose EXIF orientation is 5–8 (turned a quarter) width and height are swapped. */
  width: number;
  height: number;
  /** EXIF orientation 1–8 (1 for PNG and for JPEGs without one). */
  orientation: number;
}

const u16be = (b: Uint8Array, i: number) => (b[i]! << 8) | b[i + 1]!;
const u32be = (b: Uint8Array, i: number) => ((b[i]! << 24) | (b[i + 1]! << 16) | (b[i + 2]! << 8) | b[i + 3]!) >>> 0;

const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

/** "png", "jpeg" or null, from the first bytes (not from any Content-Type). */
export function sniffImageType(b: Uint8Array): ImageType | null {
  if (b.length >= 8 && PNG_SIGNATURE.every((v, i) => b[i] === v)) return "png";
  if (b.length >= 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return "jpeg";
  return null;
}

/** The orientation tag (0x0112) of an EXIF block whose TIFF header starts at `tiff`; 1 when absent or unreadable. */
function exifOrientation(b: Uint8Array, tiff: number, end: number): number {
  if (tiff + 8 > end) return 1;
  const le = b[tiff] === 0x49 && b[tiff + 1] === 0x49;
  const be = b[tiff] === 0x4d && b[tiff + 1] === 0x4d;
  if (!le && !be) return 1;
  const r16 = (i: number) => (le ? b[i]! | (b[i + 1]! << 8) : u16be(b, i));
  const r32 = (i: number) => (le ? (b[i]! | (b[i + 1]! << 8) | (b[i + 2]! << 16) | (b[i + 3]! << 24)) >>> 0 : u32be(b, i));
  if (r16(tiff + 2) !== 42) return 1;
  const ifd = tiff + r32(tiff + 4);
  if (ifd + 2 > end) return 1;
  const n = r16(ifd);
  for (let k = 0; k < n; k++) {
    const e = ifd + 2 + 12 * k;
    if (e + 12 > end) return 1;
    if (r16(e) === 0x0112) {
      const v = r16(e + 8);
      return v >= 1 && v <= 8 ? v : 1;
    }
  }
  return 1;
}

const isSof = (m: number) => m >= 0xc0 && m <= 0xcf && m !== 0xc4 && m !== 0xc8 && m !== 0xcc;

/**
 * Type and size of a PNG (from IHDR) or a JPEG (from the first SOFn frame header, turned upright by the EXIF
 * orientation in APP1 when there is one); null for anything else, a truncated header or a zero size.
 */
export function readPictureInfo(b: Uint8Array): PictureInfo | null {
  const type = sniffImageType(b);
  if (type === "png") {
    if (b.length < 24 || String.fromCharCode(b[12]!, b[13]!, b[14]!, b[15]!) !== "IHDR") return null;
    const width = u32be(b, 16);
    const height = u32be(b, 20);
    return width > 0 && height > 0 ? { type, width, height, orientation: 1 } : null;
  }
  if (type !== "jpeg") return null;
  let orientation = 1;
  let i = 2;
  while (i < b.length) {
    if (b[i] !== 0xff) return null;
    while (i < b.length && b[i] === 0xff) i += 1; // fill bytes
    if (i >= b.length) return null;
    const marker = b[i]!;
    i += 1;
    if (marker === 0xd8 || marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) continue; // no length
    if (marker === 0xd9 || marker === 0xda) return null; // end of image / scan data before any frame header
    if (i + 2 > b.length) return null;
    const len = u16be(b, i);
    if (len < 2 || i + len > b.length) return null;
    const data = i + 2;
    const end = i + len;
    if (marker === 0xe1 && end - data >= 6 && String.fromCharCode(...b.subarray(data, data + 4)) === "Exif" && b[data + 4] === 0 && b[data + 5] === 0) {
      orientation = exifOrientation(b, data + 6, end);
    }
    if (isSof(marker)) {
      if (end - data < 5) return null;
      const h = u16be(b, data + 1);
      const w = u16be(b, data + 3);
      if (w === 0 || h === 0) return null;
      const turned = orientation >= 5;
      return { type, width: turned ? h : w, height: turned ? w : h, orientation };
    }
    i = end;
  }
  return null;
}

/** The id of a picture: the first 24 hex digits of the SHA-256 of its bytes. */
export function imageIdOf(bytes: Uint8Array): string {
  return new Bun.CryptoHasher("sha256").update(bytes).digest("hex").slice(0, 24);
}

export interface StoredImage {
  id: string;
  type: ImageType;
  width: number;
  height: number;
  orientation: number;
  /** Size of the file in bytes. */
  bytes: number;
  /** When it was (last) uploaded, ms since the epoch; the list is newest first by this. */
  added: number;
}

export type PutResult =
  | { ok: true; image: StoredImage; created: boolean }
  | { ok: false; status: number; reason: string };

/** Why an upload is refused, or null when the bytes are a picture the store takes. */
export function checkUpload(bytes: Uint8Array): { status: number; reason: string } | { info: PictureInfo } {
  if (bytes.length === 0) return { status: 400, reason: "Empty body: send the picture's bytes" };
  if (bytes.length > MAX_IMAGE_BYTES) return { status: 413, reason: "Picture too large: 8 MB at most" };
  if (!sniffImageType(bytes)) return { status: 415, reason: "Only JPEG and PNG pictures can be uploaded" };
  const info = readPictureInfo(bytes);
  if (!info) return { status: 400, reason: "Could not read the picture's size" };
  if (info.width > MAX_IMAGE_SIDE || info.height > MAX_IMAGE_SIDE) {
    return { status: 400, reason: `Picture too large: ${MAX_IMAGE_SIDE} pixels per side at most` };
  }
  return { info };
}

const FILE_NAME = /^([0-9a-f]{24})\.(png|jpg)$/;

export class ImageStore {
  private readonly items = new Map<string, StoredImage & { data?: Uint8Array }>();

  /** `dir` undefined: memory only (tests). The directory is created when missing and read back at once. */
  constructor(
    readonly dir?: string,
    private readonly now: () => number = Date.now,
  ) {
    if (dir === undefined) return;
    mkdirSync(dir, { recursive: true });
    for (const name of readdirSync(dir)) {
      const m = FILE_NAME.exec(name);
      if (!m) continue;
      try {
        const path = join(dir, name);
        const bytes = new Uint8Array(readFileSync(path));
        const info = readPictureInfo(bytes);
        if (!info || EXT[info.type] !== m[2]) continue;
        this.items.set(m[1]!, { id: m[1]!, ...info, bytes: bytes.length, added: statSync(path).mtimeMs });
      } catch {
        // unreadable file: skipped
      }
    }
  }

  get count(): number {
    return this.items.size;
  }

  /** Store a picture (or find it again: then it moves to the front of the list). */
  put(bytes: Uint8Array): PutResult {
    const c = checkUpload(bytes);
    if (!("info" in c)) return { ok: false, ...c };
    const id = imageIdOf(bytes);
    const added = this.now();
    const old = this.items.get(id);
    if (old) {
      old.added = added;
      if (this.dir !== undefined) {
        try {
          const t = new Date(added);
          utimesSync(this.path(old), t, t);
        } catch {
          // the list order is only a nicety
        }
      }
      return { ok: true, image: this.public(old), created: false };
    }
    const image: StoredImage = { id, ...c.info, bytes: bytes.length, added };
    if (this.dir === undefined) {
      this.items.set(id, { ...image, data: bytes.slice() });
    } else {
      const path = this.path(image);
      const tmp = `${path}.${process.pid}.tmp`;
      writeFileSync(tmp, bytes);
      renameSync(tmp, path);
      this.items.set(id, image);
    }
    return { ok: true, image, created: true };
  }

  info(id: string): StoredImage | null {
    const it = isImageId(id) ? this.items.get(id) : undefined;
    return it ? this.public(it) : null;
  }

  /** For the reducer (decor.add / decor.image): the upright size of a stored picture. */
  readonly lookup: ImageLookup = (id) => {
    const it = this.info(id);
    return it ? { width: it.width, height: it.height } : null;
  };

  /** Newest first. */
  list(): StoredImage[] {
    return [...this.items.values()].map((it) => this.public(it)).sort((a, b) => b.added - a.added || a.id.localeCompare(b.id));
  }

  /** The response for GET /images/<id>: the bytes with their type and long caching (ids never change), or 404. */
  response(id: string): Response {
    const it = isImageId(id) ? this.items.get(id) : undefined;
    if (!it) return new Response("No such picture", { status: 404, headers: { "content-type": "text/plain; charset=utf-8" } });
    const headers = { "content-type": IMAGE_MIME[it.type], "cache-control": "public, max-age=31536000, immutable" };
    return new Response(it.data ?? Bun.file(this.path(it)), { headers });
  }

  private path(it: { id: string; type: ImageType }): string {
    return join(this.dir!, `${it.id}.${EXT[it.type]}`);
  }

  private public(it: StoredImage & { data?: Uint8Array }): StoredImage {
    const { data: _data, ...rest } = it;
    return rest;
  }
}

const text = (status: number, body: string) => new Response(body, { status, headers: { "content-type": "text/plain; charset=utf-8" } });

/** POST /images: the body is the picture's bytes. 201 (new) or 200 (already stored) with { id, width, height }. */
export async function handleUpload(store: ImageStore, req: Request, log: (line: string) => void = () => {}): Promise<Response> {
  const declared = Number(req.headers.get("content-length") ?? "0");
  if (declared > MAX_IMAGE_BYTES) return text(413, "Picture too large: 8 MB at most");
  const bytes = new Uint8Array(await req.arrayBuffer());
  let r: PutResult;
  try {
    r = store.put(bytes);
  } catch (e) {
    log(`storing a picture failed: ${e instanceof Error ? e.message : String(e)}`);
    return text(500, "Could not store the picture");
  }
  if (!r.ok) return text(r.status, r.reason);
  const { id, width, height, type } = r.image;
  if (r.created) log(`picture stored: ${id} ${type} ${width}x${height} (${(bytes.length / 1024).toFixed(0)} KB)`);
  return Response.json({ id, width, height }, { status: r.created ? 201 : 200 });
}

/** GET /images: [{ id, width, height }], newest first. */
export function handleList(store: ImageStore): Response {
  return Response.json(store.list().map(({ id, width, height }) => ({ id, width, height })));
}
