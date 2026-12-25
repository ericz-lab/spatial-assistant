// Fitting landmark boxes to the room mesh (docs/protocol.md "按网格校正地标"): the console's `Fit landmarks to mesh`.
// For each table / seat box it finds the flat, upward-facing part of the mesh that is its top and proposes the box
// that top gives (same bottom, new top height, centre and footprint), with how much it would change and whether the
// change is small enough to apply without a look. It also proposes boxes for flat surfaces no landmark covers.
// Pure functions of a decoded RoomMesh and the landmarks; tested in LandmarkFitTests. The text the console shows is in
// LandmarkFitText.

import Foundation
import simd

/// An axis-aligned box in room coordinates: centre x, y, z and sides w (x), h (y), d (z), like a landmark's.
public struct FitBox: Hashable, Sendable {
    public var x, y, z, w, h, d: Double
    public init(x: Double, y: Double, z: Double, w: Double, h: Double, d: Double) {
        self.x = x; self.y = y; self.z = z; self.w = w; self.h = h; self.d = d
    }
    public init(_ lm: Landmark) { self.init(x: lm.x, y: lm.y, z: lm.z, w: lm.w, h: lm.h, d: lm.d) }
    public var top: Double { y + h / 2 }
    public var bottom: Double { y - h / 2 }
    /// Every value rounded to the millimetre (what is sent to the server).
    public var rounded: FitBox {
        func mm(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return FitBox(x: mm(x), y: mm(y), z: mm(z), w: mm(w), h: mm(h), d: mm(d))
    }
}

public enum LandmarkFit {
    // MARK: rules

    /// A triangle is part of a flat top when its unit normal's y is at least this (about 37 degrees from level).
    public static let flatNormalY = 0.8
    /// Flat triangles are only looked at between these heights (centroid y): above the floor, below high shelves.
    public static let minPatchY = 0.1
    public static let maxPatchY = 1.6
    /// Two flat triangles sharing an edge are one patch when their centroids differ in height by at most this.
    public static let joinStep = 0.03
    /// A landmark looks for its top this far around its footprint.
    public static let searchMargin = 0.4
    /// A patch's overlap with a landmark is counted over the footprint grown by this.
    public static let overlapMargin = 0.1
    /// Height histogram bins (summed over three neighbouring bins to find the strongest height).
    public static let heightBin = 0.02
    /// Triangles within this of the top height are the top.
    public static let topBand = 0.04
    /// A top smaller than this is not trusted.
    public static let minSupportArea = 0.02
    /// Extents are measured from the top's vertices, dropping this fraction at each end (stray spikes).
    public static let trim = 0.01
    /// The vertex clustering that simplified the mesh pulls edges inward by about a quarter cell on each side; the
    /// cell is estimated as the median edge length of the top's triangles, and the measured footprint is grown by this
    /// many cells per side.
    public static let edgeGrowth = 0.25

    /// `small`: the top within 5 cm, the centre within 10 cm and each side within 20 %.
    public static let smallTop = 0.05
    public static let smallMove = 0.10
    public static let smallSide = 0.20
    /// Changes under this everywhere (after rounding to the centimetre) mean the box already fits.
    public static let unchanged = 0.01

    /// New surfaces: a flat patch of at least this area, with its top between these heights, that no landmark covers.
    public static let newMinArea = 0.25
    public static let newMinTop = 0.2
    public static let newMaxTop = 1.3
    /// Below this top height a new surface is suggested as a seat, from it up as a table.
    public static let seatBelow = 0.55
    /// A patch is covered when at least this share of its top lies within some landmark's footprint (grown 5 cm).
    /// A patch higher than a seat's top (by 5 cm) with this share of it within `searchMargin` of the seat (or one of its
    /// parts) is that seat's back or arm, not a new surface.
    public static let coveredShare = 0.5
    /// Flat triangles of other patches join a top only through steps of at most this many cells from it (a bumpy top
    /// falls apart into pieces next to each other; a table standing in a sofa's corner is further away).
    public static let joinCells = 1.5

    /// Shapes that are not rectangles (an L-shaped sofa): the top is drawn onto a grid of the local cell, small holes
    /// closed (one dilation, one erosion). When the occupied cells fill less than `splitFill` of their bounding
    /// rectangle, they are cut into at most `maxParts` rectangles (the rectangle holding the most occupied cells while at
    /// least `partFull` occupied, take it away, repeat; parts never overlap);
    /// a rectangle narrower than `minPartSide` or smaller than `minPartArea` is not a part. With two parts or more the
    /// proposal splits.
    public static let splitFill = 0.75
    public static let maxParts = 3
    public static let minPartSide = 0.25
    public static let minPartArea = 0.15
    /// A part may have this share of its cells empty at most (ragged edges, small gaps).
    public static let partFull = 0.9
    /// A part's edge row or column of cells less occupied than this is trimmed off (left for the next part).
    public static let trimShare = 0.6

    // MARK: results

    public enum Change: String, Hashable, Sendable {
        /// Safe to apply without a look.
        case small
        /// Needs a human look in the 3D view.
        case big
        /// Nothing to apply (see `reason`).
        case none
    }

    /// An extra box of a split proposal: a new landmark with the original's kind, top and bottom.
    public struct Part: Hashable, Sendable {
        /// The original's name with a letter: `Seat 1 B`, `Seat 1 C`.
        public var name: String
        public var box: FitBox
    }

    /// What the fit found for one landmark.
    public struct Proposal: Hashable, Sendable, Identifiable {
        public var id: String { landmarkID }
        public var landmarkID: String
        public var name: String
        /// The landmark's kind (the parts get it too).
        public var kind: String? = nil
        public var current: FitBox
        /// The box from the mesh (for a split, the largest part); nil when nothing was found or the landmark is skipped.
        public var proposed: FitBox?
        public var change: Change
        /// Why nothing is proposed (`no mesh near it`, `no flat surface found`, `already matches the mesh`,
        /// `door — not fitted`, ...), or why a change is big when that is not just its size (nil otherwise).
        public var reason: String?
        /// Area of the mesh top the proposal stands on (m²).
        public var supportArea: Double
        /// A split (the top is not a rectangle): the other boxes, added as new landmarks. Empty otherwise.
        public var parts: [Part] = []
        /// How much of its bounding rectangle the top fills (0...1), nil when nothing was found.
        public var fill: Double? = nil

        public var topChange: Double { (proposed?.top ?? current.top) - current.top }
        public var move: Double {
            guard let p = proposed else { return 0 }
            return hypot(p.x - current.x, p.z - current.z)
        }

        /// The `landmark.update` that applies it (millimetres; only what changed), or nil.
        public var updateMessage: ClientMessage? {
            guard let p = proposed?.rounded, change != .none else { return nil }
            let c = current
            func v(_ new: Double, _ old: Double) -> Double? { abs(new - old) < 0.0005 ? nil : new }
            let m = ClientMessage.landmarkUpdate(id: landmarkID, x: v(p.x, c.x), y: v(p.y, c.y), z: v(p.z, c.z),
                                                 w: v(p.w, c.w), h: v(p.h, c.h), d: v(p.d, c.d))
            return m
        }

        /// Everything one Apply sends: the `landmark.update`, then a `landmark.add` per part (each is one placement
        /// record, so Undo takes them back one at a time, the last part first).
        public var messages: [ClientMessage] {
            guard let u = updateMessage else { return [] }
            return [u] + parts.map { LandmarkFit.addMessage(name: $0.name, box: $0.box, kind: kind) }
        }
    }

    /// A flat surface no landmark covers, as a box standing on the floor (or several, for an L).
    public struct NewSurface: Hashable, Sendable, Identifiable {
        public var id: String { name }
        /// The free scan-style name it would get (`Table 3`, `Seat 2`).
        public var name: String
        /// `table` or `seat`, by height.
        public var kind: String
        /// The largest box.
        public var box: FitBox
        public var supportArea: Double
        /// More boxes when the surface is not a rectangle (`Seat 2 B`, ...).
        public var parts: [Part] = []

        /// The `landmark.add` that adds the main box.
        public var addMessage: ClientMessage { LandmarkFit.addMessage(name: name, box: box, kind: kind) }
        /// Everything one Add sends: the main box, then each part.
        public var addMessages: [ClientMessage] {
            [addMessage] + parts.map { LandmarkFit.addMessage(name: $0.name, box: $0.box, kind: kind) }
        }
    }

    public struct Result: Hashable, Sendable {
        /// One per landmark, in the order of `landmarks`.
        public var proposals: [Proposal]
        /// Front to back, then left to right.
        public var newSurfaces: [NewSurface]
        /// The estimated clustering cell of the mesh (metres).
        public var cell: Double
    }

    static func addMessage(name: String, box: FitBox, kind: String?) -> ClientMessage {
        let b = box.rounded
        return .landmarkAdd(name: name, x: b.x, y: b.y, z: b.z, w: b.w, h: b.h, d: b.d, kind: kind)
    }

    // MARK: fitting

    public static func fit(mesh: RoomMesh, landmarks: [Landmark]) -> Result {
        let tris = Tris(mesh)
        let patches = tris.flatPatches()
        var patchOf = [Int](repeating: -1, count: tris.flat.count)
        for (i, p) in patches.enumerated() { for t in p.tris { patchOf[t] = i } }
        // First every landmark picks its patch, so one landmark's top is not pulled into another's.
        let picks = landmarks.map { choosePatch($0, tris: tris, patches: patches) }
        var claimed: [Int: Int] = [:]
        for (k, pick) in picks.enumerated() { if case .found(let i, _) = pick, claimed[i] == nil { claimed[i] = k } }
        var taken = Set(landmarks.map(\.name))
        var proposals: [Proposal] = []
        for (k, lm) in landmarks.enumerated() {
            // Landmarks that picked the same patch are boxes of one piece of furniture (an applied split): they share
            // its top, each keeping the triangles nearest to its own box.
            var siblings: [(lm: Landmark, before: Bool)] = []
            if case .found(let i, _) = picks[k] {
                for (j, other) in landmarks.enumerated() where j != k {
                    if case .found(let oi, _) = picks[j], oi == i { siblings.append((other, j < k)) }
                }
            }
            let p = fitOne(lm, pick: picks[k], tris: tris, patches: patches, patchOf: patchOf,
                           others: Set(claimed.filter { $0.value != k }.keys), siblings: siblings, taken: &taken)
            proposals.append(p)
        }
        var used = Set<Int>()
        for pick in picks { if case .found(let i, _) = pick { used.insert(i) } }
        var fitted: [(box: FitBox, seat: Bool)] = []
        for (lm, p) in zip(landmarks, proposals) {
            let seat = lm.kind == "seat" || (lm.kind == nil && lm.name.hasPrefix("Seat "))
            if let b = p.proposed { fitted.append((b, seat)) }
            for part in p.parts { fitted.append((part.box, seat)) }
        }
        let news = newSurfaces(tris: tris, patches: patches, used: used, landmarks: landmarks, fitted: fitted, taken: &taken)
        return Result(proposals: proposals, newSurfaces: news, cell: tris.cell)
    }

    /// Why a landmark is not fitted at all (nil: it is).
    public static func skipReason(_ lm: Landmark) -> String? {
        switch lm.kind {
        case "door": return "door — not fitted"
        case "window": return "window — not fitted"
        default: break
        }
        if !(lm.w > 0 && lm.h > 0 && lm.d > 0) { return "flat marker — not fitted" }
        return nil
    }

    enum Pick { case none(String), found(Int, outside: Bool) }

    static func choosePatch(_ lm: Landmark, tris: Tris, patches: [Patch]) -> Pick {
        if let r = skipReason(lm) { return .none(r) }
        let hw = lm.w / 2, hd = lm.d / 2
        func inside(_ c: SIMD3<Double>, _ m: Double) -> Bool { abs(c.x - lm.x) <= hw + m && abs(c.z - lm.z) <= hd + m }
        if !tris.centroids.contains(where: { inside($0, searchMargin) }) { return .none("no mesh near it") }
        // The patch that overlaps the box most; failing that, the largest one around it.
        var best: (index: Int, score: Double)?
        var nearest: (index: Int, area: Double)?
        for (i, p) in patches.enumerated() {
            var overlap = 0.0, around = 0.0
            for t in p.tris {
                let c = tris.centroids[t]
                if inside(c, overlapMargin) { overlap += tris.areas[t] }
                if inside(c, searchMargin) { around += tris.areas[t] }
            }
            if overlap > 0, overlap > (best?.score ?? 0) { best = (i, overlap) }
            if around > 0, around > (nearest?.area ?? 0) { nearest = (i, around) }
        }
        if let b = best { return .found(b.index, outside: false) }
        if let n = nearest { return .found(n.index, outside: true) }
        return .none("no flat surface found")
    }

    /// `Seat 1 B`, `Seat 1 C`, ...: the first letters from B whose names are not taken, always on the base name, so a
    /// part of `Seat 1 B` is `Seat 1 C`, not `Seat 1 B B`.
    static func partNames(_ name: String, count: Int, taken: inout Set<String>) -> [String] {
        let base = RoomScanFitter.partBaseName(name)
        var out: [String] = []
        var letter = UnicodeScalar("B").value
        while out.count < count && letter <= UnicodeScalar("Z").value {
            let n = "\(base) \(Character(UnicodeScalar(letter)!))"
            if !taken.contains(n) { out.append(n); taken.insert(n) }
            letter += 1
        }
        return out
    }

    static func fitOne(_ lm: Landmark, pick: Pick, tris: Tris, patches: [Patch], patchOf: [Int], others: Set<Int>,
                       siblings: [(lm: Landmark, before: Bool)] = [], taken: inout Set<String>) -> Proposal {
        let cur = FitBox(lm)
        var out = Proposal(landmarkID: lm.id, name: lm.name, kind: lm.kind, current: cur, proposed: nil, change: .none,
                           reason: nil, supportArea: 0)
        guard case .found(let pickIndex, let outside) = pick else {
            if case .none(let r) = pick { out.reason = r }
            return out
        }
        let hw = lm.w / 2, hd = lm.d / 2
        func inside(_ c: SIMD3<Double>) -> Bool { abs(c.x - lm.x) <= hw && abs(c.z - lm.z) <= hd }
        // With siblings: a triangle is this landmark's when its box is the nearest (then the nearest centre, then the
        // earlier landmark).
        func distance(_ l: Landmark, _ c: SIMD3<Double>) -> (box: Double, centre: Double) {
            let dx = max(0, abs(c.x - l.x) - l.w / 2), dz = max(0, abs(c.z - l.z) - l.d / 2)
            return ((dx * dx + dz * dz).squareRoot(), ((c.x - l.x) * (c.x - l.x) + (c.z - l.z) * (c.z - l.z)).squareRoot())
        }
        func owns(_ c: SIMD3<Double>) -> Bool {
            if siblings.isEmpty { return true }
            let mine = distance(lm, c)
            for s in siblings {
                let o = distance(s.lm, c)
                if o.box < mine.box - 1e-9 { return false }
                if abs(o.box - mine.box) <= 1e-9 && (o.centre < mine.centre - 1e-9 || (abs(o.centre - mine.centre) <= 1e-9 && s.before)) {
                    return false
                }
            }
            return true
        }
        let patch = patches[pickIndex]
        let top = topHeight(patch.tris, tris)
        // The top: the patch's triangles at that height, and other flat triangles at that height inside the box and
        // next to the patch (a bumpy top can fall apart into pieces), never from a patch another landmark picked.
        var topTris = patch.tris.filter { abs(tris.centroids[$0].y - top) <= topBand && owns(tris.centroids[$0]) }
        let candidates = tris.centroids.indices.filter { t in
            let c = tris.centroids[t]
            return tris.flat[t] && patchOf[t] != pickIndex && !others.contains(patchOf[t]) && abs(c.y - top) <= topBand && inside(c)
                && owns(c)
        }
        if !topTris.isEmpty {
            topTris += tris.grow(from: topTris, candidates: candidates, reach: joinCells * tris.localCell(topTris))
        }
        let area = topTris.reduce(0) { $0 + tris.areas[$1] }
        guard area >= minSupportArea, let ext = tris.extent(topTris) else {
            if let s = siblings.first(where: { distance($0.lm, SIMD3(lm.x, 0, lm.z)).box == 0 }) ?? siblings.first {
                out.reason = "same surface as \(s.lm.name) — nothing left to fit; remove it if it is a copy"
            } else {
                out.reason = "no flat surface found"
            }
            return out
        }
        let refined = weightedHeight(topTris, tris)
        let bottom = min(max(0, cur.bottom), refined - 0.02)
        let shape = Raster(topTris, tris: tris, cell: tris.localCell(topTris)).shape()
        out.fill = shape.fill
        out.supportArea = area
        if shape.rects.count >= 2 {
            let boxes = shape.rects.map { box($0, top: refined, bottom: bottom, room: tris.room) }
            out.proposed = boxes[0]
            out.parts = zip(partNames(lm.name, count: boxes.count - 1, taken: &taken), boxes.dropFirst()).map { Part(name: $0, box: $1) }
            out.change = .big
            out.reason = splitReason(shape.rects)
            return out
        }
        let room = tris.room
        var lo = ext.lo, hi = ext.hi
        // A side shared with a sibling box stays where it is or moves back from it, never further in: otherwise the
        // shared mesh at the seam (and the quarter-cell growth) would push it a little further on every fit.
        for s in siblings {
            let gx = abs(lm.x - s.lm.x) - (lm.w + s.lm.w) / 2, gz = abs(lm.z - s.lm.z) - (lm.d + s.lm.d) / 2
            if gz >= gx {
                if lm.z <= s.lm.z { hi.y = min(hi.y, max(cur.z + cur.d / 2, s.lm.z - s.lm.d / 2)) }
                else { lo.y = max(lo.y, min(cur.z - cur.d / 2, s.lm.z + s.lm.d / 2)) }
            } else {
                if lm.x <= s.lm.x { hi.x = min(hi.x, max(cur.x + cur.w / 2, s.lm.x - s.lm.w / 2)) }
                else { lo.x = max(lo.x, min(cur.x - cur.w / 2, s.lm.x + s.lm.w / 2)) }
            }
        }
        let prop = box((lo: lo, hi: hi), top: refined, bottom: bottom, room: room)
        out.proposed = prop

        let c = cur, p = prop
        func cm(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        let same = [c.x - p.x, c.z - p.z, c.top - p.top, c.w - p.w, c.d - p.d, c.bottom - p.bottom].allSatisfy { abs(cm($0)) < unchanged }
        if same {
            out.change = .none
            out.reason = "already matches the mesh"
        } else if outside {
            out.change = .big
            out.reason = "the nearest flat surface is outside it"
        } else if !RoomMath.isSurface(lm) {
            out.change = .big
            out.reason = "marked by hand, not a scanned table or seat"
        } else {
            let small = abs(p.top - c.top) <= smallTop + 1e-9 && hypot(p.x - c.x, p.z - c.z) <= smallMove + 1e-9
                && abs(p.w - c.w) <= smallSide * c.w + 1e-9 && abs(p.d - c.d) <= smallSide * c.d + 1e-9
            out.change = small ? .small : .big
        }
        return out
    }

    /// `splits into 2 boxes (L shape)`, `splits into 3 boxes (U shape)` (both others on the same side of the largest),
    /// `splits into 3 boxes (T shape)` otherwise.
    static func splitReason(_ r: [Rect]) -> String {
        guard r.count == 3 else { return "splits into \(r.count) boxes (L shape)" }
        let m = r[0]
        func side(_ o: Rect) -> Int {
            if o.hi.y <= m.lo.y + 1e-9 { return 0 }
            if o.lo.y >= m.hi.y - 1e-9 { return 1 }
            if o.hi.x <= m.lo.x + 1e-9 { return 2 }
            return 3
        }
        let a = side(r[1]), b = side(r[2])
        let u = a == b && (a < 2 ? abs(r[1].mid.x - r[2].mid.x) > 1e-9 : abs(r[1].mid.y - r[2].mid.y) > 1e-9)
        return "splits into 3 boxes (\(u ? "U" : "T") shape)"
    }

    /// A box standing between `bottom` and `top` over an x / z rectangle (`lo.y` / `hi.y` are z), clipped to the room.
    static func box(_ r: (lo: SIMD2<Double>, hi: SIMD2<Double>), top: Double, bottom: Double, room: RoomSize) -> FitBox {
        let x0 = max(0, r.lo.x), x1 = min(room.width, r.hi.x)
        let z0 = max(0, r.lo.y), z1 = min(room.depth, r.hi.y)
        return FitBox(x: (x0 + x1) / 2, y: (top + bottom) / 2, z: (z0 + z1) / 2, w: max(0, x1 - x0), h: top - bottom, d: max(0, z1 - z0))
    }

    static func box(_ r: Rect, top: Double, bottom: Double, room: RoomSize) -> FitBox {
        box((lo: r.lo, hi: r.hi), top: top, bottom: bottom, room: room)
    }

    static func newSurfaces(tris: Tris, patches: [Patch], used: Set<Int>, landmarks: [Landmark],
                            fitted: [(box: FitBox, seat: Bool)], taken: inout Set<String>) -> [NewSurface] {
        // Footprints that count as covering: every landmark with a volume (doors and windows aside) and every proposal.
        let volumes = landmarks.filter { skipReason($0) == nil }
        let boxes = volumes.map(FitBox.init) + fitted.map(\.box)
        let seats = volumes.filter { $0.kind == "seat" || ($0.kind == nil && $0.name.hasPrefix("Seat ")) }.map(FitBox.init)
            + fitted.filter(\.seat).map(\.box)
        var found: [(boxes: [FitBox], area: Double)] = []
        // Each unused patch's top; neighbouring patches at the same height (within reach, as for a landmark's top) are
        // one surface.
        var tops: [Int: (top: Double, tris: [Int])] = [:]
        for (i, p) in patches.enumerated() where !used.contains(i) {
            let top = topHeight(p.tris, tris)
            guard top >= newMinTop, top <= newMaxTop else { continue }
            tops[i] = (top, p.tris.filter { abs(tris.centroids[$0].y - top) <= topBand })
        }
        var grouped = Set<Int>()
        var patchOf: [Int: Int] = [:]
        for (i, t) in tops { for x in t.tris { patchOf[x] = i } }
        for i in tops.keys.sorted() where !grouped.contains(i) {
            let (top, seed) = tops[i]!
            grouped.insert(i)
            let others = tops.keys.sorted().filter { !grouped.contains($0) && abs(tops[$0]!.top - top) <= topBand }
            let joined = tris.grow(from: seed, candidates: others.flatMap { tops[$0]!.tris }, reach: joinCells * tris.localCell(seed))
            let members = Set(joined.compactMap { patchOf[$0] })
            grouped.formUnion(members)
            let topTris = (seed + members.sorted().flatMap { tops[$0]!.tris }).sorted()
            let area = topTris.reduce(0) { $0 + tris.areas[$1] }
            guard area >= newMinArea, let ext = tris.extent(topTris) else { continue }
            var covered = 0.0
            for t in topTris {
                let c = tris.centroids[t]
                if boxes.contains(where: { abs(c.x - $0.x) <= $0.w / 2 + 0.05 && abs(c.z - $0.z) <= $0.d / 2 + 0.05 }) {
                    covered += tris.areas[t]
                }
            }
            guard covered < coveredShare * area else { continue }
            let h = weightedHeight(topTris, tris)
            let isBack = seats.contains { seat in
                guard h > seat.top + 0.05 else { return false }
                var near = 0.0
                for t in topTris {
                    let c = tris.centroids[t]
                    if abs(c.x - seat.x) <= seat.w / 2 + searchMargin && abs(c.z - seat.z) <= seat.d / 2 + searchMargin { near += tris.areas[t] }
                }
                return near >= coveredShare * area
            }
            guard !isBack else { continue }
            let shape = Raster(topTris, tris: tris, cell: tris.localCell(topTris)).shape()
            if shape.rects.count >= 2 {
                found.append((shape.rects.map { box($0, top: h, bottom: 0, room: tris.room) }, area))
            } else {
                found.append(([box((lo: ext.lo, hi: ext.hi), top: h, bottom: 0, room: tris.room)], area))
            }
        }
        found.sort { a, b in
            let p = a.boxes[0], q = b.boxes[0]
            if p.z != q.z { return p.z < q.z }
            if p.x != q.x { return p.x < q.x }
            return p.y < q.y
        }
        return found.map { f in
            let kind = f.boxes[0].top < seatBelow ? "seat" : "table"
            let name = freeName(kind == "seat" ? "Seat" : "Table", taken: taken)
            taken.insert(name)
            let parts = zip(partNames(name, count: f.boxes.count - 1, taken: &taken), f.boxes.dropFirst()).map { Part(name: $0, box: $1) }
            return NewSurface(name: name, kind: kind, box: f.boxes[0], supportArea: f.area, parts: parts)
        }
    }

    /// The smallest `Title N` (N ≥ 1) not in `taken`.
    public static func freeName(_ title: String, taken: Set<String>) -> String {
        var n = 1
        while taken.contains("\(title) \(n)") { n += 1 }
        return "\(title) \(n)"
    }

    /// The strongest height of some flat triangles: area histogram in `heightBin` bins, summed over three neighbours.
    static func topHeight(_ ts: [Int], _ tris: Tris) -> Double {
        var bins: [Int: Double] = [:]
        for t in ts { bins[Int((tris.centroids[t].y / heightBin).rounded()), default: 0] += tris.areas[t] }
        var bestK = 0, bestA = -1.0
        for k in bins.keys.sorted() {
            let a = (bins[k - 1] ?? 0) + bins[k]! + (bins[k + 1] ?? 0)
            if a > bestA { bestA = a; bestK = k }
        }
        return Double(bestK) * heightBin
    }

    /// Area-weighted mean centroid height.
    static func weightedHeight(_ ts: [Int], _ tris: Tris) -> Double {
        var s = 0.0, a = 0.0
        for t in ts { s += tris.centroids[t].y * tris.areas[t]; a += tris.areas[t] }
        return a > 0 ? s / a : 0
    }

    // MARK: shape

    /// An x / z rectangle in metres (`lo.y` / `hi.y` are z).
    struct Rect: Hashable {
        var lo: SIMD2<Double>, hi: SIMD2<Double>
        var mid: SIMD2<Double> { (lo + hi) / 2 }
    }

    /// Some flat triangles drawn onto a grid of `g` (x, z), one empty cell of padding round it.
    struct Raster {
        let g: Double
        let ox: Double, oz: Double
        let nx: Int, nz: Int
        var on: [Bool]

        init(_ ts: [Int], tris: Tris, cell: Double) {
            g = max(cell, 0.01)
            var lo = SIMD2<Double>(.infinity, .infinity), hi = SIMD2<Double>(-.infinity, -.infinity)
            for t in ts {
                for e in 0..<3 {
                    let v = tris.vertex(tris.indices[3 * t + e])
                    lo = simd_min(lo, SIMD2(v.x, v.z)); hi = simd_max(hi, SIMD2(v.x, v.z))
                }
            }
            if ts.isEmpty { lo = .zero; hi = .zero }
            ox = lo.x - g; oz = lo.y - g
            nx = Int(((hi.x - lo.x) / g).rounded(.up)) + 2
            nz = Int(((hi.y - lo.y) / g).rounded(.up)) + 2
            on = [Bool](repeating: false, count: nx * nz)
            for t in ts {
                let a = tris.vertex(tris.indices[3 * t]), b = tris.vertex(tris.indices[3 * t + 1]), c = tris.vertex(tris.indices[3 * t + 2])
                let p = [SIMD2(a.x, a.z), SIMD2(b.x, b.z), SIMD2(c.x, c.z)]
                let m = (p[0] + p[1] + p[2]) / 3
                mark(m.x, m.y)
                let i0 = max(0, Int(((min(p[0].x, p[1].x, p[2].x) - ox) / g).rounded(.down)))
                let i1 = min(nx - 1, Int(((max(p[0].x, p[1].x, p[2].x) - ox) / g).rounded(.down)))
                let j0 = max(0, Int(((min(p[0].y, p[1].y, p[2].y) - oz) / g).rounded(.down)))
                let j1 = min(nz - 1, Int(((max(p[0].y, p[1].y, p[2].y) - oz) / g).rounded(.down)))
                guard i0 <= i1, j0 <= j1 else { continue }
                func cross(_ u: SIMD2<Double>, _ v: SIMD2<Double>, _ w: SIMD2<Double>) -> Double {
                    (v.x - u.x) * (w.y - u.y) - (v.y - u.y) * (w.x - u.x)
                }
                for i in i0...i1 {
                    for j in j0...j1 {
                        let q = SIMD2(ox + (Double(i) + 0.5) * g, oz + (Double(j) + 0.5) * g)
                        let d0 = cross(p[0], p[1], q), d1 = cross(p[1], p[2], q), d2 = cross(p[2], p[0], q)
                        if (d0 >= 0 && d1 >= 0 && d2 >= 0) || (d0 <= 0 && d1 <= 0 && d2 <= 0) { on[i * nz + j] = true }
                    }
                }
            }
        }

        mutating func mark(_ x: Double, _ z: Double) {
            let i = Int(((x - ox) / g).rounded(.down)), j = Int(((z - oz) / g).rounded(.down))
            if i >= 0, i < nx, j >= 0, j < nz { on[i * nz + j] = true }
        }

        func at(_ i: Int, _ j: Int) -> Bool { i >= 0 && i < nx && j >= 0 && j < nz && on[i * nz + j] }

        /// One dilation then one erosion (4-neighbours): small holes and nicks close, the outline stays.
        func closed() -> Raster {
            var d = self
            for i in 0..<nx { for j in 0..<nz { d.on[i * nz + j] = at(i, j) || at(i - 1, j) || at(i + 1, j) || at(i, j - 1) || at(i, j + 1) } }
            var e = d
            for i in 0..<nx { for j in 0..<nz { e.on[i * nz + j] = d.at(i, j) && d.at(i - 1, j) && d.at(i + 1, j) && d.at(i, j - 1) && d.at(i, j + 1) } }
            return e
        }

        /// The fill of the bounding rectangle and, when it is below `splitFill`, the parts (largest first; a single
        /// rectangle or none means no split).
        func shape() -> (fill: Double, rects: [Rect]) {
            let r = closed()
            var count = 0, i0 = Int.max, i1 = -1, j0 = Int.max, j1 = -1
            for i in 0..<nx { for j in 0..<nz where r.on[i * nz + j] { count += 1; i0 = min(i0, i); i1 = max(i1, i); j0 = min(j0, j); j1 = max(j1, j) } }
            guard count > 0 else { return (0, []) }
            let fill = Double(count) / Double((i1 - i0 + 1) * (j1 - j0 + 1))
            guard fill < LandmarkFit.splitFill else { return (fill, []) }
            var cells: [(i0: Int, i1: Int, j0: Int, j1: Int)] = []
            var taken = [Bool](repeating: false, count: nx * nz)
            while cells.count < LandmarkFit.maxParts, let found = r.bestRectangle(taken: taken) {
                let b = r.trimmed(found, taken: taken)
                let w = Double(b.i1 - b.i0 + 1) * g, d = Double(b.j1 - b.j0 + 1) * g
                guard min(w, d) >= LandmarkFit.minPartSide, w * d >= LandmarkFit.minPartArea else { break }
                cells.append(b)
                for i in b.i0...b.i1 { for j in b.j0...b.j1 { taken[i * nz + j] = true } }
            }
            guard cells.count >= 2 else { return (fill, []) }
            // Grow every outer side by the clustering compensation; sides shared with another part stay.
            let grow = LandmarkFit.edgeGrowth * g
            let rects = cells.enumerated().map { k, b -> Rect in
                func touches(_ f: (_ o: (i0: Int, i1: Int, j0: Int, j1: Int)) -> Bool) -> Bool {
                    cells.enumerated().contains { $0.offset != k && f($0.element) }
                }
                let ov = { (o: (i0: Int, i1: Int, j0: Int, j1: Int)) in o.j0 <= b.j1 && o.j1 >= b.j0 }
                let oh = { (o: (i0: Int, i1: Int, j0: Int, j1: Int)) in o.i0 <= b.i1 && o.i1 >= b.i0 }
                let left = touches { $0.i1 == b.i0 - 1 && ov($0) }, right = touches { $0.i0 == b.i1 + 1 && ov($0) }
                let front = touches { $0.j1 == b.j0 - 1 && oh($0) }, back = touches { $0.j0 == b.j1 + 1 && oh($0) }
                return Rect(lo: SIMD2(ox + Double(b.i0) * g - (left ? 0 : grow), oz + Double(b.j0) * g - (front ? 0 : grow)),
                            hi: SIMD2(ox + Double(b.i1 + 1) * g + (right ? 0 : grow), oz + Double(b.j1 + 1) * g + (back ? 0 : grow)))
            }
            return (fill, rects)
        }

        /// `b` with every side moved in while its row or column of cells is less than `trimShare` occupied (the tolerance of
        /// `partFull` lets a part take a half-empty edge row, e.g. the start of the other arm of an L).
        func trimmed(_ b: (i0: Int, i1: Int, j0: Int, j1: Int), taken: [Bool]) -> (i0: Int, i1: Int, j0: Int, j1: Int) {
            var r = b
            func share(_ is_: ClosedRange<Int>, _ js: ClosedRange<Int>) -> Double {
                var n = 0, k = 0
                for i in is_ { for j in js { k += 1; if on[i * nz + j] && !taken[i * nz + j] { n += 1 } } }
                return k == 0 ? 1 : Double(n) / Double(k)
            }
            var moved = true
            while moved {
                moved = false
                if r.i1 > r.i0, share(r.i0...r.i0, r.j0...r.j1) < LandmarkFit.trimShare { r.i0 += 1; moved = true }
                if r.i1 > r.i0, share(r.i1...r.i1, r.j0...r.j1) < LandmarkFit.trimShare { r.i1 -= 1; moved = true }
                if r.j1 > r.j0, share(r.i0...r.i1, r.j0...r.j0) < LandmarkFit.trimShare { r.j0 += 1; moved = true }
                if r.j1 > r.j0, share(r.i0...r.i1, r.j1...r.j1) < LandmarkFit.trimShare { r.j1 -= 1; moved = true }
            }
            return r
        }

        /// The rectangle (cells, inclusive) with the most occupied cells among those at least `partFull` occupied and
        /// with no cell in `taken`; ties: the first in x then z order. A summed-area table makes each test O(1).
        func bestRectangle(taken: [Bool]) -> (i0: Int, i1: Int, j0: Int, j1: Int)? {
            let w = nz + 1
            var occ = [Int](repeating: 0, count: (nx + 1) * w), tk = occ
            for i in 0..<nx {
                for j in 0..<nz {
                    let k = (i + 1) * w + j + 1
                    occ[k] = (on[i * nz + j] && !taken[i * nz + j] ? 1 : 0) + occ[k - w] + occ[k - 1] - occ[k - w - 1]
                    tk[k] = (taken[i * nz + j] ? 1 : 0) + tk[k - w] + tk[k - 1] - tk[k - w - 1]
                }
            }
            func sum(_ t: [Int], _ i0: Int, _ i1: Int, _ j0: Int, _ j1: Int) -> Int {
                t[(i1 + 1) * w + j1 + 1] - t[i0 * w + j1 + 1] - t[(i1 + 1) * w + j0] + t[i0 * w + j0]
            }
            var best: (count: Int, r: (i0: Int, i1: Int, j0: Int, j1: Int))?
            for i0 in 0..<nx {
                for i1 in i0..<nx {
                    for j0 in 0..<nz {
                        for j1 in j0..<nz {
                            let n = sum(occ, i0, i1, j0, j1)
                            guard n > (best?.count ?? 0) else { continue }
                            let cells = (i1 - i0 + 1) * (j1 - j0 + 1)
                            guard Double(n) >= LandmarkFit.partFull * Double(cells), sum(tk, i0, i1, j0, j1) == 0 else { continue }
                            best = (n, (i0, i1, j0, j1))
                        }
                    }
                }
            }
            return best?.r
        }
    }

    // MARK: mesh helpers

    struct Patch { var tris: [Int] }

    /// Per-triangle centroid, area and whether it is flat (facing up), plus the estimated clustering cell.
    struct Tris {
        let room: RoomSize
        let positions: [Float]
        let indices: [UInt32]
        var centroids: [SIMD3<Double>] = []
        var areas: [Double] = []
        var flat: [Bool] = []
        var cell: Double = RoomMesh.startCell

        init(_ m: RoomMesh) {
            room = m.room; positions = m.positions; indices = m.indices
            let n = m.triangleCount
            centroids.reserveCapacity(n); areas.reserveCapacity(n); flat.reserveCapacity(n)
            var edges: [Double] = []
            edges.reserveCapacity(3 * n)
            for t in 0..<n {
                let a = vertex(indices[3 * t]), b = vertex(indices[3 * t + 1]), c = vertex(indices[3 * t + 2])
                let nrm = simd_cross(b - a, c - a)
                let len = simd_length(nrm)
                centroids.append((a + b + c) / 3)
                areas.append(len / 2)
                let cy = (a.y + b.y + c.y) / 3
                flat.append(len > 1e-12 && nrm.y / len >= flatNormalY && cy >= minPatchY && cy <= maxPatchY)
                edges += [simd_length(b - a), simd_length(c - b), simd_length(a - c)]
            }
            if !edges.isEmpty {
                edges.sort()
                cell = edges[edges.count / 2]
            }
        }

        func vertex(_ i: UInt32) -> SIMD3<Double> {
            let k = Int(i) * 3
            return SIMD3(Double(positions[k]), Double(positions[k + 1]), Double(positions[k + 2]))
        }

        /// Connected flat patches: flat triangles sharing an edge, with centroid heights within `joinStep`.
        /// Deterministic: patches in order of their first triangle, triangles in index order.
        func flatPatches() -> [Patch] {
            let n = flat.count
            var parent = Array(0..<n)
            func find(_ i: Int) -> Int {
                var r = i
                while parent[r] != r { r = parent[r] }
                var j = i
                while parent[j] != r { let nx = parent[j]; parent[j] = r; j = nx }
                return r
            }
            var byEdge: [UInt64: Int] = [:]
            for t in 0..<n where flat[t] {
                for e in 0..<3 {
                    let a = indices[3 * t + e], b = indices[3 * t + (e + 1) % 3]
                    let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
                    if let o = byEdge[key] {
                        if abs(centroids[o].y - centroids[t].y) <= joinStep {
                            let ra = find(o), rb = find(t)
                            if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
                        }
                    } else {
                        byEdge[key] = t
                    }
                }
            }
            var groups: [Int: Int] = [:]
            var out: [Patch] = []
            for t in 0..<n where flat[t] {
                let r = find(t)
                if let g = groups[r] { out[g].tris.append(t) } else { groups[r] = out.count; out.append(Patch(tris: [t])) }
            }
            return out
        }

        /// The candidates reachable from `seed` in steps of at most `reach` (a candidate joins when its centroid is that
        /// close to a vertex already in), in index order.
        func grow(from seed: [Int], candidates: [Int], reach: Double) -> [Int] {
            guard !candidates.isEmpty, reach > 0 else { return [] }
            struct Key: Hashable { var i: Int, j: Int }
            var buckets: [Key: [SIMD2<Double>]] = [:]
            func key(_ x: Double, _ z: Double) -> Key { Key(i: Int((x / reach).rounded(.down)), j: Int((z / reach).rounded(.down))) }
            func add(_ t: Int) {
                for e in 0..<3 {
                    let v = vertex(indices[3 * t + e])
                    buckets[key(v.x, v.z), default: []].append(SIMD2(v.x, v.z))
                }
            }
            seed.forEach(add)
            var left = candidates, joined: [Int] = []
            var changed = true
            while changed {
                changed = false
                var rest: [Int] = []
                for t in left {
                    let c = centroids[t], k = key(c.x, c.z)
                    var hit = false
                    search: for di in -1...1 {
                        for dj in -1...1 {
                            for p in buckets[Key(i: k.i + di, j: k.j + dj)] ?? [] where simd_distance(p, SIMD2(c.x, c.z)) <= reach {
                                hit = true
                                break search
                            }
                        }
                    }
                    if hit { joined.append(t); add(t); changed = true } else { rest.append(t) }
                }
                left = rest
            }
            return joined.sorted()
        }

        /// The median edge length of some triangles (the clustering cell where they are), else the whole mesh's.
        func localCell(_ ts: [Int]) -> Double {
            var e: [Double] = []
            e.reserveCapacity(3 * ts.count)
            for t in ts {
                let a = vertex(indices[3 * t]), b = vertex(indices[3 * t + 1]), c = vertex(indices[3 * t + 2])
                e += [simd_length(b - a), simd_length(c - b), simd_length(a - c)]
            }
            guard !e.isEmpty else { return cell }
            e.sort()
            return e[e.count / 2]
        }

        /// The x / z extent of some triangles' vertices, trimmed by `trim` at each end and grown by `edgeGrowth` cells.
        /// `lo.y` / `hi.y` hold z.
        func extent(_ ts: [Int]) -> (lo: SIMD2<Double>, hi: SIMD2<Double>)? {
            var seen = Set<UInt32>()
            var xs: [Double] = [], zs: [Double] = []
            for t in ts {
                for e in 0..<3 {
                    let i = indices[3 * t + e]
                    guard seen.insert(i).inserted else { continue }
                    let v = vertex(i)
                    xs.append(v.x); zs.append(v.z)
                }
            }
            guard xs.count >= 3 else { return nil }
            xs.sort(); zs.sort()
            let k = Int((Double(xs.count - 1) * trim).rounded())
            let g = edgeGrowth * localCell(ts)
            return (SIMD2(xs[k] - g, zs[k] - g), SIMD2(xs[xs.count - 1 - k] + g, zs[zs.count - 1 - k] + g))
        }
    }
}
