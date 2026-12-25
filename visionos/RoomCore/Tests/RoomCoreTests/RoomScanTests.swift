import Foundation
import Testing
import simd
@testable import RoomCore

/// Planes of a box room laid out by a ground-truth frame, in world space.
private func rect(_ kind: ScannedPlane.Kind, _ align: ScannedPlane.Alignment, in f: RoomFrame, _ corners: [Vec3]) -> ScannedPlane {
    ScannedPlane(kind: kind, alignment: align, points: corners.map(f.roomToWorld))
}

private func horizontal(_ kind: ScannedPlane.Kind, in f: RoomFrame, x: ClosedRange<Double>, z: ClosedRange<Double>, y: Double) -> ScannedPlane {
    rect(kind, .horizontal, in: f, [Vec3(x.lowerBound, y, z.lowerBound), Vec3(x.upperBound, y, z.lowerBound),
                                     Vec3(x.upperBound, y, z.upperBound), Vec3(x.lowerBound, y, z.upperBound)])
}

/// A vertical plane at constant x (`x:` given) or constant z (`z:` given).
private func vertical(_ kind: ScannedPlane.Kind, in f: RoomFrame, x: Double? = nil, z: Double? = nil,
                      along: ClosedRange<Double>, y: ClosedRange<Double>) -> ScannedPlane {
    let p: (Double, Double) -> Vec3 = { a, h in x != nil ? Vec3(x!, h, a) : Vec3(a, h, z!) }
    return rect(kind, .vertical, in: f, [p(along.lowerBound, y.lowerBound), p(along.upperBound, y.lowerBound),
                                         p(along.upperBound, y.upperBound), p(along.lowerBound, y.upperBound)])
}

private func boxRoom(_ f: RoomFrame, ceiling: Bool = true, walls: Set<String> = ["left", "right", "front", "back"]) -> [ScannedPlane] {
    let s = f.size
    var planes = [horizontal(.floor, in: f, x: 0...s.width, z: 0...s.depth, y: 0)]
    if ceiling { planes.append(horizontal(.ceiling, in: f, x: 0...s.width, z: 0...s.depth, y: s.height)) }
    if walls.contains("left") { planes.append(vertical(.wall, in: f, x: 0, along: 0...s.depth, y: 0...s.height)) }
    if walls.contains("right") { planes.append(vertical(.wall, in: f, x: s.width, along: 0...s.depth, y: 0...s.height)) }
    if walls.contains("front") { planes.append(vertical(.wall, in: f, z: 0, along: 0...s.width, y: 0...s.height)) }
    if walls.contains("back") { planes.append(vertical(.wall, in: f, z: s.depth, along: 0...s.width, y: 0...s.height)) }
    return planes
}

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-3) -> Bool { abs(a - b) < eps }
private func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ eps: Float = 1e-3) -> Bool { simd_distance(a, b) < eps }

private func sameFrame(_ a: RoomFrame, _ b: RoomFrame) -> Bool {
    near(a.origin, b.origin) && near(a.depthAxis, b.depthAxis)
        && near(a.size.width, b.size.width) && near(a.size.height, b.size.height) && near(a.size.depth, b.size.depth)
}

private let truth = RoomFrame(origin: SIMD3(-2, -1.2, 1), yaw: 0, size: RoomSize(width: 4.12, height: 2.6, depth: 5.3))

@Suite struct RoomScanFitterTests {
    private func fit(_ f: RoomFrame, _ planes: [ScannedPlane], facing: SIMD3<Float>? = nil) -> RoomScanResult {
        let head = f.roomToWorld(Vec3(f.size.width / 2, 1.6, 0.6))
        return RoomScanFitter.fit(planes: planes, headPosition: head, headForward: facing ?? f.depthAxis)
    }

    @Test func axisAlignedRoom() {
        let r = fit(truth, boxRoom(truth))
        #expect(sameFrame(r.frame, truth))
        #expect(r.floorFound && r.ceilingFound && r.wallCount == 4)
        #expect(r.guessedSides.isEmpty && r.notes.isEmpty)
        #expect(r.foundText == "floor, ceiling, 4 walls")
        #expect(r.sizeText == "4.12 m wide x 2.60 m high x 5.30 m deep")
    }

    @Test func roomRotated30Degrees() {
        let f = RoomFrame(origin: SIMD3(0.7, 0, -0.4), yaw: .pi / 6, size: truth.size)
        // Facing slightly off the depth axis still picks it.
        let facing = simd_quatf(angle: 0.3, axis: SIMD3(0, 1, 0)).act(f.depthAxis) + SIMD3(0, -0.4, 0)
        let r = fit(f, boxRoom(f), facing: facing)
        #expect(sameFrame(r.frame, f))
    }

    @Test func missingCeilingUsesDefaultHeight() {
        let r = fit(truth, boxRoom(truth, ceiling: false))
        #expect(!r.ceilingFound)
        #expect(near(r.size.height, RoomScanFitter.defaultHeight))
        #expect(r.notes.contains { $0.contains("Ceiling not seen") })
        #expect(near(r.size.width, 4.12) && near(r.size.depth, 5.3))
    }

    @Test func noWallsAlignsToHeadAndUsesFloor() {
        let facing = SIMD3<Float>(sin(0.4), 0, -cos(0.4))
        let r = fit(truth, boxRoom(truth, walls: []), facing: facing)
        #expect(r.wallCount == 0)
        #expect(near(r.frame.depthAxis, simd_normalize(facing)))
        #expect(r.notes.contains { $0.contains("No walls") })
        #expect(r.floorFound)
    }

    @Test func nothingSeenGivesDefaultBoxAroundUser() {
        let head = SIMD3<Float>(0.5, 1.5, 0.2)
        let r = RoomScanFitter.fit(planes: [], headPosition: head, headForward: SIMD3(0, 0, -1))
        #expect(near(r.size.width, 4) && near(r.size.depth, 4) && near(r.size.height, 2.5))
        #expect(near(Double(r.frame.origin.y), Double(head.y - RoomScanFitter.assumedEyeHeight)))
        #expect(r.foundText == "nothing yet")
        let me = r.frame.worldToRoom(head)
        #expect(near(me.x, 2) && near(me.z, 0))
    }

    @Test func depthFollowsWhereTheUserFaces() {
        let corners = [Vec3(0, 0, 0), Vec3(truth.size.width, 0, 0), Vec3(0, 0, truth.size.depth),
                       Vec3(truth.size.width, 0, truth.size.depth)].map(truth.roomToWorld)
        let dirs = [truth.depthAxis, truth.rightAxis, -truth.depthAxis, -truth.rightAxis]
        for (i, d) in dirs.enumerated() {
            let r = fit(truth, boxRoom(truth), facing: d)
            #expect(near(r.frame.depthAxis, d))
            let swapped = i % 2 == 1
            #expect(near(r.size.width, swapped ? 5.3 : 4.12) && near(r.size.depth, swapped ? 4.12 : 5.3))
            // Same floor rectangle, whichever corner is the origin.
            let got = [Vec3(0, 0, 0), Vec3(r.size.width, 0, 0), Vec3(0, 0, r.size.depth),
                       Vec3(r.size.width, 0, r.size.depth)].map(r.frame.roomToWorld)
            for c in corners { #expect(got.contains { near($0, c) }) }
        }
    }

    @Test func missingWallIsReportedAsGuessed() {
        let r = fit(truth, boxRoom(truth, walls: ["left", "right", "front"]))
        #expect(r.guessedSides == ["back"])
        #expect(near(r.size.depth, 5.3)) // from the floor
        #expect(r.guessText?.contains("back side") == true)
    }

    @Test func sidesAreClamped() {
        let big = RoomFrame(origin: .zero, yaw: 0, size: RoomSize(width: 20, height: 3, depth: 0.1))
        let r = fit(big, [horizontal(.floor, in: big, x: 0...20, z: 0...0.1, y: 0)])
        #expect(near(r.size.width, RoomScanFitter.maxSide) && near(r.size.depth, RoomScanFitter.minSide))
    }

    @Test func furnitureBecomesBoxes() {
        var planes = boxRoom(truth)
        planes.append(horizontal(.table, in: truth, x: 1...2, z: 2...2.8, y: 0.75))
        planes.append(horizontal(.seat, in: truth, x: 2.5...3, z: 1...1.5, y: 0.45))
        planes.append(vertical(.door, in: truth, x: 0, along: 1...1.9, y: 0...2))
        planes.append(vertical(.window, in: truth, z: 5.3, along: 1...2.2, y: 1...2))
        planes.append(horizontal(.table, in: truth, x: 3...3.1, z: 3...3.1, y: 0.7))    // too small
        planes.append(horizontal(.table, in: truth, x: 10...11, z: 2...3, y: 0.7))      // outside the room
        planes.append(horizontal(.other, in: truth, x: 1...2, z: 1...2, y: 0.3))         // not furniture
        let r = fit(truth, planes)
        #expect(r.furniture.map(\.name) == ["Seat 1", "Door 1", "Table 1", "Window 1"])
        let t = r.furniture.first { $0.name == "Table 1" }!
        #expect(near(t.center.x, 1.5) && near(t.center.y, 0.375) && near(t.center.z, 2.4))
        #expect(near(t.w, 1) && near(t.h, 0.75) && near(t.d, 0.8))
        let door = r.furniture.first { $0.name == "Door 1" }!
        #expect(near(door.w, RoomScanFitter.thinBox / 2)) // half of the thin box is clipped by the wall
        #expect(near(door.h, 2) && near(door.d, 0.9) && near(door.center.z, 1.45))
        #expect(r.foundText == "floor, ceiling, 4 walls, 1 table, 1 seat, 1 door, 1 window")
    }

    @Test func nearDuplicatesMerge() {
        var planes = boxRoom(truth)
        planes.append(horizontal(.table, in: truth, x: 1...2, z: 2...2.8, y: 0.75))
        planes.append(horizontal(.table, in: truth, x: 1.9...2.6, z: 2.1...2.8, y: 0.76))
        planes.append(horizontal(.seat, in: truth, x: 1.5...2, z: 2...2.5, y: 0.45)) // other class: kept apart
        let r = fit(truth, planes)
        #expect(r.furniture.filter { $0.kind == .table }.count == 1)
        let t = r.furniture.first { $0.kind == .table }!
        #expect(near(t.w, 1.6) && near(t.d, 0.8))
        #expect(r.furniture.count == 2)
    }

    @Test func numberingIsStable() {
        var planes = boxRoom(truth)
        planes.append(horizontal(.table, in: truth, x: 2.5...3.5, z: 3...3.6, y: 0.7))
        planes.append(horizontal(.table, in: truth, x: 0.5...1.5, z: 1...1.6, y: 0.7))
        planes.append(horizontal(.table, in: truth, x: 0.3...1.0, z: 3...3.6, y: 0.7))
        let a = fit(truth, planes)
        #expect(a.furniture.map(\.name) == ["Table 1", "Table 2", "Table 3"])
        #expect(near(a.furniture[0].center.z, 1.3))
        #expect(near(a.furniture[1].center.x, 0.65))
        let b = fit(truth, planes.reversed())
        #expect(a.furniture == b.furniture)
    }

    @Test func autoLandmarkNames() {
        for n in ["Table 1", "Seat 12", "Door 3", "Window 1", "Seat 1 B", "Table 2 Z", "Seat 1 B B"] { #expect(RoomScanFitter.isAutoLandmarkName(n)) }
        for n in ["Table", "Table 0", "table 1", "Island", "Table 1 ", "Table 01", "Lamp 1", "Seat 1 A", "Seat 1 b", "Seat 1 BB", "Island B"] {
            #expect(!RoomScanFitter.isAutoLandmarkName(n))
        }
    }
}
