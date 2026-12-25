import Foundation
import Testing
@testable import RoomCore

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) < eps }

@Suite struct TreeTests {
    let tree = TreeState(base: Vec3(2, 0, 2), height: 1.5)

    @Test func shapeMatchesTheServer() {
        #expect(near(tree.foliageRadius, 0.54))
        #expect(near(tree.foliageBottomY, 0.18))
        #expect(near(tree.radius(at: 0.5), 0.27))
        #expect(tree.radius(at: 1) == 0)
        // Angle 0 faces the front (−z), π/2 the right (+x).
        let front = tree.ornamentPosition(angle: 0, t: 0)
        #expect(near(front.x, 2) && near(front.z, 2 - 0.54) && near(front.y, 0.18))
        let right = tree.ornamentPosition(angle: .pi / 2, t: 0.5)
        #expect(near(right.x, 2.27) && near(right.z, 2) && near(right.y, 0.18 + 0.5 * 1.32))
        // t is clamped below the star.
        #expect(near(tree.ornamentPosition(angle: 0, t: 1).y, tree.y(at: Tree.maxOrnamentT)))
        #expect(near(tree.starPosition.y, 1.56))
    }

    @Test func wireRunsOnTheConeTheShortWayRoundAndSags() {
        let w = tree.wirePath(from: (6.1, 0.4), to: (0.4, 0.42))!
        #expect(w.count == Tree.wireSegments + 1)
        #expect(w.first == tree.ornamentPosition(angle: 6.1, t: 0.4))
        #expect(w.last == tree.ornamentPosition(angle: 0.4, t: 0.42))
        for p in w {
            let s = tree.coneSpot(p)!
            let q = tree.conePoint(angle: s.angle, t: s.t)
            #expect(near(q.x, p.x, 1e-9) && near(q.z, p.z, 1e-9))
        }
        let mid = w[Tree.wireSegments / 2]
        #expect(mid.z < 2 && abs(mid.x - 2) < 0.1)
        #expect(mid.y < min(w.first!.y, w.last!.y))
        // Same numbers as shared/tree.ts (the test there checks the same properties).
        // Across the tree: no wire.
        #expect(tree.wirePath(from: (0, 0.1), to: (.pi, 0.1)) == nil)
        // Wires follow the hanging order; balls in between do not break the string.
        var t = tree
        t.ornaments = [
            TreeOrnament(id: "l1", light: .warm, angle: 0, t: 0.3),
            TreeOrnament(id: "b", color: .red, angle: 0.1, t: 0.3),
            TreeOrnament(id: "l2", light: .red, angle: 0.3, t: 0.32),
            TreeOrnament(id: "l3", light: .blue, angle: .pi + 0.3, t: 0.1),
            TreeOrnament(id: "l4", light: .pink, angle: .pi + 0.5, t: 0.12),
        ]
        #expect(t.wires.count == 2)
        #expect(t.wires[1].first == t.ornamentPosition(angle: .pi + 0.3, t: 0.1))
        #expect(t.hungLights.map(\.id) == ["l1", "l2", "l3", "l4"])
        #expect(t.balls.map(\.id) == ["b"])
    }

    @Test func coneSpotInvertsThePosition() {
        for (a, t) in [(0.3, 0.1), (2.5, 0.6), (5.9, 0.8)] {
            let s = tree.coneSpot(tree.ornamentPosition(angle: a, t: t))!
            #expect(near(s.angle, a, 1e-9) && near(s.t, t, 1e-9))
        }
        #expect(tree.coneSpot(Vec3(2, 0.05, 1.6)) == nil)
        #expect(tree.coneSpot(Vec3(2, 1.7, 2)) == nil)
    }

    @Test func frontClickGivesTheFrontFacingSpot() {
        // Centre line: angle 0 (straight at the viewer).
        let mid = tree.spot(frontX: 2, y: 0.18 + 0.5 * 1.32)!
        #expect(near(mid.angle, 0) && near(mid.t, 0.5))
        // Half the radius to the right at that height: asin(0.5) = π/6.
        let r = tree.spot(frontX: 2 + 0.27 / 2, y: 0.18 + 0.5 * 1.32)!
        #expect(near(r.angle, .pi / 6))
        // To the left: the angle wraps to just under 2π; the ball lands where the click was.
        let l = tree.spot(frontX: 2 - 0.2, y: 0.5)!
        #expect(l.angle > 1.5 * .pi)
        let p = tree.ornamentPosition(angle: l.angle, t: l.t)
        #expect(near(p.x, 1.8, 1e-9) && near(p.y, 0.5, 1e-9) && p.z < 2)
        #expect(Tree.facesFront(l.angle) && Tree.facesFront(r.angle) && !Tree.facesFront(.pi))
        // Outside the triangle, below the foliage (the trunk) or above the tip: not on the tree.
        #expect(tree.spot(frontX: 2.5, y: 1.2) == nil)
        #expect(tree.spot(frontX: 2, y: 0.1) == nil)
        #expect(tree.spot(frontX: 2, y: 1.6) == nil)
        // Slack widens the silhouette a little.
        #expect(tree.spot(frontX: 2 + 0.27 + 0.02, y: 0.18 + 0.66, slack: 0.03) != nil)
    }

    @Test func topClickGivesAngleAndRadius() {
        let c = tree.spot(topX: 2, z: 2)!
        #expect(c.t == 1 && c.angle == 0)
        let front = tree.spot(topX: 2, z: 2 - 0.27)!
        #expect(near(front.angle, 0) && near(front.t, 0.5))
        let back = tree.spot(topX: 2, z: 2 + 0.54)!
        #expect(near(back.angle, .pi) && near(back.t, 0))
        let right = tree.spot(topX: 2.1, z: 2)!
        #expect(near(right.angle, .pi / 2))
        let left = tree.spot(topX: 1.9, z: 2)!
        #expect(near(left.angle, 1.5 * .pi))
        #expect(tree.spot(topX: 2.6, z: 2) == nil)
    }

    @Test func summaryText() {
        let table = Landmark(id: "t", name: "Table 2", x: 1, y: 0.36, z: 1, w: 1.2, h: 0.72, d: 0.8, kind: "table")
        var t = TreeState(base: Vec3(1, 0.72, 1), height: 0.6, lights: .on, star: true)
        t.ornaments = [("red", 0.1), ("gold", 3.0), ("red", 0.5), ("blue", 1), ("gold", 4), ("red", 6), ("blue", 2)].enumerated().map {
            TreeOrnament(id: "o\($0.offset)", color: OrnamentColor(rawValue: $0.element.0)!, angle: $0.element.1, t: 0.5)
        }
        t.ornaments += [(LightColor.warm, 0.2), (.red, 0.4), (.warm, 3.1), (.warm, 0.6), (.red, 5.9)].enumerated().map {
            TreeOrnament(id: "l\($0.offset)", light: $0.element.0, angle: $0.element.1, t: 0.3)
        }
        #expect(t.summary([table]) == "Tree 1: 0.60 m, on Table 2 at x 1.00, z 1.00 · lights on · 5 lights (3 warm, 2 red) · 7 balls (3 red, 2 gold, 2 blue) · star on")
        #expect(t.sidesText == "Front half: 4 balls, 4 lights · back half: 3 balls, 1 light (Top view shows all)")
        let bare = TreeState(id: "tree-b", name: "Tree 3", base: Vec3(3, 0, 3), height: 1.5)
        #expect(bare.summary([table]) == "Tree 3: 1.50 m, on the floor at x 3.00, z 3.00 · lights off · no lights · no balls · star off")
        var one = bare
        one.lights = .twinkle
        one.ornaments = [TreeOrnament(id: "a", color: .white, angle: 0, t: 0), TreeOrnament(id: "b", light: .blue, angle: 0, t: 0)]
        #expect(one.summary([]) == "Tree 3: 1.50 m, on the floor at x 3.00, z 3.00 · lights twinkle · 1 light (1 blue) · 1 ball (1 white) · star off")
        #expect(TreeState(base: Vec3(3, 0.4, 3)).supportText([]) == "at 0.40 m")
        #expect(Tree.colorTitle(.silver) == "Silver")
        #expect(Tree.colorTitle(LightColor.warm) == "Warm White" && Tree.colorTitle(LightColor.pink) == "Pink")
        #expect(Tree.hex(LightColor.warm) == "#ffd38f" && Tree.hex(one.ornaments[1]) == "#2f7bff")
    }

    @Test func decodesLenientlyAndEncodesMessages() throws {
        // No kind: a ball; a pink ball, a gold light and an unknown kind are dropped.
        let json = #"{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":1,"y":1,"z":1},"trees":[{"id":"tree-a","name":"Tree 1","base":{"x":2,"y":0,"z":2},"height":1.5,"lights":"blink","star":true,"ornaments":[{"id":"a","color":"gold","angle":1,"t":0.5},{"id":"b","color":"pink","angle":1,"t":0.5},{"id":"c","kind":"light","color":"pink","angle":1,"t":0.5},{"id":"d","kind":"light","color":"gold","angle":1,"t":0.5},{"id":"e","kind":"star","color":"red","angle":1,"t":0.5}]},{"name":"no id","base":{"x":1,"y":0,"z":1}},{"id":"tree-b","base":{"x":3,"y":0,"z":3}}],"placements":[{"kind":"tree","id":"tree-a"},{"kind":"tree"}]}"#
        let s = try JSONDecoder().decode(RoomState.self, from: Data(json.utf8))
        // A tree without an id is dropped; a missing name is the id.
        #expect(s.trees.map(\.id) == ["tree-a", "tree-b"])
        #expect(s.trees.map(\.name) == ["Tree 1", "tree-b"])
        #expect(s.tree(id: "tree-b")?.base.x == 3 && s.tree(id: "nope") == nil)
        let tree = s.trees.first
        #expect(tree?.lights == .off)
        #expect(tree?.star == true)
        #expect(tree?.ornaments.map(\.id) == ["a", "c"])
        #expect(tree?.ornaments[0].ballColor == .gold && tree?.ornaments[1].lightColor == .pink)
        for (raw, mode) in [("on", TreeLights.on), ("twinkle", .twinkle), ("warm", .on), ("color", .on), ("off", .off)] {
            let j = #"{"id":"t","base":{"x":0,"y":0,"z":0},"lights":""# + raw + #""}"#
            #expect(try JSONDecoder().decode(TreeState.self, from: Data(j.utf8)).lights == mode)
        }
        #expect(s.placements == [.tree(id: "tree-a")])
        #expect(ClientMessage.treePlace(x: 1, y: 0, z: 2).json() == #"{"type":"tree.place","x":1,"y":0,"z":2}"#)
        #expect(ClientMessage.treeMove(tree: "a", x: 1, y: 0, z: 2).json() == #"{"tree":"a","type":"tree.move","x":1,"y":0,"z":2}"#)
        #expect(ClientMessage.treeRemove(tree: "a").json() == #"{"tree":"a","type":"tree.remove"}"#)
        #expect(ClientMessage.treeOrnamentAdd(tree: "a", color: .red, angle: 0.5, t: 0.25).json() == #"{"angle":0.5,"color":"red","kind":"ball","t":0.25,"tree":"a","type":"tree.ornament.add"}"#)
        #expect(ClientMessage.treeLightAdd(tree: "a", color: .warm, angle: 0.5, t: 0.25).json() == #"{"angle":0.5,"color":"warm","kind":"light","t":0.25,"tree":"a","type":"tree.ornament.add"}"#)
        #expect(ClientMessage.treeOrnamentRemove(tree: "a", id: "o").json() == #"{"id":"o","tree":"a","type":"tree.ornament.remove"}"#)
        #expect(ClientMessage.treeLights(tree: "a", mode: .twinkle).json() == #"{"mode":"twinkle","tree":"a","type":"tree.lights"}"#)
        #expect(ClientMessage.treeOrnamentsClear(tree: "a", kind: .light).json() == #"{"kind":"light","tree":"a","type":"tree.ornaments.clear"}"#)
        #expect(ClientMessage.treeStar(tree: "a", on: false).json() == #"{"on":false,"tree":"a","type":"tree.star"}"#)
        #expect(ClientMessage.treeOrnamentsClear(tree: "a").json() == #"{"tree":"a","type":"tree.ornaments.clear"}"#)
        #expect(Prompts.refusal(code: "no_tree", reason: "No such tree", .zh) == "没有这棵圣诞树")
        #expect(Prompts.refusal(code: "no_tree", reason: "No such tree", .en) == "No such tree")
        #expect(Prompts.refusal(code: "too_many_trees", reason: "Too many trees: 6 is the most", .zh) == "圣诞树太多了，最多 6 棵")
        #expect(Prompts.refusal(code: "tree_overlap", reason: "Too close to Tree 1: trees may not overlap", .zh) == "离另一棵树太近了，树不能叠在一起")
    }

    @Test func startsInFrontOfTheHeadOnTheFloor() {
        let head = HeadPose(pos: Vec3(1, 1.6, 0.5), forward: Vec3(0.6, -0.5, 0.8))
        let p = Tree.startPosition(head: head, room: .default)
        let flat = (0.6 * 0.6 + 0.8 * 0.8).squareRoot()
        #expect(near(p.x, 1 + 0.6 / flat * 1.2) && p.y == 0 && near(p.z, 0.5 + 0.8 / flat * 1.2))
        // Looking straight down: the default spot; clamped into the room.
        #expect(Tree.startPosition(head: HeadPose(pos: Vec3(1, 1.6, 0.5), forward: Vec3(0, -1, 0)), room: .default) == Vec3(2, 0, 1.5))
        #expect(Tree.startPosition(head: HeadPose(pos: Vec3(3.8, 1.6, 3.8), forward: Vec3(0, 0, 1)), room: .default).z == 4)
    }

    @Test func severalTrees() {
        let table = Landmark(id: "t", name: "Table 2", x: 1, y: 0.36, z: 1, w: 1.2, h: 0.72, d: 0.8, kind: "table")
        let room = RoomSize(width: 4, height: 2.5, depth: 4)
        // Same numbers as shared/tree.test.ts treesOverlap.
        let a = (base: Vec3(2, 0, 2), height: 1.5)
        #expect(Tree.overlap(a, (Vec3(3, 0, 2), 1.5)))
        #expect(!Tree.overlap(a, (Vec3(3.08, 0, 2), 1.5)))
        #expect(Tree.overlap(a, (Vec3(2.5, 0, 2), 0.5)))
        #expect(!Tree.overlap(a, (Vec3(2.5, 1.5 * Tree.treeTotal, 2), 0.5)))
        // Placement like the server's placeTree: the floor default, a table's top and default, off the walls.
        let floor = Tree.placement(x: 3, z: 3, room: room, landmarks: [table])
        #expect(floor.base == Vec3(3, 0, 3) && floor.height == 1.5)
        let onTable = Tree.placement(x: 1, z: 1, room: room, landmarks: [table])
        #expect(near(onTable.base.y, 0.72) && onTable.height == 0.6)
        let wall = Tree.placement(x: 3.9, z: 0.1, room: room, landmarks: [])
        #expect(near(wall.base.x, 4 - 0.54) && near(wall.base.z, 0.54))

        let t1 = TreeState(id: "a", name: "Tree 1", base: Vec3(3, 0, 3))
        let t2 = TreeState(id: "b", name: "Tree 2", base: Vec3(1, 0.72, 1), height: 0.6)
        var s = RoomState(room: room, landmarks: [table], trees: [t1, t2])
        #expect(Tree.placeRefusal(x: 2.4, z: 3, in: s) == "too close to Tree 1")
        #expect(Tree.placeRefusal(x: 0.6, z: 3.4, in: s) == nil)
        #expect(Tree.moveRefusal(t1, x: 2.9, z: 3, in: s) == nil)
        #expect(Tree.moveRefusal(t2, x: 2.6, z: 3, in: s) == "too close to Tree 1")
        s.trees = (0..<6).map { TreeState(id: "t\($0)", name: "Tree \($0 + 1)", base: Vec3(0.6, 0, 0.6)) }
        #expect(Tree.placeRefusal(x: 3, z: 3, in: s) == "6 trees is the most")

        // Picking: Top, the circle holding the click (nearest centre when two do); Front, the tree in the
        // current layer first, then the nearest trunk sideways.
        let near1 = TreeState(id: "n", name: "Near", base: Vec3(2, 0, 1))
        let far1 = TreeState(id: "f", name: "Far", base: Vec3(2.3, 0, 3))
        #expect(Tree.pick([t1, t2], topX: 3.1, z: 3.2)?.tree.id == "a")
        #expect(Tree.pick([t1, t2], topX: 1.1, z: 1)?.tree.id == "b")
        #expect(Tree.pick([t1, t2], topX: 2, z: 2) == nil)
        #expect(Tree.pick([near1, far1], frontX: 2.2, y: 0.8, layer: 0.9...1.1)?.tree.id == "n")
        #expect(Tree.pick([near1, far1], frontX: 2.2, y: 0.8, layer: 2.9...3.1)?.tree.id == "f")
        // Neither in the layer: the one whose trunk is nearer sideways.
        #expect(Tree.pick([near1, far1], frontX: 2.25, y: 0.8, layer: 2.0...2.1)?.tree.id == "f")
        #expect(Tree.pick([near1, far1], frontX: 2.05, y: 0.8, layer: 2.0...2.1)?.tree.id == "n")
        #expect(Tree.pick([near1, far1], frontX: 0.5, y: 0.8, layer: 0.9...1.1) == nil)
        #expect(near1.touchesLayer(1.5...1.6) && !near1.touchesLayer(1.6...1.7))
    }
}
