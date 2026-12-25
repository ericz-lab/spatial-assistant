// Text the Mac console's `Fit landmarks to mesh` panel shows (docs/protocol.md "按网格校正地标"), so the AI reading a
// screenshot can tell what each Apply would do. Pure functions of LandmarkFit's results; tested in LandmarkFitTests.

import Foundation

public enum LandmarkFitText {
    static func m(_ v: Double) -> String { String(format: "%.2f", v) }
    static func size(_ b: FitBox) -> String { "\(m(b.w))×\(m(b.d))" }

    /// The button's title.
    public static let button = "Fit landmarks to mesh"

    /// Why the button is disabled, or nil when it can be used: no mesh, still loading, or it could not be loaded.
    public static func unavailable(hasInfo: Bool, loaded: Bool, failure: String?) -> String? {
        if !hasInfo { return "No room mesh yet — send one from the headset (Send room mesh)" }
        if let failure, !loaded { return "The room mesh could not be loaded (\(failure))" }
        if !loaded { return "The room mesh is still loading" }
        return nil
    }

    /// One row's change, e.g. `top 0.35 → 0.34 m · moves 0.02 m · 1.20×0.65 → 1.10×0.59 m`. Nil without a proposal.
    public static func change(_ p: LandmarkFit.Proposal) -> String? {
        guard let n = p.proposed else { return nil }
        let c = p.current
        var parts = ["top \(m(c.top)) → \(m(n.top)) m", "moves \(m(p.move)) m", "\(size(c)) → \(size(n)) m"]
        if abs(n.bottom - c.bottom) >= 0.005 { parts.insert("bottom \(m(c.bottom)) → \(m(n.bottom)) m", at: 1) }
        return parts.joined(separator: " · ")
    }

    /// The row's tag: `small change`, `big change — check in the 3D view` (with why, when that is not just its size),
    /// or why nothing is proposed.
    public static func tag(_ p: LandmarkFit.Proposal) -> String {
        switch p.change {
        case .small: return "small change"
        case .big:
            if !p.parts.isEmpty, let r = p.reason { return "big change — \(r) — check in the 3D view" }
            let base = "big change — check in the 3D view"
            return p.reason.map { "\(base) (\($0))" } ?? base
        case .none: return p.reason ?? "nothing to change"
        }
    }

    /// A split's extra boxes, one line each: `+ Seat 1 B: 1.00×0.80 m, top 0.39 m (new landmark)`.
    public static func parts(_ p: LandmarkFit.Proposal) -> [String] {
        p.parts.map { "+ \($0.name): \(size($0.box)) m, top \(m($0.box.top)) m (new landmark)" }
    }

    /// What one Apply of a split does: `One Apply resizes Seat 1 and adds Seat 1 B · Undo takes them back one at a
    /// time, Seat 1 B first`. Nil when it does not split.
    public static func splitNote(_ p: LandmarkFit.Proposal) -> String? {
        guard !p.parts.isEmpty else { return nil }
        let names = p.parts.map(\.name)
        return "One Apply resizes \(p.name) and adds \(list(names)) · Undo takes them back one at a time, \(names.last!) first"
    }

    /// A new surface's extra boxes, one line each: `+ Seat 2 B: 0.90×0.60 m`.
    public static func parts(_ s: LandmarkFit.NewSurface) -> [String] {
        s.parts.map { "+ \($0.name): \(size($0.box)) m" }
    }

    static func list(_ xs: [String]) -> String {
        xs.count <= 1 ? (xs.first ?? "") : xs.dropLast().joined(separator: ", ") + " and " + xs.last!
    }

    /// The flat area the proposal stands on, e.g. `0.81 m² of flat mesh`.
    public static func support(_ p: LandmarkFit.Proposal) -> String? {
        p.proposed == nil ? nil : "\(m(p.supportArea)) m² of flat mesh"
    }

    /// Everything about one row in one line, for its accessibility label.
    public static func accessibility(_ p: LandmarkFit.Proposal) -> String {
        ([p.name, change(p), tag(p)].compactMap { $0 } + parts(p) + [splitNote(p)].compactMap { $0 }).joined(separator: ", ")
    }

    /// `Apply the change to Table 1`.
    public static func applyLabel(_ p: LandmarkFit.Proposal) -> String { "Apply the change to \(p.name)" }

    /// A new surface's line, e.g. `top 0.32 m · 2.00×0.50 m · 0.58 m² of flat mesh, no landmark there`.
    public static func newSurface(_ s: LandmarkFit.NewSurface) -> String {
        "top \(m(s.box.top)) m · \(size(s.box)) m · \(m(s.supportArea)) m² of flat mesh, no landmark there"
    }

    /// `Add as Table 3`; `Add as Seat 2 and Seat 2 B` for a surface in parts.
    public static func addButton(_ s: LandmarkFit.NewSurface) -> String { "Add as \(list([s.name] + s.parts.map(\.name)))" }

    /// `Apply all small changes (2)`.
    public static func applyAll(_ r: LandmarkFit.Result) -> String {
        "Apply all small changes (\(r.proposals.filter { $0.change == .small }.count))"
    }

    /// The panel's summary, e.g. `6 landmarks: 2 small changes, 1 big change, 3 with nothing to apply · 1 new surface`.
    public static func summary(_ r: LandmarkFit.Result) -> String {
        func n(_ k: Int, _ w: String, _ ws: String) -> String { "\(k) \(k == 1 ? w : ws)" }
        let small = r.proposals.filter { $0.change == .small }.count
        let big = r.proposals.filter { $0.change == .big }.count
        let none = r.proposals.count - small - big
        if r.proposals.isEmpty { return "No landmarks yet · " + n(r.newSurfaces.count, "new surface", "new surfaces") }
        return "\(n(r.proposals.count, "landmark", "landmarks")): \(n(small, "small change", "small changes")), "
            + "\(n(big, "big change", "big changes")), \(none) with nothing to apply · "
            + n(r.newSurfaces.count, "new surface", "new surfaces")
    }
}
