// Swift mirror of shared/props.ts: balls, balloons and dice sets with their cups (骰盅). The state the server
// sends (`RoomState.props`, `RoomState.dice`), the real sizes the clients model them with, the die-face rule
// and the prop / dice messages. See docs/protocol.md, "props" and "dice". The server simulates everything;
// clients only draw the snapshots and send intent.

import Foundation

// MARK: - Balls

public enum BallVariant: String, Codable, Sendable, CaseIterable { case soccer, basketball, beach, tennis, bouncy }

/// One kind of ball (shared/props.ts BALLS): radius and mass of the real thing and the server's tuning.
public struct BallSpec: Hashable, Sendable {
    public var radius: Double
    public var mass: Double
    public var restitution: Double
    public var friction: Double
    /// Rolling resistance coefficient (a rolling ball loses `rolling × g` of speed per second).
    public var rolling: Double
    /// Drag coefficient Cd.
    public var drag: Double
}

public enum Props {
    public static let maxProps = 60
    public static let balls: [BallVariant: BallSpec] = [
        .soccer: BallSpec(radius: 0.11, mass: 0.43, restitution: 0.79, friction: 0.6, rolling: 0.03, drag: 0.3),
        .basketball: BallSpec(radius: 0.119, mass: 0.62, restitution: 0.87, friction: 0.7, rolling: 0.02, drag: 0.47),
        .beach: BallSpec(radius: 0.2, mass: 0.12, restitution: 0.7, friction: 0.5, rolling: 0.06, drag: 0.47),
        .tennis: BallSpec(radius: 0.0335, mass: 0.058, restitution: 0.76, friction: 0.7, rolling: 0.04, drag: 0.55),
        .bouncy: BallSpec(radius: 0.0225, mass: 0.05, restitution: 0.93, friction: 0.9, rolling: 0.015, drag: 0.47),
    ]
    public static func ball(_ v: BallVariant) -> BallSpec { balls[v]! }

    /// Every balloon is physically a sphere of this radius (a heart is drawn `heartSize` around the same centre).
    public static let balloonRadius = 0.14
    public static let balloonHeart = (width: 0.3, height: 0.28, thickness: 0.15)
    /// The knot at the bottom (local −y) of the balloon.
    public static let balloonKnot = 0.012
    /// Length of the string drawn hanging from the knot (not simulated).
    public static func stringLength(_ gas: BalloonGas) -> Double { gas == .helium ? 1.2 : 0.3 }

    public static func radius(_ p: Prop) -> Double {
        if p.kind == .balloon { return balloonRadius }
        return p.variant.map { ball($0).radius } ?? p.radius
    }
}

// MARK: - Balloons

public enum BalloonColor: String, Codable, Sendable, CaseIterable {
    case red, pink, orange, yellow, green, blue, purple, gold
    /// Same colours as shared/props.ts BALLOON_HEX.
    public var hex: String {
        switch self {
        case .red: "#e03131"
        case .pink: "#f06595"
        case .orange: "#f76707"
        case .yellow: "#fcc419"
        case .green: "#37b24d"
        case .blue: "#1c7ed6"
        case .purple: "#7048e8"
        case .gold: "#d4a72c"
        }
    }
}
public enum BalloonShape: String, Codable, Sendable, CaseIterable { case round, heart }
public enum BalloonGas: String, Codable, Sendable, CaseIterable { case helium, air }

// MARK: - Prop state

public enum PropKind: String, Codable, Sendable, CaseIterable { case ball, balloon }

/// One of `state.props`: a ball or a balloon. `x,y,z` is its centre, `q` its rotation (room frame, like a
/// cube's), `held` the hand holding it ("left" / "right") or nil.
public struct Prop: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var kind: PropKind
    public var x: Double
    public var y: Double
    public var z: Double
    public var q: Quat
    public var radius: Double
    public var held: String?
    /// Balls only.
    public var variant: BallVariant?
    /// Balloons only.
    public var color: BalloonColor?
    public var shape: BalloonShape?
    public var gas: BalloonGas?

    public var position: Vec3 { Vec3(x, y, z) }

    public init(id: String, name: String = "Ball 1", ball variant: BallVariant, at p: Vec3, q: Quat = .identity, held: String? = nil) {
        self.id = id; self.name = name; kind = .ball; x = p.x; y = p.y; z = p.z; self.q = q
        radius = Props.ball(variant).radius; self.held = held; self.variant = variant
    }
    public init(id: String, name: String = "Balloon 1", balloon color: BalloonColor, shape: BalloonShape = .round, gas: BalloonGas = .helium,
                at p: Vec3, q: Quat = .identity, held: String? = nil) {
        self.id = id; self.name = name; kind = .balloon; x = p.x; y = p.y; z = p.z; self.q = q
        radius = Props.balloonRadius; self.held = held; self.color = color; self.shape = shape; self.gas = gas
    }

    enum CodingKeys: String, CodingKey { case id, name, kind, x, y, z, q, radius, held, variant, color, shape, gas }
    /// Fails (and is dropped from the array) for an unknown kind, ball variant or balloon colour.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? id
        kind = try c.decode(PropKind.self, forKey: .kind)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        z = try c.decode(Double.self, forKey: .z)
        q = ((try? c.decodeIfPresent(Quat.self, forKey: .q)) ?? nil) ?? .identity
        let h = (try? c.decodeIfPresent(String.self, forKey: .held)) ?? nil
        held = h == "left" || h == "right" ? h : nil
        if kind == .ball {
            variant = try c.decode(BallVariant.self, forKey: .variant)
            radius = Props.ball(variant!).radius
        } else {
            color = try c.decode(BalloonColor.self, forKey: .color)
            shape = ((try? c.decodeIfPresent(BalloonShape.self, forKey: .shape)) ?? nil) ?? .round
            gas = ((try? c.decodeIfPresent(BalloonGas.self, forKey: .gas)) ?? nil) ?? .helium
            radius = Props.balloonRadius
        }
    }
}

// MARK: - Dice

/// Real sizes of a die, the tray and the cup (shared/props.ts DIE, DICE_TRAY, DICE_CUP), metres and kilograms.
public enum DiceSpec {
    public static let dieSize = 0.016
    /// Rounding radius of the die's edges and corners.
    public static let dieEdgeRadius = 0.0018
    public static let dieMass = 0.0045
    public static let pipRadius = 0.0016
    /// The single pip of the 1 is bigger.
    public static let pipRadiusOne = 0.0032
    /// Pips sit at −pipOffset, 0, +pipOffset from the face centre along the face's u and v.
    public static let pipOffset = 0.0045
    public static let pipDepth = 0.0008
    public static let dieColor = "#f7f3e8"
    public static let pipColor = "#1b1b1b"
    /// Chinese dice: the 1 and the 4 have red pips.
    public static let redPipColor = "#c92a2a"

    public static let trayRadius = 0.062
    public static let trayThickness = 0.012
    public static let trayColor = "#5c1a1b"
    public static let trayFeltColor = "#1f5d3a"

    public static let cupRimOuterRadius = 0.046
    public static let cupRimInnerRadius = 0.042
    public static let cupTopOuterRadius = 0.04
    public static let cupTopInnerRadius = 0.036
    /// Rim to the outside of the top.
    public static let cupHeight = 0.088
    public static let cupTopThickness = 0.005
    public static let knobRadius = 0.01
    /// Knob centre above the rim.
    public static let knobCenter = 0.092
    public static let cupColor = "#7a1f1f"
    public static let knobColor = "#d4a72c"

    public static let minDice = 1
    public static let maxDice = 6
    public static let defaultDice = 5
    public static let maxSets = 4

    /// Inner radius of the cup at a height above its rim.
    public static func cupInnerRadius(_ h: Double) -> Double {
        let top = cupHeight - cupTopThickness
        let t = min(1, max(0, h / top))
        return cupRimInnerRadius + (cupTopInnerRadius - cupRimInnerRadius) * t
    }

    /// One face: its value, outward normal and the face's own axes for pips (u right, v up seen from outside),
    /// in the die's local frame (room conventions). Right-handed die: +y 1, −z 2, +x 3, −x 4, +z 5, −y 6.
    public struct Face: Sendable {
        public var value: Int
        public var normal: Vec3
        public var u: Vec3
        public var v: Vec3
    }
    public static let faces: [Face] = [
        Face(value: 1, normal: Vec3(0, 1, 0), u: Vec3(1, 0, 0), v: Vec3(0, 0, 1)),
        Face(value: 2, normal: Vec3(0, 0, -1), u: Vec3(1, 0, 0), v: Vec3(0, 1, 0)),
        Face(value: 3, normal: Vec3(1, 0, 0), u: Vec3(0, 0, 1), v: Vec3(0, 1, 0)),
        Face(value: 4, normal: Vec3(-1, 0, 0), u: Vec3(0, 0, -1), v: Vec3(0, 1, 0)),
        Face(value: 5, normal: Vec3(0, 0, 1), u: Vec3(-1, 0, 0), v: Vec3(0, 1, 0)),
        Face(value: 6, normal: Vec3(0, -1, 0), u: Vec3(1, 0, 0), v: Vec3(0, 0, -1)),
    ]
    /// Pip centres of each value in units of `pipOffset` along the face's u and v.
    public static let pips: [Int: [(Double, Double)]] = [
        1: [(0, 0)],
        2: [(-1, 1), (1, -1)],
        3: [(-1, 1), (0, 0), (1, -1)],
        4: [(-1, 1), (1, 1), (-1, -1), (1, -1)],
        5: [(-1, 1), (1, 1), (0, 0), (-1, -1), (1, -1)],
        6: [(-1, 1), (-1, 0), (-1, -1), (1, 1), (1, 0), (1, -1)],
    ]
    /// A face counts as up within about 15° of straight up.
    public static let flatCos = 0.966

    /// The value on top of a die with rotation q, or nil when it is cocked.
    public static func value(_ q: Quat, flatCos: Double = DiceSpec.flatCos) -> Int? {
        var best = -2.0, value = 0
        for f in faces {
            let up = rotate(q, f.normal).y
            if up > best { best = up; value = f.value }
        }
        return best >= flatCos ? value : nil
    }

    /// Where the dice lie on the tray (x, z from its centre) for n dice; same as shared/props.ts diceSlots.
    public static func slots(_ n: Int) -> [(x: Double, z: Double)] {
        let k = min(maxDice, max(minDice, n))
        if k == 1 { return [(0, 0)] }
        if k == 2 { return [(-0.012, 0), (0.012, 0)] }
        func ring(_ count: Int, _ r: Double, _ a0: Double) -> [(x: Double, z: Double)] {
            (0..<count).map { i in
                let a = a0 + 2 * Double.pi * Double(i) / Double(count)
                return (r * cos(a), r * sin(a))
            }
        }
        if k == 3 { return ring(3, 0.0145, .pi / 2) }
        if k == 4 { return ring(4, 0.0163, .pi / 4) }
        return [(0, 0)] + ring(k - 1, k == 5 ? 0.0245 : 0.025, .pi / 4)
    }

    /// Rotate v by the unit quaternion q (room frame).
    public static func rotate(_ q: Quat, _ v: Vec3) -> Vec3 {
        let tx = 2 * (q.y * v.z - q.z * v.y)
        let ty = 2 * (q.z * v.x - q.x * v.z)
        let tz = 2 * (q.x * v.y - q.y * v.x)
        return Vec3(v.x + q.w * tx + (q.y * tz - q.z * ty),
                    v.y + q.w * ty + (q.z * tx - q.x * tz),
                    v.z + q.w * tz + (q.x * ty - q.y * tx))
    }
}

/// A pose in the room frame.
public struct DicePose: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    public var q: Quat
    public init(x: Double, y: Double, z: Double, q: Quat = .identity) { self.x = x; self.y = y; self.z = z; self.q = q }
    public var position: Vec3 { Vec3(x, y, z) }

    enum CodingKeys: String, CodingKey { case x, y, z, q }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        z = try c.decode(Double.self, forKey: .z)
        q = ((try? c.decodeIfPresent(Quat.self, forKey: .q)) ?? nil) ?? .identity
    }
}

/// One die ("<set>.d1" …). While its set is covered only `id` is sent: nothing tells how the dice lie.
public struct Die: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var pose: DicePose?
    /// The face up, only while the set is open, the cup off and this die at rest lying flat.
    public var value: Int?
    public var held: String?
    public init(id: String, pose: DicePose? = nil, value: Int? = nil, held: String? = nil) {
        self.id = id; self.pose = pose; self.value = value; self.held = held
    }
    enum CodingKeys: String, CodingKey { case id, x, y, z, q, value, held }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        if let x = (try? c.decodeIfPresent(Double.self, forKey: .x)) ?? nil,
           let y = (try? c.decodeIfPresent(Double.self, forKey: .y)) ?? nil,
           let z = (try? c.decodeIfPresent(Double.self, forKey: .z)) ?? nil {
            pose = DicePose(x: x, y: y, z: z, q: ((try? c.decodeIfPresent(Quat.self, forKey: .q)) ?? nil) ?? .identity)
        }
        let v = (try? c.decodeIfPresent(Int.self, forKey: .value)) ?? nil
        value = v.flatMap { (1...6).contains($0) ? $0 : nil }
        let h = (try? c.decodeIfPresent(String.self, forKey: .held)) ?? nil
        held = h == "left" || h == "right" ? h : nil
    }
}

/// The cup ("<set>.cup"): `pose` is the centre of its rim, its axis the local +y (open end down when upright).
public struct DiceCup: Decodable, Hashable, Sendable {
    public var id: String
    public var pose: DicePose
    public var held: String?
    public init(id: String, pose: DicePose, held: String? = nil) { self.id = id; self.pose = pose; self.held = held }
    enum CodingKeys: String, CodingKey { case id, held }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        pose = try DicePose(from: decoder)
        let h = (try? c.decodeIfPresent(String.self, forKey: .held)) ?? nil
        held = h == "left" || h == "right" ? h : nil
    }
}

/// `dice.action`: what the server is doing with the set. Unknown values decode as `.busy`.
public enum DiceAction: String, Codable, Sendable, CaseIterable {
    case shake, lift, cover, drop, seat, busy
    public init(from decoder: Decoder) throws {
        self = DiceAction(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .busy
    }
}

/// One of `state.dice`: a tray (`base`, centre of its bottom), a cup and 1–6 dice.
public struct DiceSet: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var base: DicePose
    public var cup: DiceCup
    public var dice: [Die]
    /// The cup sits over the dice on the tray.
    public var covered: Bool
    /// The dice rattle (for sound).
    public var shaking: Bool
    public var action: DiceAction?
    /// The hand holding the whole closed set.
    public var held: String?
    /// Sum of the values, only when every die shows one.
    public var total: Int?

    public init(id: String, name: String = "Dice 1", base: DicePose, cup: DiceCup? = nil, dice: [Die] = [], covered: Bool = true,
                shaking: Bool = false, action: DiceAction? = nil, held: String? = nil, total: Int? = nil) {
        self.id = id; self.name = name; self.base = base
        self.cup = cup ?? DiceCup(id: "\(id).cup", pose: DicePose(x: base.x, y: base.y + DiceSpec.trayThickness, z: base.z, q: base.q))
        self.dice = dice; self.covered = covered; self.shaking = shaking; self.action = action; self.held = held; self.total = total
    }

    enum CodingKeys: String, CodingKey { case id, name, base, cup, dice, covered, shaking, action, held, total }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? id
        base = try c.decode(DicePose.self, forKey: .base)
        cup = try c.decode(DiceCup.self, forKey: .cup)
        dice = (try? c.decode(LossyArray<Die>.self, forKey: .dice))?.items ?? []
        covered = ((try? c.decodeIfPresent(Bool.self, forKey: .covered)) ?? nil) ?? true
        shaking = ((try? c.decodeIfPresent(Bool.self, forKey: .shaking)) ?? nil) ?? false
        action = (try? c.decodeIfPresent(DiceAction.self, forKey: .action)) ?? nil
        let h = (try? c.decodeIfPresent(String.self, forKey: .held)) ?? nil
        held = h == "left" || h == "right" ? h : nil
        total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? nil
    }

    /// Whether a grab may start now: nothing scripted is running.
    public var isIdle: Bool { action == nil }

    /// Which id to send in `prop.grab` for a pinch at p: while covered the cup when the pinch is on its top half
    /// (near the knob), else the whole set; while open the nearest of the cup and the dice. Same as shared/props.ts diceGrabId.
    public func grabID(at p: Vec3) -> String {
        if covered { return p.y - cup.pose.y > DiceSpec.cupHeight * 0.55 ? cup.id : id }
        var best = cup.id
        var bestD = DiceSet.distanceToCup(cup.pose, p)
        for d in dice {
            guard let dp = d.pose else { continue }
            let dd = hypot(hypot(p.x - dp.x, p.y - dp.y), p.z - dp.z) - DiceSpec.dieSize / 2
            if dd < bestD { bestD = dd; best = d.id }
        }
        return best
    }

    /// Distance from p to the cup's outside (a capsule rim → knob).
    public static func distanceToCup(_ cup: DicePose, _ p: Vec3) -> Double {
        let axis = DiceSpec.rotate(cup.q, Vec3(0, 1, 0))
        return distanceToSegment(p, cup.position, axis, DiceSpec.knobCenter) - DiceSpec.cupRimOuterRadius
    }

    static func distanceToSegment(_ p: Vec3, _ a: Vec3, _ axis: Vec3, _ len: Double) -> Double {
        let d = Vec3(p.x - a.x, p.y - a.y, p.z - a.z)
        let t = min(len, max(0, d.x * axis.x + d.y * axis.y + d.z * axis.z))
        let e = Vec3(d.x - axis.x * t, d.y - axis.y * t, d.z - axis.z * t)
        return (e.x * e.x + e.y * e.y + e.z * e.z).squareRoot()
    }
}

// MARK: - Messages

/// The prop and dice messages (shared/props.ts PropMessage). Sent as `ClientMessage.prop(_)`.
public enum PropMessage: Sendable, Equatable {
    /// A ball at x,y,z (nil variant: soccer); the server keeps it inside the room and out of tables, then it falls.
    case addBall(at: Vec3, variant: BallVariant? = nil)
    /// A balloon (nil: red, round, helium).
    case addBalloon(at: Vec3, color: BalloonColor? = nil, shape: BalloonShape? = nil, gas: BalloonGas? = nil)
    case remove(id: String)
    case clear
    /// Throw it gently to the headset user (refused without a head pose).
    case toss(id: String)
    /// Headset only: start holding a prop, a covered set (`<set>`), its cup (`<set>.cup`) or one die.
    case grab(id: String, hand: String)
    /// Headset only: let go of whatever that hand holds.
    case release(hand: String)
    /// A covered dice set on the table / seat top under (x, z), or on the floor.
    case dicePlace(at: Vec3, count: Int? = nil)
    case diceShake(set: String)
    case diceLift(set: String)
    case diceCover(set: String)
    case diceRemove(set: String)

    public var type: String {
        switch self {
        case .addBall, .addBalloon: "prop.add"
        case .remove: "prop.remove"
        case .clear: "props.clear"
        case .toss: "prop.toss"
        case .grab: "prop.grab"
        case .release: "prop.release"
        case .dicePlace: "dice.place"
        case .diceShake: "dice.shake"
        case .diceLift: "dice.lift"
        case .diceCover: "dice.cover"
        case .diceRemove: "dice.remove"
        }
    }

    public func json() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data: Data?
        switch self {
        case .addBall(let p, let variant):
            struct M: Encodable { let type = "prop.add"; let kind = "ball"; let x, y, z: Double; let variant: BallVariant? }
            data = try? enc.encode(M(x: p.x, y: p.y, z: p.z, variant: variant))
        case .addBalloon(let p, let color, let shape, let gas):
            struct M: Encodable { let type = "prop.add"; let kind = "balloon"; let x, y, z: Double; let color: BalloonColor?; let shape: BalloonShape?; let gas: BalloonGas? }
            data = try? enc.encode(M(x: p.x, y: p.y, z: p.z, color: color, shape: shape, gas: gas))
        case .remove(let id), .toss(let id):
            struct M: Encodable { let type: String; let id: String }
            data = try? enc.encode(M(type: type, id: id))
        case .clear:
            struct M: Encodable { let type = "props.clear" }
            data = try? enc.encode(M())
        case .grab(let id, let hand):
            struct M: Encodable { let type = "prop.grab"; let id: String; let hand: String }
            data = try? enc.encode(M(id: id, hand: hand))
        case .release(let hand):
            struct M: Encodable { let type = "prop.release"; let hand: String }
            data = try? enc.encode(M(hand: hand))
        case .dicePlace(let p, let count):
            struct M: Encodable { let type = "dice.place"; let x, y, z: Double; let count: Int? }
            data = try? enc.encode(M(x: p.x, y: p.y, z: p.z, count: count))
        case .diceShake(let set), .diceLift(let set), .diceCover(let set), .diceRemove(let set):
            struct M: Encodable { let type: String; let set: String }
            data = try? enc.encode(M(type: type, set: set))
        }
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

public extension RoomState {
    func prop(id: String) -> Prop? { props.first { $0.id == id } }
    func diceSet(id: String) -> DiceSet? { dice.first { $0.id == id } }
}
