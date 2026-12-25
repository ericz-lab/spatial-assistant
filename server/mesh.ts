// The stored room mesh (docs/protocol.md "房间网格"): POST /mesh takes the headset's mesh (shared/mesh.ts format,
// checked with decodeMesh and against the current room), GET /mesh serves it with its id as the ETag, DELETE /mesh
// removes it. There is one mesh at a time; the state's `mesh` field says which (id = first 24 hex digits of the
// SHA-256 of the bytes). With a file it is kept there (and read back on start when it fits the saved room);
// without one (tests) it stays in memory. The bytes are stored and served unchanged.

import { readFileSync, renameSync, rmSync, statSync, writeFileSync, mkdirSync } from "node:fs";
import { dirname } from "node:path";
import type { Room } from "../shared/coords";
import { MAX_MESH_BYTES, decodeMesh, meshTriangleCount, meshVertexCount, sameRoom } from "../shared/mesh";
import type { MeshInfo } from "../shared/protocol";

export function meshIdOf(bytes: Uint8Array): string {
  return new Bun.CryptoHasher("sha256").update(bytes).digest("hex").slice(0, 24);
}

/** The header's Float32 sizes back to millimetres (6.239999771 -> 6.24). */
const mm = (r: Room): Room => ({ width: Math.round(r.width * 1000) / 1000, height: Math.round(r.height * 1000) / 1000, depth: Math.round(r.depth * 1000) / 1000 });

const size = (r: Room) => `${r.width.toFixed(2)} x ${r.height.toFixed(2)} x ${r.depth.toFixed(2)} m`;

export type MeshPutResult = { ok: true; info: MeshInfo; created: boolean } | { ok: false; status: number; reason: string };

export class MeshStore {
  private bytes: Uint8Array | null = null;
  private meta: MeshInfo | null = null;

  /** `file` undefined: memory only (tests). */
  constructor(
    readonly file?: string,
    private readonly now: () => number = Date.now,
  ) {}

  get info(): MeshInfo | null {
    return this.meta;
  }

  /**
   * Read the file back (on start). Returns the mesh's info when the file is a valid mesh built for `room`;
   * null when there is no file, it is not valid, or it was built for another room (then it is left alone and the
   * next upload replaces it). `why` gets a line for the log.
   */
  load(room: Room, why: (line: string) => void = () => {}): MeshInfo | null {
    if (this.file === undefined) return null;
    let bytes: Uint8Array;
    try {
      bytes = new Uint8Array(readFileSync(this.file));
    } catch {
      why(`no saved room mesh at ${this.file}`);
      return null;
    }
    const r = decodeMesh(bytes);
    if (!r.ok) {
      why(`saved room mesh at ${this.file} not used: ${r.reason}`);
      return null;
    }
    if (!sameRoom(r.mesh.room, room)) {
      why(`saved room mesh at ${this.file} not used: it is for a ${size(r.mesh.room)} room, the room is ${size(room)}`);
      return null;
    }
    let updatedAt = this.now();
    try {
      updatedAt = Math.round(statSync(this.file).mtimeMs);
    } catch {
      // keep now
    }
    this.bytes = bytes;
    this.meta = { id: meshIdOf(bytes), vertices: meshVertexCount(r.mesh), triangles: meshTriangleCount(r.mesh), bytes: bytes.length, room: mm(r.mesh.room), updatedAt };
    return this.meta;
  }

  /** Store a mesh for the current `room` (refused when it was built for another size: send room.set first). */
  put(bytes: Uint8Array, room: Room): MeshPutResult {
    const r = decodeMesh(bytes);
    if (!r.ok) return r;
    if (!sameRoom(r.mesh.room, room)) {
      return { ok: false, status: 409, reason: `Mesh is for a ${size(r.mesh.room)} room but the room is ${size(room)}: send room.set first` };
    }
    const id = meshIdOf(bytes);
    if (this.meta && this.meta.id === id) return { ok: true, info: this.meta, created: false };
    if (this.file !== undefined) {
      mkdirSync(dirname(this.file), { recursive: true });
      const tmp = `${this.file}.${process.pid}.tmp`;
      writeFileSync(tmp, bytes);
      renameSync(tmp, this.file);
    }
    this.bytes = bytes.slice();
    this.meta = { id, vertices: meshVertexCount(r.mesh), triangles: meshTriangleCount(r.mesh), bytes: bytes.length, room: mm(r.mesh.room), updatedAt: this.now() };
    return { ok: true, info: this.meta, created: true };
  }

  /** Forget the mesh (and delete its file). */
  clear(): void {
    this.bytes = null;
    this.meta = null;
    if (this.file !== undefined) rmSync(this.file, { force: true });
  }

  /** GET /mesh: the bytes with the id as ETag (304 when If-None-Match has it), or 404. */
  response(req: Request): Response {
    if (!this.bytes || !this.meta) return text(404, "No room mesh: scan the room in the headset");
    const etag = `"${this.meta.id}"`;
    const headers = { "content-type": "application/octet-stream", etag, "x-mesh-id": this.meta.id, "cache-control": "no-cache" };
    const inm = req.headers.get("if-none-match");
    if (inm && inm.split(",").some((t) => t.trim() === etag)) return new Response(null, { status: 304, headers });
    return new Response(this.bytes, { headers });
  }
}

const text = (status: number, body: string) => new Response(body, { status, headers: { "content-type": "text/plain; charset=utf-8" } });

/** POST /mesh: 201 (new) or 200 (the same bytes again) with { id, vertices, triangles }; 4xx with a reason. */
export async function handleMeshUpload(store: MeshStore, req: Request, room: Room, stored: (info: MeshInfo) => void, log: (line: string) => void = () => {}): Promise<Response> {
  const declared = Number(req.headers.get("content-length") ?? "0");
  if (declared > MAX_MESH_BYTES) return text(413, "Mesh too large: 8 MB at most");
  const bytes = new Uint8Array(await req.arrayBuffer());
  let r: MeshPutResult;
  try {
    r = store.put(bytes, room);
  } catch (e) {
    log(`storing the room mesh failed: ${e instanceof Error ? e.message : String(e)}`);
    return text(500, "Could not store the room mesh");
  }
  if (!r.ok) {
    log(`room mesh refused (${r.status}): ${r.reason}`);
    return text(r.status, r.reason);
  }
  const { id, vertices, triangles } = r.info;
  if (r.created) {
    log(`room mesh stored: ${id}, ${vertices} vertices, ${triangles} triangles (${(bytes.length / 1024).toFixed(0)} KB)`);
    stored(r.info);
  }
  return Response.json({ id, vertices, triangles }, { status: r.created ? 201 : 200 });
}

/** The / page line, e.g. "Mesh: 38512 triangles, 21034 vertices (698 KB), for a 6.24 x 2.70 x 9.38 m room, updated 2026-12-20T21:04:00.000Z". */
export function meshLine(info: MeshInfo | null): string {
  if (!info) return "Mesh: none";
  return `Mesh: ${info.triangles} triangles, ${info.vertices} vertices (${(info.bytes / 1024).toFixed(0)} KB), for a ${size(info.room)} room, updated ${new Date(info.updatedAt).toISOString()}`;
}
