// The room mesh on the console side (docs/protocol.md "房间网格"): when the state's `mesh.id` changes, fetch
// GET /mesh, decode and prepare it off the main thread (RoomCore's RoomMesh), and make one SceneKit geometry of it:
// matte light grey, smooth normals, back faces culled (walls seen from outside the room are see-through).
// The 3D views draw `geometry`; `statusText` is the line under the camera buttons; `mesh` (decoded) is what
// `Fit landmarks to mesh` fits the landmarks to.

import AppKit
import Foundation
import Observation
import RoomCore
import SceneKit

@MainActor
@Observable
final class RoomMeshStore {
    /// The WebSocket URL of the server (the mesh is on the same host and port).
    @ObservationIgnored var server: URL?
    /// The mesh the state names (nil: there is none).
    private(set) var info: MeshInfo?
    /// The geometry of `loadedID`'s mesh.
    private(set) var geometry: SCNGeometry?
    /// The decoded mesh of `loadedID` (for `Fit landmarks to mesh`).
    private(set) var mesh: RoomMesh?
    private(set) var loadedID: String?
    private(set) var failure: String?
    @ObservationIgnored private var loadingID: String?
    @ObservationIgnored private var failedAt = Date.distantPast

    /// Called with every state.
    func update(_ new: MeshInfo?) {
        if new != info { info = new }
        guard let new else {
            if geometry != nil || loadedID != nil { geometry = nil; mesh = nil; loadedID = nil }
            if failure != nil { failure = nil }
            return
        }
        guard new.id != loadedID, new.id != loadingID else { return }
        // A failed fetch is tried again after 10 s (with the next state that arrives).
        if failure != nil && Date().timeIntervalSince(failedAt) < 10 { return }
        fetch(new.id)
    }

    var isLoading: Bool { info != nil && info?.id != loadedID && failure == nil }

    var statusText: String {
        RoomMeshText.console(info, loading: isLoading, failure: info?.id == loadedID ? nil : failure)
    }

    private func fetch(_ id: String) {
        guard let server, let url = RoomMesh.url(server: server) else { return }
        loadingID = id
        failure = nil
        Task {
            defer { loadingID = nil }
            do {
                let (data, resp) = try await URLSession.shared.data(from: url)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { throw Failure(text: "the server answered \(code)") }
                let prepared = try await Task.detached(priority: .userInitiated) { () throws -> Prepared in
                    switch RoomMesh.decode(data) {
                    case .failure(let e): throw Failure(text: e.reason)
                    case .success(let m): return Prepared(m)
                    }
                }.value
                // The state may have moved on while this loaded; keep what arrived only if it is still wanted.
                guard info?.id == id else { return }
                geometry = prepared.geometry()
                mesh = prepared.mesh
                loadedID = id
                failure = nil
            } catch {
                failure = (error as? Failure)?.text ?? error.localizedDescription
                failedAt = Date()
            }
        }
    }

    private struct Failure: Error { var text: String }

    /// The decoded mesh as SceneKit wants it (mirrored, normals, swapped winding), built off the main thread.
    private struct Prepared: Sendable {
        var positions: Data
        var normals: Data
        var indices: Data
        var vertexCount: Int
        var triangleCount: Int
        var mesh: RoomMesh

        init(_ m: RoomMesh) {
            mesh = m
            let r = m.forRendering()
            positions = r.positions.withUnsafeBufferPointer { Data(buffer: $0) }
            normals = r.normals.withUnsafeBufferPointer { Data(buffer: $0) }
            indices = r.indices.withUnsafeBufferPointer { Data(buffer: $0) }
            vertexCount = m.vertexCount
            triangleCount = m.triangleCount
        }

        func geometry() -> SCNGeometry {
            let src = SCNGeometrySource(data: positions, semantic: .vertex, vectorCount: vertexCount, usesFloatComponents: true,
                                        componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
            let nor = SCNGeometrySource(data: normals, semantic: .normal, vectorCount: vertexCount, usesFloatComponents: true,
                                        componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
            let el = SCNGeometryElement(data: indices, primitiveType: .triangles, primitiveCount: triangleCount, bytesPerIndex: 4)
            let g = SCNGeometry(sources: [src, nor], elements: [el])
            g.materials = [RoomMeshStore.material()]
            return g
        }
    }

    /// Matte light grey, lit (Lambert), front faces only.
    nonisolated static func material() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .lambert
        m.diffuse.contents = NSColor(white: 0.86, alpha: 1)
        m.isDoubleSided = false
        m.cullMode = .back
        return m
    }
}
