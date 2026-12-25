// Wall decorations (mirrors shared/decor.ts; contract in docs/protocol.md "墙面挂饰坐标" and "decor").
//
// Every item hangs flat on one wall. Wall coordinates:
//   wall  back (z = depth), front (z = 0), left (x = 0), right (x = width)
//   u     the room coordinate along the wall: x on back / front, z on left / right
//   y     height of the item's centre
// w × h is the outer size along the wall, d how far it stands out into the room (metres); its back touches
// the wall plane. Facing the wall from inside the room, "right" is back +x, front −x, left +z, right −z; the
// inward normal is back −z, front +z, left +x, right −x.

import Foundation

public enum DecorKind: String, Codable, Sendable, CaseIterable {
    case frame, wreath, clock, knot, fu, stocking, bunting

    /// English name, as in "Frame 1" (shared/decor.ts DECOR_LABELS).
    public var label: String {
        switch self {
        case .frame: "Frame"
        case .wreath: "Wreath"
        case .clock: "Clock"
        case .knot: "Chinese Knot"
        case .fu: "Fu Sign"
        case .stocking: "Stocking"
        case .bunting: "Bunting"
        }
    }
}

public enum DecorWall: String, Codable, Sendable, CaseIterable {
    case back, front, left, right

    /// "back wall", ... (shared/decor.ts WALL_LABELS).
    public var label: String { "\(rawValue) wall" }
}

public enum DecorSize: String, Codable, Sendable, CaseIterable { case small, medium, large }

/// Frame moulding finishes.
public enum FrameStyle: String, Codable, Sendable, CaseIterable { case wood, black, gold, white }

/// w × h along the wall, d out from it (metres).
public struct DecorDims: Hashable, Sendable {
    public var w: Double
    public var h: Double
    public var d: Double
    public init(w: Double, h: Double, d: Double) { self.w = w; self.h = h; self.d = d }
}

/// A frame's outer size, border widths and the opening that shows the picture (shared/decor.ts FrameGeometry).
public struct FrameGeometry: Hashable, Sendable {
    public var w: Double
    public var h: Double
    public var d: Double
    public var moulding: Double
    /// Mat width, 0 without a mat.
    public var mat: Double
    public var openingW: Double
    public var openingH: Double
}

/// One of `state.decor`. Frame fields (`style`, `mat`, `image`, `aspect`) are meaningful only for `kind == .frame`.
public struct DecorState: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var kind: DecorKind
    public var wall: DecorWall
    public var u: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var d: Double
    public var size: DecorSize
    public var style: FrameStyle
    public var mat: Bool
    /// Picture id in the server's store (`Decor.imageURL`), nil for an empty frame.
    public var image: String?
    /// Picture width / height (upright).
    public var aspect: Double

    public init(id: String = "decor-1", name: String = "Frame 1", kind: DecorKind = .frame, wall: DecorWall = .back,
                u: Double, y: Double, size: DecorSize = .medium, style: FrameStyle = .wood, mat: Bool = false,
                image: String? = nil, aspect: Double = Decor.defaultFrameAspect) {
        self.id = id; self.name = name; self.kind = kind; self.wall = wall; self.u = u; self.y = y
        self.size = size; self.style = style; self.mat = mat; self.image = image; self.aspect = aspect
        let dims = Decor.dims(kind, size, aspect: aspect, mat: mat)
        w = dims.w; h = dims.h; d = dims.d
    }

    enum CodingKeys: String, CodingKey { case id, name, kind, wall, u, y, w, h, d, size, style, mat, image, aspect }
    /// Lenient: `id`, `kind`, `wall`, `u` and `y` are required (unknown kind or wall: the item is dropped). A
    /// missing name is the id, size medium, style wood, mat false, aspect the default; a missing or
    /// non-positive w / h / d is computed from the kind and size.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(DecorKind.self, forKey: .kind)
        wall = try c.decode(DecorWall.self, forKey: .wall)
        u = try c.decode(Double.self, forKey: .u)
        y = try c.decode(Double.self, forKey: .y)
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? id
        size = ((try? c.decodeIfPresent(DecorSize.self, forKey: .size)) ?? nil) ?? .medium
        style = ((try? c.decodeIfPresent(FrameStyle.self, forKey: .style)) ?? nil) ?? .wood
        mat = ((try? c.decodeIfPresent(Bool.self, forKey: .mat)) ?? nil) ?? false
        let img = (try? c.decodeIfPresent(String.self, forKey: .image)) ?? nil
        image = img.flatMap { Decor.isImageId($0) ? $0 : nil }
        let a = (try? c.decodeIfPresent(Double.self, forKey: .aspect)) ?? nil
        aspect = a.map { $0 > 0 ? Decor.clampFrameAspect($0) : Decor.defaultFrameAspect } ?? Decor.defaultFrameAspect
        let dims = Decor.dims(kind, size, aspect: aspect, mat: mat)
        func pos(_ k: CodingKeys, _ fallback: Double) -> Double {
            let v = (try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil
            return v.map { $0 > 0 ? $0 : fallback } ?? fallback
        }
        w = pos(.w, dims.w); h = pos(.h, dims.h); d = pos(.d, dims.d)
    }
}

public enum Decor {
    public static let maxDecor = 60
    public static let defaultFrameAspect = 0.75
    public static let minFrameAspect = 0.25
    public static let maxFrameAspect = 4.0

    /// Frame tables per size class (shared/decor.ts FRAME_*).
    public static func frameLongSide(_ s: DecorSize) -> Double { switch s { case .small: 0.3; case .medium: 0.5; case .large: 0.8 } }
    public static func frameMoulding(_ s: DecorSize) -> Double { switch s { case .small: 0.02; case .medium: 0.03; case .large: 0.04 } }
    public static func frameMat(_ s: DecorSize) -> Double { switch s { case .small: 0.03; case .medium: 0.05; case .large: 0.07 } }
    public static func frameDepth(_ s: DecorSize) -> Double { switch s { case .small: 0.02; case .medium: 0.025; case .large: 0.03 } }

    /// Bunting (shared/decor.ts BUNTING_*).
    public static func buntingFlagCount(_ s: DecorSize) -> Int { switch s { case .small: 7; case .medium: 12; case .large: 18 } }
    public static func buntingSag(_ s: DecorSize) -> Double { switch s { case .small: 0.1; case .medium: 0.16; case .large: 0.24 } }
    public static let buntingFlagW = 0.14
    public static let buntingFlagH = 0.18
    public static let buntingColors = ["#d62828", "#e3a400", "#2a9d4b", "#1f5fd6", "#f5f5f0"]
    public static let buntingCordSegments = 24

    /// Outer sizes of every kind but the frame (shared/decor.ts DECOR_DIMS).
    public static func table(_ kind: DecorKind, _ s: DecorSize) -> DecorDims {
        func t(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ c: (Double, Double, Double)) -> DecorDims {
            let v = s == .small ? a : s == .medium ? b : c
            return DecorDims(w: v.0, h: v.1, d: v.2)
        }
        switch kind {
        case .frame: return dims(.frame, s)
        case .wreath: return t((0.3, 0.3, 0.08), (0.45, 0.45, 0.1), (0.6, 0.6, 0.12))
        case .clock: return t((0.25, 0.25, 0.04), (0.3, 0.3, 0.045), (0.4, 0.4, 0.05))
        case .knot: return t((0.14, 0.4, 0.02), (0.2, 0.6, 0.02), (0.28, 0.85, 0.025))
        case .fu: return t((0.3, 0.3, 0.002), (0.42, 0.42, 0.002), (0.6, 0.6, 0.002))
        case .stocking: return t((0.18, 0.3, 0.06), (0.25, 0.45, 0.07), (0.32, 0.6, 0.08))
        case .bunting: return t((1.2, 0.28, 0.01), (2, 0.34, 0.01), (3, 0.42, 0.01))
        }
    }

    public static func clampFrameAspect(_ a: Double) -> Double {
        RoomMath.clamp(a.isFinite && a > 0 ? a : defaultFrameAspect, minFrameAspect, maxFrameAspect)
    }

    /// shared/decor.ts frameGeometry: the outer long side is fixed per size class, the opening takes the aspect.
    public static func frameGeometry(_ size: DecorSize, aspect: Double, mat: Bool) -> FrameGeometry {
        let a = clampFrameAspect(aspect)
        let L = frameLongSide(size)
        let moulding = frameMoulding(size)
        let m = mat ? frameMat(size) : 0
        let b = moulding + m
        let ow: Double, oh: Double
        if a >= 1 { ow = L - 2 * b; oh = ow / a } else { oh = L - 2 * b; ow = oh * a }
        return FrameGeometry(w: ow + 2 * b, h: oh + 2 * b, d: frameDepth(size), moulding: moulding, mat: m, openingW: ow, openingH: oh)
    }

    public static func dims(_ kind: DecorKind, _ size: DecorSize, aspect: Double = defaultFrameAspect, mat: Bool = false) -> DecorDims {
        guard kind == .frame else { return table(kind, size) }
        let g = frameGeometry(size, aspect: aspect, mat: mat)
        return DecorDims(w: g.w, h: g.h, d: g.d)
    }

    // MARK: walls

    public static func wallLength(_ wall: DecorWall, _ room: RoomSize) -> Double {
        wall == .back || wall == .front ? room.width : room.depth
    }

    /// Unit normal from the wall into the room.
    public static func normal(_ wall: DecorWall) -> Vec3 {
        switch wall {
        case .back: Vec3(0, 0, -1)
        case .front: Vec3(0, 0, 1)
        case .left: Vec3(1, 0, 0)
        case .right: Vec3(-1, 0, 0)
        }
    }

    /// Unit "right" for someone in the room facing the wall.
    public static func right(_ wall: DecorWall) -> Vec3 {
        switch wall {
        case .back: Vec3(1, 0, 0)
        case .front: Vec3(-1, 0, 0)
        case .left: Vec3(0, 0, 1)
        case .right: Vec3(0, 0, -1)
        }
    }

    /// The room point at (u, y) on the wall, `out` metres into the room.
    public static func point(_ wall: DecorWall, u: Double, y: Double, _ room: RoomSize, out: Double = 0) -> Vec3 {
        switch wall {
        case .back: Vec3(u, y, room.depth - out)
        case .front: Vec3(u, y, out)
        case .left: Vec3(out, y, u)
        case .right: Vec3(room.width - out, y, u)
        }
    }

    /// A room point in that wall's coordinates, and its distance from the wall into the room.
    public static func coords(_ wall: DecorWall, _ p: Vec3, _ room: RoomSize) -> (u: Double, y: Double, out: Double) {
        switch wall {
        case .back: (p.x, p.y, room.depth - p.z)
        case .front: (p.x, p.y, p.z)
        case .left: (p.z, p.y, p.x)
        case .right: (p.z, p.y, room.width - p.x)
        }
    }

    /// The wall nearest to p (ties: back, front, left, right).
    public static func nearestWall(_ p: Vec3, _ room: RoomSize) -> DecorWall {
        var best = DecorWall.back
        var bestD = Double.infinity
        for w in DecorWall.allCases {
            let d = abs(coords(w, p, room).out)
            if d < bestD - 1e-12 { best = w; bestD = d }
        }
        return best
    }

    public static func fits(_ wall: DecorWall, w: Double, h: Double, _ room: RoomSize) -> Bool {
        w <= wallLength(wall, room) + 1e-9 && h <= room.height + 1e-9
    }

    /// (u, y) moved the least so the whole item is on the wall; centred along a side it does not fit.
    public static func clampOnWall(_ wall: DecorWall, u: Double, y: Double, w: Double, h: Double, _ room: RoomSize) -> (u: Double, y: Double) {
        let len = wallLength(wall, room)
        let cu = len >= w ? RoomMath.clamp(u, w / 2, len - w / 2) : len / 2
        let cy = room.height >= h ? RoomMath.clamp(y, h / 2, room.height - h / 2) : room.height / 2
        return (cu, cy)
    }

    /// Same wall and the w × h rectangles share area (touching is allowed).
    public static func overlap(_ a: DecorState, _ b: DecorState) -> Bool {
        guard a.wall == b.wall else { return false }
        return abs(a.u - b.u) < (a.w + b.w) / 2 - 1e-9 && abs(a.y - b.y) < (a.h + b.h) / 2 - 1e-9
    }

    /// The newest item whose box (`DecorState.box`) grown by `tol` contains p.
    public static func item(at p: Vec3, in items: [DecorState], _ room: RoomSize, tol: Double = 0.02) -> DecorState? {
        for it in items.reversed() {
            let b = it.box(room)
            if p.x >= b.min.x - tol, p.x <= b.max.x + tol, p.y >= b.min.y - tol, p.y <= b.max.y + tol,
               p.z >= b.min.z - tol, p.z <= b.max.z + tol { return it }
        }
        return nil
    }

    /// Where a ray first meets an item's front face (d into the room), coming from the room side.
    public static func rayHit(origin o: Vec3, direction: Vec3, _ items: [DecorState], _ room: RoomSize)
        -> (item: DecorState, dist: Double, point: Vec3, u: Double, y: Double)? {
        let len = (direction.x * direction.x + direction.y * direction.y + direction.z * direction.z).squareRoot()
        guard len > 1e-12 else { return nil }
        let dir = Vec3(direction.x / len, direction.y / len, direction.z / len)
        var best: (item: DecorState, dist: Double, point: Vec3, u: Double, y: Double)?
        for it in items {
            let n = normal(it.wall)
            let denom = dir.x * n.x + dir.y * n.y + dir.z * n.z
            guard denom < -1e-12 else { continue }
            let s = (coords(it.wall, o, room).out - it.d) / -denom
            guard s >= 0 else { continue }
            let p = Vec3(o.x + s * dir.x, o.y + s * dir.y, o.z + s * dir.z)
            let c = coords(it.wall, p, room)
            guard abs(c.u - it.u) <= it.w / 2 + 1e-9, abs(c.y - it.y) <= it.h / 2 + 1e-9 else { continue }
            if best == nil || s < best!.dist { best = (it, s, p, c.u, c.y) }
        }
        return best
    }

    /// "<label> N" with the smallest N not in use (shared/decor.ts decorName).
    public static func name(_ kind: DecorKind, existing: [DecorState]) -> String {
        let used = Set(existing.map(\.name))
        var n = 1
        while used.contains("\(kind.label) \(n)") { n += 1 }
        return "\(kind.label) \(n)"
    }

    // MARK: pictures

    /// Picture ids: 24 lowercase hex digits (shared/decor.ts IMAGE_ID_PATTERN).
    public static func isImageId(_ s: String) -> Bool {
        s.utf8.count == 24 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// `http://host:port/images/<id>` (nil for an invalid id).
    public static func imageURL(host: String, port: Int, id: String) -> URL? {
        guard isImageId(id) else { return nil }
        var c = URLComponents()
        c.scheme = "http"; c.host = host; c.port = port; c.path = "/images/\(id)"
        return c.url
    }

    /// The picture URL on the same server as a WebSocket (or http) URL, e.g. ws://mac.local:4517/ws?role=headset.
    public static func imageURL(server: URL, id: String) -> URL? {
        guard isImageId(id) else { return nil }
        return endpoint(server, path: "/images/\(id)")
    }

    /// `POST` the picture's bytes here; `GET` lists the stored pictures, newest first.
    public static func imagesURL(server: URL) -> URL? { endpoint(server, path: "/images") }

    static func endpoint(_ server: URL, path: String) -> URL? {
        guard var c = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        switch c.scheme?.lowercased() {
        case "ws": c.scheme = "http"
        case "wss": c.scheme = "https"
        default: break
        }
        c.path = path; c.query = nil; c.fragment = nil
        return c.url
    }

    // MARK: bunting

    /// Height of the cord at s metres right of the centre (facing the wall): top − sag·(1 − (2s/w)²).
    public static func buntingCordY(_ b: DecorState, s: Double) -> Double {
        let k = 2 * s / b.w
        return b.y + b.h / 2 - buntingSag(b.size) * (1 - k * k)
    }

    static func buntingPoint(_ b: DecorState, s: Double, _ room: RoomSize, out: Double) -> Vec3 {
        let r = right(b.wall)
        let sgn = r.x + r.z
        return point(b.wall, u: b.u + sgn * s, y: buntingCordY(b, s: s), room, out: out)
    }

    /// The cord from the left end to the right end, buntingCordSegments + 1 points.
    public static func buntingCord(_ b: DecorState, _ room: RoomSize, out: Double = 0) -> [Vec3] {
        (0...buntingCordSegments).map { i in
            buntingPoint(b, s: -b.w / 2 + Double(i) / Double(buntingCordSegments) * b.w, room, out: out)
        }
    }

    /// The flags from the left end: top corners on the cord, tip buntingFlagH below the cord at the flag's centre.
    public static func buntingFlags(_ b: DecorState, _ room: RoomSize, out: Double = 0)
        -> [(topLeft: Vec3, topRight: Vec3, tip: Vec3, color: String)] {
        let n = buntingFlagCount(b.size)
        return (0..<n).map { i in
            let s = -b.w / 2 + (Double(i) + 0.5) * b.w / Double(n)
            let mid = buntingPoint(b, s: s, room, out: out)
            return (buntingPoint(b, s: s - buntingFlagW / 2, room, out: out), buntingPoint(b, s: s + buntingFlagW / 2, room, out: out),
                    Vec3(mid.x, mid.y - buntingFlagH, mid.z), buntingColors[i % buntingColors.count])
        }
    }
}

public extension DecorState {
    var isFrame: Bool { kind == .frame }

    /// Centre on the wall plane (the item's back); the front face is `d` further along `Decor.normal(wall)`.
    func center(_ room: RoomSize) -> Vec3 { Decor.point(wall, u: u, y: y, room) }

    /// Outer corners as seen facing the wall: top-left, top-right, bottom-right, bottom-left (`out` into the room).
    func corners(_ room: RoomSize, out: Double = 0) -> [Vec3] {
        let r = Decor.right(wall)
        let sgn = r.x + r.z
        let l = u - sgn * w / 2, rr = u + sgn * w / 2, top = y + h / 2, bottom = y - h / 2
        return [Decor.point(wall, u: l, y: top, room, out: out), Decor.point(wall, u: rr, y: top, room, out: out),
                Decor.point(wall, u: rr, y: bottom, room, out: out), Decor.point(wall, u: l, y: bottom, room, out: out)]
    }

    /// Axis-aligned box it fills (wall plane out to d), for the console's Front and Top views.
    func box(_ room: RoomSize) -> (min: Vec3, max: Vec3) {
        let a = Decor.point(wall, u: u - w / 2, y: y - h / 2, room)
        let b = Decor.point(wall, u: u + w / 2, y: y + h / 2, room, out: d)
        return (Vec3(Swift.min(a.x, b.x), Swift.min(a.y, b.y), Swift.min(a.z, b.z)),
                Vec3(Swift.max(a.x, b.x), Swift.max(a.y, b.y), Swift.max(a.z, b.z)))
    }

    /// The frame's borders and opening (meaningful for frames).
    var frameGeometry: FrameGeometry { Decor.frameGeometry(size, aspect: aspect, mat: mat) }
}

// MARK: - Messages

/// The decor.* messages (sent as `ClientMessage.decor`). Positions are room points; the server snaps them to the
/// nearest wall unless `wall` is given.
public enum DecorMessage: Sendable, Equatable {
    /// Hang a new item centred at the point (frames may take style, mat and a picture id).
    case add(kind: DecorKind, at: Vec3, wall: DecorWall? = nil, size: DecorSize? = nil, style: FrameStyle? = nil,
             mat: Bool? = nil, image: String? = nil)
    case move(id: String, at: Vec3, wall: DecorWall? = nil)
    case resize(id: String, size: DecorSize)
    /// Frames only; at least one of the two.
    case style(id: String, style: FrameStyle? = nil, mat: Bool? = nil)
    /// Frames only: show this stored picture (nil: empty the frame).
    case image(id: String, image: String?)
    case remove(id: String)
    case clear

    public var type: String {
        switch self {
        case .add: "decor.add"
        case .move: "decor.move"
        case .resize: "decor.resize"
        case .style: "decor.style"
        case .image: "decor.image"
        case .remove: "decor.remove"
        case .clear: "decor.clear"
        }
    }

    public func json() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data: Data?
        switch self {
        case .add(let kind, let p, let wall, let size, let style, let mat, let image):
            struct M: Encodable {
                let type = "decor.add"; let kind: DecorKind; let x, y, z: Double; let wall: DecorWall?; let size: DecorSize?
                let style: FrameStyle?; let mat: Bool?; let image: String?
            }
            data = try? enc.encode(M(kind: kind, x: p.x, y: p.y, z: p.z, wall: wall, size: size, style: style, mat: mat, image: image))
        case .move(let id, let p, let wall):
            struct M: Encodable { let type = "decor.move"; let id: String; let x, y, z: Double; let wall: DecorWall? }
            data = try? enc.encode(M(id: id, x: p.x, y: p.y, z: p.z, wall: wall))
        case .resize(let id, let size):
            struct M: Encodable { let type = "decor.resize"; let id: String; let size: DecorSize }
            data = try? enc.encode(M(id: id, size: size))
        case .style(let id, let style, let mat):
            struct M: Encodable { let type = "decor.style"; let id: String; let style: FrameStyle?; let mat: Bool? }
            data = try? enc.encode(M(id: id, style: style, mat: mat))
        case .image(let id, let image):
            // `image` is always sent, null included (null empties the frame).
            struct M: Encodable {
                let id: String; let image: String?
                enum K: String, CodingKey { case type, id, image }
                func encode(to encoder: Encoder) throws {
                    var c = encoder.container(keyedBy: K.self)
                    try c.encode("decor.image", forKey: .type)
                    try c.encode(id, forKey: .id)
                    try c.encode(image, forKey: .image)
                }
            }
            data = try? enc.encode(M(id: id, image: image))
        case .remove(let id):
            struct M: Encodable { let type = "decor.remove"; let id: String }
            data = try? enc.encode(M(id: id))
        case .clear:
            struct M: Encodable { let type = "decor.clear" }
            data = try? enc.encode(M())
        }
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
