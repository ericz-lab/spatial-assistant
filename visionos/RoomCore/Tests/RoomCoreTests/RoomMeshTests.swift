import CryptoKit
import Foundation
import simd
import Testing
@testable import RoomCore

@Suite struct RoomMeshTests {
    let room = RoomSize(width: 4, height: 2.5, depth: 4)

    func square() -> RoomMesh {
        RoomMesh(room: room, positions: [0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 0, 1], indices: [0, 1, 2, 2, 1, 3])
    }

    /// The same pieces as `sampleParts` in shared/mesh.test.ts.
    func sampleParts() -> [RoomMeshPart] {
        func grid(_ n: Int, _ at: (Double, Double) -> [Double], flip: Bool) -> RoomMeshPart {
            var p: [Float] = [], idx: [UInt32] = []
            for i in 0...n { for j in 0...n { p += at(Double(i), Double(j)).map { Float($0) } } }
            func id(_ i: Int, _ j: Int) -> UInt32 { UInt32(i * (n + 1) + j) }
            for i in 0..<n {
                for j in 0..<n {
                    let a = id(i, j), b = id(i, j + 1), c = id(i + 1, j), d = id(i + 1, j + 1)
                    idx += flip ? [a, c, b, c, d, b] : [a, b, c, c, b, d]
                }
            }
            return RoomMeshPart(positions: p, indices: idx)
        }
        let floor = grid(20, { i, j in [0.5 + i * 0.05, 0.01, 0.5 + j * 0.05] }, flip: false)
        let ceil = grid(10, { i, j in [1 + i * 0.1, 2.45, 1 + j * 0.1] }, flip: true)
        let wall = grid(10, { i, j in [0.02, j * 0.1, 1 + i * 0.1] }, flip: false)
        let outside = RoomMeshPart(positions: [5, 0, 1, 5.2, 0, 1, 5, 0, 1.2].map { Float($0) }, indices: [0, 1, 2])
        var table = grid(4, { i, j in [2 + i * 0.1, 0.75, 2 + j * 0.1] }, flip: true)
        table.normals = Array(repeating: [Float(0), 1, 0], count: table.positions.count / 3).flatMap { $0 }
        let flagged = RoomMeshPart(positions: [3, 0.5, 3, 3, 0.5, 3.3, 3.3, 0.5, 3, 3.3, 0.5, 3.3].map { Float($0) },
                               indices: [0, 1, 2, 2, 1, 3], ceiling: [false, true])
        return [floor, ceil, wall, outside, table, flagged]
    }

    @Test func encodesTheSameBytesAsTheServerFixture() throws {
        let url = try #require(Bundle.module.url(forResource: "room-mesh-square", withExtension: "bin", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        #expect(square().encode() == data)
        let m = try RoomMesh.decode(data).get()
        #expect(m == square())
        #expect(m.vertexCount == 4 && m.triangleCount == 2)
    }

    @Test func refusesWhatTheServerRefuses() {
        let good = square().encode()
        func edit(_ f: (inout [UInt8]) -> Void) -> String? {
            var b = [UInt8](good)
            f(&b)
            if case .failure(let e) = RoomMesh.decode(Data(b)) { return e.reason }
            return nil
        }
        func put32(_ b: inout [UInt8], _ o: Int, _ v: UInt32) { for k in 0..<4 { b[o + k] = UInt8((v >> (8 * UInt32(k))) & 0xff) } }
        func putF(_ b: inout [UInt8], _ o: Int, _ v: Float) { put32(&b, o, v.bitPattern) }
        #expect(edit { $0 = [] } == "Empty body: send the mesh's bytes")
        #expect(edit { $0[0] = 0x41 } == "Not a room mesh: it must start with RMSH")
        #expect(edit { put32(&$0, 4, 2) } == "Unsupported mesh version 2: only 1")
        #expect(edit { put32(&$0, 8, 150_001) } == "Mesh too large: 150000 vertices and 300000 triangles at most")
        #expect(edit { put32(&$0, 12, 0) } == "Mesh is empty: at least 3 vertices and 1 triangle")
        #expect(edit { put32(&$0, 12, 1) } == "Mesh length does not match its vertex and triangle counts")
        #expect(edit { putF(&$0, 16, 0.1) } == "Mesh room size is not valid: each side must be 0.5–50 m")
        #expect(edit { putF(&$0, 28 + 16, .infinity) } == "Mesh vertex 1 is not a finite number")
        #expect(edit { putF(&$0, 28 + 24, 4.6) } == "Mesh vertex 2 is outside the room box (more than 0.5 m)")
        #expect(edit { putF(&$0, 28 + 24, 4.4) } == nil)
        #expect(edit { put32(&$0, 28 + 48 + 20, 4) } == "Mesh triangle 1 refers to a missing vertex")
        if case .failure(let e) = RoomMesh.decode(Data(count: RoomMesh.maxBytes + 1)) { #expect(e.status == 413) } else { Issue.record("accepted") }
    }

    @Test func buildsTheSharedCaseLikeTheServerCode() {
        let b = RoomMesh.build(parts: sampleParts(), room: room)
        #expect(b.cell == 0.06)
        #expect(b.input == 800 + 200 + 200 + 1 + 32 + 2)
        #expect(b.outside == 1)
        #expect(b.ceiling == 201)
        // The numbers shared/mesh.test.ts checks (SAMPLE_VERTICES, SAMPLE_TRIANGLES, SAMPLE_SHA256).
        #expect(b.mesh.vertexCount == 473)
        #expect(b.mesh.triangleCount == 811)
        let hash = SHA256.hash(data: b.mesh.encode()).map { String(format: "%02x", $0) }.joined()
        #expect(hash == "f8de49b9e914496ab6571b40cb549da530378e472e91f1e69b7ff116da4fc74e")
    }

    @Test func coarsensUntilUnderTheLimitsAndDropsBadTriangles() {
        let b = RoomMesh.build(parts: sampleParts(), room: room, maxTriangles: 100)
        #expect(b.cell > 0.06)
        #expect(b.mesh.triangleCount <= 100)
        let dup = RoomMeshPart(positions: [0, 0, 0, 0, 0, 1, 1, 0, 0, 0.001, 0, 0], indices: [0, 1, 2, 2, 0, 1, 0, 3, 1, 0, 0, 1])
        let d = RoomMesh.build(parts: [dup], room: room, startCell: 0.01)
        #expect(d.mesh.indices == [0, 1, 2])
        #expect(abs(d.mesh.positions[0] - 0.0005) < 1e-6)
        #expect(RoomMesh.build(parts: [], room: room).mesh.triangleCount == 0)
    }

    @Test func anchorsGoIntoRoomCoordinates() {
        // A frame turned a quarter (room depth along world −x) with its origin at (1, 0, 2).
        let frame = RoomFrame(origin: SIMD3(1, 0, 2), yaw: .pi / 2, size: room)
        // The anchor sits 1 m up; its vertex (0, 0, 0) is at world (1, 1, 1)…
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(1, 1, 1, 1)
        let part = RoomMeshPart.fromAnchor(frame: frame, transform: t, vertices: [.zero, SIMD3(-1, 0, 0), SIMD3(0, 0, -1)],
                                       normals: [SIMD3(0, 1, 0), SIMD3(0, 1, 0), SIMD3(-1, 0, 0)], faces: [0, 1, 2])
        func at(_ i: Int) -> Vec3 { Vec3(Double(part.positions[3 * i]), Double(part.positions[3 * i + 1]), Double(part.positions[3 * i + 2])) }
        for (i, want) in [Vec3(1, 1, 0), Vec3(1, 1, 1), Vec3(2, 1, 0)].enumerated() { #expect(at(i).distance(to: want) < 1e-5) }
        let n = part.normals!
        #expect(abs(n[1] - 1) < 1e-6)
        // World −x is room +z (depth).
        #expect(abs(n[8] - 1) < 1e-5)
    }

    @Test func normalsAndTheMirroredDrawing() {
        let m = square() // a floor square: (b − a) × (c − a) is +y
        let n = m.vertexNormals()
        for i in 0..<4 { #expect(n[3 * i] == 0 && n[3 * i + 1] == 1 && n[3 * i + 2] == 0) }
        let r = m.forRendering()
        #expect(r.positions[5] == -1) // vertex 1's z
        #expect(r.indices == [0, 2, 1, 2, 3, 1])
        // In the mirrored (SceneKit) space the swapped triangle is still counter-clockwise seen from above (+y).
        func p(_ i: UInt32) -> SIMD3<Float> { SIMD3(r.positions[Int(i) * 3], r.positions[Int(i) * 3 + 1], r.positions[Int(i) * 3 + 2]) }
        let c = simd_cross(p(r.indices[1]) - p(r.indices[0]), p(r.indices[2]) - p(r.indices[0]))
        #expect(c.y > 0)
    }

    @Test func stateFieldAndStatusLine() throws {
        let json = #"{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":1,"y":1,"z":1},"landmarks":[],"objects":[],"mesh":{"id":"0123456789abcdef01234567","vertices":21034,"triangles":38512,"bytes":714436,"room":{"width":4,"height":2.5,"depth":4},"updatedAt":1766264640000}}"#
        let s = try JSONDecoder().decode(RoomState.self, from: Data(json.utf8))
        let info = try #require(s.mesh)
        #expect(info.triangles == 38512)
        let utc = TimeZone(identifier: "UTC")!
        #expect(RoomMeshText.console(info, loading: false, failure: nil, timeZone: utc) == "Room mesh: 38,512 triangles, updated 21:04")
        #expect(RoomMeshText.console(info, loading: true, failure: nil) == "Room mesh: loading 38,512 triangles…")
        #expect(RoomMeshText.console(info, loading: false, failure: "the server answered 404") == "Room mesh: could not load (the server answered 404)")
        #expect(RoomMeshText.console(nil, loading: false, failure: nil) == "Room mesh: none — scan the room in the headset")
        let none = try JSONDecoder().decode(RoomState.self, from: Data(#"{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":1,"y":1,"z":1},"mesh":null}"#.utf8))
        #expect(none.mesh == nil)
        #expect(RoomMesh.url(server: URL(string: "ws://mac.local:4517/ws?role=console")!)?.absoluteString == "http://mac.local:4517/mesh")
    }
}
