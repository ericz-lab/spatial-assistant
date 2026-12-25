// Swift mirror of shared/protocol.ts (see docs/protocol.md).
// Decoding is lenient: unknown fields are ignored, optional/new fields
// (cube rotation `q`, `chess`, `tower`) may be missing, and array items that fail to
// decode are dropped instead of failing the whole snapshot.

import Foundation

public struct Vec3: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    public init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    public init(x: Double, y: Double, z: Double) { self.init(x, y, z) }
    public static let zero = Vec3(0, 0, 0)
}

public struct Quat: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    public var w: Double
    public init(x: Double, y: Double, z: Double, w: Double) { self.x = x; self.y = y; self.z = z; self.w = w }
    public static let identity = Quat(x: 0, y: 0, z: 0, w: 1)
}

public struct RoomSize: Codable, Hashable, Sendable {
    public var width: Double
    public var height: Double
    public var depth: Double
    public init(width: Double, height: Double, depth: Double) {
        self.width = width; self.height = height; self.depth = depth
    }
    public static let `default` = RoomSize(width: 4, height: 2.5, depth: 4)
}

public struct CubeObject: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var x: Double
    public var y: Double
    public var z: Double
    public var size: Double
    public var color: String
    /// Optional rotation in room coordinates; missing means identity.
    public var q: Quat?

    public var position: Vec3 { Vec3(x, y, z) }
    public var rotation: Quat { q ?? .identity }

    public init(id: String, x: Double, y: Double, z: Double, size: Double = 0.2, color: String = "#2f6fec", q: Quat? = nil) {
        self.id = id; self.kind = "cube"; self.x = x; self.y = y; self.z = z
        self.size = size; self.color = color; self.q = q
    }

    enum CodingKeys: String, CodingKey { case id, kind, x, y, z, size, color, q }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "cube"
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        z = try c.decode(Double.self, forKey: .z)
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? 0.2
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "#2f6fec"
        q = try? c.decodeIfPresent(Quat.self, forKey: .q)
    }
}

/// A named box. `x,y,z` is its centre; `w` its size along x, `h` along y, `d` along z.
/// `d == 0` is a flat rectangle at depth z (older servers omit `d`).
public struct Landmark: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var x: Double
    public var y: Double
    public var z: Double
    public var w: Double
    public var h: Double
    public var d: Double
    /// What the room scan saw it as (`table`, `seat`, `door`, `window`); nil for hand-marked
    /// landmarks and older servers. Tables and seats are surfaces (`RoomMath.isSurface`).
    public var kind: String?

    public var center: Vec3 { Vec3(x, y, z) }
    public var isBox: Bool { d > 0 }

    public init(id: String, name: String, x: Double, y: Double, z: Double, w: Double, h: Double, d: Double = 0,
                kind: String? = nil) {
        self.id = id; self.name = name; self.x = x; self.y = y; self.z = z; self.w = w; self.h = h; self.d = d
        self.kind = kind
    }

    enum CodingKeys: String, CodingKey { case id, name, x, y, z, w, h, d, kind }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        z = try c.decode(Double.self, forKey: .z)
        w = max(0, try c.decodeIfPresent(Double.self, forKey: .w) ?? 0)
        h = max(0, try c.decodeIfPresent(Double.self, forKey: .h) ?? 0)
        d = max(0, (try? c.decodeIfPresent(Double.self, forKey: .d)) ?? 0)
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil
    }
}

/// One entry of `state.placements` (what `placement.undo` would remove), oldest first.
public enum Placement: Decodable, Hashable, Sendable {
    case cube(id: String)
    case landmark(id: String)
    /// A `landmark.update` of that landmark (`placement.undo` gives it its old box and name back).
    /// The record's `prev` box is not decoded: the console only needs to name the landmark.
    case landmarkUpdate(id: String)
    case chess
    /// The block tower (one at a time; `placement.undo` removes it).
    case tower
    /// One Christmas tree (`placement.undo` removes that tree with its decorations).
    case tree(id: String)
    /// The browser panel (one at a time; `placement.undo` closes it).
    case browser
    /// A ball or balloon (`prop.add`; Props.swift).
    case prop(id: String)
    /// A dice set (`dice.place`; Props.swift).
    case dice(id: String)
    /// One wall decoration (`placement.undo` takes it down).
    case decor(id: String)

    enum CodingKeys: String, CodingKey { case kind, id }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "cube": self = .cube(id: try c.decode(String.self, forKey: .id))
        case "landmark": self = .landmark(id: try c.decode(String.self, forKey: .id))
        case "landmarkUpdate": self = .landmarkUpdate(id: try c.decode(String.self, forKey: .id))
        case "chess": self = .chess
        case "tower": self = .tower
        case "tree": self = .tree(id: try c.decode(String.self, forKey: .id))
        case "browser": self = .browser
        case "prop": self = .prop(id: try c.decode(String.self, forKey: .id))
        case "dice": self = .dice(id: try c.decode(String.self, forKey: .id))
        case "decor": self = .decor(id: try c.decode(String.self, forKey: .id))
        default: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown placement kind")
        }
    }
}

/// One hand as reported in `headset.pose`. `palm` is an extension the server is gaining.
/// Which tree a pointing finger points at and the spot on it (shared/tree.ts TreePointing). Set by the server.
public struct TreePointing: Codable, Hashable, Sendable {
    public var tree: String
    public var angle: Double
    public var t: Double
    public init(tree: String, angle: Double, t: Double) { self.tree = tree; self.angle = angle; self.t = t }
    public var spot: TreeSpot { TreeSpot(angle: angle, t: t) }
}

public struct HandState: Codable, Hashable, Sendable {
    public var indexTip: Vec3?
    public var pointing: Bool
    public var target: Vec3?
    public var palm: Vec3?
    /// Id of the table or seat landmark `target` is on (`RoomMath.pointingHit`); nil when the
    /// target is on the room box or a tree (and on older headsets). Left out of the JSON when nil.
    public var targetLandmark: String?
    /// The tree the finger points at, worked out by the server (shared/tree.ts pointingTreeHit); `target` is
    /// then on its foliage. The headset never sends it (the server would drop it).
    public var targetTree: TreePointing?

    public init(indexTip: Vec3? = nil, pointing: Bool = false, target: Vec3? = nil, palm: Vec3? = nil,
                targetLandmark: String? = nil, targetTree: TreePointing? = nil) {
        self.indexTip = indexTip; self.pointing = pointing; self.target = target; self.palm = palm
        self.targetLandmark = targetLandmark
        self.targetTree = targetTree
    }
    public static let untracked = HandState()

    enum CodingKeys: String, CodingKey { case indexTip, pointing, target, palm, targetLandmark, targetTree }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        indexTip = try c.decodeIfPresent(Vec3.self, forKey: .indexTip)
        pointing = try c.decodeIfPresent(Bool.self, forKey: .pointing) ?? false
        target = try c.decodeIfPresent(Vec3.self, forKey: .target)
        palm = try c.decodeIfPresent(Vec3.self, forKey: .palm)
        targetLandmark = (try? c.decodeIfPresent(String.self, forKey: .targetLandmark)) ?? nil
        targetTree = (try? c.decodeIfPresent(TreePointing.self, forKey: .targetTree)) ?? nil
    }
    /// The server treats a missing indexTip/target as invalid, so nulls are written explicitly.
    /// `targetTree` is the server's and is never written.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let indexTip { try c.encode(indexTip, forKey: .indexTip) } else { try c.encodeNil(forKey: .indexTip) }
        try c.encode(pointing, forKey: .pointing)
        if let target { try c.encode(target, forKey: .target) } else { try c.encodeNil(forKey: .target) }
        if let palm { try c.encode(palm, forKey: .palm) } else { try c.encodeNil(forKey: .palm) }
        try c.encodeIfPresent(targetLandmark, forKey: .targetLandmark)
    }
}

public struct HeadPose: Codable, Hashable, Sendable {
    public var pos: Vec3
    public var forward: Vec3
    public init(pos: Vec3, forward: Vec3) { self.pos = pos; self.forward = forward }
}

public struct Hands: Codable, Hashable, Sendable {
    public var left: HandState
    public var right: HandState
    public init(left: HandState, right: HandState) { self.left = left; self.right = right }
}

public struct HeadsetState: Decodable, Hashable, Sendable {
    public var connected: Bool
    public var head: HeadPose?
    public var hands: Hands?
    /// How many headset connections are open (missing on older servers: nil). With 2 or more,
    /// the server applies the poses of only one of them, preferring the one with hand tracking.
    public var count: Int?
    public init(connected: Bool, head: HeadPose? = nil, hands: Hands? = nil, count: Int? = nil) {
        self.connected = connected; self.head = head; self.hands = hands; self.count = count
    }
}

// MARK: - Chess (xiangqi)

public enum ChessSide: String, Codable, Sendable { case red, black }

public struct ChessSquare: Codable, Hashable, Sendable {
    public var file: Int
    public var rank: Int
    public init(file: Int, rank: Int) { self.file = file; self.rank = rank }
}

public struct ChessMove: Codable, Hashable, Sendable {
    public var from: ChessSquare
    public var to: ChessSquare
    public init(from: ChessSquare, to: ChessSquare) { self.from = from; self.to = to }
}

public struct ChessPiece: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    /// "K" | "A" | "B" | "N" | "R" | "C" | "P"
    public var type: String
    public var side: ChessSide
    public var file: Int
    public var rank: Int
    public var square: ChessSquare { ChessSquare(file: file, rank: rank) }
    public init(id: String, type: String, side: ChessSide, file: Int, rank: Int) {
        self.id = id; self.type = type; self.side = side; self.file = file; self.rank = rank
    }
}

public struct ChessBoardPose: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    public var yaw: Double
    public var cell: Double
    public init(x: Double, y: Double, z: Double, yaw: Double, cell: Double = ChessBoardPose.defaultCell) {
        self.x = x; self.y = y; self.z = z; self.yaw = yaw; self.cell = cell
    }
    public static let defaultCell = 0.045

    enum CodingKeys: String, CodingKey { case x, y, z, yaw, cell }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        z = try c.decode(Double.self, forKey: .z)
        yaw = try c.decodeIfPresent(Double.self, forKey: .yaw) ?? 0
        let cell = try c.decodeIfPresent(Double.self, forKey: .cell) ?? Self.defaultCell
        self.cell = cell > 0 ? cell : Self.defaultCell
    }
}

public struct ChessState: Decodable, Hashable, Sendable {
    public var board: ChessBoardPose
    public var pieces: [ChessPiece]
    public var turn: ChessSide
    /// "playing" | "red_wins" | "black_wins" | "draw"
    public var status: String
    public var inCheck: Bool
    public var lastMove: ChessMove?
    public var moves: [String]

    public init(board: ChessBoardPose, pieces: [ChessPiece], turn: ChessSide = .red, status: String = "playing",
                inCheck: Bool = false, lastMove: ChessMove? = nil, moves: [String] = []) {
        self.board = board; self.pieces = pieces; self.turn = turn; self.status = status
        self.inCheck = inCheck; self.lastMove = lastMove; self.moves = moves
    }

    enum CodingKeys: String, CodingKey { case board, pieces, turn, status, inCheck, lastMove, moves }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        board = try c.decode(ChessBoardPose.self, forKey: .board)
        pieces = (try? c.decode(LossyArray<ChessPiece>.self, forKey: .pieces))?.items ?? []
        turn = (try? c.decode(ChessSide.self, forKey: .turn)) ?? .red
        status = (try? c.decode(String.self, forKey: .status)) ?? "playing"
        inCheck = (try? c.decode(Bool.self, forKey: .inCheck)) ?? false
        lastMove = try? c.decodeIfPresent(ChessMove.self, forKey: .lastMove)
        moves = (try? c.decode([String].self, forKey: .moves)) ?? []
    }

    public var isUsersTurn: Bool { turn == .red && status == "playing" }
}

// MARK: - Block tower

/// Whose move it is in the block tower game. The human plays in the headset, the AI through the console.
public enum TowerPlayer: String, Codable, Sendable, CaseIterable { case human, ai }

/// `tower.status`. Unknown values decode as `.playing` (see `TowerState.init(from:)`).
public enum TowerStatus: String, Codable, Sendable, CaseIterable {
    case playing
    case humanWins = "human_wins"
    case aiWins = "ai_wins"
}

/// `tower.phase`: idle (waiting for a move), held (the human holds `active`), moving (the server moves
/// `active`, either sliding it out for `tower.pull` or carrying it to the top), settling (waiting for the
/// tower to come to rest). Unknown values decode as `.settling`, which allows no grabs.
public enum TowerPhase: String, Codable, Sendable, CaseIterable { case idle, held, moving, settling }

/// `tower.endReason`: why a finished game ended (the tower fell, or the player to move had nothing left to take).
public enum TowerEndReason: String, Codable, Sendable, CaseIterable {
    case fell
    case noMoves = "no_moves"
}

/// `tower.lastMove.put`: the taken block was laid on the set-aside pile by the server, or put down by the
/// human where they let go. Unknown values decode as `.pile`.
public enum TowerPut: String, Codable, Sendable, CaseIterable { case pile, down }

/// `tower.aside`: the set-aside pile's footprint centre on its support (room coords), the yaw of its bottom
/// layer, and whether it went to the floor because the table had no room.
public struct TowerAside: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    public var yaw: Double
    public var onFloor: Bool
    public init(x: Double, y: Double, z: Double, yaw: Double = 0, onFloor: Bool = false) {
        self.x = x; self.y = y; self.z = z; self.yaw = yaw; self.onFloor = onFloor
    }

    enum CodingKeys: String, CodingKey { case x, y, z, yaw, onFloor }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        z = try c.decode(Double.self, forKey: .z)
        yaw = (try? c.decodeIfPresent(Double.self, forKey: .yaw)) ?? 0
        onFloor = ((try? c.decodeIfPresent(Bool.self, forKey: .onFloor)) ?? nil) ?? false
    }
}

/// A logical place in the tower: level 0 is the bottom, slot 0/1/2 (letters A/B/C, B in the middle).
public struct TowerPlace: Codable, Hashable, Sendable {
    public var level: Int
    public var slot: Int
    public init(level: Int, slot: Int) { self.level = level; self.slot = slot }
}

/// `tower.base`: centre of the base plate's TOP surface (room coords) and the tower's yaw about +y
/// (same convention as the chess board, see `TowerBase.localToRoom`).
public struct TowerBase: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    public var yaw: Double
    public init(x: Double, y: Double, z: Double, yaw: Double = 0) { self.x = x; self.y = y; self.z = z; self.yaw = yaw }

    enum CodingKeys: String, CodingKey { case x, y, z, yaw }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        z = try c.decode(Double.self, forKey: .z)
        yaw = (try? c.decodeIfPresent(Double.self, forKey: .yaw)) ?? 0
    }
}

/// `tower.size`: one block's long side `l`, width `w` and height `h` in metres (missing → defaults).
public struct TowerBlockSize: Codable, Hashable, Sendable {
    public var l: Double
    public var w: Double
    public var h: Double
    public init(l: Double = 0.15, w: Double = 0.05, h: Double = 0.03) { self.l = l; self.w = w; self.h = h }
    public static let `default` = TowerBlockSize()

    enum CodingKeys: String, CodingKey { case l, w, h }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get(_ k: CodingKeys, _ d: Double) -> Double {
            let v = (try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil
            return v.map { $0 > 0 ? $0 : d } ?? d
        }
        l = get(.l, Self.default.l); w = get(.w, Self.default.w); h = get(.h, Self.default.h)
    }
}

/// One block. `id` is stable for the whole game ("tb-<level>-<slot>" of its starting place);
/// `level`/`slot` are its place in the tower (blocks never move to another place); `takenBy` is nil while
/// it is in the tower and who took it once it has been set aside; `x,y,z` + `q` its physical pose in room
/// coords (its own long axis is its local x).
public struct TowerBlock: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var level: Int
    public var slot: Int
    public var takenBy: TowerPlayer?
    public var x: Double
    public var y: Double
    public var z: Double
    public var q: Quat

    public var position: Vec3 { Vec3(x, y, z) }
    public var place: TowerPlace { TowerPlace(level: level, slot: slot) }
    /// Still standing in the tower (not taken out).
    public var inTower: Bool { takenBy == nil }

    public init(id: String, level: Int, slot: Int, x: Double, y: Double, z: Double, q: Quat = .identity, takenBy: TowerPlayer? = nil) {
        self.id = id; self.level = level; self.slot = slot; self.x = x; self.y = y; self.z = z; self.q = q; self.takenBy = takenBy
    }

    enum CodingKeys: String, CodingKey { case id, level, slot, x, y, z, q, takenBy }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        level = try c.decode(Int.self, forKey: .level)
        slot = try c.decode(Int.self, forKey: .slot)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        z = try c.decode(Double.self, forKey: .z)
        q = ((try? c.decodeIfPresent(Quat.self, forKey: .q)) ?? nil) ?? .identity
        // An unknown player still counts as taken (out of the tower).
        takenBy = ((try? c.decodeIfPresent(String.self, forKey: .takenBy)) ?? nil).map { TowerPlayer(rawValue: $0) ?? .ai }
    }
}

/// `tower.lastMove`: the last completed move: who took which block from where, and where it went.
public struct TowerMove: Decodable, Hashable, Sendable {
    public var by: TowerPlayer
    public var id: String
    public var from: TowerPlace
    public var put: TowerPut
    public init(by: TowerPlayer, id: String, from: TowerPlace, put: TowerPut = .pile) {
        self.by = by; self.id = id; self.from = from; self.put = put
    }

    enum CodingKeys: String, CodingKey { case by, id, from, put }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        by = try c.decode(TowerPlayer.self, forKey: .by)
        id = try c.decode(String.self, forKey: .id)
        from = try c.decode(TowerPlace.self, forKey: .from)
        put = ((try? c.decodeIfPresent(String.self, forKey: .put)) ?? nil).flatMap(TowerPut.init(rawValue:)) ?? .pile
    }
}

/// `state.tower` (nil = no tower). Geometry and rules live in Tower.swift.
public struct TowerState: Decodable, Hashable, Sendable {
    public var base: TowerBase
    public var size: TowerBlockSize
    public var blocks: [TowerBlock]
    public var turn: TowerPlayer
    public var status: TowerStatus
    public var phase: TowerPhase
    /// The block held by the human or moved by the server, if any.
    public var active: String?
    /// Completed moves.
    public var moves: Int
    public var lastMove: TowerMove?
    /// The set-aside pile (nil from an old server).
    public var aside: TowerAside?
    /// Why the game ended; nil while playing (and from an old server).
    public var endReason: TowerEndReason?

    public init(base: TowerBase, size: TowerBlockSize = .default, blocks: [TowerBlock] = [],
                turn: TowerPlayer = .human, status: TowerStatus = .playing, phase: TowerPhase = .idle,
                active: String? = nil, moves: Int = 0, lastMove: TowerMove? = nil,
                aside: TowerAside? = nil, endReason: TowerEndReason? = nil) {
        self.base = base; self.size = size; self.blocks = blocks; self.turn = turn; self.status = status
        self.phase = phase; self.active = active; self.moves = moves; self.lastMove = lastMove
        self.aside = aside; self.endReason = endReason
    }

    enum CodingKeys: String, CodingKey { case base, size, blocks, turn, status, phase, active, moves, lastMove, aside, endReason }
    /// Lenient: only `base` is required. Unknown `turn` → .ai, unknown `status` → .playing,
    /// unknown `phase` → .settling (so an unknown value never lets the human grab).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        base = try c.decode(TowerBase.self, forKey: .base)
        size = ((try? c.decodeIfPresent(TowerBlockSize.self, forKey: .size)) ?? nil) ?? .default
        blocks = (try? c.decode(LossyArray<TowerBlock>.self, forKey: .blocks))?.items ?? []
        turn = ((try? c.decodeIfPresent(String.self, forKey: .turn)) ?? nil).map { TowerPlayer(rawValue: $0) ?? .ai } ?? .human
        status = ((try? c.decodeIfPresent(String.self, forKey: .status)) ?? nil).flatMap(TowerStatus.init(rawValue:)) ?? .playing
        phase = ((try? c.decodeIfPresent(String.self, forKey: .phase)) ?? nil).map { TowerPhase(rawValue: $0) ?? .settling } ?? .idle
        active = (try? c.decodeIfPresent(String.self, forKey: .active)) ?? nil
        moves = ((try? c.decodeIfPresent(Int.self, forKey: .moves)) ?? nil) ?? 0
        lastMove = (try? c.decodeIfPresent(TowerMove.self, forKey: .lastMove)) ?? nil
        aside = (try? c.decodeIfPresent(TowerAside.self, forKey: .aside)) ?? nil
        endReason = ((try? c.decodeIfPresent(String.self, forKey: .endReason)) ?? nil).flatMap(TowerEndReason.init(rawValue:))
    }
}

// MARK: - Christmas tree

/// `tree.lights`: the hung bulbs dark, glowing, or glowing and each twinkling on its own. Unknown values
/// decode as `.off`; the old garland modes `warm` / `color` decode as `.on`.
public enum TreeLights: String, Codable, Sendable, CaseIterable {
    case off, on, twinkle
    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = TreeLights(rawValue: raw) ?? (raw == "warm" || raw == "color" ? .on : .off)
    }
}

/// A ball colour (fixed palette, same order as shared/tree.ts ORNAMENT_COLORS).
public enum OrnamentColor: String, Codable, Sendable, CaseIterable { case red, gold, silver, blue, green, white }

/// A light bulb colour (same order as shared/tree.ts LIGHT_COLORS; `warm` is warm white).
public enum LightColor: String, Codable, Sendable, CaseIterable { case warm, red, green, blue, yellow, pink }

/// What a decoration is: a glass ball or a light bulb.
public enum OrnamentKind: String, Codable, Sendable, CaseIterable { case ball, light }

/// One ball or light on the tree: on the foliage cone at `angle` (radians about +y; 0 faces the front of
/// the room, −z; π/2 faces +x) and `t` (0 = lowest branches, 1 = tip). `color` is a raw colour of the
/// kind's palette (`ballColor` / `lightColor`). Geometry in Tree.swift.
public struct TreeOrnament: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: OrnamentKind
    public var color: String
    public var angle: Double
    public var t: Double
    public init(id: String, color: OrnamentColor, angle: Double, t: Double) {
        self.id = id; kind = .ball; self.color = color.rawValue; self.angle = angle; self.t = t
    }
    public init(id: String, light: LightColor, angle: Double, t: Double) {
        self.id = id; kind = .light; color = light.rawValue; self.angle = angle; self.t = t
    }
    public var ballColor: OrnamentColor? { kind == .ball ? OrnamentColor(rawValue: color) : nil }
    public var lightColor: LightColor? { kind == .light ? LightColor(rawValue: color) : nil }
    public var isLight: Bool { kind == .light }

    enum CodingKeys: String, CodingKey { case id, kind, color, angle, t }
    /// No `kind` (older servers): a ball. Fails (and is dropped) when the kind or the colour is unknown.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decodeIfPresent(OrnamentKind.self, forKey: .kind) ?? .ball
        color = try c.decode(String.self, forKey: .color)
        angle = try c.decode(Double.self, forKey: .angle)
        t = try c.decode(Double.self, forKey: .t)
        let ok = kind == .ball ? OrnamentColor(rawValue: color) != nil : LightColor(rawValue: color) != nil
        if !ok { throw DecodingError.dataCorruptedError(forKey: .color, in: c, debugDescription: "unknown colour") }
    }
}

/// One of `state.trees`. `id` is the server's ("tree-…"), named in every tree message; `name` ("Tree 1") is
/// what the console, the headset and the / page call it. `base` is the centre of the bottom of the trunk;
/// `height` base to tip.
public struct TreeState: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var base: Vec3
    public var height: Double
    public var lights: TreeLights
    public var star: Bool
    public var ornaments: [TreeOrnament]

    public init(id: String = "tree-1", name: String = "Tree 1", base: Vec3, height: Double = 1.5, lights: TreeLights = .off,
                star: Bool = false, ornaments: [TreeOrnament] = []) {
        self.id = id; self.name = name
        self.base = base; self.height = height; self.lights = lights; self.star = star; self.ornaments = ornaments
    }

    enum CodingKeys: String, CodingKey { case id, name, base, height, lights, star, ornaments }
    /// Lenient: only `id` and `base` are required (a missing name is the id); a missing or non-positive height
    /// is 1.5, unknown lights are off, balls that fail to decode (unknown colour …) are dropped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? id
        base = try c.decode(Vec3.self, forKey: .base)
        let h = (try? c.decodeIfPresent(Double.self, forKey: .height)) ?? nil
        height = h.map { $0 > 0 ? $0 : 1.5 } ?? 1.5
        lights = ((try? c.decodeIfPresent(TreeLights.self, forKey: .lights)) ?? nil) ?? .off
        star = ((try? c.decodeIfPresent(Bool.self, forKey: .star)) ?? nil) ?? false
        ornaments = (try? c.decode(LossyArray<TreeOrnament>.self, forKey: .ornaments))?.items ?? []
    }
}

// MARK: - Browser

/// `state.browser` (nil = closed): the shared web browser panel. `pos` is the panel's centre; `yaw`
/// (radians about +y) is the way the page faces, 0 = the front of the room (−z), π/2 = +x (see
/// `Browser.normal`). The headset's web view (the only browser) shows `url` and reports where its page goes;
/// geometry in Browser.swift, the console's picture and input in BrowserMirror.swift.
public struct BrowserState: Decodable, Hashable, Sendable {
    public var pos: Vec3
    public var yaw: Double
    public var width: Double
    public var height: Double
    public var url: String
    /// The page title the headset's web view reported; "" until it loaded.
    public var title: String
    /// Bumped by every browser.navigate: a new seq makes the headset load `url`.
    public var seq: Int

    public init(pos: Vec3, yaw: Double = 0, width: Double = Browser.defaultWidth, height: Double = Browser.defaultHeight,
                url: String = Browser.defaultURL, title: String = "", seq: Int = 1) {
        self.pos = pos; self.yaw = yaw; self.width = width; self.height = height
        self.url = url; self.title = title; self.seq = seq
    }

    enum CodingKeys: String, CodingKey { case pos, yaw, width, height, url, title, seq }
    /// Lenient: `pos` and `url` are required; a missing or non-positive size is the default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pos = try c.decode(Vec3.self, forKey: .pos)
        url = try c.decode(String.self, forKey: .url)
        yaw = ((try? c.decodeIfPresent(Double.self, forKey: .yaw)) ?? nil) ?? 0
        let w = (try? c.decodeIfPresent(Double.self, forKey: .width)) ?? nil
        let h = (try? c.decodeIfPresent(Double.self, forKey: .height)) ?? nil
        width = w.map { $0 > 0 ? $0 : Browser.defaultWidth } ?? Browser.defaultWidth
        height = h.map { $0 > 0 ? $0 : Browser.defaultHeight } ?? Browser.defaultHeight
        title = ((try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil) ?? ""
        seq = ((try? c.decodeIfPresent(Int.self, forKey: .seq)) ?? nil) ?? 0
    }
}

// MARK: - Follow

/// What the cursor follows (`state.follow`). Unknown or missing values decode as `.off`.
public enum FollowMode: String, Codable, Sendable, CaseIterable {
    case off, hand, head
}

// MARK: - Language

/// `state.language`: the language of the headset's game prompts (tower and chess labels and
/// refusals, `Prompts`). Missing or unknown values decode as `.zh`. The control panel and the
/// Mac console stay English.
public enum PromptLanguage: String, Codable, Sendable, CaseIterable {
    case zh, en
}

// MARK: - Room state

public struct RoomState: Decodable, Hashable, Sendable {
    public var room: RoomSize
    public var layerCount: Int
    public var cursor: Vec3
    public var bubble: String
    public var objects: [CubeObject]
    public var landmarks: [Landmark]
    public var headset: HeadsetState?
    public var chess: ChessState?
    /// The block tower game (missing, null or malformed: nil).
    public var tower: TowerState?
    /// The Christmas trees, oldest first (missing: none; malformed ones are dropped).
    public var trees: [TreeState]
    /// The browser panel (missing, null or malformed: nil).
    public var browser: BrowserState?
    /// Placement history, oldest first (missing on older servers).
    public var placements: [Placement]
    /// What the cursor follows (missing on older servers: off).
    public var follow: FollowMode
    /// The hand the server follows in "hand" mode: "left" or "right"; nil when not following
    /// a hand, before any hand was seen, or on older servers (missing or unknown values).
    public var followHand: String?
    /// Language of the headset's game prompts (missing on older servers: zh).
    public var language: PromptLanguage
    /// How many consoles are connected (missing on older servers: nil). The headset sends browser pictures only
    /// while one is.
    public var consoles: Int?
    /// Balls and balloons (missing on older servers: none; malformed ones are dropped). Props.swift.
    public var props: [Prop] = []
    /// Dice sets (missing on older servers: none; malformed ones are dropped). Props.swift.
    public var dice: [DiceSet] = []
    /// Wall decorations and picture frames, oldest first (missing on older servers: none; malformed ones dropped).
    public var decor: [DecorState]
    /// The stored room mesh (RoomMesh.swift; fetch the bytes from GET /mesh when its id changes); nil when there
    /// is none (or on older servers).
    public var mesh: MeshInfo?

    public init(room: RoomSize = .default, layerCount: Int = 32, cursor: Vec3 = Vec3(2, 1.25, 1),
                bubble: String = "", objects: [CubeObject] = [], landmarks: [Landmark] = [],
                headset: HeadsetState? = nil, chess: ChessState? = nil, tower: TowerState? = nil,
                trees: [TreeState] = [], browser: BrowserState? = nil, placements: [Placement] = [], follow: FollowMode = .off, followHand: String? = nil,
                language: PromptLanguage = .zh, consoles: Int? = nil, decor: [DecorState] = []) {
        self.room = room; self.layerCount = layerCount; self.cursor = cursor; self.bubble = bubble
        self.objects = objects; self.landmarks = landmarks; self.headset = headset; self.chess = chess
        self.tower = tower; self.trees = trees; self.browser = browser; self.placements = placements; self.follow = follow; self.followHand = followHand
        self.language = language; self.consoles = consoles
        self.decor = decor
    }

    enum CodingKeys: String, CodingKey { case room, layerCount, cursor, bubble, objects, landmarks, headset, chess, tower, trees, browser, placements, follow, followHand, language, consoles, decor }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        room = try c.decode(RoomSize.self, forKey: .room)
        layerCount = (try? c.decode(Int.self, forKey: .layerCount)) ?? 32
        cursor = try c.decode(Vec3.self, forKey: .cursor)
        bubble = (try? c.decode(String.self, forKey: .bubble)) ?? ""
        objects = ((try? c.decode(LossyArray<CubeObject>.self, forKey: .objects))?.items ?? [])
            .filter { $0.kind == "cube" }
        landmarks = (try? c.decode(LossyArray<Landmark>.self, forKey: .landmarks))?.items ?? []
        headset = try? c.decodeIfPresent(HeadsetState.self, forKey: .headset)
        // `chess` may be absent, null, or (while the server evolves) malformed: treat all as "no game".
        chess = (try? c.decodeIfPresent(ChessState.self, forKey: .chess)) ?? nil
        tower = (try? c.decodeIfPresent(TowerState.self, forKey: .tower)) ?? nil
        trees = (try? c.decode(LossyArray<TreeState>.self, forKey: .trees))?.items ?? []
        browser = (try? c.decodeIfPresent(BrowserState.self, forKey: .browser)) ?? nil
        placements = (try? c.decode(LossyArray<Placement>.self, forKey: .placements))?.items ?? []
        follow = (try? c.decode(FollowMode.self, forKey: .follow)) ?? .off
        let hand = (try? c.decodeIfPresent(String.self, forKey: .followHand)) ?? nil
        followHand = hand == "left" || hand == "right" ? hand : nil
        language = (try? c.decode(PromptLanguage.self, forKey: .language)) ?? .zh
        consoles = (try? c.decodeIfPresent(Int.self, forKey: .consoles)) ?? nil
        let pc = try decoder.container(keyedBy: PropKeys.self)
        props = (try? pc.decode(LossyArray<Prop>.self, forKey: .props))?.items ?? []
        dice = (try? pc.decode(LossyArray<DiceSet>.self, forKey: .dice))?.items ?? []
        decor = (try? c.decode(LossyArray<DecorState>.self, forKey: .decor))?.items ?? []
        mesh = (try? pc.decodeIfPresent(MeshInfo.self, forKey: .mesh)) ?? nil
    }
    enum PropKeys: String, CodingKey { case props, dice, mesh }
}

/// Decodes an array, dropping elements that fail to decode.
struct LossyArray<T: Decodable>: Decodable {
    var items: [T]
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var out: [T] = []
        while !c.isAtEnd {
            if let v = try? c.decode(T.self) { out.append(v) } else { _ = try? c.decode(Skip.self) }
        }
        items = out
    }
    private struct Skip: Decodable { init(from decoder: Decoder) throws {} }
}

// MARK: - Server -> client

public enum ServerMessage: Sendable {
    case state(RoomState)
    /// A refusal: the English `reason`, and for tower / chess / undo refusals a stable `code`
    /// (`no_tower`, `illegal_move`, ...) that `Prompts.refusal` words in the state's language.
    case error(reason: String, code: String?)
    /// Headset only: a console's input for the page (relayed by the server, BrowserMirror.swift).
    case browserInput(BrowserInput)
    case other(String)

    public static func parse(_ data: Data) -> ServerMessage? {
        struct Envelope: Decodable { var type: String }
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data) else { return nil }
        switch env.type {
        case "state":
            struct S: Decodable { var state: RoomState }
            guard let s = try? JSONDecoder().decode(S.self, from: data) else { return nil }
            return .state(s.state)
        case "error":
            struct E: Decodable { var reason: String?; var message: String?; var code: String? }
            let e = try? JSONDecoder().decode(E.self, from: data)
            return .error(reason: e?.reason ?? e?.message ?? "error", code: e?.code)
        default:
            if env.type.hasPrefix("browser."), let input = BrowserInput.parse(data) { return .browserInput(input) }
            return .other(env.type)
        }
    }
}

// MARK: - Client -> server

public enum ClientMessage: Sendable, Equatable {
    case cursorSet(Vec3)
    case bubbleSet(String)
    case layersSet(Int)
    case roomSet(RoomSize)
    case objectAdd(x: Double, y: Double, z: Double, size: Double? = nil, color: String? = nil)
    case objectRemove(id: String)
    case objectsClear
    /// `x,y,z` is the box centre; `d` 0 makes a flat landmark. `kind` (`table`, `seat`, `door`,
    /// `window`) is what the room scan saw; nil (left out) for hand-marked landmarks.
    case landmarkAdd(name: String, x: Double, y: Double, z: Double, w: Double, h: Double, d: Double, kind: String? = nil)
    case landmarkRemove(id: String)
    /// Change a landmark in place (`landmark.update`): nil fields are left out and stay as they are. The server
    /// clamps the centre into the room; `placement.undo` puts the old box back.
    case landmarkUpdate(id: String, name: String? = nil, x: Double? = nil, y: Double? = nil, z: Double? = nil,
                        w: Double? = nil, h: Double? = nil, d: Double? = nil)
    case headsetPose(head: HeadPose, hands: Hands)
    case chessStart(x: Double, y: Double, z: Double, yaw: Double)
    /// Move the board. `snap` nil (left out) or true: over a table or seat the server rests it on the
    /// top whatever y is; false keeps y as sent (the headset's hand drag, to set the height by hand).
    case chessPlace(x: Double, y: Double, z: Double, yaw: Double, snap: Bool? = nil)
    case chessMove(from: ChessSquare, to: ChessSquare)
    case chessUndo
    case chessReset
    case chessEnd
    case placementUndo
    case followSet(FollowMode)
    /// Console only: the language of the headset's game prompts.
    case languageSet(PromptLanguage)
    /// Build a new tower with its base top-centre at x,y,z (the server clamps it into the room);
    /// nil `yaw` / `levels` are left out (server defaults 0 and 12; levels 3...18).
    case towerStart(x: Double, y: Double, z: Double, yaw: Double? = nil, levels: Int? = nil)
    /// Take a block out: from the console it is the AI's move, from the headset the human's.
    /// The server slides it out and sets it aside beside the tower by itself.
    case towerPull(id: String)
    /// Headset only: the human starts holding a block.
    case towerGrab(id: String)
    /// Headset only: the hand's displacement since the grab, in ROOM coordinates (metres).
    case towerDrag(dx: Double, dy: Double, dz: Double)
    /// Headset only: let go of the held block.
    case towerRelease
    /// Rebuild the tower at the same base with the same number of levels.
    case towerReset
    /// Remove the tower.
    case towerEnd
    /// Put up another Christmas tree here (refused past `Tree.maxTrees` or when it would overlap another).
    /// The server stands it on the table / seat top under (x, z) or on the floor, whatever y is; nil
    /// `height` is left out (server default 1.5 m on the floor, 0.6 m on a surface).
    case treePlace(x: Double, y: Double, z: Double, height: Double? = nil)
    /// The rest name the tree by its id (`tree`).
    /// Move that tree here, keeping its decorations (and its height on the same kind of support).
    case treeMove(tree: String, x: Double, y: Double, z: Double, height: Double? = nil)
    case treeRemove(tree: String)
    /// Hang a ball at (angle, t) on that tree's foliage cone (the server normalises the angle and clamps t).
    case treeOrnamentAdd(tree: String, color: OrnamentColor, angle: Double, t: Double)
    /// Hang one light bulb at (angle, t); the wire joins it to the light hung before it on that tree.
    case treeLightAdd(tree: String, color: LightColor, angle: Double, t: Double)
    case treeOrnamentRemove(tree: String, id: String)
    /// Take off every decoration of that kind (nil: everything) from that tree.
    case treeOrnamentsClear(tree: String, kind: OrnamentKind? = nil)
    case treeLights(tree: String, mode: TreeLights)
    case treeStar(tree: String, on: Bool)
    /// Open the browser panel (nil `url`: Google), or move the open one (and navigate when `url` is given).
    /// nil `at`: beside the user (on their right, from the head pose); otherwise centred near that point.
    case browserOpen(url: String? = nil, at: Vec3? = nil)
    /// Show this http(s) address on both devices.
    case browserNavigate(url: String)
    /// Move the panel centre near this point; the server turns it to face the head.
    case browserPlace(Vec3)
    case browserClose
    /// Headset only: where its web view's page is now and its title, for state seq `seq`.
    case browserLocation(url: String, title: String, seq: Int)
    /// Console only: input for the page in the headset (relayed by the server, never stored).
    case browserInput(BrowserInput)
    /// Balls, balloons and dice (Props.swift).
    case prop(PropMessage)
    /// Wall decorations (Decor.swift).
    case decor(DecorMessage)

    public var type: String {
        switch self {
        case .cursorSet: "cursor.set"
        case .bubbleSet: "bubble.set"
        case .layersSet: "layers.set"
        case .roomSet: "room.set"
        case .objectAdd: "object.add"
        case .objectRemove: "object.remove"
        case .objectsClear: "objects.clear"
        case .landmarkAdd: "landmark.add"
        case .landmarkRemove: "landmark.remove"
        case .landmarkUpdate: "landmark.update"
        case .headsetPose: "headset.pose"
        case .chessStart: "chess.start"
        case .chessPlace: "chess.place"
        case .chessMove: "chess.move"
        case .chessUndo: "chess.undo"
        case .chessReset: "chess.reset"
        case .chessEnd: "chess.end"
        case .placementUndo: "placement.undo"
        case .followSet: "follow.set"
        case .languageSet: "language.set"
        case .towerStart: "tower.start"
        case .towerPull: "tower.pull"
        case .towerGrab: "tower.grab"
        case .towerDrag: "tower.drag"
        case .towerRelease: "tower.release"
        case .towerReset: "tower.reset"
        case .towerEnd: "tower.end"
        case .treePlace: "tree.place"
        case .treeMove: "tree.move"
        case .treeRemove: "tree.remove"
        case .treeOrnamentAdd, .treeLightAdd: "tree.ornament.add"
        case .treeOrnamentRemove: "tree.ornament.remove"
        case .treeOrnamentsClear: "tree.ornaments.clear"
        case .treeLights: "tree.lights"
        case .treeStar: "tree.star"
        case .browserOpen: "browser.open"
        case .browserNavigate: "browser.navigate"
        case .browserPlace: "browser.place"
        case .browserClose: "browser.close"
        case .browserLocation: "browser.location"
        case .browserInput(let i): i.type
        case .prop(let m): m.type
        case .decor(let m): m.type
        }
    }

    public func json() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data: Data?
        switch self {
        case .cursorSet(let p):
            struct M: Encodable { let type = "cursor.set"; let x, y, z: Double }
            data = try? enc.encode(M(x: p.x, y: p.y, z: p.z))
        case .bubbleSet(let text):
            struct M: Encodable { let type = "bubble.set"; let text: String }
            data = try? enc.encode(M(text: text))
        case .layersSet(let count):
            struct M: Encodable { let type = "layers.set"; let count: Int }
            data = try? enc.encode(M(count: count))
        case .roomSet(let r):
            struct M: Encodable { let type = "room.set"; let width, height, depth: Double }
            data = try? enc.encode(M(width: r.width, height: r.height, depth: r.depth))
        case .objectAdd(let x, let y, let z, let size, let color):
            struct M: Encodable { let type = "object.add"; let x, y, z: Double; let size: Double?; let color: String? }
            data = try? enc.encode(M(x: x, y: y, z: z, size: size, color: color))
        case .objectRemove(let id):
            struct M: Encodable { let type = "object.remove"; let id: String }
            data = try? enc.encode(M(id: id))
        case .landmarkAdd(let name, let x, let y, let z, let w, let h, let d, let kind):
            struct M: Encodable { let type = "landmark.add"; let name: String; let x, y, z, w, h, d: Double; let kind: String? }
            data = try? enc.encode(M(name: name, x: x, y: y, z: z, w: w, h: h, d: d, kind: kind))
        case .landmarkRemove(let id):
            struct M: Encodable { let type = "landmark.remove"; let id: String }
            data = try? enc.encode(M(id: id))
        case .landmarkUpdate(let id, let name, let x, let y, let z, let w, let h, let d):
            struct M: Encodable { let type = "landmark.update"; let id: String; let name: String?; let x, y, z, w, h, d: Double? }
            data = try? enc.encode(M(id: id, name: name, x: x, y: y, z: z, w: w, h: h, d: d))
        case .headsetPose(let head, let hands):
            struct M: Encodable { let type = "headset.pose"; let head: HeadPose; let hands: Hands }
            data = try? enc.encode(M(head: head, hands: hands))
        case .chessStart(let x, let y, let z, let yaw):
            struct M: Encodable { let type = "chess.start"; let x, y, z, yaw: Double }
            data = try? enc.encode(M(x: x, y: y, z: z, yaw: yaw))
        case .chessPlace(let x, let y, let z, let yaw, let snap):
            struct M: Encodable { let type = "chess.place"; let x, y, z, yaw: Double; let snap: Bool? }
            data = try? enc.encode(M(x: x, y: y, z: z, yaw: yaw, snap: snap))
        case .chessMove(let from, let to):
            struct M: Encodable { let type = "chess.move"; let from, to: ChessSquare }
            data = try? enc.encode(M(from: from, to: to))
        case .followSet(let mode):
            struct M: Encodable { let type = "follow.set"; let mode: FollowMode }
            data = try? enc.encode(M(mode: mode))
        case .languageSet(let language):
            struct M: Encodable { let type = "language.set"; let language: PromptLanguage }
            data = try? enc.encode(M(language: language))
        case .towerStart(let x, let y, let z, let yaw, let levels):
            struct M: Encodable { let type = "tower.start"; let x, y, z: Double; let yaw: Double?; let levels: Int? }
            data = try? enc.encode(M(x: x, y: y, z: z, yaw: yaw, levels: levels))
        case .towerPull(let id):
            struct M: Encodable { let type = "tower.pull"; let id: String }
            data = try? enc.encode(M(id: id))
        case .towerGrab(let id):
            struct M: Encodable { let type = "tower.grab"; let id: String }
            data = try? enc.encode(M(id: id))
        case .towerDrag(let dx, let dy, let dz):
            struct M: Encodable { let type = "tower.drag"; let dx, dy, dz: Double }
            data = try? enc.encode(M(dx: dx, dy: dy, dz: dz))
        case .treePlace(let x, let y, let z, let height):
            struct M: Encodable { let type = "tree.place"; let x, y, z: Double; let height: Double? }
            data = try? enc.encode(M(x: x, y: y, z: z, height: height))
        case .treeMove(let tree, let x, let y, let z, let height):
            struct M: Encodable { let type = "tree.move"; let tree: String; let x, y, z: Double; let height: Double? }
            data = try? enc.encode(M(tree: tree, x: x, y: y, z: z, height: height))
        case .treeRemove(let tree):
            struct M: Encodable { let type = "tree.remove"; let tree: String }
            data = try? enc.encode(M(tree: tree))
        case .treeOrnamentAdd(let tree, let color, let angle, let t):
            struct M: Encodable { let type = "tree.ornament.add"; let tree: String; let kind = "ball"; let color: OrnamentColor; let angle, t: Double }
            data = try? enc.encode(M(tree: tree, color: color, angle: angle, t: t))
        case .treeLightAdd(let tree, let color, let angle, let t):
            struct M: Encodable { let type = "tree.ornament.add"; let tree: String; let kind = "light"; let color: LightColor; let angle, t: Double }
            data = try? enc.encode(M(tree: tree, color: color, angle: angle, t: t))
        case .treeOrnamentsClear(let tree, let kind):
            struct M: Encodable { let type = "tree.ornaments.clear"; let tree: String; let kind: OrnamentKind? }
            data = try? enc.encode(M(tree: tree, kind: kind))
        case .treeOrnamentRemove(let tree, let id):
            struct M: Encodable { let type = "tree.ornament.remove"; let tree: String; let id: String }
            data = try? enc.encode(M(tree: tree, id: id))
        case .treeLights(let tree, let mode):
            struct M: Encodable { let type = "tree.lights"; let tree: String; let mode: TreeLights }
            data = try? enc.encode(M(tree: tree, mode: mode))
        case .treeStar(let tree, let on):
            struct M: Encodable { let type = "tree.star"; let tree: String; let on: Bool }
            data = try? enc.encode(M(tree: tree, on: on))
        case .browserOpen(let url, let at):
            struct M: Encodable { let type = "browser.open"; let url: String?; let x, y, z: Double? }
            data = try? enc.encode(M(url: url, x: at?.x, y: at?.y, z: at?.z))
        case .browserNavigate(let url):
            struct M: Encodable { let type = "browser.navigate"; let url: String }
            data = try? enc.encode(M(url: url))
        case .browserPlace(let p):
            struct M: Encodable { let type = "browser.place"; let x, y, z: Double }
            data = try? enc.encode(M(x: p.x, y: p.y, z: p.z))
        case .browserLocation(let url, let title, let seq):
            struct M: Encodable { let type = "browser.location"; let url, title: String; let seq: Int }
            data = try? enc.encode(M(url: url, title: String(title.prefix(200)), seq: seq))
        case .browserInput(let i):
            return i.json()
        case .prop(let m):
            return m.json()
        case .decor(let m):
            return m.json()
        case .objectsClear, .chessUndo, .chessReset, .chessEnd, .placementUndo, .towerRelease, .towerReset, .towerEnd,
             .browserClose:
            struct M: Encodable { let type: String }
            data = try? enc.encode(M(type: type))
        }
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
