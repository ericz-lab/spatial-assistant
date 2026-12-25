// The room mesh (docs/protocol.md "房间网格"): the real surfaces of the room as one triangle mesh in ROOM
// coordinates. The headset builds it from ARKit's scene reconstruction (RoomMeshPart.fromAnchor, RoomMesh.build) and
// uploads it (POST /mesh); the console fetches it (GET /mesh), decodes it and draws it (RoomMesh.forRendering).
//
// Mirrors shared/mesh.ts: the same binary format, limits and builder, so the same input gives the same bytes.
// Format, little-endian: "RMSH", u32 version 1, u32 vertex count V, u32 triangle count T, f32 room width,
// height, depth (28 bytes), then V × 3 f32 positions, then T × 3 u32 indices.
// Winding: (b − a) × (c − a) in room coordinates points to the side the surface was seen from.

import Foundation
import simd

public struct RoomMesh: Hashable, Sendable {
    public static let magic: [UInt8] = Array("RMSH".utf8)
    public static let version: UInt32 = 1
    public static let headerBytes = 28
    public static let maxVertices = 150_000
    public static let maxTriangles = 300_000
    public static let maxBytes = 8 * 1024 * 1024
    /// Vertices may lie this far outside the room box (the server's check).
    public static let margin = 0.5
    /// The builder drops triangles with a corner more than this far outside the room box.
    public static let buildMargin = 0.3
    /// The builder drops downward-facing triangles whose corners are all within this of the room height.
    public static let ceilingBand = 0.25
    public static let startCell = 0.06
    public static let cellGrowth = 1.5

    /// The room the mesh was built for.
    public var room: RoomSize
    /// x, y, z per vertex, room coordinates.
    public var positions: [Float]
    /// a, b, c per triangle.
    public var indices: [UInt32]

    public init(room: RoomSize, positions: [Float], indices: [UInt32]) {
        self.room = room; self.positions = positions; self.indices = indices
    }

    public var vertexCount: Int { positions.count / 3 }
    public var triangleCount: Int { indices.count / 3 }

    public static func byteLength(vertices: Int, triangles: Int) -> Int { headerBytes + 12 * vertices + 12 * triangles }

    // MARK: encode / decode

    public func encode() -> Data {
        var d = Data(capacity: Self.byteLength(vertices: vertexCount, triangles: triangleCount))
        d.append(contentsOf: Self.magic)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func f32(_ v: Float) { withUnsafeBytes(of: v.bitPattern.littleEndian) { d.append(contentsOf: $0) } }
        u32(Self.version)
        u32(UInt32(vertexCount))
        u32(UInt32(triangleCount))
        f32(Float(room.width)); f32(Float(room.height)); f32(Float(room.depth))
        positions.forEach(f32)
        indices.forEach(u32)
        return d
    }

    public struct DecodeError: Error, Equatable, Sendable, LocalizedError {
        /// The HTTP status the server answers with for this (400 or 413).
        public var status: Int
        public var reason: String
        public var errorDescription: String? { reason }
    }

    /// Read and check a mesh exactly as the server does (shared/mesh.ts `decodeMesh`).
    public static func decode(_ data: Data) -> Result<RoomMesh, DecodeError> {
        func fail(_ r: String, _ s: Int = 400) -> Result<RoomMesh, DecodeError> { .failure(DecodeError(status: s, reason: r)) }
        let b = [UInt8](data)
        if b.isEmpty { return fail("Empty body: send the mesh's bytes") }
        if b.count > maxBytes { return fail("Mesh too large: 8 MB at most", 413) }
        guard b.count >= headerBytes, Array(b[0..<4]) == magic else { return fail("Not a room mesh: it must start with RMSH") }
        func u32(_ o: Int) -> UInt32 { UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24 }
        func f32(_ o: Int) -> Float { Float(bitPattern: u32(o)) }
        let ver = u32(4)
        guard ver == version else { return fail("Unsupported mesh version \(ver): only \(version)") }
        let v = Int(u32(8)), t = Int(u32(12))
        if v > maxVertices || t > maxTriangles {
            return fail("Mesh too large: \(maxVertices) vertices and \(maxTriangles) triangles at most", 413)
        }
        if v < 3 || t < 1 { return fail("Mesh is empty: at least 3 vertices and 1 triangle") }
        guard b.count == byteLength(vertices: v, triangles: t) else { return fail("Mesh length does not match its vertex and triangle counts") }
        let sides = [Double(f32(16)), Double(f32(20)), Double(f32(24))]
        guard sides.allSatisfy({ $0.isFinite && $0 >= 0.5 - 1e-3 && $0 <= 50 + 1e-3 }) else {
            return fail("Mesh room size is not valid: each side must be 0.5–50 m")
        }
        var positions = [Float](repeating: 0, count: 3 * v)
        var o = headerBytes
        for i in 0..<(3 * v) {
            let x = f32(o)
            o += 4
            guard x.isFinite else { return fail("Mesh vertex \(i / 3) is not a finite number") }
            if Double(x) < -margin || Double(x) > sides[i % 3] + margin {
                return fail("Mesh vertex \(i / 3) is outside the room box (more than 0.5 m)")
            }
            positions[i] = x
        }
        var indices = [UInt32](repeating: 0, count: 3 * t)
        for i in 0..<(3 * t) {
            let k = u32(o)
            o += 4
            guard Int(k) < v else { return fail("Mesh triangle \(i / 3) refers to a missing vertex") }
            indices[i] = k
        }
        return .success(RoomMesh(room: RoomSize(width: sides[0], height: sides[1], depth: sides[2]), positions: positions, indices: indices))
    }

    /// Whether two room sizes are the same within 1 mm.
    public static func sameRoom(_ a: RoomSize, _ b: RoomSize) -> Bool {
        abs(a.width - b.width) <= 1e-3 && abs(a.height - b.height) <= 1e-3 && abs(a.depth - b.depth) <= 1e-3
    }

    /// `GET` the stored mesh, `POST` a new one, on the same server as a WebSocket (or http) URL.
    public static func url(server: URL) -> URL? { Decor.endpoint(server, path: "/mesh") }

    // MARK: normals and drawing

    /// Area-weighted vertex normals (unit, room coordinates), x, y, z per vertex. A vertex used by no triangle
    /// (or only by ones without area) gets (0, 1, 0).
    public func vertexNormals() -> [Float] {
        var acc = [SIMD3<Double>](repeating: .zero, count: vertexCount)
        func p(_ i: UInt32) -> SIMD3<Double> {
            let k = Int(i) * 3
            return SIMD3(Double(positions[k]), Double(positions[k + 1]), Double(positions[k + 2]))
        }
        var k = 0
        while k + 2 < indices.count {
            let a = indices[k], b = indices[k + 1], c = indices[k + 2]
            let n = simd_cross(p(b) - p(a), p(c) - p(a)) // length = twice the area: area weighting
            acc[Int(a)] += n; acc[Int(b)] += n; acc[Int(c)] += n
            k += 3
        }
        var out = [Float](repeating: 0, count: positions.count)
        for (i, n) in acc.enumerated() {
            let l = simd_length(n)
            let u = l > 1e-12 ? n / l : SIMD3<Double>(0, 1, 0)
            out[3 * i] = Float(u.x); out[3 * i + 1] = Float(u.y); out[3 * i + 2] = Float(u.z)
        }
        return out
    }

    /// The mesh as SceneKit / RealityKit draw it: room (x, y, z) at (x, y, −z), normals likewise, and each triangle
    /// as (a, c, b), because the mirror turns the winding round (so front faces stay the ones seen from the room).
    public func forRendering() -> (positions: [Float], normals: [Float], indices: [UInt32]) {
        var p = positions
        var n = vertexNormals()
        var i = 0
        while i + 2 < p.count { p[i + 2] = -p[i + 2]; n[i + 2] = -n[i + 2]; i += 3 }
        var idx = indices
        var k = 0
        while k + 2 < idx.count { idx.swapAt(k + 1, k + 2); k += 3 }
        return (p, n, idx)
    }
}

// MARK: - Building from raw surface pieces

/// One piece of raw surface (e.g. one ARKit mesh anchor), already in room coordinates.
public struct RoomMeshPart: Sendable {
    /// x, y, z per vertex.
    public var positions: [Float]
    /// a, b, c per triangle.
    public var indices: [UInt32]
    /// Optional x, y, z per vertex: the side the surface faces. Triangles are turned to agree with them.
    public var normals: [Float]?
    /// Optional, one per triangle: classified as ceiling (dropped).
    public var ceiling: [Bool]?

    public init(positions: [Float], indices: [UInt32], normals: [Float]? = nil, ceiling: [Bool]? = nil) {
        self.positions = positions; self.indices = indices; self.normals = normals; self.ceiling = ceiling
    }

    /// One mesh anchor in room coordinates: `vertices` and `normals` in the anchor's space, `transform` its
    /// world-from-anchor transform, `frame` the room frame (world ↔ room).
    public static func fromAnchor(frame: RoomFrame, transform: simd_float4x4, vertices: [SIMD3<Float>],
                                  normals: [SIMD3<Float>]?, faces: [UInt32], ceiling: [Bool]? = nil) -> RoomMeshPart {
        var pos: [Float] = []
        pos.reserveCapacity(vertices.count * 3)
        for v in vertices {
            let w = transform * SIMD4<Float>(v, 1)
            let r = frame.worldToRoom(SIMD3<Float>(w.x, w.y, w.z))
            pos.append(Float(r.x)); pos.append(Float(r.y)); pos.append(Float(r.z))
        }
        var nor: [Float]?
        if let normals, normals.count == vertices.count {
            let m = simd_float3x3(SIMD3(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z),
                                  SIMD3(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z),
                                  SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z))
            var out: [Float] = []
            out.reserveCapacity(normals.count * 3)
            for n in normals {
                let r = frame.worldDirectionToRoom(m * n)
                out.append(Float(r.x)); out.append(Float(r.y)); out.append(Float(r.z))
            }
            nor = out
        }
        return RoomMeshPart(positions: pos, indices: faces, normals: nor, ceiling: ceiling)
    }
}

public struct BuiltRoomMesh: Sendable {
    public var mesh: RoomMesh
    /// The clustering cell the mesh was simplified with (metres).
    public var cell: Double
    /// Triangles in the input, and how many were dropped as outside the box or as ceiling.
    public var input: Int
    public var outside: Int
    public var ceiling: Int
}

extension RoomMesh {
    /// Put the pieces together as one mesh in the room (shared/mesh.ts `buildRoomMesh`, step for step): drop
    /// triangles with a corner more than `buildMargin` outside the box, drop the ceiling, then simplify by vertex
    /// clustering (`startCell`, grown by `cellGrowth` until under the limits), removing triangles that collapse,
    /// repeat or have no area.
    public static func build(parts: [RoomMeshPart], room: RoomSize, maxVertices: Int = maxVertices,
                             maxTriangles: Int = maxTriangles, startCell: Double = startCell) -> BuiltRoomMesh {
        var pos: [Double] = []
        var tris: [(Int, Int, Int)] = []
        var input = 0, outside = 0, ceiling = 0
        let m = buildMargin
        func inBox(_ x: Double, _ y: Double, _ z: Double) -> Bool {
            x >= -m && x <= room.width + m && y >= -m && y <= room.height + m && z >= -m && z <= room.depth + m
        }
        for part in parts {
            let nv = part.positions.count / 3
            let base = pos.count / 3
            pos.reserveCapacity(pos.count + 3 * nv)
            for i in 0..<(3 * nv) { pos.append(Double(part.positions[i])) }
            let nt = part.indices.count / 3
            for k in 0..<nt {
                input += 1
                let a = Int(part.indices[3 * k])
                var b = Int(part.indices[3 * k + 1])
                var c = Int(part.indices[3 * k + 2])
                guard a < nv, b < nv, c < nv else { continue }
                func P(_ i: Int, _ j: Int) -> Double { pos[3 * (base + i) + j] }
                guard [a, b, c].allSatisfy({ P($0, 0).isFinite && P($0, 1).isFinite && P($0, 2).isFinite && inBox(P($0, 0), P($0, 1), P($0, 2)) }) else {
                    outside += 1
                    continue
                }
                var n = cross(SIMD3(P(a, 0), P(a, 1), P(a, 2)), SIMD3(P(b, 0), P(b, 1), P(b, 2)), SIMD3(P(c, 0), P(c, 1), P(c, 2)))
                if let q = part.normals, q.count >= 3 * nv {
                    let sx = Double(q[3 * a]) + Double(q[3 * b]) + Double(q[3 * c])
                    let sy = Double(q[3 * a + 1]) + Double(q[3 * b + 1]) + Double(q[3 * c + 1])
                    let sz = Double(q[3 * a + 2]) + Double(q[3 * b + 2]) + Double(q[3 * c + 2])
                    if n.x * sx + n.y * sy + n.z * sz < 0 {
                        swap(&b, &c)
                        n = -n
                    }
                }
                let len = (n.x * n.x + n.y * n.y + n.z * n.z).squareRoot()
                let nearTop = min(P(a, 1), P(b, 1), P(c, 1)) >= room.height - ceilingBand
                let flagged = part.ceiling.map { k < $0.count && $0[k] } ?? false
                if flagged || (nearTop && len > 0 && n.y / len < -0.7) {
                    ceiling += 1
                    continue
                }
                tris.append((base + a, base + b, base + c))
            }
        }
        var cell = startCell
        while true {
            let r = cluster(pos, tris, cell: cell, room: room)
            if (r.vertexCount <= maxVertices && r.triangleCount <= maxTriangles) || cell > 10 {
                return BuiltRoomMesh(mesh: r, cell: cell, input: input, outside: outside, ceiling: ceiling)
            }
            cell *= cellGrowth
        }
    }

    private static func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> {
        let u = b - a, v = c - a
        return SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
    }

    private struct CellKey: Hashable { var x: Int64, y: Int64, z: Int64 }
    private struct TriKey: Hashable { var a: Int, b: Int, c: Int }

    private static func cluster(_ pos: [Double], _ tris: [(Int, Int, Int)], cell: Double, room: RoomSize) -> RoomMesh {
        var cellOf: [CellKey: Int] = [:]
        var clusterOf = [Int](repeating: -1, count: pos.count / 3)
        var sums: [Double] = [] // x, y, z, count per cluster
        func assign(_ i: Int) -> Int {
            if clusterOf[i] >= 0 { return clusterOf[i] }
            let x = pos[3 * i], y = pos[3 * i + 1], z = pos[3 * i + 2]
            let key = CellKey(x: Int64((x / cell).rounded(.down)), y: Int64((y / cell).rounded(.down)), z: Int64((z / cell).rounded(.down)))
            let c: Int
            if let known = cellOf[key] {
                c = known
            } else {
                c = sums.count / 4
                cellOf[key] = c
                sums.append(contentsOf: [0, 0, 0, 0])
            }
            sums[4 * c] += x; sums[4 * c + 1] += y; sums[4 * c + 2] += z; sums[4 * c + 3] += 1
            clusterOf[i] = c
            return c
        }
        let mapped = tris.map { (assign($0.0), assign($0.1), assign($0.2)) }
        func avg(_ c: Int) -> SIMD3<Double> {
            let n = sums[4 * c + 3]
            return SIMD3(sums[4 * c] / n, sums[4 * c + 1] / n, sums[4 * c + 2] / n)
        }
        var seen = Set<TriKey>()
        var outIndex: [Int: UInt32] = [:]
        var outPos: [Float] = []
        var outIdx: [UInt32] = []
        for (a, b, c) in mapped {
            if a == b || b == c || a == c { continue }
            let s = [a, b, c].sorted()
            let key = TriKey(a: s[0], b: s[1], c: s[2])
            if seen.contains(key) { continue }
            let n = cross(avg(a), avg(b), avg(c))
            if (n.x * n.x + n.y * n.y + n.z * n.z).squareRoot() < 1e-10 { continue }
            seen.insert(key)
            for k in [a, b, c] {
                if let o = outIndex[k] {
                    outIdx.append(o)
                } else {
                    let o = UInt32(outPos.count / 3)
                    outIndex[k] = o
                    let p = avg(k)
                    outPos.append(Float(p.x)); outPos.append(Float(p.y)); outPos.append(Float(p.z))
                    outIdx.append(o)
                }
            }
        }
        return RoomMesh(room: room, positions: outPos, indices: outIdx)
    }
}

// MARK: - The state's `mesh` field and status lines

/// `state.mesh`: what the server stores (the bytes are fetched from GET /mesh when `id` changes).
public struct MeshInfo: Decodable, Hashable, Sendable {
    /// First 24 hex digits of the SHA-256 of the bytes.
    public var id: String
    public var vertices: Int
    public var triangles: Int
    public var bytes: Int
    /// The room the mesh was built for.
    public var room: RoomSize
    /// When the server stored it, ms since the epoch.
    public var updatedAt: Double

    public init(id: String, vertices: Int, triangles: Int, bytes: Int, room: RoomSize, updatedAt: Double) {
        self.id = id; self.vertices = vertices; self.triangles = triangles; self.bytes = bytes; self.room = room; self.updatedAt = updatedAt
    }

    public var updatedDate: Date { Date(timeIntervalSince1970: updatedAt / 1000) }
}

public enum RoomMeshText {
    /// "38,512" (grouped with commas so a screen reader does not read two numbers).
    public static func count(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = ","
        f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    /// "21:04" in the given time zone (the local one by default).
    public static func clock(_ d: Date, timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// The console's line: `Room mesh: 38,512 triangles, updated 21:04`, `Room mesh: none — scan the room in the
    /// headset`, `Room mesh: loading 38,512 triangles…`, `Room mesh: could not load (…)`.
    public static func console(_ info: MeshInfo?, loading: Bool, failure: String?, timeZone: TimeZone = .current) -> String {
        guard let info else { return "Room mesh: none — scan the room in the headset" }
        if let failure { return "Room mesh: could not load (\(failure))" }
        if loading { return "Room mesh: loading \(count(info.triangles)) triangles…" }
        return "Room mesh: \(count(info.triangles)) triangles, updated \(clock(info.updatedDate, timeZone: timeZone))"
    }
}
