import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdtempSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { RoomState, ServerMessage } from "../shared/protocol";
import type { FrameDecor } from "../shared/decor";
import { startApp, type App } from "./app";
import { ImageStore, MAX_IMAGE_BYTES, imageIdOf, readPictureInfo, sniffImageType } from "./images";

/** A PNG header (signature + IHDR) followed by `extra` bytes; enough for the size reader and the store. */
function png(width: number, height: number, extra = 16): Uint8Array<ArrayBuffer> {
  const b = new Uint8Array(33 + extra);
  b.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]);
  new DataView(b.buffer).setUint32(16, width);
  new DataView(b.buffer).setUint32(20, height);
  b[24] = 8;
  b[25] = 6;
  for (let i = 33; i < b.length; i++) b[i] = i & 0xff;
  return b;
}

/** A JPEG with an optional EXIF orientation (APP1, little- or big-endian), a DQT-like filler segment and SOF0. */
function jpeg(width: number, height: number, orientation?: number, bigEndian = false): Uint8Array<ArrayBuffer> {
  const parts: number[] = [0xff, 0xd8];
  // APP0 JFIF
  parts.push(0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00);
  if (orientation !== undefined) {
    const tiff: number[] = [];
    const w16 = (v: number) => (bigEndian ? tiff.push(v >> 8, v & 0xff) : tiff.push(v & 0xff, v >> 8));
    const w32 = (v: number) => (bigEndian ? tiff.push(v >>> 24, (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff) : tiff.push(v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, v >>> 24));
    tiff.push(...(bigEndian ? [0x4d, 0x4d] : [0x49, 0x49]));
    w16(42);
    w32(8);
    w16(2); // two entries: something else, then the orientation
    w16(0x010f); w16(2); w32(4); w32(0);
    w16(0x0112); w16(3); w32(1); w16(orientation); w16(0);
    w32(0);
    const body = [0x45, 0x78, 0x69, 0x66, 0, 0, ...tiff];
    parts.push(0xff, 0xe1, (body.length + 2) >> 8, (body.length + 2) & 0xff, ...body);
  }
  // DQT filler
  parts.push(0xff, 0xdb, 0x00, 0x05, 1, 2, 3);
  // SOF0: length 17, precision 8, height, width, 3 components
  parts.push(0xff, 0xc0, 0x00, 0x11, 0x08, height >> 8, height & 0xff, width >> 8, width & 0xff, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1);
  parts.push(0xff, 0xda, 0x00, 0x02, 0x12, 0x34, 0xff, 0xd9);
  return new Uint8Array(parts);
}

describe("reading the picture size", () => {
  test("PNG and JPEG, with EXIF orientation turning the size upright", () => {
    expect(readPictureInfo(png(640, 480))).toEqual({ type: "png", width: 640, height: 480, orientation: 1 });
    expect(readPictureInfo(jpeg(4032, 3024))).toEqual({ type: "jpeg", width: 4032, height: 3024, orientation: 1 });
    expect(readPictureInfo(jpeg(4032, 3024, 6))).toEqual({ type: "jpeg", width: 3024, height: 4032, orientation: 6 });
    expect(readPictureInfo(jpeg(4032, 3024, 8, true))).toEqual({ type: "jpeg", width: 3024, height: 4032, orientation: 8 });
    expect(readPictureInfo(jpeg(4032, 3024, 3, true))).toEqual({ type: "jpeg", width: 4032, height: 3024, orientation: 3 });
    expect(readPictureInfo(jpeg(100, 50, 42))).toEqual({ type: "jpeg", width: 100, height: 50, orientation: 1 });
  });

  test("anything else, truncated headers and zero sizes are null", () => {
    const gif = new TextEncoder().encode("GIF89a\x01\x00\x01\x00");
    expect(sniffImageType(gif)).toBeNull();
    expect(readPictureInfo(gif)).toBeNull();
    expect(readPictureInfo(new Uint8Array())).toBeNull();
    expect(readPictureInfo(png(640, 480).slice(0, 20))).toBeNull();
    expect(readPictureInfo(png(0, 480))).toBeNull();
    const j = jpeg(800, 600);
    expect(readPictureInfo(j.slice(0, j.length - 20))).toBeNull(); // cut inside the SOF segment
    expect(readPictureInfo(new Uint8Array([0xff, 0xd8, 0xff, 0xda, 0, 2, 0xff, 0xd9]))).toBeNull(); // scan before any frame header
    expect(readPictureInfo(new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0x00]))).toBeNull();
  });
});

describe("the store", () => {
  test("in memory: content ids, the same picture once, newest first, refusals", () => {
    let t = 1000;
    const s = new ImageStore(undefined, () => t);
    const a = png(640, 480);
    const r1 = s.put(a);
    expect(r1).toMatchObject({ ok: true, created: true, image: { id: imageIdOf(a), type: "png", width: 640, height: 480, bytes: a.length, added: 1000 } });
    expect(imageIdOf(a)).toMatch(/^[0-9a-f]{24}$/);
    t = 2000;
    const b = jpeg(300, 400);
    s.put(b);
    expect(s.list().map((i) => i.id)).toEqual([imageIdOf(b), imageIdOf(a)]);
    t = 3000;
    const again = s.put(a.slice());
    expect(again).toMatchObject({ ok: true, created: false, image: { id: imageIdOf(a), added: 3000 } });
    expect(s.count).toBe(2);
    expect(s.list()[0]!.id).toBe(imageIdOf(a));
    expect(s.lookup(imageIdOf(b))).toEqual({ width: 300, height: 400 });
    expect(s.lookup("ffffffffffffffffffffffff")).toBeNull();
    expect(s.info("../../etc/passwd")).toBeNull();
    expect(s.put(new Uint8Array())).toMatchObject({ ok: false, status: 400 });
    expect(s.put(new TextEncoder().encode("hello world"))).toMatchObject({ ok: false, status: 415, reason: "Only JPEG and PNG pictures can be uploaded" });
    expect(s.put(png(20000, 10))).toMatchObject({ ok: false, status: 400, reason: "Picture too large: 16384 pixels per side at most" });
    expect(s.put(new Uint8Array(MAX_IMAGE_BYTES + 1).fill(0xff))).toMatchObject({ ok: false, status: 413 });
  });

  test("on disk: files named by id, read back by a new store", async () => {
    const dir = mkdtempSync(join(tmpdir(), "room-images-"));
    try {
      const s = new ImageStore(join(dir, "images"));
      const a = png(640, 480);
      const b = jpeg(300, 400, 6);
      s.put(a);
      s.put(b);
      expect(readdirSync(join(dir, "images")).sort()).toEqual([`${imageIdOf(a)}.png`, `${imageIdOf(b)}.jpg`].sort());
      const t = new ImageStore(join(dir, "images"));
      expect(t.count).toBe(2);
      expect(t.info(imageIdOf(b))).toMatchObject({ type: "jpeg", width: 400, height: 300, orientation: 6 });
      const res = t.response(imageIdOf(a));
      expect(res.headers.get("content-type")).toBe("image/png");
      expect(new Uint8Array(await res.arrayBuffer())).toEqual(a);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("over HTTP and WebSocket", () => {
  let app: App;
  let http: string;
  beforeAll(() => {
    app = startApp({ port: 0 });
    http = `http://localhost:${app.server.port}`;
  });
  afterAll(async () => {
    await app.stop();
  });

  const upload = (body: Uint8Array<ArrayBuffer>, type = "application/octet-stream") => fetch(`${http}/images`, { method: "POST", body, headers: { "content-type": type } });

  test("upload, fetch and list", async () => {
    const a = png(1200, 800);
    const r = await upload(a);
    expect(r.status).toBe(201);
    const j = (await r.json()) as { id: string; width: number; height: number };
    expect(j).toEqual({ id: imageIdOf(a), width: 1200, height: 800 });
    const again = await upload(a);
    expect(again.status).toBe(200);
    expect(await again.json()).toEqual(j);
    const g = await fetch(`${http}/images/${j.id}`);
    expect(g.status).toBe(200);
    expect(g.headers.get("content-type")).toBe("image/png");
    expect(g.headers.get("cache-control")).toContain("immutable");
    expect(new Uint8Array(await g.arrayBuffer())).toEqual(a);
    const b = jpeg(640, 480, 6);
    await upload(b, "image/jpeg");
    const list = (await (await fetch(`${http}/images`)).json()) as Array<{ id: string; width: number; height: number }>;
    expect(list[0]).toEqual({ id: imageIdOf(b), width: 480, height: 640 });
    expect(list.map((i) => i.id)).toContain(j.id);
    const page = await (await fetch(`${http}/`)).text();
    expect(page).toContain("Decor: none, 2 pictures stored");
  });

  test("bad uploads are refused with a reason", async () => {
    const r1 = await upload(new TextEncoder().encode("<svg></svg>"), "image/png"); // the Content-Type does not count
    expect(r1.status).toBe(415);
    expect(await r1.text()).toBe("Only JPEG and PNG pictures can be uploaded");
    const r2 = await upload(new Uint8Array());
    expect(r2.status).toBe(400);
    const r3 = await upload(new Uint8Array(MAX_IMAGE_BYTES + 10).fill(0xff));
    expect(r3.status).toBe(413);
    const r4 = await upload(png(640, 480).slice(0, 20));
    expect(r4.status).toBe(400);
    expect(await r4.text()).toBe("Could not read the picture's size");
  });

  test("ids are checked strictly: no way out of the store", async () => {
    for (const path of [
      "/images/..%2F..%2Fpackage.json",
      "/images/%2e%2e%2fpackage.json",
      "/images/..%5C..%5Cpackage.json",
      "/images/ABCDEF0123456789ABCDEF01",
      "/images/ffffffffffffffffffffffff",
      "/images/ffffffffffffffffffffffff.png",
      "/images/",
      "/images/a/b",
    ]) {
      const r = await fetch(`${http}${path}`);
      expect(r.status).toBe(404);
      expect(r.headers.get("content-type") ?? "").not.toContain("image/");
    }
  });

  test("an uploaded picture goes into a frame, which takes its shape", async () => {
    const pic = jpeg(3000, 2000);
    const { id } = (await (await upload(pic)).json()) as { id: string };
    const ws = new WebSocket(`ws://localhost:${app.server.port}/ws?role=console`);
    const states: RoomState[] = [];
    const errors: Array<{ reason: string; code?: string }> = [];
    ws.onmessage = (ev) => {
      const m = JSON.parse(String(ev.data)) as ServerMessage;
      if (m.type === "state") states.push(m.state);
      else errors.push({ reason: m.reason, code: m.code });
    };
    await new Promise<void>((resolve) => (ws.onopen = () => resolve()));
    const wait = async (pred: () => boolean) => {
      const end = performance.now() + 2000;
      while (!pred()) {
        if (performance.now() > end) throw new Error("timed out");
        await Bun.sleep(5);
      }
    };
    ws.send(JSON.stringify({ type: "decor.add", kind: "frame", x: 2, y: 1.5, z: 3.9 }));
    await wait(() => (states.at(-1)?.decor.length ?? 0) === 1);
    const frame = states.at(-1)!.decor[0] as FrameDecor;
    ws.send(JSON.stringify({ type: "decor.image", id: frame.id, image: "ffffffffffffffffffffffff" }));
    await wait(() => errors.length === 1);
    expect(errors[0]).toEqual({ reason: "No such picture: upload it to /images first", code: "no_image" });
    ws.send(JSON.stringify({ type: "decor.image", id: frame.id, image: id }));
    await wait(() => (states.at(-1)?.decor[0] as FrameDecor).image === id);
    const f = states.at(-1)!.decor[0] as FrameDecor;
    expect(f.aspect).toBe(1.5);
    expect(f.w).toBe(0.5);
    expect(f.wall).toBe("back");
    ws.send(JSON.stringify({ type: "decor.add", kind: "frame", x: 0.5, y: 1.5, z: 3.9, image: id, size: "small" }));
    await wait(() => (states.at(-1)?.decor.length ?? 0) === 2);
    expect(states.at(-1)!.decor[1]).toMatchObject({ name: "Frame 2", image: id, aspect: 1.5, w: 0.3 });
    const page = await (await fetch(`${http}/`)).text();
    expect(page).toContain("Decor: 2 on the walls");
    ws.close();
  });
});
