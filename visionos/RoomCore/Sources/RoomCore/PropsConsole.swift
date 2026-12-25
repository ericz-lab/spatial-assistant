// The Mac console's balls, balloons and dice sets: menu titles, which thing a grid click means, where to draw a
// dice set (magnified when it would be too small to read), the dice geometry the painter projects, and the
// text the AI reads per thing. Pure functions of the state; tested in PropsConsoleTests.

import Foundation

// MARK: - Titles

public extension BallVariant {
    /// "Soccer Ball", "Basketball", … for menus and status text.
    var title: String {
        switch self {
        case .soccer: "Soccer Ball"
        case .basketball: "Basketball"
        case .beach: "Beach Ball"
        case .tennis: "Tennis Ball"
        case .bouncy: "Bouncy Ball"
        }
    }
}

public extension BalloonColor {
    /// "Red", "Gold", …
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public enum PropsMenu {
    /// The "Add Balloon" submenu's groups, each with one item per colour.
    public static let balloonGroups: [(title: String, shape: BalloonShape, gas: BalloonGas)] = [
        ("Round, Helium (floats up)", .round, .helium),
        ("Heart, Helium (floats up)", .heart, .helium),
        ("Round, Air (sinks to the floor)", .round, .air),
        ("Heart, Air (sinks to the floor)", .heart, .air),
    ]

    /// Why "Add Ball" / "Add Balloon" would be refused (shared/props.ts MAX_PROPS), as menu text, or nil.
    public static func addRefusal(_ s: RoomState) -> String? {
        s.props.count >= Props.maxProps ? "\(Props.maxProps) balls and balloons is the most" : nil
    }

    /// Why "Place Dice Cup" would be refused (MAX_DICE_SETS), or nil.
    public static func diceRefusal(_ s: RoomState) -> String? {
        s.dice.count >= DiceSpec.maxSets ? "\(DiceSpec.maxSets) dice sets is the most" : nil
    }

    /// "1 Die", "2 Dice", … "5 Dice (usual)".
    public static func diceCountTitle(_ n: Int) -> String {
        (n == 1 ? "1 Die" : "\(n) Dice") + (n == DiceSpec.defaultDice ? " (usual)" : "")
    }

    /// "the right hand" for a `held` value.
    public static func handText(_ held: String) -> String { "the \(held) hand" }
}

// MARK: - Props

public extension Prop {
    /// "Soccer Ball" / "red heart balloon (helium)".
    var kindTitle: String {
        if kind == .ball { return (variant ?? .soccer).title }
        let shapeWord = shape == .heart ? "heart balloon" : "balloon"
        return "\(color?.rawValue ?? "red") \(shapeWord) (\((gas ?? .helium).rawValue))"
    }

    /// Where it is, in words: "held by the right hand", "on the floor", "on Table 1", "at the ceiling", "in the air".
    func whereText(_ s: RoomState) -> String {
        if let h = held { return "held by \(PropsMenu.handText(h))" }
        let r = radius
        if y - r < 0.02 { return "on the floor" }
        if let lm = RoomMath.surfaceAt(s.landmarks, x: x, z: z), abs(y - r - RoomMath.surfaceTop(lm)) < 0.02 {
            return "on \(lm.name)"
        }
        if y + r > s.room.height - 0.03 { return "at the ceiling" }
        return "in the air"
    }

    /// One line for the console: "Ball 1: Soccer Ball, on the floor at x 1.20, z 2.00 (Layer 16)".
    func statusText(_ s: RoomState) -> String {
        let layer = RoomMath.zToLayer(z, s.room, s.layerCount)
        return "\(name): \(kindTitle), \(whereText(s)) at " + String(format: "x %.2f, z %.2f", x, z) + " (Layer \(layer))"
    }

    /// Why "Toss to Me" cannot be used now (the server's no_headset / prop_held), or nil.
    func tossRefusal(_ s: RoomState) -> String? {
        if let h = held { return "held by \(PropsMenu.handText(h))" }
        guard let hs = s.headset, hs.connected else { return "needs a connected headset" }
        return hs.head == nil ? "headset waiting for its pose" : nil
    }

    /// Front view: whether it reaches into this depth band (otherwise it is drawn faint).
    func touchesLayer(_ band: ClosedRange<Double>) -> Bool {
        z + radius >= band.lowerBound && z - radius < band.upperBound
    }
}

public extension Props {
    /// The ball or balloon a click at plane point `p` means: of those whose disc (radius at least `minRadius`, plus
    /// `slack`; balloons a little taller) holds the point, Front: the ones in the current layer (`band`) first, then
    /// the nearest relative to its size.
    static func pick(_ props: [Prop], _ mode: GridMode, at p: PlanePoint, band: ClosedRange<Double>,
                     minRadius: Double = 0, slack: Double = 0) -> Prop? {
        var best: (Prop, Int, Double)?
        for o in props {
            let c = mode.plane(o.position)
            let r = max(o.radius, minRadius) * (o.kind == .balloon && mode == .front ? 1.15 : 1) + slack
            let d = hypot(p.a - c.a, p.b - c.b)
            guard d <= r else { continue }
            let rank = mode == .front && !o.touchesLayer(band) ? 1 : 0
            let rel = d / r
            if best == nil || (rank, rel) < (best!.1, best!.2) { best = (o, rank, rel) }
        }
        return best?.0
    }

    /// The angle (radians, screen convention: x right, y down) a ball's own x axis shows at in this view, so the
    /// drawn pattern turns as the ball rolls.
    static func screenAngle(_ q: Quat, _ mode: GridMode) -> Double {
        let ax = DiceSpec.rotate(q, Vec3(1, 0, 0))
        switch mode {
        case .front: return atan2(-ax.y, ax.x)
        case .top: return atan2(-ax.z, ax.x)
        }
    }
}

// MARK: - Dice

/// What the console asks of a dice set.
public enum DiceCommand: String, Sendable, CaseIterable { case shake, lift, cover }

public extension DiceSet {
    /// The dice values in order, nil for a die that shows none (covered, rolling, cocked or held).
    var values: [Int?] { dice.map(\.value) }

    /// "3 5 2 6 1 = 17" when every die shows a value, nil otherwise.
    var valuesText: String? {
        guard let total, !dice.isEmpty, dice.allSatisfy({ $0.value != nil }) else { return nil }
        return dice.compactMap(\.value).map(String.init).joined(separator: " ") + " = \(total)"
    }

    /// The set's state in words: "covered", "shaking the cup…", "3 5 2 6 1 = 17", "cup off, dice still rolling", …
    var stateText: String {
        if let h = held { return "held by \(PropsMenu.handText(h)), covered" }
        switch action {
        case .shake: return "shaking the cup…"
        case .lift: return "lifting the cup…"
        case .cover: return "gathering the dice and covering them…"
        case .drop, .seat: return "settling…"
        case .busy: return "busy…"
        case nil: break
        }
        if covered { return "covered" }
        let cupHeld = cup.held.map { " (cup held by \(PropsMenu.handText($0)))" } ?? ""
        if let v = valuesText { return v + cupHeld }
        let known = values.compactMap { $0 }
        if known.isEmpty { return "cup off, dice still rolling" + cupHeld }
        let shown = values.map { $0.map(String.init) ?? "?" }.joined(separator: " ")
        return "\(shown), not all at rest yet" + cupHeld
    }

    /// "on Table 1" / "on the floor" / "at 0.75 m".
    func supportText(_ landmarks: [Landmark]) -> String {
        if base.y < 1e-3 { return "on the floor" }
        if let s = RoomMath.surfaceAt(landmarks, x: base.x, z: base.z), abs(RoomMath.surfaceTop(s) - base.y) < 0.01 {
            return "on \(s.name)"
        }
        return String(format: "at %.2f m", base.y)
    }

    /// One line for the console: "Dice 1: covered · 5 dice on Table 1 at x 2.00, z 2.00".
    func statusText(_ landmarks: [Landmark]) -> String {
        let n = dice.count
        return "\(name): \(stateText) · \(n) \(n == 1 ? "die" : "dice") \(supportText(landmarks)) at "
            + String(format: "x %.2f, z %.2f", base.x, base.z)
    }

    /// Why that command cannot be used now (the server would refuse it or do nothing), as menu text, or nil.
    func refusal(_ c: DiceCommand) -> String? {
        if let h = held { return "held by \(PropsMenu.handText(h))" }
        if action != nil { return "busy: \(stateText)" }
        switch c {
        case .shake: return covered ? nil : "the cup is off: Cover first"
        case .lift: return covered ? nil : "the cup is already off"
        case .cover:
            if covered { return "already covered" }
            return cup.held.map { "the cup is held by \(PropsMenu.handText($0))" }
        }
    }

    /// Front view: whether the tray reaches into this depth band (otherwise it is drawn faint).
    func touchesLayer(_ band: ClosedRange<Double>) -> Bool {
        base.z + DiceSpec.trayRadius >= band.lowerBound && base.z - DiceSpec.trayRadius < band.upperBound
    }

    /// A room point moved away from the tray's centre `scale` times (the console's magnified drawing).
    func magnified(_ p: Vec3, _ scale: Double) -> Vec3 {
        Vec3(base.x + (p.x - base.x) * scale, base.y + (p.y - base.y) * scale, base.z + (p.z - base.z) * scale)
    }

    /// The tray's outline: its bottom and top circles (16 points each), room frame.
    var trayPoints: [Vec3] {
        DiceGeometry.circle(DicePose(x: base.x, y: base.y, z: base.z, q: base.q), radius: DiceSpec.trayRadius, heights: [0, DiceSpec.trayThickness])
    }

    /// The tray's felt top (a circle at its top surface).
    var feltPoints: [Vec3] {
        DiceGeometry.circle(DicePose(x: base.x, y: base.y, z: base.z, q: base.q), radius: DiceSpec.trayRadius * 0.84,
                            heights: [DiceSpec.trayThickness])
    }

    /// The cup's outline: rim circle and top circle, room frame.
    var cupPoints: [Vec3] {
        DiceGeometry.circle(cup.pose, radius: DiceSpec.cupRimOuterRadius, heights: [0])
            + DiceGeometry.circle(cup.pose, radius: DiceSpec.cupTopOuterRadius, heights: [DiceSpec.cupHeight])
    }

    /// The knob's centre.
    var knobCenter: Vec3 { DiceGeometry.local(cup.pose, Vec3(0, DiceSpec.knobCenter, 0)) }

    /// Everything that is drawn, magnified, in this view's plane.
    func displayRect(_ mode: GridMode, scale: Double) -> PlaneRect {
        let k = knobCenter, kr = DiceSpec.knobRadius
        var pts = trayPoints + cupPoints
        pts += [Vec3(k.x - kr, k.y, k.z), Vec3(k.x + kr, k.y, k.z), Vec3(k.x, k.y - kr, k.z), Vec3(k.x, k.y + kr, k.z),
                Vec3(k.x, k.y, k.z - kr), Vec3(k.x, k.y, k.z + kr)]
        for d in dice { if let p = d.pose { pts += DiceGeometry.dieCorners(p) } }
        let ps = pts.map { mode.plane(magnified($0, scale)) }
        return PlaneRect(minA: ps.map(\.a).min()!, minB: ps.map(\.b).min()!, maxA: ps.map(\.a).max()!, maxB: ps.map(\.b).max()!)
    }
}

public extension DiceSpec {
    /// How many times larger the console draws a dice set so the tray is at least `minTrayPoints` in radius on
    /// screen (1 when it already is). `pointsPerMetre` is the grid's scale.
    static func displayScale(pointsPerMetre k: Double, minTrayPoints: Double = 44) -> Double {
        max(1, minTrayPoints / max(trayRadius * k, 1e-9))
    }

    /// The dice set a click at plane point `p` means (its magnified drawing grown by `slack`): Front, sets in the
    /// current layer first; then the one whose tray centre is nearest.
    static func pick(_ sets: [DiceSet], _ mode: GridMode, at p: PlanePoint, band: ClosedRange<Double>, scale: Double, slack: Double = 0) -> DiceSet? {
        var best: (DiceSet, Int, Double)?
        for s in sets {
            let r = s.displayRect(mode, scale: scale).padded(slack)
            guard r.contains(p) else { continue }
            let rank = mode == .front && !s.touchesLayer(band) ? 1 : 0
            let c = mode.plane(s.base.position)
            let d = hypot(p.a - c.a, p.b - c.b)
            if best == nil || (rank, d) < (best!.1, best!.2) { best = (s, rank, d) }
        }
        return best?.0
    }
}

/// Room-frame points of the dice and the cup, for drawing them in any view.
public enum DiceGeometry {
    /// A point given in a pose's local frame, in the room frame.
    public static func local(_ pose: DicePose, _ v: Vec3) -> Vec3 {
        let r = DiceSpec.rotate(pose.q, v)
        return Vec3(pose.x + r.x, pose.y + r.y, pose.z + r.z)
    }

    /// Circles of `radius` about the pose's local y axis at those local heights, 16 points each.
    public static func circle(_ pose: DicePose, radius: Double, heights: [Double], count: Int = 16) -> [Vec3] {
        heights.flatMap { h in
            (0..<count).map { i in
                let a = 2 * Double.pi * Double(i) / Double(count)
                return local(pose, Vec3(radius * cos(a), h, radius * sin(a)))
            }
        }
    }

    /// A die's eight corners.
    public static func dieCorners(_ pose: DicePose) -> [Vec3] {
        let h = DiceSpec.dieSize / 2
        var out: [Vec3] = []
        for sx in [-h, h] { for sy in [-h, h] { for sz in [-h, h] { out.append(local(pose, Vec3(sx, sy, sz))) } } }
        return out
    }

    /// The face of a die turned most toward a viewer looking along `view` (Top: (0, −1, 0), Front: (0, 0, 1)).
    public static func faceToward(_ pose: DicePose, view: Vec3) -> DiceSpec.Face {
        var best = DiceSpec.faces[0], bestD = Double.infinity
        for f in DiceSpec.faces {
            let n = DiceSpec.rotate(pose.q, f.normal)
            let d = n.x * view.x + n.y * view.y + n.z * view.z
            if d < bestD { bestD = d; best = f }
        }
        return best
    }

    /// The pips on that face: room-frame centres and whether they are red (the 1 and the 4).
    public static func pips(_ pose: DicePose, face f: DiceSpec.Face) -> [(center: Vec3, red: Bool)] {
        let h = DiceSpec.dieSize / 2, o = DiceSpec.pipOffset
        return (DiceSpec.pips[f.value] ?? []).map { (a, b) in
            let v = Vec3(f.normal.x * h + (f.u.x * a + f.v.x * b) * o,
                         f.normal.y * h + (f.u.y * a + f.v.y * b) * o,
                         f.normal.z * h + (f.u.z * a + f.v.z * b) * o)
            return (local(pose, v), f.value == 1 || f.value == 4)
        }
    }
}
