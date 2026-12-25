import Foundation
import Testing
@testable import RoomCore

@Suite struct PropStatusTests {
    @Test func lines() {
        var s = RoomState()
        #expect(PropStatus.propsLine(s).hasPrefix("No balls"))
        s.props = [Prop(id: "a", name: "Ball 1", ball: .soccer, at: Vec3(1, 1, 1), held: "right"),
                   Prop(id: "b", name: "Ball 2", ball: .tennis, at: Vec3(1, 1, 1)),
                   Prop(id: "c", name: "Balloon 1", balloon: .gold, shape: .heart, at: Vec3(1, 2, 1))]
        #expect(PropStatus.propsLine(s) == "2 balls (soccer, tennis), 1 balloon (gold heart); Ball 1 in your right hand.")
        let base = DicePose(x: 1, y: 0.75, z: 1)
        s.dice = [DiceSet(id: "dice-1", name: "Dice 1", base: base, dice: [Die(id: "d1"), Die(id: "d2")], covered: true, shaking: true),
                  DiceSet(id: "dice-2", name: "Dice 2", base: base, dice: [Die(id: "e1", value: 3), Die(id: "e2", value: 5)], covered: false, total: 8),
                  DiceSet(id: "dice-3", name: "Dice 3", base: base, dice: [Die(id: "f1")], covered: false)]
        #expect(PropStatus.diceLines(s) == ["Dice 1: covered, 2 dice (rattling)", "Dice 2: 3 + 5 = 8", "Dice 3: open, rolling…"])
    }
}
