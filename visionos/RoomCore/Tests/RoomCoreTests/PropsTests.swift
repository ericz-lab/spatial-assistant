import Foundation
import Testing
@testable import RoomCore

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) < eps }

/// A rotation that puts `value` on top, turned by yaw about the vertical (same as shared/props.ts dieRotationFor).
private func rotationFor(_ value: Int, yaw: Double) -> Quat {
    let h = sqrt(0.5)
    let tip: Quat = switch value {
    case 1: .identity
    case 2: Quat(x: h, y: 0, z: 0, w: h)     // −z up
    case 3: Quat(x: 0, y: 0, z: h, w: h)     // +x up
    case 4: Quat(x: 0, y: 0, z: -h, w: h)    // −x up
    case 5: Quat(x: -h, y: 0, z: 0, w: h)    // +z up
    default: Quat(x: 1, y: 0, z: 0, w: 0)    // −y up
    }
    let yq = Quat(x: 0, y: sin(yaw / 2), z: 0, w: cos(yaw / 2))
    return Quat(x: yq.w * tip.x + yq.x * tip.w + yq.y * tip.z - yq.z * tip.y,
                y: yq.w * tip.y - yq.x * tip.z + yq.y * tip.w + yq.z * tip.x,
                z: yq.w * tip.z + yq.x * tip.y - yq.y * tip.x + yq.z * tip.w,
                w: yq.w * tip.w - yq.x * tip.x - yq.y * tip.y - yq.z * tip.z)
}

@Suite struct PropsTests {
    @Test func tablesMatchTheServer() {
        #expect(Props.ball(.soccer).radius == 0.11 && Props.ball(.basketball).mass == 0.62)
        #expect(Props.ball(.tennis).radius == 0.0335 && Props.ball(.bouncy).restitution == 0.93)
        #expect(Props.balls.count == BallVariant.allCases.count)
        #expect(BalloonColor.allCases.count == 8 && BalloonColor.gold.hex == "#d4a72c")
        #expect(Props.stringLength(.helium) == 1.2 && Props.stringLength(.air) == 0.3)
        #expect(DiceSpec.cupInnerRadius(0) == DiceSpec.cupRimInnerRadius)
        #expect(near(DiceSpec.cupInnerRadius(1), DiceSpec.cupTopInnerRadius))
        // Same numbers as shared/props.ts diceSlots.
        #expect(DiceSpec.slots(2).map(\.x) == [-0.012, 0.012])
        let five = DiceSpec.slots(5)
        #expect(five.count == 5 && five[0] == (0, 0) && near(five[1].x, 0.0245 * cos(.pi / 4)))
        #expect(DiceSpec.slots(9).count == 6)
    }

    @Test func dieFacesAndValues() {
        for f in DiceSpec.faces {
            let o = DiceSpec.faces.first { $0.value == 7 - f.value }!
            #expect(f.normal.x + o.normal.x == 0 && f.normal.y + o.normal.y == 0 && f.normal.z + o.normal.z == 0)
            #expect(DiceSpec.pips[f.value]!.count == f.value)
        }
        for v in 1...6 {
            for yaw in [0.0, 0.7, 2.5, -1.2] { #expect(DiceSpec.value(rotationFor(v, yaw: yaw)) == v) }
        }
        let tip = { (deg: Double) in Quat(x: sin(deg * .pi / 360), y: 0, z: 0, w: cos(deg * .pi / 360)) }
        #expect(DiceSpec.value(tip(10)) == 1)
        #expect(DiceSpec.value(tip(30)) == nil)
        #expect(DiceSpec.value(tip(90)) == 2)
    }

    @Test func decodesPropsAndDiceDroppingBadOnes() throws {
        let json = """
        {"type":"state","state":{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":0,"y":0,"z":0},"objects":[],"landmarks":[],
         "props":[
           {"id":"prop-1","name":"Ball 1","kind":"ball","variant":"tennis","x":1,"y":0.0335,"z":1,"q":{"x":0,"y":0,"z":0,"w":1},"radius":0.0335,"held":"right"},
           {"id":"prop-2","name":"Balloon 1","kind":"balloon","color":"gold","shape":"heart","gas":"air","x":2,"y":0.14,"z":2,"q":{"x":0,"y":0,"z":0,"w":1},"radius":0.14},
           {"id":"prop-3","kind":"ball","variant":"rugby","x":1,"y":1,"z":1,"radius":0.1},
           {"id":"prop-4","kind":"kite","x":1,"y":1,"z":1}
         ],
         "dice":[
           {"id":"dice-1","name":"Dice 1","base":{"x":2,"y":0.75,"z":2,"q":{"x":0,"y":0,"z":0,"w":1}},
            "cup":{"id":"dice-1.cup","x":2,"y":0.762,"z":2,"q":{"x":0,"y":0,"z":0,"w":1}},
            "dice":[{"id":"dice-1.d1"},{"id":"dice-1.d2"}],"covered":true,"shaking":true,"action":"shake"},
           {"id":"dice-2","name":"Dice 2","base":{"x":1,"y":0,"z":1,"q":{"x":0,"y":0,"z":0,"w":1}},
            "cup":{"id":"dice-2.cup","x":1.15,"y":0,"z":1,"q":{"x":0,"y":0,"z":0,"w":1},"held":"left"},
            "dice":[{"id":"dice-2.d1","x":1,"y":0.02,"z":1,"q":{"x":0,"y":0,"z":0,"w":1},"value":1},{"id":"dice-2.d2","x":1.02,"y":0.02,"z":1,"value":9}],
            "covered":false,"shaking":false,"action":"juggle","total":4},
           {"id":"dice-3"}
         ],
         "placements":[{"kind":"prop","id":"prop-1"},{"kind":"dice","id":"dice-1"}]}}
        """
        guard case .state(let s)? = ServerMessage.parse(Data(json.utf8)) else { Issue.record("no state"); return }
        #expect(s.props.count == 2)
        #expect(s.props[0].variant == .tennis && s.props[0].held == "right" && s.props[0].radius == 0.0335)
        #expect(s.props[1].kind == .balloon && s.props[1].color == .gold && s.props[1].shape == .heart && s.props[1].gas == .air)
        #expect(s.prop(id: "prop-2")?.name == "Balloon 1")
        #expect(s.dice.count == 2)
        let a = s.dice[0], b = s.dice[1]
        #expect(a.covered && a.shaking && a.action == .shake && a.dice.allSatisfy { $0.pose == nil && $0.value == nil } && a.total == nil)
        #expect(!a.isIdle)
        #expect(!b.covered && b.cup.held == "left" && b.action == .busy && b.total == 4)
        #expect(b.dice[0].value == 1 && b.dice[0].pose?.x == 1 && b.dice[1].value == nil && b.dice[1].pose?.q == .identity)
        #expect(s.placements == [.prop(id: "prop-1"), .dice(id: "dice-1")])

        // Older servers send neither.
        let old = #"{"type":"state","state":{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":0,"y":0,"z":0},"objects":[],"landmarks":[]}}"#
        guard case .state(let o)? = ServerMessage.parse(Data(old.utf8)) else { Issue.record("no state"); return }
        #expect(o.props.isEmpty && o.dice.isEmpty)
    }

    @Test func grabIDs() {
        let set = DiceSet(id: "dice-1", base: DicePose(x: 2, y: 0.75, z: 2), dice: [Die(id: "dice-1.d1")])
        #expect(set.cup.id == "dice-1.cup" && set.cup.pose.y == 0.762)
        #expect(set.grabID(at: Vec3(2, 0.762 + 0.09, 2)) == "dice-1.cup")
        #expect(set.grabID(at: Vec3(2.05, 0.78, 2)) == "dice-1")
        var open = set
        open.covered = false
        open.cup = DiceCup(id: "dice-1.cup", pose: DicePose(x: 2.15, y: 0.75, z: 2))
        open.dice = [Die(id: "dice-1.d1", pose: DicePose(x: 2, y: 0.77, z: 2), value: 3)]
        #expect(open.grabID(at: Vec3(2, 0.79, 2)) == "dice-1.d1")
        #expect(open.grabID(at: Vec3(2.15, 0.85, 2)) == "dice-1.cup")
    }

    @Test func messagesEncode() throws {
        func obj(_ m: PropMessage) throws -> [String: Any] {
            let s = ClientMessage.prop(m).json()
            #expect(ClientMessage.prop(m).type == m.type)
            return try JSONSerialization.jsonObject(with: Data(s.utf8)) as! [String: Any]
        }
        var o = try obj(.addBall(at: Vec3(1, 2, 3), variant: .basketball))
        #expect(o["type"] as? String == "prop.add" && o["kind"] as? String == "ball" && o["variant"] as? String == "basketball" && o["z"] as? Double == 3)
        o = try obj(.addBall(at: Vec3(1, 2, 3)))
        #expect(o["variant"] == nil)
        o = try obj(.addBalloon(at: Vec3(1, 2, 3), color: .pink, shape: .heart))
        #expect(o["kind"] as? String == "balloon" && o["color"] as? String == "pink" && o["shape"] as? String == "heart" && o["gas"] == nil)
        o = try obj(.toss(id: "prop-1"))
        #expect(o["type"] as? String == "prop.toss" && o["id"] as? String == "prop-1")
        o = try obj(.grab(id: "dice-1.cup", hand: "left"))
        #expect(o["type"] as? String == "prop.grab" && o["hand"] as? String == "left")
        o = try obj(.release(hand: "right"))
        #expect(o["type"] as? String == "prop.release" && o["hand"] as? String == "right")
        o = try obj(.clear)
        #expect(o["type"] as? String == "props.clear" && o.count == 1)
        o = try obj(.dicePlace(at: Vec3(2, 0, 2), count: 3))
        #expect(o["type"] as? String == "dice.place" && o["count"] as? Int == 3)
        for (m, t) in [(PropMessage.diceShake(set: "d"), "dice.shake"), (.diceLift(set: "d"), "dice.lift"),
                       (.diceCover(set: "d"), "dice.cover"), (.diceRemove(set: "d"), "dice.remove")] {
            o = try obj(m)
            #expect(o["type"] as? String == t && o["set"] as? String == "d")
        }
        o = try obj(.remove(id: "prop-2"))
        #expect(o["type"] as? String == "prop.remove" && o["id"] as? String == "prop-2")
    }

    @Test func refusalsInChinese() {
        for code in ["no_prop", "too_many_props", "prop_held", "no_headset", "hand_not_tracked", "too_far", "no_dice",
                     "too_many_dice", "dice_busy", "dice_covered", "dice_not_covered"] {
            #expect(Prompts.zhRefusals[code] != nil)
        }
        #expect(Prompts.refusal(code: "dice_busy", reason: "Dice 1 is busy", .zh) == "骰子正在动，稍等一下")
    }
}
