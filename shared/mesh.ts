// The room mesh (docs/protocol.md "房间网格"): the real surfaces of the room (walls, floor, sofa, cabinets, bed…)
// as one triangle mesh in ROOM coordinates, captured by the headset's scene reconstruction, stored by the server
// (POST /mesh, GET /mesh) and drawn by the console's 3D view. No colours: apps get no camera frames.
//
// Binary format, little-endian, 28-byte header then the data:
//   0  "RMSH" (4 ASCII bytes)
//   4  u32 version (1)
//   8  u32 vertex count V
//   12 u32 triangle count T
//   16 f32 room width, 20 f32 room height, 24 f32 room depth (the room the mesh was built for, metres)
//   28 V × (f32 x, f32 y, f32 z)  vertex positions in room coordinates
//   28 + 12V  T × (u32 a, u32 b, u32 c)  vertex indices
// Winding: n = (b − a) × (c − a), computed in room coordinates, points to the side the surface was seen from
// (into the room). SceneKit and RealityKit draw room (x, y, z) at (x, y, −z), which mirrors the mesh: they draw
// each triangle as (a, c, b) to keep it front-facing.
//
// Mirrored in visionos/RoomCore/Sources/RoomCore/RoomMesh.swift (same limits, same builder, same bytes).

import { MAX_ROOM_SIZE, MIN_ROOM_SIZE, type Room } from "./coords";

export const MESH_MAGIC = "RMSH";
export const MESH_VERSION = 1;
export const MESH_HEADER_BYTES = 28;
export const MAX_MESH_VERTICES = 150_000;
export const MAX_MESH_TRIANGLES = 300_000;
export const MAX_MESH_BYTES = 8 * 1024 * 1024;
/** Vertices may lie this far outside the room box (the server's check; the builder keeps them within BUILD_MARGIN). */
export const MESH_MARGIN = 0.5;
/** The builder drops triangles with a corner more than this far outside the room box. */
export const BUILD_MARGIN = 0.3;
/** The builder drops downward-facing triangles whose corners are all within this of the room height (the ceiling). */
export const CEILING_BAND = 0.25;
/** First clustering cell (metres); grown by CELL_GROWTH until the mesh is under the limits. */
export const START_CELL = 0.06;
export const CELL_GROWTH = 1.5;

export interface RoomMesh {
  /** The room the mesh was built for. */
  room: Room;
  /** x, y, z per vertex, room coordinates. */
  positions: Float32Array;
  /** a, b, c per triangle. */
  indices: Uint32Array;
}

export const meshVertexCount = (m: RoomMesh) => m.positions.length / 3;
export const meshTriangleCount = (m: RoomMesh) => m.indices.length / 3;

/** The encoded size of a mesh with V vertices and T triangles. */
export const meshByteLength = (vertices: number, triangles: number) => MESH_HEADER_BYTES + 12 * vertices + 12 * triangles;

export function encodeMesh(m: RoomMesh): Uint8Array<ArrayBuffer> {
  const v = meshVertexCount(m);
  const t = meshTriangleCount(m);
  const out = new Uint8Array(meshByteLength(v, t));
  const dv = new DataView(out.buffer);
  for (let i = 0; i < 4; i++) out[i] = MESH_MAGIC.charCodeAt(i);
  dv.setUint32(4, MESH_VERSION, true);
  dv.setUint32(8, v, true);
  dv.setUint32(12, t, true);
  dv.setFloat32(16, m.room.width, true);
  dv.setFloat32(20, m.room.height, true);
  dv.setFloat32(24, m.room.depth, true);
  let o = MESH_HEADER_BYTES;
  for (let i = 0; i < m.positions.length; i++, o += 4) dv.setFloat32(o, m.positions[i]!, true);
  for (let i = 0; i < m.indices.length; i++, o += 4) dv.setUint32(o, m.indices[i]!, true);
  return out;
}

export type DecodeResult = { ok: true; mesh: RoomMesh } | { ok: false; status: number; reason: string };

const fail = (reason: string, status = 400): DecodeResult => ({ ok: false, status, reason });

/** Read and check a mesh: header, limits, length, finite coordinates inside the box (+ MESH_MARGIN), indices in range. */
export function decodeMesh(b: Uint8Array): DecodeResult {
  if (b.length === 0) return fail("Empty body: send the mesh's bytes");
  if (b.length > MAX_MESH_BYTES) return fail("Mesh too large: 8 MB at most", 413);
  if (b.length < MESH_HEADER_BYTES || String.fromCharCode(b[0]!, b[1]!, b[2]!, b[3]!) !== MESH_MAGIC) {
    return fail("Not a room mesh: it must start with RMSH");
  }
  const dv = new DataView(b.buffer, b.byteOffset, b.byteLength);
  const version = dv.getUint32(4, true);
  if (version !== MESH_VERSION) return fail(`Unsupported mesh version ${version}: only ${MESH_VERSION}`);
  const v = dv.getUint32(8, true);
  const t = dv.getUint32(12, true);
  if (v > MAX_MESH_VERTICES || t > MAX_MESH_TRIANGLES) {
    return fail(`Mesh too large: ${MAX_MESH_VERTICES} vertices and ${MAX_MESH_TRIANGLES} triangles at most`, 413);
  }
  if (v < 3 || t < 1) return fail("Mesh is empty: at least 3 vertices and 1 triangle");
  if (b.length !== meshByteLength(v, t)) return fail("Mesh length does not match its vertex and triangle counts");
  const room: Room = { width: dv.getFloat32(16, true), height: dv.getFloat32(20, true), depth: dv.getFloat32(24, true) };
  const sides = [room.width, room.height, room.depth];
  // Float32 of a clamped size may be a hair off the limit.
  if (!sides.every((s) => Number.isFinite(s) && s >= MIN_ROOM_SIZE - 1e-3 && s <= MAX_ROOM_SIZE + 1e-3)) {
    return fail("Mesh room size is not valid: each side must be 0.5–50 m");
  }
  const positions = new Float32Array(3 * v);
  let o = MESH_HEADER_BYTES;
  for (let i = 0; i < 3 * v; i++, o += 4) {
    const x = dv.getFloat32(o, true);
    if (!Number.isFinite(x)) return fail(`Mesh vertex ${Math.floor(i / 3)} is not a finite number`);
    const hi = sides[i % 3]! + MESH_MARGIN;
    if (x < -MESH_MARGIN || x > hi) return fail(`Mesh vertex ${Math.floor(i / 3)} is outside the room box (more than ${MESH_MARGIN} m)`);
    positions[i] = x;
  }
  const indices = new Uint32Array(3 * t);
  for (let i = 0; i < 3 * t; i++, o += 4) {
    const k = dv.getUint32(o, true);
    if (k >= v) return fail(`Mesh triangle ${Math.floor(i / 3)} refers to a missing vertex`);
    indices[i] = k;
  }
  return { ok: true, mesh: { room, positions, indices } };
}

/** Whether two room sizes are the same within 1 mm (a mesh header's Float32 against the state's numbers). */
export function sameRoom(a: Room, b: Room): boolean {
  return Math.abs(a.width - b.width) <= 1e-3 && Math.abs(a.height - b.height) <= 1e-3 && Math.abs(a.depth - b.depth) <= 1e-3;
}

// ---------- Building a mesh from raw surface pieces ----------

/** One piece of raw surface (e.g. one ARKit mesh anchor), already in room coordinates. */
export interface MeshPart {
  /** x, y, z per vertex. */
  positions: ArrayLike<number>;
  /** a, b, c per triangle. */
  indices: ArrayLike<number>;
  /** Optional x, y, z per vertex: the side the surface faces. Triangles are turned to agree with them. */
  normals?: ArrayLike<number>;
  /** Optional, one per triangle: the surface was classified as ceiling (dropped). */
  ceiling?: ArrayLike<boolean>;
}

export interface BuildOptions {
  maxVertices?: number;
  maxTriangles?: number;
  startCell?: number;
}

export interface BuiltMesh extends RoomMesh {
  /** The clustering cell the mesh was simplified with (metres). */
  cell: number;
  /** Triangles in the input, and how many were dropped as outside the box or as ceiling. */
  input: number;
  outside: number;
  ceiling: number;
}

interface Tri {
  a: number;
  b: number;
  c: number;
}

/**
 * Put the pieces together as one mesh in the room: drop triangles with a corner more than BUILD_MARGIN outside the
 * box, drop the ceiling (downward-facing triangles near the room height, and those classified as ceiling), then
 * simplify by vertex clustering on a grid (START_CELL, grown by CELL_GROWTH until under the limits): every vertex
 * moves to the average of its cell, and triangles that collapse, repeat or have no area are removed. Deterministic:
 * the same input in the same order gives the same bytes (here and in RoomCore).
 */
export function buildRoomMesh(parts: MeshPart[], room: Room, opts: BuildOptions = {}): BuiltMesh {
  const maxV = opts.maxVertices ?? MAX_MESH_VERTICES;
  const maxT = opts.maxTriangles ?? MAX_MESH_TRIANGLES;
  // Flatten the kept triangles' vertices into one array of doubles.
  const pos: number[] = [];
  const tris: Tri[] = [];
  let input = 0;
  let outside = 0;
  let ceiling = 0;
  const m = BUILD_MARGIN;
  const inBox = (x: number, y: number, z: number) =>
    x >= -m && x <= room.width + m && y >= -m && y <= room.height + m && z >= -m && z <= room.depth + m;
  for (const part of parts) {
    const p = part.positions;
    const nv = Math.floor(p.length / 3);
    const base = pos.length / 3;
    for (let i = 0; i < 3 * nv; i++) pos.push(Number(p[i]));
    const nt = Math.floor(part.indices.length / 3);
    for (let k = 0; k < nt; k++) {
      input += 1;
      const a = Number(part.indices[3 * k]);
      let b = Number(part.indices[3 * k + 1]);
      let c = Number(part.indices[3 * k + 2]);
      if (!(a < nv && b < nv && c < nv)) continue;
      const P = (i: number, j: number) => pos[3 * (base + i) + j]!;
      if (![a, b, c].every((i) => Number.isFinite(P(i, 0)) && Number.isFinite(P(i, 1)) && Number.isFinite(P(i, 2)) && inBox(P(i, 0), P(i, 1), P(i, 2)))) {
        outside += 1;
        continue;
      }
      let n = cross(P(a, 0), P(a, 1), P(a, 2), P(b, 0), P(b, 1), P(b, 2), P(c, 0), P(c, 1), P(c, 2));
      if (part.normals && part.normals.length >= 3 * nv) {
        const q = part.normals;
        const sx = Number(q[3 * a]) + Number(q[3 * b]) + Number(q[3 * c]);
        const sy = Number(q[3 * a + 1]) + Number(q[3 * b + 1]) + Number(q[3 * c + 1]);
        const sz = Number(q[3 * a + 2]) + Number(q[3 * b + 2]) + Number(q[3 * c + 2]);
        if (n[0] * sx + n[1] * sy + n[2] * sz < 0) {
          [b, c] = [c, b];
          n = [-n[0], -n[1], -n[2]];
        }
      }
      const len = Math.sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
      const nearTop = Math.min(P(a, 1), P(b, 1), P(c, 1)) >= room.height - CEILING_BAND;
      if (part.ceiling?.[k] === true || (nearTop && len > 0 && n[1] / len < -0.7)) {
        ceiling += 1;
        continue;
      }
      tris.push({ a: base + a, b: base + b, c: base + c });
    }
  }
  let cell = opts.startCell ?? START_CELL;
  for (;;) {
    const r = cluster(pos, tris, cell);
    const v = r.positions.length / 3;
    const t = r.indices.length / 3;
    if ((v <= maxV && t <= maxT) || cell > 10) return { room: { ...room }, ...r, cell, input, outside, ceiling };
    cell *= CELL_GROWTH;
  }
}

function cross(ax: number, ay: number, az: number, bx: number, by: number, bz: number, cx: number, cy: number, cz: number): [number, number, number] {
  const ux = bx - ax, uy = by - ay, uz = bz - az;
  const vx = cx - ax, vy = cy - ay, vz = cz - az;
  return [uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx];
}

/** Vertex clustering: see buildRoomMesh. */
function cluster(pos: number[], tris: Tri[], cell: number): { positions: Float32Array; indices: Uint32Array } {
  const cellOf = new Map<string, number>(); // grid cell -> cluster
  const clusterOf = new Map<number, number>(); // input vertex -> cluster
  const sums: number[] = []; // x, y, z, count per cluster
  const assign = (i: number) => {
    const known = clusterOf.get(i);
    if (known !== undefined) return known;
    const x = pos[3 * i]!, y = pos[3 * i + 1]!, z = pos[3 * i + 2]!;
    const key = `${Math.floor(x / cell)},${Math.floor(y / cell)},${Math.floor(z / cell)}`;
    let c = cellOf.get(key);
    if (c === undefined) {
      c = sums.length / 4;
      cellOf.set(key, c);
      sums.push(0, 0, 0, 0);
    }
    sums[4 * c] = sums[4 * c]! + x;
    sums[4 * c + 1] = sums[4 * c + 1]! + y;
    sums[4 * c + 2] = sums[4 * c + 2]! + z;
    sums[4 * c + 3] = sums[4 * c + 3]! + 1;
    clusterOf.set(i, c);
    return c;
  };
  const mapped: [number, number, number][] = tris.map((t) => [assign(t.a), assign(t.b), assign(t.c)]);
  const avg = (c: number, j: number) => sums[4 * c + j]! / sums[4 * c + 3]!;
  const seen = new Set<string>();
  const outIndex = new Map<number, number>();
  const outPos: number[] = [];
  const outIdx: number[] = [];
  for (const [a, b, c] of mapped) {
    if (a === b || b === c || a === c) continue;
    const key = [a, b, c].sort((x, y) => x - y).join(",");
    if (seen.has(key)) continue;
    const n = cross(avg(a, 0), avg(a, 1), avg(a, 2), avg(b, 0), avg(b, 1), avg(b, 2), avg(c, 0), avg(c, 1), avg(c, 2));
    if (Math.sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]) < 1e-10) continue;
    seen.add(key);
    for (const k of [a, b, c]) {
      let o = outIndex.get(k);
      if (o === undefined) {
        o = outPos.length / 3;
        outIndex.set(k, o);
        outPos.push(avg(k, 0), avg(k, 1), avg(k, 2));
      }
      outIdx.push(o);
    }
  }
  return { positions: Float32Array.from(outPos), indices: Uint32Array.from(outIdx) };
}
