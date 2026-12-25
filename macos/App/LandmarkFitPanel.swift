// `Fit landmarks to mesh` (docs/protocol.md "按网格校正地标"): the panel in the middle column that lists, per landmark,
// what RoomCore's LandmarkFit proposes from the room mesh (as text from LandmarkFitText), with Apply buttons that send
// `landmark.update`, `Add as …` buttons for flat surfaces no landmark covers (`landmark.add`), and Undo. While it is
// open the 3D view draws every proposal as an orange box (`FitOverlay`); the row under the mouse, or the one clicked,
// is drawn thicker and filled. The fit is worked out off the main thread and again whenever the landmarks or the mesh
// change (so after an Apply the list shows what is left).

import RoomCore
import SwiftUI

/// What the 3D view draws for an open fit panel.
struct FitOverlay: Equatable {
    struct Box: Equatable {
        var id: String
        var title: String
        var box: FitBox
        /// A new landmark (always labelled).
        var isNew: Bool
        /// Labelled even when not highlighted.
        var labelled = false
    }
    var boxes: [Box]
    var highlight: String?

    var key: String { boxes.map { "\($0.id)\($0.box)" }.joined() + "|\(highlight ?? "")" }
}

@MainActor
@Observable
final class LandmarkFitModel {
    var isOpen = false
    private(set) var result: LandmarkFit.Result?
    private(set) var computing = false
    /// The row under the mouse, and the one clicked (the hovered one wins for the highlight).
    var hovered: String?
    var selected: String?
    @ObservationIgnored private var inputKey: String?
    @ObservationIgnored private var pendingKey: String?

    var highlight: String? { hovered ?? selected }

    /// Work the fit out again when the panel is open and the landmarks or the mesh changed.
    func refresh(state: RoomState?, mesh: RoomMesh?, meshID: String?) {
        guard isOpen, let state, let mesh, let meshID else {
            if !isOpen || mesh == nil { result = nil; inputKey = nil }
            return
        }
        let landmarks = state.landmarks
        let key = meshID + "|\(landmarks)"
        guard key != inputKey, key != pendingKey else { return }
        pendingKey = key
        computing = true
        Task {
            let r = await Task.detached(priority: .userInitiated) { LandmarkFit.fit(mesh: mesh, landmarks: landmarks) }.value
            guard pendingKey == key else { return }
            pendingKey = nil
            inputKey = key
            result = r
            computing = false
            if let s = selected, !r.proposals.contains(where: { $0.id == s }), !r.newSurfaces.contains(where: { $0.id == s }) { selected = nil }
        }
    }

    func close() {
        isOpen = false
        result = nil
        inputKey = nil
        pendingKey = nil
        computing = false
        hovered = nil
        selected = nil
    }

    var overlay: FitOverlay? {
        guard isOpen, let r = result else { return nil }
        var boxes: [FitOverlay.Box] = []
        for p in r.proposals where p.change != .none {
            guard let b = p.proposed else { continue }
            // A split's boxes are all named (the original keeps its name, the parts are new landmarks).
            boxes.append(.init(id: p.id, title: p.parts.isEmpty ? "\(p.name) fitted" : p.name, box: b, isNew: false, labelled: !p.parts.isEmpty))
            for part in p.parts { boxes.append(.init(id: p.id, title: "\(part.name) (new)", box: part.box, isNew: true)) }
        }
        for s in r.newSurfaces {
            boxes.append(.init(id: s.id, title: "\(s.name) (new)", box: s.box, isNew: true))
            for part in s.parts { boxes.append(.init(id: s.id, title: "\(part.name) (new)", box: part.box, isNew: true)) }
        }
        return FitOverlay(boxes: boxes, highlight: highlight)
    }
}

struct LandmarkFitPanel: View {
    let model: ConsoleModel
    @Bindable var fit: LandmarkFitModel

    static let orange = Color(red: 0.93, green: 0.45, blue: 0.05)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(LandmarkFitText.button).font(.headline)
                Spacer()
                Button("Close") { fit.close() }
                    .accessibilityLabel("Close the landmark fit panel")
            }
            if let r = fit.result {
                Text(LandmarkFitText.summary(r)).font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    let small = r.proposals.filter { $0.change == .small }
                    Button(LandmarkFitText.applyAll(r)) { model.applyFits(small) }
                        .disabled(small.isEmpty)
                        .accessibilityLabel(small.isEmpty ? "Apply all small changes: there are none"
                                                          : "Apply all small changes: " + small.map(\.name).joined(separator: ", "))
                    undoButton
                }
                .controlSize(.large)
                Text("Orange boxes in the 3D view: what each Apply or Add would make. Hover or click a row to highlight its box.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(r.proposals) { p in proposalRow(p) }
                        if !r.newSurfaces.isEmpty {
                            Text("Flat surfaces with no landmark").font(.subheadline.weight(.semibold)).padding(.top, 4)
                            ForEach(r.newSurfaces) { s in newRow(s) }
                        }
                    }
                }
            } else {
                Text(fit.computing ? "Fitting the landmarks to the room mesh…" : "Waiting for the room mesh…")
                    .foregroundStyle(.secondary)
                undoButton.controlSize(.large)
                Spacer(minLength: 0)
            }
        }
    }

    private var undoButton: some View {
        let empty = model.state?.placements.isEmpty ?? true
        return Button(model.undoTitle) { model.send(.placementUndo) }
            .disabled(empty)
            .lineLimit(1)
            .accessibilityLabel(model.undoTitle)
            .accessibilityValue(empty ? "Nothing to undo" : "")
    }

    /// Under the highlighted row: says which box in the 3D view is drawn thick.
    private var litNote: some View {
        Text("Highlighted: the thick filled orange box in the 3D view").font(.caption.weight(.semibold)).foregroundStyle(Self.orange)
    }

    private func tagColor(_ c: LandmarkFit.Change) -> Color {
        switch c {
        case .small: Color(red: 0.12, green: 0.5, blue: 0.2)
        case .big: Self.orange
        case .none: .secondary
        }
    }

    private func proposalRow(_ p: LandmarkFit.Proposal) -> some View {
        let lit = fit.highlight == p.id
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).fontWeight(.semibold)
                Text(LandmarkFitText.tag(p)).font(.callout.weight(.medium)).foregroundStyle(tagColor(p.change))
                    .fixedSize(horizontal: false, vertical: true)
                if let line = LandmarkFitText.change(p) {
                    Text(line).font(.callout.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(LandmarkFitText.parts(p), id: \.self) { line in
                    Text(line).font(.callout.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                }
                if let note = LandmarkFitText.splitNote(p) {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let sup = LandmarkFitText.support(p) {
                    Text(sup).font(.caption).foregroundStyle(.secondary)
                }
                if lit { litNote }
            }
            Spacer(minLength: 4)
            if p.change != .none {
                Button("Apply") { model.applyFits([p]) }
                    .controlSize(.large)
                    .accessibilityLabel(LandmarkFitText.applyLabel(p) + (p.change == .big ? " (big change)" : ""))
            }
        }
        .padding(6)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(lit ? Self.orange : Color.gray, lineWidth: lit ? 2.5 : 0.5))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { fit.hovered = p.id } else if fit.hovered == p.id { fit.hovered = nil }
        }
        .onTapGesture { fit.selected = fit.selected == p.id ? nil : p.id }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LandmarkFitText.accessibility(p))
    }

    private func newRow(_ s: LandmarkFit.NewSurface) -> some View {
        let lit = fit.highlight == s.id
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(s.name) (new \(s.kind))").fontWeight(.semibold)
                Text(LandmarkFitText.newSurface(s)).font(.callout.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                ForEach(LandmarkFitText.parts(s), id: \.self) { line in
                    Text(line).font(.callout.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                }
                if lit { litNote }
            }
            Spacer(minLength: 4)
            Button(LandmarkFitText.addButton(s)) { s.addMessages.forEach(model.send) }
                .controlSize(.large)
                .accessibilityLabel("\(LandmarkFitText.addButton(s)): a new \(s.kind) landmark here")
        }
        .padding(6)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(lit ? Self.orange : Color.gray, lineWidth: lit ? 2.5 : 0.5))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { fit.hovered = s.id } else if fit.hovered == s.id { fit.hovered = nil }
        }
        .onTapGesture { fit.selected = fit.selected == s.id ? nil : s.id }
        .accessibilityElement(children: .contain)
        .accessibilityLabel((["\(s.name), new \(s.kind): \(LandmarkFitText.newSurface(s))"] + LandmarkFitText.parts(s)).joined(separator: ", "))
    }
}

/// The `Fit landmarks to mesh` button beside the `Room mesh` toggle, with why it is disabled.
struct FitLandmarksButton: View {
    let model: ConsoleModel

    var body: some View {
        let store = model.roomMesh
        let reason = LandmarkFitText.unavailable(hasInfo: store.info != nil, loaded: store.mesh != nil && store.loadedID == store.info?.id,
                                                 failure: store.failure)
        HStack(spacing: 6) {
            Button(model.landmarkFit.isOpen ? "Close fit panel" : LandmarkFitText.button) {
                if model.landmarkFit.isOpen { model.landmarkFit.close() } else { model.openLandmarkFit() }
            }
            .disabled(reason != nil && !model.landmarkFit.isOpen)
            .fixedSize()
            .accessibilityLabel(model.landmarkFit.isOpen ? "Close the landmark fit panel"
                                : reason.map { "Fit landmarks to mesh: unavailable. \($0)" }
                                ?? "Fit landmarks to mesh: list what the room mesh says each landmark box should be")
            if let reason, !model.landmarkFit.isOpen, store.info != nil {
                // Without a mesh the status line beside already says so.
                Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
            }
        }
    }
}
