// The room mesh from ARKit's scene reconstruction: each MeshAnchor's vertices, normals, triangles and per-face
// classification read out of its Metal buffers, put into room coordinates (RoomMeshPart.fromAnchor) and built into one
// simplified mesh in the room box (RoomMesh.build, docs/protocol.md "房间网格"). Runs off the main actor.

import ARKit
import Foundation
import RoomCore
import simd

enum RoomMeshCapture {
    /// Ceiling in ar_surface_classification / ar_mesh_classification (ARKit's scene_reconstruction.h: none, wall,
    /// floor, ceiling, …).
    static let ceilingClass = 3

    struct Result: Sendable {
        var built: BuiltRoomMesh
        /// Anchors whose buffers were in a format this does not read (skipped).
        var skipped: Int
        var anchors: Int
    }

    static func build(anchors: [MeshAnchor], frame: RoomFrame, room: RoomSize) -> Result {
        var parts: [RoomMeshPart] = []
        var skipped = 0
        for a in anchors {
            if let p = part(a, frame: frame) { parts.append(p) } else { skipped += 1 }
        }
        return Result(built: RoomMesh.build(parts: parts, room: room), skipped: skipped, anchors: anchors.count)
    }

    /// One anchor in room coordinates, or nil when its buffers are not float3 positions and 16/32-bit triangles.
    static func part(_ a: MeshAnchor, frame: RoomFrame) -> RoomMeshPart? {
        let g = a.geometry
        guard let vertices = float3s(g.vertices) else { return nil }
        let normals = float3s(g.normals)
        let f = g.faces
        guard f.primitive == .triangle, f.primitive.indexCount == 3, f.bytesPerIndex == 4 || f.bytesPerIndex == 2 else { return nil }
        let n = f.count * 3
        guard f.buffer.length >= n * f.bytesPerIndex else { return nil }
        var faces = [UInt32](repeating: 0, count: n)
        let raw = f.buffer.contents()
        if f.bytesPerIndex == 4 {
            let p = raw.assumingMemoryBound(to: UInt32.self)
            for i in 0..<n { faces[i] = p[i] }
        } else {
            let p = raw.assumingMemoryBound(to: UInt16.self)
            for i in 0..<n { faces[i] = UInt32(p[i]) }
        }
        var ceiling: [Bool]?
        if let c = g.classifications, c.count == f.count, let classes = integers(c) {
            ceiling = classes.map { $0 == ceilingClass }
        }
        return RoomMeshPart.fromAnchor(frame: frame, transform: a.originFromAnchorTransform, vertices: vertices,
                                   normals: normals?.count == vertices.count ? normals : nil, faces: faces, ceiling: ceiling)
    }

    private static func float3s(_ s: GeometrySource) -> [SIMD3<Float>]? {
        guard s.format == .float3, s.componentsPerVector == 3, s.stride >= 12,
              s.buffer.length >= s.offset + max(0, s.count - 1) * s.stride + (s.count > 0 ? 12 : 0) else { return nil }
        let raw = s.buffer.contents().advanced(by: s.offset)
        var out = [SIMD3<Float>]()
        out.reserveCapacity(s.count)
        for i in 0..<s.count {
            let p = raw.advanced(by: i * s.stride).assumingMemoryBound(to: Float.self)
            out.append(SIMD3(p[0], p[1], p[2]))
        }
        return out
    }

    /// One integer per vector (the classification source), for the 8, 16 and 32-bit formats.
    private static func integers(_ s: GeometrySource) -> [Int]? {
        let size: Int
        switch s.format {
        case .uchar, .char: size = 1
        case .ushort, .short: size = 2
        case .uint, .int: size = 4
        default: return nil
        }
        guard s.count == 0 || s.buffer.length >= s.offset + (s.count - 1) * s.stride + size else { return nil }
        let raw = s.buffer.contents().advanced(by: s.offset)
        return (0..<s.count).map { i in
            let p = raw.advanced(by: i * s.stride)
            switch s.format {
            case .uchar: return Int(p.load(as: UInt8.self))
            case .char: return Int(p.load(as: Int8.self))
            case .ushort: return Int(p.loadUnaligned(as: UInt16.self))
            case .short: return Int(p.loadUnaligned(as: Int16.self))
            case .uint: return Int(p.loadUnaligned(as: UInt32.self))
            default: return Int(p.loadUnaligned(as: Int32.self))
            }
        }
    }
}
