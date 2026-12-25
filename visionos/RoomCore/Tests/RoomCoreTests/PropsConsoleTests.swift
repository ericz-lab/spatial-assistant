import Foundation
import Testing
@testable import RoomCore

@Suite struct PropsConsoleTests {
    let table = Landmark(id: "lm-1", name: "Table 1", x: 2, y: 0.375, z: 2, w: 1, h: 0.75, d: 0.6)

    func state(props: [Prop] = [], dice: [DiceSet] = [], head: Bool = false) -> RoomState {
        var s = RoomState(room: RoomSize(width: 4, height: 2.5, depth: 4), layerCount: 32, landmarks: [table])
        s.props = props
        s.dice = dice
        if head { s.headset = HeadsetState(connected: true, head: HeadPose(pos: Vec3(2, 1.6, 1), forward: Vec3(0, 0, 1))) }
        return s
    }

    @Test func titles() {
        #expect(BallVariant.allCases.map(\.title) == ["Soccer Ball", "Basketball", "Beach Ball", "Tennis Ball", "Bouncy Ball"])
        #expect(BalloonColor.gold.title == "Gold")
        #expect(PropsMenu.diceCountTitle(1) == "1 Die" && PropsMenu.diceCountTitle(5) == "5 Dice (usual)" && PropsMenu.diceCountTitle(6) == "6 Dice")
        #expect(PropsMenu.balloonGroups.count == 4)
        let b = Prop(id: "p2", name: "Balloon 1", balloon: .pink, shape: .heart, gas: .air, at: Vec3(1, 1, 1))
        #expect(b.kindTitle == "pink heart balloon (air)")
    }

    @Test func whereAndStatus() {
        let floor = Prop(id: "p1", name: "Ball 1", ball: .soccer, at: Vec3(1.2, 0.11, 2))
        let onTable = Prop(id: "p2", name: "Ball 2", ball: .tennis, at: Vec3(2, 0.75 + 0.0335, 2))
        let ceiling = Prop(id: "p3", name: "Balloon 1", balloon: .red, at: Vec3(1, 2.5 - 0.14, 3))
        let held = Prop(id: "p4", name: "Ball 3", ball: .bouncy, at: Vec3(1, 1.2, 1), held: "right")
        let s = state(props: [floor, onTable, ceiling, held])
        #expect(floor.statusText(s) == "Ball 1: Soccer Ball, on the floor at x 1.20, z 2.00 (Layer 17)")
        #expect(onTable.whereText(s) == "on Table 1")
        #expect(ceiling.whereText(s) == "at the ceiling")
        #expect(held.whereText(s) == "held by the right hand")
        #expect(Prop(id: "p5", ball: .beach, at: Vec3(1, 1, 1)).whereText(s) == "in the air")
    }

    @Test func tossRefusals() {
        let ball = Prop(id: "p1", ball: .soccer, at: Vec3(1, 0.11, 1))
        #expect(ball.tossRefusal(state()) == "needs a connected headset")
        #expect(ball.tossRefusal(state(head: true)) == nil)
        var held = ball; held.held = "left"
        #expect(held.tossRefusal(state(head: true)) == "held by the left hand")
        #expect(PropsMenu.addRefusal(state()) == nil)
        let many = (0..<Props.maxProps).map { Prop(id: "p\($0)", ball: .tennis, at: Vec3(1, 0.1, 1)) }
        #expect(PropsMenu.addRefusal(state(props: many)) == "60 balls and balloons is the most")
    }

    @Test func pickPrefersCurrentLayerAndUsesMinimumRadius() {
        let near = Prop(id: "a", ball: .tennis, at: Vec3(1, 0.5, 1.0))
        let far = Prop(id: "b", ball: .soccer, at: Vec3(1, 0.5, 3.0))
        let band = 0.9...1.1
        #expect(Props.pick([far, near], .front, at: PlanePoint(1.0, 0.52), band: band)?.id == "a")
        // Outside the tennis ball's real radius but inside the minimum clickable one.
        #expect(Props.pick([near], .front, at: PlanePoint(1.05, 0.5), band: band) == nil)
        #expect(Props.pick([near], .front, at: PlanePoint(1.05, 0.5), band: band, minRadius: 0.06)?.id == "a")
        // Top view: by position in x, z only.
        #expect(Props.pick([far, near], .top, at: PlanePoint(1.0, 3.05), band: band)?.id == "b")
        #expect(Props.pick([far, near], .top, at: PlanePoint(2.0, 2.0), band: band) == nil)
    }

    @Test func screenAngleTurnsWithTheBall() {
        #expect(abs(Props.screenAngle(.identity, .front)) < 1e-9)
        let h = sqrt(0.5)
        // 90° about +z: local x points up, which is −90° on screen (y down).
        #expect(abs(Props.screenAngle(Quat(x: 0, y: 0, z: h, w: h), .front) + .pi / 2) < 1e-9)
    }

    func diceSet(covered: Bool, values: [Int?] = [3, 5, 2, 6, 1], action: DiceAction? = nil) -> DiceSet {
        let base = DicePose(x: 2, y: 0.75, z: 2)
        let dice = values.enumerated().map { i, v in
            Die(id: "dice-1.d\(i + 1)", pose: covered ? nil : DicePose(x: 2 + Double(i) * 0.02, y: 0.77, z: 2), value: covered ? nil : v)
        }
        let total = !covered && values.allSatisfy { $0 != nil } ? values.compactMap { $0 }.reduce(0, +) : nil
        return DiceSet(id: "dice-1", base: base, dice: dice, covered: covered, action: action, total: total)
    }

    @Test func diceText() {
        let landmarks = [table]
        #expect(diceSet(covered: true).statusText(landmarks) == "Dice 1: covered · 5 dice on Table 1 at x 2.00, z 2.00")
        #expect(diceSet(covered: false).stateText == "3 5 2 6 1 = 17")
        #expect(diceSet(covered: false).valuesText == "3 5 2 6 1 = 17")
        #expect(diceSet(covered: false, values: [3, nil, 2]).stateText == "3 ? 2, not all at rest yet")
        #expect(diceSet(covered: false, values: [nil, nil]).stateText == "cup off, dice still rolling")
        #expect(diceSet(covered: true, action: .shake).stateText == "shaking the cup…")
        var floor = diceSet(covered: true, values: [1])
        floor.base = DicePose(x: 1, y: 0, z: 1)
        #expect(floor.statusText([]) == "Dice 1: covered · 1 die on the floor at x 1.00, z 1.00")
    }

    @Test func diceRefusals() {
        let covered = diceSet(covered: true), open = diceSet(covered: false)
        #expect(covered.refusal(.shake) == nil && covered.refusal(.lift) == nil && covered.refusal(.cover) == "already covered")
        #expect(open.refusal(.shake) == "the cup is off: Cover first" && open.refusal(.lift) == "the cup is already off" && open.refusal(.cover) == nil)
        #expect(diceSet(covered: true, action: .shake).refusal(.lift) == "busy: shaking the cup…")
        var held = covered; held.held = "right"
        #expect(held.refusal(.shake) == "held by the right hand")
        let four = (0..<4).map { _ in covered }
        #expect(PropsMenu.diceRefusal(state(dice: four)) == "4 dice sets is the most")
    }

    @Test func diceDisplayScaleAndPick() {
        // At 150 points per metre the 6.2 cm tray is 9.3 pt in radius: drawn about 4.7 times larger.
        #expect(abs(DiceSpec.displayScale(pointsPerMetre: 150) - 44 / 9.3) < 1e-9)
        #expect(DiceSpec.displayScale(pointsPerMetre: 2000) == 1)
        let s = diceSet(covered: true)
        let band = 1.9...2.1
        // Top: a click 0.2 m from the centre only hits the magnified drawing.
        #expect(DiceSpec.pick([s], .top, at: PlanePoint(2.2, 2.0), band: band, scale: 1) == nil)
        #expect(DiceSpec.pick([s], .top, at: PlanePoint(2.2, 2.0), band: band, scale: 4.7)?.id == "dice-1")
        // Front: the cup's top (rim + 8.8 cm) is part of it.
        #expect(DiceSpec.pick([s], .front, at: PlanePoint(2.0, 0.75 + 0.012 + 0.08), band: band, scale: 1)?.id == "dice-1")
        let r = s.displayRect(.front, scale: 1)
        #expect(abs(r.minA - (2 - DiceSpec.trayRadius)) < 1e-6 && abs(r.minB - 0.75) < 1e-6)
    }

    @Test func dieFacesAndPips() {
        let up = DicePose(x: 0, y: 0, z: 0)
        #expect(DiceGeometry.faceToward(up, view: Vec3(0, -1, 0)).value == 1)
        #expect(DiceGeometry.faceToward(up, view: Vec3(0, 0, 1)).value == 2)
        let five = DiceGeometry.pips(up, face: DiceSpec.faces[4])
        #expect(five.count == 5 && five.allSatisfy { !$0.red && abs($0.center.z - DiceSpec.dieSize / 2) < 1e-12 })
        #expect(DiceGeometry.pips(up, face: DiceSpec.faces[0]).first?.red == true)
        #expect(DiceGeometry.dieCorners(up).count == 8)
    }
}
