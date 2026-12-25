import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { encodeMesh, type RoomMesh } from "../shared/mesh";
import type { RoomState, ServerMessage } from "../shared/protocol";
import { startApp, type App } from "./app";
import { MeshStore, meshIdOf, meshLine } from "./mesh";
import { createInitialState, reduce } from "./state";

const DEFAULT = { width: 4, height: 2.5, depth: 4 };

/** A floor square and a wall square in a room of that size. */
function mesh(room = DEFAULT, lift = 0): Uint8Array<ArrayBuffer> {
  const m: RoomMesh = {
    room,
    positions: Float32Array.from([0, lift, 0, 0, lift, 1, 1, lift, 0, 1, lift, 1, 0, 0, 2, 0, 1, 2, 0, 0, 3]),
    indices: Uint32Array.from([0, 1, 2, 2, 1, 3, 4, 5, 6]),
  };
  return encodeMesh(m);
}

describe("the store", () => {
  test("in memory: content id, the same bytes again, refusals, clear", () => {
    let t = 1000;
    const s = new MeshStore(undefined, () => t);
    const a = mesh();
    const r = s.put(a, DEFAULT);
    expect(r).toEqual({ ok: true, created: true, info: { id: meshIdOf(a), vertices: 7, triangles: 3, bytes: a.length, room: DEFAULT, updatedAt: 1000 } });
    t = 2000;
    expect(s.put(a.slice(), DEFAULT)).toMatchObject({ ok: true, created: false, info: { updatedAt: 1000 } });
    expect(s.put(new Uint8Array(), DEFAULT)).toEqual({ ok: false, status: 400, reason: "Empty body: send the mesh's bytes" });
    expect(s.put(mesh({ width: 6.24, height: 2.7, depth: 9.38 }), DEFAULT)).toEqual({
      ok: false,
      status: 409,
      reason: "Mesh is for a 6.24 x 2.70 x 9.38 m room but the room is 4.00 x 2.50 x 4.00 m: send room.set first",
    });
    expect(s.info?.id).toBe(meshIdOf(a));
    s.clear();
    expect(s.info).toBeNull();
    expect(meshLine(null)).toBe("Mesh: none");
    expect(meshLine({ id: "x", vertices: 21034, triangles: 38512, bytes: 714436, room: { width: 6.24, height: 2.7, depth: 9.38 }, updatedAt: Date.UTC(2026, 11, 20, 21, 4) })).toBe(
      "Mesh: 38512 triangles, 21034 vertices (698 KB), for a 6.24 x 2.70 x 9.38 m room, updated 2026-12-20T21:04:00.000Z",
    );
  });

  test("on disk: written, read back for the same room only, deleted by clear", () => {
    const dir = mkdtempSync(join(tmpdir(), "room-mesh-"));
    try {
      const file = join(dir, "sub", "room-mesh.bin");
      const room = { width: 6.24, height: 2.7, depth: 9.38 };
      const a = mesh(room);
      expect(new MeshStore(file).put(a, room)).toMatchObject({ ok: true, created: true });
      expect(existsSync(file)).toBe(true);
      const lines: string[] = [];
      const back = new MeshStore(file).load(room, (l) => lines.push(l));
      expect(back).toMatchObject({ id: meshIdOf(a), vertices: 7, triangles: 3, room });
      expect(new MeshStore(file).load(DEFAULT, (l) => lines.push(l))).toBeNull();
      expect(lines.at(-1)).toContain("it is for a 6.24 x 2.70 x 9.38 m room, the room is 4.00 x 2.50 x 4.00 m");
      writeFileSync(join(dir, "bad.bin"), "nope");
      expect(new MeshStore(join(dir, "bad.bin")).load(room, (l) => lines.push(l))).toBeNull();
      expect(lines.at(-1)).toContain("Not a room mesh");
      expect(new MeshStore(join(dir, "missing.bin")).load(room)).toBeNull();
      const s = new MeshStore(file);
      s.load(room);
      s.clear();
      expect(existsSync(file)).toBe(false);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("room.set to another size drops the mesh; the same size keeps it", () => {
    const info = { id: "abc", vertices: 3, triangles: 1, bytes: 76, room: DEFAULT, updatedAt: 1 };
    const s: RoomState = { ...createInitialState(), mesh: info };
    expect(reduce(s, { type: "room.set", width: 4, height: 2.5, depth: 4 }).mesh).toBe(info);
    expect(reduce(s, { type: "room.set", width: 4.0004, height: 2.5, depth: 4 }).mesh).toBe(info);
    expect(reduce(s, { type: "room.set", width: 5, height: 2.5, depth: 4 }).mesh).toBeNull();
    expect(createInitialState().mesh).toBeNull();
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

  const post = (body: Uint8Array<ArrayBuffer>) => fetch(`${http}/mesh`, { method: "POST", body, headers: { "content-type": "application/octet-stream" } });

  test("upload, broadcast, fetch with ETag, refusals, room.set and DELETE", async () => {
    const ws = new WebSocket(`ws://localhost:${app.server.port}/ws?role=console`);
    const states: RoomState[] = [];
    ws.onmessage = (ev) => {
      const m = JSON.parse(String(ev.data)) as ServerMessage;
      if (m.type === "state") states.push(m.state);
    };
    await new Promise<void>((resolve) => (ws.onopen = () => resolve()));
    const wait = async (pred: () => boolean) => {
      const end = performance.now() + 2000;
      while (!pred()) {
        if (performance.now() > end) throw new Error("timed out");
        await Bun.sleep(5);
      }
    };
    await wait(() => states.length > 0);
    expect(states.at(-1)!.mesh).toBeNull();
    expect((await fetch(`${http}/mesh`)).status).toBe(404);
    expect(await (await fetch(`${http}/`)).text()).toContain("\nMesh: none\n");

    const a = mesh();
    const r = await post(a);
    expect(r.status).toBe(201);
    expect(await r.json()).toEqual({ id: meshIdOf(a), vertices: 7, triangles: 3 });
    await wait(() => states.at(-1)?.mesh?.id === meshIdOf(a));
    expect(states.at(-1)!.mesh).toMatchObject({ vertices: 7, triangles: 3, bytes: a.length, room: DEFAULT });
    expect(app.getState().mesh?.id).toBe(meshIdOf(a));

    const g = await fetch(`${http}/mesh`);
    expect(g.status).toBe(200);
    expect(g.headers.get("etag")).toBe(`"${meshIdOf(a)}"`);
    expect(g.headers.get("x-mesh-id")).toBe(meshIdOf(a));
    expect(g.headers.get("content-type")).toBe("application/octet-stream");
    expect(new Uint8Array(await g.arrayBuffer())).toEqual(a);
    const cached = await fetch(`${http}/mesh`, { headers: { "if-none-match": `"${meshIdOf(a)}"` } });
    expect(cached.status).toBe(304);
    expect((await fetch(`${http}/mesh`, { headers: { "if-none-match": `"other"` } })).status).toBe(200);

    expect((await post(a.slice())).status).toBe(200);
    const bad = await post(new TextEncoder().encode("not a mesh at all, sorry about that"));
    expect(bad.status).toBe(400);
    expect(await bad.text()).toBe("Not a room mesh: it must start with RMSH");
    const wrong = await post(mesh({ width: 6, height: 2.5, depth: 4 }));
    expect(wrong.status).toBe(409);
    expect(await wrong.text()).toContain("send room.set first");
    expect((await post(new Uint8Array(8 * 1024 * 1024 + 10))).status).toBe(413);
    expect(app.getState().mesh?.id).toBe(meshIdOf(a)); // refusals keep the stored one
    expect(await (await fetch(`${http}/`)).text()).toContain("Mesh: 3 triangles, 7 vertices (0 KB), for a 4.00 x 2.50 x 4.00 m room, updated ");

    // A new room: the mesh goes; the new room's mesh is taken.
    ws.send(JSON.stringify({ type: "room.set", width: 6, height: 2.5, depth: 4 }));
    await wait(() => states.at(-1)?.room.width === 6);
    expect(states.at(-1)!.mesh).toBeNull();
    expect((await fetch(`${http}/mesh`)).status).toBe(404);
    const b = mesh({ width: 6, height: 2.5, depth: 4 }, 0.01);
    expect((await post(b)).status).toBe(201);
    await wait(() => states.at(-1)?.mesh?.id === meshIdOf(b));

    const del = await fetch(`${http}/mesh`, { method: "DELETE" });
    expect(del.status).toBe(200);
    await wait(() => states.at(-1)?.mesh === null);
    expect((await fetch(`${http}/mesh`, { method: "DELETE" })).status).toBe(404);
    ws.close();
  });
});

describe("persistence", () => {
  test("the mesh is read back on restart with the saved room", async () => {
    const dir = mkdtempSync(join(tmpdir(), "room-mesh-app-"));
    const layoutFile = join(dir, "room-layout.json");
    const meshFile = join(dir, "room-mesh.bin");
    try {
      const room = { width: 6.24, height: 2.7, depth: 9.38 };
      let app = startApp({ port: 0, layoutFile, meshFile });
      const ws = new WebSocket(`ws://localhost:${app.server.port}/ws?role=headset`);
      await new Promise<void>((resolve) => (ws.onopen = () => resolve()));
      ws.send(JSON.stringify({ type: "room.set", ...room }));
      const end = performance.now() + 2000;
      while (app.getState().room.width !== 6.24 && performance.now() < end) await Bun.sleep(5);
      const a = mesh(room);
      const r = await fetch(`http://localhost:${app.server.port}/mesh`, { method: "POST", body: a });
      expect(r.status).toBe(201);
      ws.close();
      await app.stop();
      app = startApp({ port: 0, layoutFile, meshFile });
      expect(app.getState().room).toEqual(room);
      expect(app.getState().mesh).toMatchObject({ id: meshIdOf(a), triangles: 3, room });
      const g = await fetch(`http://localhost:${app.server.port}/mesh`);
      expect(new Uint8Array(await g.arrayBuffer())).toEqual(a);
      await app.stop();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
