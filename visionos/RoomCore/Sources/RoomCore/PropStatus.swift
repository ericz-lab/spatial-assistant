// Short English status lines about the balls, balloons and dice for the headset's control panel.

import Foundation

public enum PropStatus {
    /// "2 balls (soccer, tennis), 1 balloon; Ball 1 in your right hand", or a hint when there are none.
    public static func propsLine(_ s: RoomState) -> String {
        let balls = s.props.filter { $0.kind == .ball }
        let balloons = s.props.filter { $0.kind == .balloon }
        guard !balls.isEmpty || !balloons.isEmpty else {
            return "No balls or balloons. Ask the AI or use the Mac app to put some in the room."
        }
        var parts: [String] = []
        if !balls.isEmpty {
            let kinds = balls.compactMap { $0.variant?.rawValue }
            parts.append("\(balls.count) ball\(balls.count == 1 ? "" : "s") (\(kinds.joined(separator: ", ")))")
        }
        if !balloons.isEmpty {
            let kinds = balloons.map { "\($0.color?.rawValue ?? "red")\($0.shape == .heart ? " heart" : "")" }
            parts.append("\(balloons.count) balloon\(balloons.count == 1 ? "" : "s") (\(kinds.joined(separator: ", ")))")
        }
        var line = parts.joined(separator: ", ")
        let held = s.props.filter { $0.held != nil }.map { "\($0.name) in your \($0.held!) hand" }
        if !held.isEmpty { line += "; " + held.joined(separator: ", ") }
        return line + "."
    }

    /// One line per dice set: "Dice 1: covered, 5 dice", "Dice 1: 3 + 5 + 1 = 9", "Dice 1: rolling…".
    public static func diceLines(_ s: RoomState) -> [String] {
        s.dice.map { d in
            var t: String
            if d.covered {
                t = "\(d.name): covered, \(d.dice.count) dice"
                if d.held != nil { t += ", in your \(d.held!) hand — shake it" }
            } else if let total = d.total {
                let values = d.dice.compactMap(\.value).map(String.init)
                t = values.count > 1 ? "\(d.name): \(values.joined(separator: " + ")) = \(total)" : "\(d.name): \(total)"
            } else {
                t = "\(d.name): open, rolling…"
            }
            if d.shaking { t += " (rattling)" } else if let a = d.action { t += " (\(a.rawValue))" }
            return t
        }
    }

    public static let hint = "Pinch a ball or balloon to pick it up (or close your hand round a big ball), move and let go to throw it; push it with your hand or walk into it to kick. Dice: pinch the knob to lift the cup and see them, pinch the cup's side to pick up the whole closed set and shake it, set it down and lift the cup."
}
