import Foundation
import Testing
@testable import RoomCore

/// Synthetic room meshes: flat grids (shared vertices, wound to face up), optional height noise, vertical skirts.
private struct MeshMaker {
    var room = RoomSize(width: 6, height: 2.5, depth: 5)
    var positions: [Float] = []
    var indices: [UInt32] = []

    /// A level rectangle from (x0, z0) to (x1, z1) at height y, triangulated on a grid of about `cell`.
    /// `noise(i, j)` lifts vertex (i, j); `inset(i, j, nx, nz)` moves it in x / z (to mimic clustering).
    mutating func flat(_ x0: Double, _ z0: Double, _ x1: Double, _ z1: Double, y: Double, cell: Double = 0.06,
                       noise: (Int, Int) -> Double = { _, _ in 0 },
                       shift: (Int, Int, Int, Int) -> (Double, Double) = { _, _, _, _ in (0, 0) }) {
        let nx = max(1, Int(((x1 - x0) / cell).rounded())), nz = max(1, Int(((z1 - z0) / cell).rounded()))
        let base = UInt32(positions.count / 3)
        for i in 0...nx {
            for j in 0...nz {
                let s = shift(i, j, nx, nz)
                positions += [Float(x0 + (x1 - x0) * Double(i) / Double(nx) + s.0), Float(y + noise(i, j)),
                              Float(z0 + (z1 - z0) * Double(j) / Double(nz) + s.1)]
            }
        }
        func v(_ i: Int, _ j: Int) -> UInt32 { base + UInt32(i * (nz + 1) + j) }
        for i in 0..<nx {
            for j in 0..<nz {
                // (b − a) × (c − a) points up for (a, a + z, a + x).
                indices += [v(i, j), v(i, j + 1), v(i + 1, j)]
                indices += [v(i + 1, j), v(i, j + 1), v(i + 1, j + 1)]
            }
        }
    }

    /// One connected top (one patch, as a real sofa's seat is): the grid cells of the rectangle whose centres `keep`,
    /// sharing their vertices.
    mutating func shape(_ x0: Double, _ z0: Double, _ x1: Double, _ z1: Double, y: Double, cell: Double = 0.06,
                        keep: (Double, Double) -> Bool) {
        let nx = max(1, Int(((x1 - x0) / cell).rounded())), nz = max(1, Int(((z1 - z0) / cell).rounded()))
        let base = UInt32(positions.count / 3)
        func px(_ i: Int) -> Double { x0 + (x1 - x0) * Double(i) / Double(nx) }
        func pz(_ j: Int) -> Double { z0 + (z1 - z0) * Double(j) / Double(nz) }
        for i in 0...nx { for j in 0...nz { positions += [Float(px(i)), Float(y), Float(pz(j))] } }
        func v(_ i: Int, _ j: Int) -> UInt32 { base + UInt32(i * (nz + 1) + j) }
        for i in 0..<nx {
            for j in 0..<nz where keep((px(i) + px(i + 1)) / 2, (pz(j) + pz(j + 1)) / 2) {
                indices += [v(i, j), v(i, j + 1), v(i + 1, j)]
                indices += [v(i + 1, j), v(i, j + 1), v(i + 1, j + 1)]
            }
        }
    }

    /// A vertical wall from (x0, z) to (x1, z), from y0 to y1 (not flat: never a top).
    mutating func wall(_ x0: Double, _ x1: Double, z: Double, y0: Double, y1: Double) {
        let b = UInt32(positions.count / 3)
        positions += [Float(x0), Float(y0), Float(z), Float(x1), Float(y0), Float(z), Float(x0), Float(y1), Float(z), Float(x1), Float(y1), Float(z)]
        indices += [b, b + 1, b + 2, b + 1, b + 3, b + 2]
    }

    var mesh: RoomMesh { RoomMesh(room: room, positions: positions, indices: indices) }
}

private func table(_ id: String, _ name: String, kind: String? = "table", x: Double, z: Double, w: Double, d: Double, top: Double) -> Landmark {
    Landmark(id: id, name: name, x: x, y: top / 2, z: z, w: w, h: top, d: d, kind: kind)
}

/// The floor plus whatever `add` puts in.
private func room(_ add: (inout MeshMaker) -> Void) -> RoomMesh {
    var m = MeshMaker()
    m.flat(0, 0, 6, 5, y: 0, cell: 0.25)
    add(&m)
    return m.mesh
}

@Suite struct LandmarkFitTests {
    @Test func tableOffsetFromItsLandmark() throws {
        // The real top is 1.0 × 0.6 at 0.72 m centred (2.06, 2.0); the box says (2.0, 2.0), top 0.75.
        let mesh = room { $0.flat(1.56, 1.7, 2.56, 2.3, y: 0.72) }
        let lm = table("t", "Table 1", x: 2.0, z: 2.0, w: 1.0, d: 0.6, top: 0.75)
        let r = LandmarkFit.fit(mesh: mesh, landmarks: [lm])
        let p = try #require(r.proposals.first)
        let b = try #require(p.proposed)
        #expect(abs(b.top - 0.72) < 0.005)
        #expect(abs(b.bottom) < 1e-9) // the scanned box stands on the floor and still does
        #expect(abs(b.x - 2.06) < 0.01 && abs(b.z - 2.0) < 0.01)
        #expect(abs(b.w - 1.0) < 0.04 && abs(b.d - 0.6) < 0.04)
        #expect(p.change == .small)
        #expect(abs(p.topChange + 0.03) < 0.005 && abs(p.move - 0.06) < 0.01)
        // Moved 25 cm instead: a big change.
        let far = LandmarkFit.fit(mesh: room { $0.flat(1.75, 1.7, 2.75, 2.3, y: 0.72) }, landmarks: [lm])
        #expect(far.proposals[0].change == .big && far.proposals[0].reason == nil)
        #expect(LandmarkFitText.tag(far.proposals[0]) == "big change — check in the 3D view")
    }

    @Test func twoAdjacentSurfacesAtDifferentHeightsStayApart() throws {
        // A seat 1.2 × 0.6 at 0.42 m and, touching its back edge, a side table at 0.62 m with a skirt between.
        let mesh = room {
            $0.flat(1.0, 2.0, 2.2, 2.6, y: 0.42)
            $0.flat(1.0, 2.6, 2.2, 3.0, y: 0.62)
            $0.wall(1.0, 2.2, z: 2.6, y0: 0.42, y1: 0.62)
        }
        let seat = table("s", "Seat 1", kind: "seat", x: 1.6, z: 2.35, w: 1.3, d: 0.6, top: 0.45)
        let r = LandmarkFit.fit(mesh: mesh, landmarks: [seat])
        let b = try #require(r.proposals[0].proposed)
        #expect(abs(b.top - 0.42) < 0.005)
        #expect(abs(b.z - 2.3) < 0.015 && abs(b.d - 0.6) < 0.04) // the table behind is not merged in
        #expect(abs(b.w - 1.2) < 0.04)
        #expect(r.proposals[0].change == .small)
        // The table behind the seat is higher and right behind it: taken as its back, not a new surface.
        #expect(r.newSurfaces.isEmpty)
        // Steps touching without a skirt are told apart by height too.
        let steps = room {
            $0.flat(1.0, 2.0, 2.2, 2.6, y: 0.42, cell: 0.1)
            $0.flat(1.0, 2.6, 2.2, 3.0, y: 0.72, cell: 0.1)
        }
        let t = table("t", "Table 1", x: 1.6, z: 2.8, w: 1.2, d: 0.4, top: 0.72)
        let rs = LandmarkFit.fit(mesh: steps, landmarks: [t])
        let bt = try #require(rs.proposals[0].proposed)
        #expect(abs(bt.top - 0.72) < 0.005 && abs(bt.d - 0.4) < 0.06) // grown by a quarter of its 10 cm cell per side
    }

    @Test func bumpyTop() throws {
        // A cushion with ±1.5 cm bumps (deterministic) around 0.40 m.
        let mesh = room {
            $0.flat(2.0, 1.0, 3.6, 1.8, y: 0.40, noise: { i, j in 0.015 * sin(Double(i) * 1.7 + Double(j) * 2.3) })
        }
        let seat = table("s", "Seat 1", kind: "seat", x: 2.8, z: 1.4, w: 1.6, d: 0.8, top: 0.41)
        let p = LandmarkFit.fit(mesh: mesh, landmarks: [seat]).proposals[0]
        let b = try #require(p.proposed)
        #expect(abs(b.top - 0.40) < 0.01)
        #expect(abs(b.w - 1.6) < 0.05 && abs(b.d - 0.8) < 0.05)
        #expect(p.change == .small || p.change == .none)
    }

    @Test func erodedEdgesAreGrownBack() throws {
        // Vertex clustering pulls the border vertices inward: here by a quarter cell on every side.
        let cell = 0.06
        let mesh = room {
            $0.flat(1.0, 1.0, 2.2, 1.72, y: 0.74, cell: cell, shift: { i, j, nx, nz in
                (i == 0 ? cell / 4 : i == nx ? -cell / 4 : 0, j == 0 ? cell / 4 : j == nz ? -cell / 4 : 0)
            })
        }
        let r = LandmarkFit.fit(mesh: mesh, landmarks: [table("t", "Table 1", x: 1.6, z: 1.36, w: 1.2, d: 0.72, top: 0.74)])
        let b = try #require(r.proposals[0].proposed)
        // Measured 1.2 − cell/2 wide; grown back by a quarter of the estimated cell (the median edge) on each side.
        #expect(abs(b.w - 1.2) < 0.02 && abs(b.d - 0.72) < 0.02)
        #expect(r.proposals[0].change == .none && r.proposals[0].reason == "already matches the mesh")
        #expect(r.proposals[0].updateMessage == nil)
    }

    @Test func nothingToFit() {
        let lm = table("t", "Table 1", x: 2, z: 2, w: 1, d: 0.6, top: 0.7)
        // Only a wall far away: no mesh near the table.
        var far = MeshMaker()
        far.wall(5, 6, z: 4.9, y0: 0, y1: 2.4)
        #expect(LandmarkFit.fit(mesh: far.mesh, landmarks: [lm]).proposals[0].reason == "no mesh near it")
        // A wall right through it and the floor (below the heights looked at): no flat surface.
        var wall = MeshMaker()
        wall.flat(0, 0, 6, 5, y: 0, cell: 0.25)
        wall.wall(1, 3, z: 2, y0: 0, y1: 2.4)
        let p = LandmarkFit.fit(mesh: wall.mesh, landmarks: [lm]).proposals[0]
        #expect(p.reason == "no flat surface found" && p.change == .none && p.proposed == nil)
        #expect(LandmarkFitText.tag(p) == "no flat surface found" && LandmarkFitText.change(p) == nil)
    }

    @Test func skippedAndHandMarkedLandmarks() throws {
        let mesh = room { $0.flat(1.0, 1.0, 2.2, 1.8, y: 0.9) }
        let lms = [
            Landmark(id: "d", name: "Door 1", x: 0.02, y: 1, z: 2, w: 0.05, h: 2, d: 0.9, kind: "door"),
            Landmark(id: "w", name: "Window 1", x: 3, y: 1.5, z: 4.98, w: 1, h: 1, d: 0.05, kind: "window"),
            Landmark(id: "l", name: "Lightswitch", x: 1, y: 1.2, z: 1, w: 0.1, h: 0.12, d: 0),
            Landmark(id: "i", name: "Island", x: 1.6, y: 0.45, z: 1.4, w: 1.1, h: 0.9, d: 0.8),
        ]
        let r = LandmarkFit.fit(mesh: mesh, landmarks: lms)
        #expect(r.proposals.map(\.reason) == ["door — not fitted", "window — not fitted", "flat marker — not fitted",
                                               "marked by hand, not a scanned table or seat"])
        #expect(r.proposals.map(\.change) == [.none, .none, .none, .big])
        // The island keeps its bottom (on the floor) and gets the mesh's top.
        let b = try #require(r.proposals[3].proposed)
        #expect(abs(b.top - 0.9) < 0.005 && abs(b.bottom) < 1e-9)
        #expect(LandmarkFitText.tag(r.proposals[3]) == "big change — check in the 3D view (marked by hand, not a scanned table or seat)")
        // Its own top is used by it, so it is not offered as a new surface.
        #expect(r.newSurfaces.isEmpty)
    }

    @Test func raisedBoxKeepsItsBottom() throws {
        // A shelf box from 0.5 to 0.9 m whose real top is at 0.95.
        let mesh = room { $0.flat(1.0, 1.0, 1.8, 1.4, y: 0.95) }
        let lm = Landmark(id: "s", name: "Table 1", x: 1.4, y: 0.7, z: 1.2, w: 0.8, h: 0.4, d: 0.4, kind: "table")
        let b = try #require(LandmarkFit.fit(mesh: mesh, landmarks: [lm]).proposals[0].proposed)
        #expect(abs(b.bottom - 0.5) < 1e-9 && abs(b.top - 0.95) < 0.005)
    }

    @Test func newSurfaces() throws {
        let mesh = room {
            $0.flat(1.0, 3.0, 1.9, 3.6, y: 0.72)  // a table nobody marked (0.54 m²): Table 2
            $0.flat(3.0, 1.0, 4.2, 1.45, y: 0.42) // a bench (0.54 m²): Seat 1
            $0.flat(4.5, 3.5, 4.8, 3.8, y: 0.6)   // too small (0.09 m²)
            $0.flat(2.0, 0.5, 2.8, 1.2, y: 1.45)  // too high (a shelf)
            $0.flat(1.0, 1.0, 2.0, 1.6, y: 0.75)  // Table 1's own top
        }
        let lms = [table("t1", "Table 1", x: 1.5, z: 1.3, w: 1, d: 0.6, top: 0.75)]
        let r = LandmarkFit.fit(mesh: mesh, landmarks: lms)
        #expect(r.newSurfaces.map(\.name) == ["Seat 1", "Table 2"]) // front to back
        #expect(r.newSurfaces.map(\.kind) == ["seat", "table"])
        let t = r.newSurfaces[1]
        #expect(abs(t.box.top - 0.72) < 0.005 && abs(t.box.bottom) < 1e-9)
        #expect(abs(t.box.w - 0.9) < 0.04 && abs(t.box.d - 0.6) < 0.04)
        #expect(LandmarkFitText.addButton(t) == "Add as Table 2")
        guard case .landmarkAdd(let name, _, _, _, _, let h, _, let kind) = t.addMessage else { Issue.record("not an add"); return }
        #expect(name == "Table 2" && kind == "table" && abs(h - 0.72) < 0.005)
        // Same input, same answer.
        #expect(LandmarkFit.fit(mesh: mesh, landmarks: lms) == r)
    }

    @Test func freeNames() {
        #expect(LandmarkFit.freeName("Table", taken: ["Table 1", "Table 3", "Seat 2"]) == "Table 2")
        #expect(LandmarkFit.freeName("Seat", taken: []) == "Seat 1")
    }

    @Test func updateMessageCarriesOnlyWhatChanges() throws {
        let mesh = room { $0.flat(1.56, 1.7, 2.56, 2.3, y: 0.72) }
        let lm = table("t", "Table 1", x: 2.0, z: 2.0, w: 1.0, d: 0.6, top: 0.75)
        let p = LandmarkFit.fit(mesh: mesh, landmarks: [lm]).proposals[0]
        guard case .landmarkUpdate(let id, let name, let x, let y, _, _, let h, _) = try #require(p.updateMessage) else {
            Issue.record("not an update"); return
        }
        #expect(id == "t" && name == nil)
        #expect(x != nil && y != nil && h != nil)
        #expect(abs(h! - 0.72) < 0.005 && abs(y! - 0.36) < 0.003)
    }

    @Test func text() {
        let cur = FitBox(x: 3.013, y: 0.175, z: 1.913, w: 1.201, h: 0.349, d: 0.652)
        let new = FitBox(x: 3.0, y: 0.17, z: 1.9, w: 1.1, h: 0.34, d: 0.59)
        let p = LandmarkFit.Proposal(landmarkID: "t", name: "Table 1", current: cur, proposed: new, change: .small, reason: nil, supportArea: 0.81)
        #expect(LandmarkFitText.change(p) == "top 0.35 → 0.34 m · moves 0.02 m · 1.20×0.65 → 1.10×0.59 m")
        #expect(LandmarkFitText.tag(p) == "small change")
        #expect(LandmarkFitText.support(p) == "0.81 m² of flat mesh")
        #expect(LandmarkFitText.applyLabel(p) == "Apply the change to Table 1")
        #expect(LandmarkFitText.accessibility(p) == "Table 1, top 0.35 → 0.34 m · moves 0.02 m · 1.20×0.65 → 1.10×0.59 m, small change")
        var raised = p
        raised.proposed = FitBox(x: 3.0, y: 0.4, z: 1.9, w: 1.1, h: 0.2, d: 0.59)
        #expect(LandmarkFitText.change(raised) == "top 0.35 → 0.50 m · bottom 0.00 → 0.30 m · moves 0.02 m · 1.20×0.65 → 1.10×0.59 m")
        let none = LandmarkFit.Proposal(landmarkID: "w", name: "Window 1", current: cur, proposed: nil, change: .none,
                                        reason: "window — not fitted", supportArea: 0)
        let s = LandmarkFit.NewSurface(name: "Seat 2", kind: "seat", box: FitBox(x: 3.5, y: 0.16, z: 0.6, w: 2.0, h: 0.32, d: 0.5), supportArea: 0.58)
        #expect(LandmarkFitText.newSurface(s) == "top 0.32 m · 2.00×0.50 m · 0.58 m² of flat mesh, no landmark there")
        let r = LandmarkFit.Result(proposals: [p, none], newSurfaces: [s], cell: 0.06)
        #expect(LandmarkFitText.summary(r) == "2 landmarks: 1 small change, 0 big changes, 1 with nothing to apply · 1 new surface")
        #expect(LandmarkFitText.applyAll(r) == "Apply all small changes (1)")
        // A room with no landmarks (a fresh server) still lists new surfaces.
        let empty = LandmarkFit.Result(proposals: [], newSurfaces: [s], cell: 0.06)
        #expect(LandmarkFitText.summary(empty) == "No landmarks yet · 1 new surface")
        #expect(LandmarkFitText.unavailable(hasInfo: false, loaded: false, failure: nil) == "No room mesh yet — send one from the headset (Send room mesh)")
        #expect(LandmarkFitText.unavailable(hasInfo: true, loaded: false, failure: nil) == "The room mesh is still loading")
        #expect(LandmarkFitText.unavailable(hasInfo: true, loaded: false, failure: "x") == "The room mesh could not be loaded (x)")
        #expect(LandmarkFitText.unavailable(hasInfo: true, loaded: true, failure: nil) == nil)
    }

    // MARK: shapes that are not rectangles

    /// Within about a cell and a quarter: the parts are cut along grid cells of the local cell size.
    private func near(_ b: FitBox, x0: Double, z0: Double, x1: Double, z1: Double, tol: Double = 0.08) -> Bool {
        abs(b.x - b.w / 2 - x0) < tol && abs(b.x + b.w / 2 - x1) < tol && abs(b.z - b.d / 2 - z0) < tol && abs(b.z + b.d / 2 - z1) < tol
    }

    @Test func lShapedSofaSplitsAndLeavesTheCornerFree() throws {
        // A long seat along the back (2.0 × 0.6) and a chaise on its right (0.8 × 0.8) in front of it, at 0.42 m; a
        // coffee table at almost the same height stands in the empty corner.
        let mesh = room {
            $0.flat(1.0, 2.4, 3.0, 3.0, y: 0.42)
            $0.flat(2.2, 1.6, 3.0, 2.4, y: 0.42)
            $0.flat(1.2, 1.7, 1.9, 2.2, y: 0.40)
        }
        let sofa = table("s", "Seat 1", kind: "seat", x: 2.0, z: 2.3, w: 2.0, d: 1.4, top: 0.42)
        for lms in [[sofa], [sofa, table("t", "Table 1", x: 1.55, z: 1.95, w: 0.7, d: 0.5, top: 0.40)]] {
            let r = LandmarkFit.fit(mesh: mesh, landmarks: lms)
            let p = r.proposals[0]
            let main = try #require(p.proposed)
            #expect(p.change == .big && p.reason == "splits into 2 boxes (L shape)")
            #expect(p.parts.map(\.name) == ["Seat 1 B"])
            #expect(near(main, x0: 1.0, z0: 2.4, x1: 3.0, z1: 3.0))
            #expect(near(p.parts[0].box, x0: 2.2, z0: 1.6, x1: 3.0, z1: 2.4))
            // Same top and bottom; the corner with the table stays outside both boxes.
            #expect(abs(p.parts[0].box.top - main.top) < 1e-9 && abs(p.parts[0].box.bottom) < 1e-9)
            for b in [main, p.parts[0].box] { #expect(!(abs(1.55 - b.x) < b.w / 2 && abs(1.95 - b.z) < b.d / 2)) }
            #expect(p.fill.map { $0 < LandmarkFit.splitFill } == true)
            // One Apply: the update, then the part with the same kind.
            #expect(p.messages.count == 2)
            guard case .landmarkAdd(let name, _, _, _, _, _, _, let kind) = p.messages[1] else { Issue.record("no add"); return }
            #expect(name == "Seat 1 B" && kind == "seat")
            #expect(LandmarkFitText.tag(p) == "big change — splits into 2 boxes (L shape) — check in the 3D view")
            #expect(LandmarkFitText.splitNote(p) == "One Apply resizes Seat 1 and adds Seat 1 B · Undo takes them back one at a time, Seat 1 B first")
        }
        // Without a landmark for it, the coffee table is still not merged in (it is not next to the sofa's top), and it
        // shows up as nothing (0.35 m² but inside the sofa's old box).
        let alone = LandmarkFit.fit(mesh: mesh, landmarks: [sofa]).proposals[0]
        #expect(alone.supportArea < 1.2 + 0.64 + 0.05)
    }

    @Test func lShapeTheOtherWayRound() throws {
        // Along z on the left (0.6 × 2.0) with a foot to the right at the back (1.0 × 0.6).
        let mesh = room {
            $0.flat(1.0, 1.0, 1.6, 3.0, y: 0.45)
            $0.flat(1.6, 2.4, 2.6, 3.0, y: 0.45)
        }
        let p = LandmarkFit.fit(mesh: mesh, landmarks: [table("s", "Seat 1", kind: "seat", x: 1.8, z: 2.0, w: 1.6, d: 2.0, top: 0.45)]).proposals[0]
        let main = try #require(p.proposed)
        #expect(p.parts.count == 1)
        #expect(near(main, x0: 1.0, z0: 1.0, x1: 1.6, z1: 3.0))
        #expect(near(p.parts[0].box, x0: 1.6, z0: 2.4, x1: 2.6, z1: 3.0))
    }

    @Test func uShapeMakesThreeParts() throws {
        let mesh = room {
            $0.flat(1.0, 2.6, 3.4, 3.2, y: 0.4)
            $0.flat(1.0, 1.6, 1.6, 2.6, y: 0.4)
            $0.flat(2.8, 1.6, 3.4, 2.6, y: 0.4)
        }
        let lms = [table("s", "Seat 1", kind: "seat", x: 2.2, z: 2.4, w: 2.4, d: 1.6, top: 0.4),
                   Landmark(id: "x", name: "Seat 1 B", x: 5, y: 1, z: 4, w: 0.1, h: 0.1, d: 0)] // B is taken
        let p = LandmarkFit.fit(mesh: mesh, landmarks: lms).proposals[0]
        let main = try #require(p.proposed)
        #expect(p.reason == "splits into 3 boxes (U shape)")
        #expect(p.parts.map(\.name) == ["Seat 1 C", "Seat 1 D"])
        #expect(near(main, x0: 1.0, z0: 2.6, x1: 3.4, z1: 3.2))
        let arms = p.parts.map(\.box).sorted { $0.x < $1.x }
        #expect(near(arms[0], x0: 1.0, z0: 1.6, x1: 1.6, z1: 2.6) && near(arms[1], x0: 2.8, z0: 1.6, x1: 3.4, z1: 2.6))
        #expect(p.messages.count == 3)
    }

    @Test func notchesStripsAndBumpsDoNotSplit() throws {
        // A table with a 15 cm notch in a corner.
        let notch = room {
            $0.flat(1.0, 1.0, 2.2, 1.65, y: 0.72)
            $0.flat(1.0, 1.65, 2.05, 1.8, y: 0.72)
        }
        let t = table("t", "Table 1", x: 1.6, z: 1.4, w: 1.2, d: 0.8, top: 0.72)
        #expect(LandmarkFit.fit(mesh: notch, landmarks: [t]).proposals[0].parts.isEmpty)
        // A table with a 15 cm wide strip sticking out (fill well under the threshold, but the strip is a sliver).
        let strip = room {
            $0.flat(1.0, 1.0, 2.0, 1.6, y: 0.72)
            $0.flat(1.0, 1.6, 1.15, 2.4, y: 0.72)
        }
        let ps = LandmarkFit.fit(mesh: strip, landmarks: [table("t", "Table 1", x: 1.5, z: 1.7, w: 1.0, d: 1.4, top: 0.72)]).proposals[0]
        #expect(ps.parts.isEmpty && (ps.fill ?? 1) < LandmarkFit.splitFill)
        // A bumpy, eroded rectangular top.
        let bumpy = room {
            $0.flat(2.0, 1.0, 3.6, 1.8, y: 0.40, noise: { i, j in 0.015 * sin(Double(i) * 1.7 + Double(j) * 2.3) },
                    shift: { i, j, nx, nz in (i == 0 ? 0.015 : i == nx ? -0.015 : 0, j == 0 ? 0.015 : j == nz ? -0.015 : 0) })
        }
        let pb = LandmarkFit.fit(mesh: bumpy, landmarks: [table("s", "Seat 1", kind: "seat", x: 2.8, z: 1.4, w: 1.6, d: 0.8, top: 0.41)]).proposals[0]
        #expect(pb.parts.isEmpty && (pb.fill ?? 0) > 0.9)
    }

    @Test func splitSofaKeepsItsBackOutOfNewSurfaces() {
        // The L sofa with a back (0.35 deep, 0.65 m high) behind the long seat.
        let mesh = room {
            $0.flat(1.0, 2.4, 3.0, 3.0, y: 0.42)
            $0.flat(2.2, 1.6, 3.0, 2.4, y: 0.42)
            $0.flat(1.0, 3.05, 3.0, 3.4, y: 0.65)
            $0.wall(1.0, 3.0, z: 3.02, y0: 0.42, y1: 0.65)
        }
        let r = LandmarkFit.fit(mesh: mesh, landmarks: [table("s", "Seat 1", kind: "seat", x: 2.0, z: 2.3, w: 2.0, d: 1.4, top: 0.42)])
        #expect(r.proposals[0].parts.count == 1)
        #expect(r.newSurfaces.isEmpty)
    }

    @Test func newSurfaceInParts() throws {
        // An unmarked L-shaped bench.
        let mesh = room {
            $0.flat(1.0, 2.4, 3.0, 3.0, y: 0.42)
            $0.flat(2.2, 1.6, 3.0, 2.4, y: 0.42)
        }
        let s = try #require(LandmarkFit.fit(mesh: mesh, landmarks: []).newSurfaces.first)
        #expect(s.name == "Seat 1" && s.parts.map(\.name) == ["Seat 1 B"])
        #expect(s.addMessages.count == 2)
        #expect(LandmarkFitText.addButton(s) == "Add as Seat 1 and Seat 1 B")
        #expect(LandmarkFitText.parts(s).count == 1)
    }

    // MARK: fitting again after a split

    /// Every proposal applied the way the console does: updates in place, each part and new surface added.
    private func applied(_ r: LandmarkFit.Result, to lms: [Landmark]) -> [Landmark] {
        var out: [Landmark] = []
        func lm(_ id: String, _ name: String, _ b: FitBox, _ kind: String?) -> Landmark {
            let b = b.rounded
            return Landmark(id: id, name: name, x: b.x, y: b.y, z: b.z, w: b.w, h: b.h, d: b.d, kind: kind)
        }
        for (l, p) in zip(lms, r.proposals) {
            if let b = p.proposed, p.change != .none { out.append(lm(l.id, l.name, b, l.kind)) } else { out.append(l) }
            for part in p.parts { out.append(lm("p-" + part.name, part.name, part.box, p.kind)) }
        }
        for n in r.newSurfaces {
            out.append(lm("n-" + n.name, n.name, n.box, n.kind))
            for part in n.parts { out.append(lm("n-" + part.name, part.name, part.box, n.kind)) }
        }
        return out
    }

    @Test func aSplitOnceAppliedIsNotSplitAgain() throws {
        let mesh = room { $0.shape(1.0, 1.6, 3.0, 3.0, y: 0.42) { x, z in z > 2.4 || x > 2.2 } }
        let first = [table("s", "Seat 1", kind: "seat", x: 2.0, z: 2.3, w: 2.0, d: 1.4, top: 0.42)]
        let r1 = LandmarkFit.fit(mesh: mesh, landmarks: first)
        #expect(r1.proposals[0].parts.count == 1)
        var lms = applied(r1, to: first)
        #expect(lms.map(\.name) == ["Seat 1", "Seat 1 B"])
        // Both boxes pick the sofa's one patch; each keeps its own share, so neither splits and nothing new appears.
        for _ in 0..<3 {
            let r = LandmarkFit.fit(mesh: mesh, landmarks: lms)
            #expect(r.proposals.allSatisfy { $0.parts.isEmpty && $0.change != .big }, "\(r.proposals.map { ($0.name, $0.change, $0.reason) })")
            #expect(r.newSurfaces.isEmpty)
            lms = applied(r, to: lms)
        }
        #expect(lms.count == 2)
        #expect(near(FitBox(lms[0]), x0: 1.0, z0: 2.4, x1: 3.0, z1: 3.0))
        #expect(near(FitBox(lms[1]), x0: 2.2, z0: 1.6, x1: 3.0, z1: 2.4))
        // By then nothing is left to apply: the shared side does not creep from one fit to the next.
        let last = LandmarkFit.fit(mesh: mesh, landmarks: lms)
        #expect(last.proposals.allSatisfy { $0.change == .none }, "\(last.proposals.map { ($0.name, $0.change, $0.proposed) })")
    }

    @Test func aCopyOfABoxGetsNothingAndTheRestStillFits() throws {
        // Seat 1 B is an exact copy of Seat 1 (what an older console left behind), Seat 1 B B the chaise.
        let mesh = room { $0.shape(1.0, 1.6, 3.0, 3.0, y: 0.42) { x, z in z > 2.4 || x > 2.2 } }
        let back = table("a", "Seat 1", kind: "seat", x: 2.0, z: 2.7, w: 2.0, d: 0.6, top: 0.42)
        var copy = back
        copy.id = "b"; copy.name = "Seat 1 B"
        let chaise = table("c", "Seat 1 B B", kind: "seat", x: 2.6, z: 2.0, w: 0.8, d: 0.8, top: 0.42)
        let r = LandmarkFit.fit(mesh: mesh, landmarks: [back, copy, chaise])
        #expect(r.proposals.allSatisfy { $0.parts.isEmpty })
        #expect(r.proposals[1].change == .none && r.proposals[1].reason == "same surface as Seat 1 — nothing left to fit; remove it if it is a copy")
        #expect(r.proposals[0].change != .big && r.proposals[2].change != .big)
        #expect(r.newSurfaces.isEmpty)
    }

    @Test func partNamesGoOnTheBaseName() {
        #expect(RoomScanFitter.partBaseName("Seat 1 B") == "Seat 1")
        #expect(RoomScanFitter.partBaseName("Seat 1 B B") == "Seat 1")
        #expect(RoomScanFitter.partBaseName("Seat 1") == "Seat 1")
        #expect(RoomScanFitter.partBaseName("Seat 1 A") == "Seat 1 A")
        #expect(RoomScanFitter.partBaseName("Seat 1 b") == "Seat 1 b")
        #expect(RoomScanFitter.partBaseName("B") == "B")
        #expect(RoomScanFitter.partBaseName("Sofa BB") == "Sofa BB")
        var taken: Set<String> = ["Seat 1", "Seat 1 B"]
        #expect(LandmarkFit.partNames("Seat 1 B", count: 2, taken: &taken) == ["Seat 1 C", "Seat 1 D"])
        #expect(LandmarkFit.partNames("Seat 1 B B", count: 1, taken: &taken) == ["Seat 1 E"])
        #expect(LandmarkFit.partNames("Seat 1", count: 1, taken: &taken) == ["Seat 1 F"])
        // A part that is itself split (its share of the mesh is an L) names its new part on the base name too.
        let mesh = room { $0.shape(1.0, 1.6, 3.0, 3.0, y: 0.42) { x, z in z > 2.4 || x > 2.2 } }
        let p = LandmarkFit.fit(mesh: mesh, landmarks: [
            table("t", "Table 1", x: 4.5, z: 1, w: 0.5, d: 0.5, top: 0.7),
            table("s", "Seat 1 B", kind: "seat", x: 2.0, z: 2.3, w: 2.0, d: 1.4, top: 0.42),
        ]).proposals[1]
        #expect(p.parts.map(\.name) == ["Seat 1 C"])
    }
}
