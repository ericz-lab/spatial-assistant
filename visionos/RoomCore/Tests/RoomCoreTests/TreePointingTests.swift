import Foundation
import Testing
@testable import RoomCore

@Suite struct TreePointingTests {
    let tree = TreeState(id: "tree-1", base: Vec3(2, 0, 2), height: 1.5)
    var midY: Double { 0.18 + 0.5 * 1.32 }

    @Test func levelRayFromTheFrontMeetsTheFrontOfTheCone() throws {
        let h = try #require(tree.rayHit(origin: Vec3(2, midY, 0), direction: Vec3(0, 0, 1)))
        #expect(abs(h.point.z - (2 - tree.radius(at: 0.5))) < 1e-6)
        let hit = try #require(Tree.pointingHit(tip: Vec3(2, midY, 0), target: Vec3(2, midY, 4), [tree]))
        #expect(abs(hit.spot.angle) < 1e-6 && abs(hit.spot.t - 0.5) < 1e-6)
    }

    @Test func missesAboveBesideInsideAndBehind() {
        #expect(tree.rayHit(origin: Vec3(2, 1.6, 0), direction: Vec3(0, 0, 1)) == nil)
        #expect(tree.rayHit(origin: Vec3(3, midY, 0), direction: Vec3(0, 0, 1)) == nil)
        #expect(tree.rayHit(origin: Vec3(2, midY, 2), direction: Vec3(0, 0, 1)) == nil)
        #expect(tree.rayHit(origin: Vec3(2, midY, 0), direction: Vec3(0, 0, -1)) == nil)
        // The target (a table, a wall) is in front of the tree: it wins.
        #expect(Tree.pointingHit(tip: Vec3(2, midY, 0.2), target: Vec3(2, midY, 1), [tree]) == nil)
    }

    @Test func bottomDiscAndNearestTree() throws {
        let up = try #require(tree.rayHit(origin: Vec3(2.1, 0.05, 2), direction: Vec3(0, 1, 0)))
        #expect(abs(up.point.y - 0.18) < 1e-6)
        let far = TreeState(id: "far", base: Vec3(2, 0, 3.5), height: 1.5)
        #expect(Tree.pointingHit(tip: Vec3(2, midY, 0.2), target: Vec3(2, midY, 4), [far, tree])?.tree.id == "tree-1")
    }

    @Test func targetTreeDecodesAndIsNeverSent() throws {
        let json = #"{"indexTip":null,"pointing":true,"target":{"x":1,"y":1,"z":1},"palm":null,"targetTree":{"tree":"tree-1","angle":3.1,"t":0.4}}"#
        let h = try JSONDecoder().decode(HandState.self, from: Data(json.utf8))
        #expect(h.targetTree == TreePointing(tree: "tree-1", angle: 3.1, t: 0.4))
        let out = String(decoding: try JSONEncoder().encode(h), as: UTF8.self)
        #expect(!out.contains("targetTree"))
    }
}
