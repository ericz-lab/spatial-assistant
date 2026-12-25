import { describe, expect, test } from "bun:test";
import {
  MAX_MESH_TRIANGLES,
  MAX_MESH_VERTICES,
  MESH_HEADER_BYTES,
  buildRoomMesh,
  decodeMesh,
  encodeMesh,
  meshByteLength,
  sameRoom,
  type MeshPart,
  type RoomMesh,
} from "./mesh";

const room = { width: 4, height: 2.5, depth: 4 };

/** One triangle mesh with 4 vertices and 2 triangles: a 1 m floor square at the room's front-left. */
const square = (): RoomMesh => ({
  room,
  positions: Float32Array.from([0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 0, 1]),
  indices: Uint32Array.from([0, 1, 2, 2, 1, 3]),
});

const f = Math.fround;

/**
 * The shared builder case (the same in visionos/RoomCore/Tests/RoomCoreTests/RoomMeshTests.swift): a floor grid,
 * a ceiling grid, a left wall, a piece outside the room, a triangle classified as ceiling and a piece whose
 * winding the normals turn round. Every coordinate is a Float32 (as from ARKit).
 */
function sampleParts(): MeshPart[] {
  const grid = (n: number, step: number, at: (i: number, j: number) => [number, number, number], flip: boolean) => {
    const positions: number[] = [];
    const indices: number[] = [];
    for (let i = 0; i <= n; i++) for (let j = 0; j <= n; j++) positions.push(...at(i, j).map(f));
    const id = (i: number, j: number) => i * (n + 1) + j;
    for (let i = 0; i < n; i++)
      for (let j = 0; j < n; j++) {
        const a = id(i, j), b = id(i, j + 1), c = id(i + 1, j), d = id(i + 1, j + 1);
        if (flip) indices.push(a, c, b, c, d, b);
        else indices.push(a, b, c, c, b, d);
      }
    return { positions, indices };
  };
  // Floor: x 0.5..1.5, z 0.5..1.5, 0.05 m squares, seen from above (+y).
  const floor = grid(20, 0.05, (i, j) => [0.5 + i * 0.05, 0.01, 0.5 + j * 0.05], false);
  // Ceiling at 2.45 m, facing down: dropped.
  const ceil = grid(10, 0.1, (i, j) => [1 + i * 0.1, 2.45, 1 + j * 0.1], true);
  // Left wall at x = 0.02, y 0..1, z 1..2, facing +x (into the room): the grid's (i, j) is (z, y).
  const wall = grid(10, 0.1, (i, j) => [0.02, j * 0.1, 1 + i * 0.1], false);
  // Outside: x 5..5.2 (more than 0.3 m right of the 4 m room).
  const outside: MeshPart = { positions: [5, 0, 1, 5.2, 0, 1, 5, 0, 1.2].map(f), indices: [0, 1, 2] };
  // A tabletop at 0.75 m whose winding faces down, with normals saying up: turned round, kept.
  const table = grid(4, 0.1, (i, j) => [2 + i * 0.1, 0.75, 2 + j * 0.1], true);
  const tableNormals: number[] = [];
  for (let k = 0; k < table.positions.length / 3; k++) tableNormals.push(0, 1, 0);
  // Two triangles low in the room, the second classified as ceiling (dropped).
  const flagged: MeshPart = {
    positions: [3, 0.5, 3, 3, 0.5, 3.3, 3.3, 0.5, 3, 3.3, 0.5, 3.3].map(f),
    indices: [0, 1, 2, 2, 1, 3],
    ceiling: [false, true],
  };
  return [floor, ceil, wall, outside, { ...table, normals: tableNormals }, flagged];
}

describe("the binary format", () => {
  test("encode writes the header and the data, decode reads it back", () => {
    const m = square();
    const b = encodeMesh(m);
    expect(b.length).toBe(meshByteLength(4, 2));
    expect(b.length).toBe(MESH_HEADER_BYTES + 48 + 24);
    expect(String.fromCharCode(...b.subarray(0, 4))).toBe("RMSH");
    const dv = new DataView(b.buffer);
    expect([dv.getUint32(4, true), dv.getUint32(8, true), dv.getUint32(12, true)]).toEqual([1, 4, 2]);
    expect([dv.getFloat32(16, true), dv.getFloat32(20, true), dv.getFloat32(24, true)]).toEqual([4, 2.5, 4]);
    expect(dv.getFloat32(MESH_HEADER_BYTES + 4 * 5, true)).toBe(1); // vertex 1's z
    expect(dv.getUint32(MESH_HEADER_BYTES + 48 + 4 * 5, true)).toBe(3); // triangle 1's c
    const r = decodeMesh(b);
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    expect(r.mesh.room).toEqual(room);
    expect([...r.mesh.positions]).toEqual([...m.positions]);
    expect([...r.mesh.indices]).toEqual([...m.indices]);
    expect(sameRoom(r.mesh.room, { width: 4.0004, height: 2.5, depth: 3.9996 })).toBe(true);
    expect(sameRoom(r.mesh.room, { width: 4.01, height: 2.5, depth: 4 })).toBe(false);
  });

  test("everything that is not a valid mesh is refused with a reason", () => {
    const good = encodeMesh(square());
    const edit = (fn: (dv: DataView, b: Uint8Array) => void) => {
      const b = good.slice();
      fn(new DataView(b.buffer), b);
      return decodeMesh(b);
    };
    expect(decodeMesh(new Uint8Array())).toEqual({ ok: false, status: 400, reason: "Empty body: send the mesh's bytes" });
    expect(decodeMesh(new Uint8Array(8 * 1024 * 1024 + 1))).toMatchObject({ ok: false, status: 413 });
    expect(decodeMesh(new TextEncoder().encode("hello world, this is not a mesh"))).toEqual({ ok: false, status: 400, reason: "Not a room mesh: it must start with RMSH" });
    expect(edit((dv) => dv.setUint32(4, 2, true))).toEqual({ ok: false, status: 400, reason: "Unsupported mesh version 2: only 1" });
    expect(edit((dv) => dv.setUint32(8, MAX_MESH_VERTICES + 1, true))).toMatchObject({ ok: false, status: 413 });
    expect(edit((dv) => dv.setUint32(12, MAX_MESH_TRIANGLES + 1, true))).toMatchObject({ ok: false, status: 413 });
    expect(edit((dv) => dv.setUint32(12, 0, true))).toEqual({ ok: false, status: 400, reason: "Mesh is empty: at least 3 vertices and 1 triangle" });
    expect(edit((dv) => dv.setUint32(12, 1, true))).toEqual({ ok: false, status: 400, reason: "Mesh length does not match its vertex and triangle counts" });
    expect(decodeMesh(good.slice(0, good.length - 1))).toMatchObject({ reason: "Mesh length does not match its vertex and triangle counts" });
    expect(edit((dv) => dv.setFloat32(16, 0.1, true))).toMatchObject({ reason: "Mesh room size is not valid: each side must be 0.5–50 m" });
    expect(edit((dv) => dv.setFloat32(20, Number.NaN, true))).toMatchObject({ reason: "Mesh room size is not valid: each side must be 0.5–50 m" });
    expect(edit((dv) => dv.setFloat32(MESH_HEADER_BYTES + 12 + 4, Number.POSITIVE_INFINITY, true))).toMatchObject({ reason: "Mesh vertex 1 is not a finite number" });
    expect(edit((dv) => dv.setFloat32(MESH_HEADER_BYTES + 24, 4.6, true))).toMatchObject({ reason: "Mesh vertex 2 is outside the room box (more than 0.5 m)" });
    expect(edit((dv) => dv.setFloat32(MESH_HEADER_BYTES + 4, -0.6, true))).toMatchObject({ reason: "Mesh vertex 0 is outside the room box (more than 0.5 m)" });
    expect(edit((dv) => dv.setFloat32(MESH_HEADER_BYTES + 24, 4.4, true)).ok).toBe(true); // within the margin
    expect(edit((dv) => dv.setUint32(MESH_HEADER_BYTES + 48 + 20, 4, true))).toMatchObject({ reason: "Mesh triangle 1 refers to a missing vertex" });
  });
});

describe("building the mesh from raw pieces", () => {
  test("the shared case: clipped, ceiling dropped, turned by its normals, clustered", () => {
    const m = buildRoomMesh(sampleParts(), room);
    expect(m.cell).toBe(0.06);
    expect(m.input).toBe(800 + 200 + 200 + 1 + 32 + 2);
    expect(m.outside).toBe(1);
    expect(m.ceiling).toBe(200 + 1);
    expect(m.positions.length / 3).toBe(SAMPLE_VERTICES);
    expect(m.indices.length / 3).toBe(SAMPLE_TRIANGLES);
    // Nothing up at the ceiling, nothing outside the box.
    for (let i = 0; i < m.positions.length; i += 3) {
      expect(m.positions[i + 1]!).toBeLessThan(2);
      expect(m.positions[i]!).toBeLessThan(4);
    }
    // Every triangle is front-facing as the format says: the floor and the tabletop face up, the wall faces +x.
    for (let k = 0; k < m.indices.length; k += 3) {
      const p = (i: number) => [m.positions[3 * m.indices[k + i]!]!, m.positions[3 * m.indices[k + i]! + 1]!, m.positions[3 * m.indices[k + i]! + 2]!];
      const [a, b, c] = [p(0), p(1), p(2)] as [number[], number[], number[]];
      const u = [b[0]! - a[0]!, b[1]! - a[1]!, b[2]! - a[2]!];
      const v = [c[0]! - a[0]!, c[1]! - a[1]!, c[2]! - a[2]!];
      const n = [u[1]! * v[2]! - u[2]! * v[1]!, u[2]! * v[0]! - u[0]! * v[2]!, u[0]! * v[1]! - u[1]! * v[0]!];
      if (a[0]! < 0.1) expect(n[0]!).toBeGreaterThan(0);
      else expect(n[1]!).toBeGreaterThan(0);
    }
    // The same bytes as RoomCore builds from the same input.
    const hash = new Bun.CryptoHasher("sha256").update(encodeMesh(m)).digest("hex");
    expect(hash).toBe(SAMPLE_SHA256);
  });

  test("coarser cells until the mesh is under the limits; degenerate and repeated triangles go", () => {
    const parts = sampleParts();
    const m = buildRoomMesh(parts, room, { maxTriangles: 100 });
    expect(m.cell).toBeGreaterThan(0.06);
    expect(m.indices.length / 3).toBeLessThanOrEqual(100);
    const dup: MeshPart = { positions: [0, 0, 0, 0, 0, 1, 1, 0, 0, 0.001, 0, 0].map(f), indices: [0, 1, 2, 2, 0, 1, 0, 3, 1, 0, 0, 1] };
    const d = buildRoomMesh([dup], room, { startCell: 0.01 });
    // (0,1,2) once; (2,0,1) repeats it; vertex 3 shares a cell with 0, so (0,3,1) collapses; (0,0,1) is degenerate.
    expect([...d.indices]).toEqual([0, 1, 2]);
    expect(d.positions.length).toBe(9);
    expect(d.positions[0]).toBeCloseTo(0.0005, 6);
  });

  test("an empty or fully clipped input gives an empty mesh", () => {
    expect(buildRoomMesh([], room).indices.length).toBe(0);
    const out = buildRoomMesh([{ positions: [9, 9, 9, 9, 9, 9.5, 9.5, 9, 9], indices: [0, 1, 2] }], room);
    expect(out.indices.length).toBe(0);
    expect(out.outside).toBe(1);
  });
});

// Filled in from the TypeScript builder; RoomMeshTests.swift checks the same three numbers.
const SAMPLE_VERTICES = 473;
const SAMPLE_TRIANGLES = 811;
const SAMPLE_SHA256 = "f8de49b9e914496ab6571b40cb549da530378e472e91f1e69b7ff116da4fc74e";
