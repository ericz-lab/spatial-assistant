// Right sidebar, after Slice: the headset view (what the user sees, mirrored over AirPlay through UxPlay),
// the 3D preview (only while the main area shows the grid) and status lines; then Go to (me, my pointing
// finger, landmarks, board, tower, trees, dice, browser), Nudge and Step the way I'm pointing, the browser buttons, Follow my hand /
// Follow me, Headset prompts (中文 / English), Place at cursor, the bubble, and the layer list.

import RoomCore
import SwiftUI

struct Sidebar: View {
    @Bindable var model: ConsoleModel
    @State private var resetToken = 0
    @State private var bubbleText = ""

    var body: some View {
        // Scrolls when the window is too short for everything; never pushes the other columns.
        ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 12) {
            // Enlarged, the headset view lives in the middle column instead (ContentView).
            if !model.headsetView.enlarged { HeadsetViewSection(view: model.headsetView) }

            if !model.showing3D {
                // The main area shows the grid, so a small 3D view helps; in 3D it would repeat it.
                HStack {
                    Text("3D preview").font(.headline)
                    Spacer()
                    Button("Reset view") { resetToken += 1 }.controlSize(.small)
                        .accessibilityLabel("Reset the 3D preview camera")
                }
                Preview3DView(state: model.state, camera: CameraRequest(preset: .standard, token: resetToken),
                              pictures: model.pictures.images, mesh: model.meshGeometry)
                    .frame(height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.12)))
            }

            if let s = model.state {
                StatusRow(title: "Headset", value: RoomMath.headsetStatus(s))
                StatusRow(title: "Cursor", value: RoomMath.cursorStatus(s))
                Text(String(format: "x %.2f · y %.2f · z %.2f m · room %.2f × %.2f × %.2f m",
                            s.cursor.x, s.cursor.y, s.cursor.z, s.room.width, s.room.height, s.room.depth))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)

                GoToPanel(model: model, state: s)

                VStack(alignment: .leading, spacing: 8) {
                    NudgePanel(model: model, state: s)
                    let stepDir = RoomMath.pointingDirection(s)
                    BigButton(title: "Step the way I'm pointing",
                              subtitle: stepDir.map { RoomMath.stepSubtitle(side: $0.side, direction: $0.direction) }
                                  ?? (s.headset?.connected == true ? RoomMath.notPointingText : "Needs a connected headset"),
                              enabled: stepDir != nil) { model.stepPointing() }
                }

                BrowserButtons(model: model, state: s)
                FollowButtons(model: model, state: s)
                PromptLanguagePicker(model: model, state: s)

                PlaceAtCursorPanel(model: model, state: s)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Bubble").font(.headline)
                    Text(s.bubble.isEmpty ? "Showing: (nothing)" : "Showing: “\(s.bubble)”")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    HStack {
                        TextField("What the AI says", text: $bubbleText)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { say() }
                            .accessibilityLabel("Bubble text")
                        Button("Say") { say() }
                        Button("Clear") { bubbleText = ""; model.send(.bubbleSet("")) }
                    }
                    .controlSize(.large)
                }

                LayerList(model: model, state: s)
            } else {
                Text("No state yet").foregroundStyle(.secondary)
            }
        }
        .padding(12)
        }
    }

    /// Shows the draft in the bubble, then empties the field so the next typing
    /// starts fresh instead of appending. An empty draft does nothing (use Clear).
    private func say() {
        guard !bubbleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        model.send(.bubbleSet(bubbleText))
        bubbleText = ""
    }
}

/// "Go to": one big button per named target (me, my pointing, landmarks, board, tower, trees, dice, browser), in a wrapping grid. The AI's main way to move the cursor.
struct GoToPanel: View {
    let model: ConsoleModel
    let state: RoomState

    private let columns = [GridItem(.adaptive(minimum: 130), spacing: 8, alignment: .top)]

    var body: some View {
        let s = state
        let pointing = RoomMath.pointingHand(s)
        VStack(alignment: .leading, spacing: 6) {
            Text("Go to").font(.headline)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                BigButton(title: "Me", subtitle: model.comeBackDisabledReason ?? "Cursor to 0.60 m in front of the headset",
                          enabled: model.comeBackDisabledReason == nil,
                          label: "Go to me: cursor to 0.60 m in front of the headset") { model.comeBack() }
                BigButton(title: "Where I'm pointing",
                          subtitle: pointing.map { RoomMath.pointingSubtitle(side: $0.side, target: $0.target, spot: $0.spot, s) }
                              ?? (s.headset?.connected == true ? RoomMath.notPointingText : "Needs a connected headset"),
                          enabled: pointing != nil,
                          label: "Go to where I'm pointing") { model.goToPointing() }
                ForEach(s.landmarks) { lm in
                    let sub = RoomMath.landmarkGoToSubtitle(lm, s)
                    BigButton(title: lm.name, subtitle: sub, enabled: true, label: "Go to \(lm.name), \(sub)") {
                        model.moveCursor(to: lm.center)
                    }
                }
                if s.chess != nil {
                    BigButton(title: "Chessboard", subtitle: "0.15 m above the board centre", enabled: true,
                              label: "Go to the chessboard: 0.15 m above its centre") { model.goToChessboard() }
                }
                if s.tower != nil {
                    BigButton(title: "Block Tower", subtitle: "0.15 m above the top", enabled: true,
                              label: "Go to the block tower: 0.15 m above its top") { model.goToTower() }
                }
                ForEach(s.trees) { t in
                    let sub = RoomMath.goToSubtitle("tree", z: t.base.z, s)
                    BigButton(title: t.name, subtitle: sub, enabled: true,
                              label: "Go to \(t.name), \(sub): beside it at mid height, on your side") {
                        model.moveCursor(to: RoomMath.treeGoTo(t, s))
                    }
                }
                ForEach(s.dice) { d in
                    let sub = RoomMath.goToSubtitle("dice", z: d.base.z, s)
                    BigButton(title: d.name, subtitle: sub, enabled: true,
                              label: "Go to \(d.name), \(sub): 0.25 m above the tray") {
                        model.moveCursor(to: RoomMath.diceGoTo(d, s.room))
                    }
                }
                if let b = s.browser {
                    let sub = RoomMath.goToSubtitle("browser", z: b.pos.z, s)
                    BigButton(title: "Browser", subtitle: sub, enabled: true,
                              label: "Go to the browser panel, \(sub): just in front of the page") {
                        model.moveCursor(to: RoomMath.browserGoTo(b, s.room))
                    }
                }
            }
        }
    }
}

/// "Place at cursor": the right-click menu's placements, at the cursor, plus Undo.
struct PlaceAtCursorPanel: View {
    let model: ConsoleModel
    let state: RoomState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Place at cursor").font(.headline)
            HStack(alignment: .top, spacing: 6) {
                placeButton("Cube", label: "Place a cube at the cursor") { model.placeCubeAtCursor() }
                placeButton(model.chessboardPlaceTitle(menu: false),
                            label: state.chess == nil ? "Start a chess game with the board at the cursor"
                                : "Move the chessboard to the cursor") { model.placeChessboardAtCursor() }
                placeButton(model.towerPlaceTitle(menu: false),
                            label: state.tower == nil ? "Place a block tower at the cursor"
                                : "Place a new block tower at the cursor, replacing the tower") { model.placeTowerAtCursor() }
            }
            Button { model.send(.placementUndo) } label: {
                Text(model.undoTitle).font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
            }
            .controlSize(.large)
            .disabled(state.placements.isEmpty)
            .accessibilityLabel(model.undoTitle)
            .accessibilityValue(state.placements.isEmpty ? "Nothing to undo" : "")
        }
    }

    private func placeButton(_ title: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 30)
        }
        .controlSize(.large)
        .accessibilityLabel(label)
    }
}

/// Six big buttons that move the cursor 0.30 m relative to the headset wearer, laid out as
/// Left/Right, Up/Down, Closer/Further; room axes when there is no headset pose.
struct NudgePanel: View {
    let model: ConsoleModel
    let state: RoomState

    private static let rows: [[RoomMath.NudgeDirection]] = [[.left, .right], [.up, .down], [.closer, .further]]

    var body: some View {
        let head = RoomMath.nudgeHead(state)
        VStack(alignment: .leading, spacing: 6) {
            Text("Nudge").font(.headline)
            Text(RoomMath.nudgeSubtitle(head: head))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(horizontalSpacing: 8, verticalSpacing: 6) {
                ForEach(Self.rows, id: \.self) { row in
                    GridRow {
                        ForEach(row, id: \.self) { dir in
                            let reason = RoomMath.nudgeDisabledReason(dir, cursor: state.cursor, head: head)
                            Button { model.nudge(dir) } label: {
                                VStack(spacing: 1) {
                                    Text(dir.title).font(.body.weight(.semibold))
                                    if let reason { Text(reason).font(.caption2).foregroundStyle(.secondary) }
                                }
                                .frame(maxWidth: .infinity, minHeight: 30)
                            }
                            .controlSize(.large)
                            .disabled(reason != nil)
                            .accessibilityLabel(RoomMath.nudgeAccessibilityLabel(dir, head: head))
                            .accessibilityValue(reason ?? "")
                        }
                    }
                }
            }
        }
    }
}

/// Two toggles side by side and the follow state in words. Starting needs a head pose;
/// stopping is always possible. A click on the grid also stops following (the server does that).
struct FollowButtons: View {
    let model: ConsoleModel
    let state: RoomState

    var body: some View {
        let reason = model.followDisabledReason
        let follow = state.follow
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                BigButton(title: follow == .hand ? "Stop following my hand" : "Follow my hand",
                          subtitle: follow == .hand ? "Cursor rides 8 cm above your fingertip" : (reason ?? "Cursor rides above your fingertip"),
                          enabled: follow == .hand || reason == nil) { model.toggleFollow(.hand) }
                BigButton(title: follow == .head ? "Stop following me" : "Follow me",
                          subtitle: follow == .head ? "Cursor stays 0.60 m in front of you" : (reason ?? "Cursor stays in front of you"),
                          enabled: follow == .head || reason == nil) { model.toggleFollow(.head) }
            }
            Text(RoomMath.followStatus(state))
                .font(.callout.weight(follow == .off ? .regular : .semibold))
                .foregroundStyle(follow == .off ? Color.secondary : Color.primary)
                .accessibilityLabel(RoomMath.followStatus(state))
        }
    }
}

/// Open the browser beside the user (or move it there), and move it to where they point.
struct BrowserButtons: View {
    let model: ConsoleModel
    let state: RoomState

    var body: some View {
        let open = state.browser != nil
        let head = state.headset?.connected == true && state.headset?.head != nil
        let pointing = RoomMath.pointingHand(state)
        HStack(spacing: 8) {
            BigButton(title: open ? "Move browser beside me" : "Open browser beside me",
                      subtitle: head ? "Panel 0.8 m ahead, on your right" : "No headset pose — goes in front of the cursor",
                      enabled: true) { model.openBrowserBeside() }
            BigButton(title: "Move browser to where I'm pointing",
                      subtitle: model.moveBrowserDisabledReason
                          ?? pointing.map { RoomMath.pointingSubtitle(side: $0.side, target: $0.target, spot: $0.spot, state) } ?? "",
                      enabled: model.moveBrowserDisabledReason == nil) { model.moveBrowserToPointing() }
        }
    }
}

/// "Headset prompts": the language of the headset's game labels (tower, chess), 中文 or English.
struct PromptLanguagePicker: View {
    let model: ConsoleModel
    let state: RoomState

    var body: some View {
        HStack(spacing: 8) {
            Text("Headset prompts").font(.headline)
            Picker("Headset prompts", selection: Binding(get: { state.language },
                                                        set: { model.send(.languageSet($0)) })) {
                Text("中文").tag(PromptLanguage.zh)
                Text("English").tag(PromptLanguage.en)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .fixedSize()
            .accessibilityLabel("Headset prompts language")
            .accessibilityValue(state.language == .zh ? "中文" : "English")
        }
    }
}

/// "Headset view": the live mirrored picture, one line of status text, Enlarge/Shrink and Retry.
struct HeadsetViewSection: View {
    @Bindable var view: HeadsetViewManager

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Headset view").font(.headline)
                Spacer()
                if view.canRetry {
                    Button("Retry") { view.retry() }.controlSize(.small)
                        .accessibilityLabel("Retry starting the headset view receiver")
                }
                Button("Enlarge") { view.enlarged = true }
                    .controlSize(.small)
                    .accessibilityLabel("Enlarge the headset view into the column next to the grid")
            }
            // A fixed height (16:9 at the old 320 pt sidebar), so the rest of the sidebar cannot squeeze it away.
            HeadsetPicture(view: view)
                .frame(maxWidth: .infinity)
                .frame(height: 166)
            HeadsetStatusLine(view: view)
        }
    }
}

/// The latest frame, letterboxed on black. Used in the sidebar and enlarged in the middle column.
struct HeadsetPicture: View {
    let view: HeadsetViewManager

    var body: some View {
        ZStack {
            Color.black
            if let f = view.frame {
                Image(decorative: f.image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fit)
                    .opacity(view.isLive ? 1 : 0.5)
            } else {
                Text("No picture").font(.callout).foregroundStyle(.white.opacity(0.6))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Headset view picture")
        .accessibilityValue(view.statusText)
    }
}

struct HeadsetStatusLine: View {
    let view: HeadsetViewManager

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(dotColor).frame(width: 8, height: 8)
            Text(view.statusText)
                .font(.callout.monospacedDigit())
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Headset view status: \(view.statusText)")
    }

    private var dotColor: Color {
        switch view.phase {
        case .failed, .notInstalled, .otherReceiver: .red
        case .ready where view.isLive: .green
        default: .orange
        }
    }
}

struct StatusRow: View {
    let title: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.headline).frame(width: 70, alignment: .leading)
            Text(value).font(.body.monospacedDigit()).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)   \(value)")
    }
}

struct BigButton: View {
    let title: String
    let subtitle: String
    let enabled: Bool
    /// Accessibility label; the title when nil.
    var label: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
        }
        .controlSize(.large)
        .disabled(!enabled)
        .accessibilityLabel(label ?? title)
        .accessibilityValue(subtitle)
    }
}

struct LayerList: View {
    let model: ConsoleModel
    let state: RoomState

    private static let counts = [4, 8, 12, 16, 24, 32, 48, 64]

    var body: some View {
        let s = state
        let current = model.layer
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Layers").font(.headline)
                Spacer()
                Picker("Layer count", selection: Binding(get: { s.layerCount }, set: { model.send(.layersSet($0)) })) {
                    ForEach(Array(Set(Self.counts + [s.layerCount])).sorted(), id: \.self) { Text("\($0)").tag($0) }
                }
                .labelsHidden()
                .frame(width: 70)
                .accessibilityLabel("Layer count")
            }
            Text(String(format: "Each layer %.1f cm deep", RoomMath.layerThickness(s.room, s.layerCount) * 100))
                .font(.caption).foregroundStyle(.secondary)
            ScrollViewReader { proxy in
                List(1...max(1, s.layerCount), id: \.self) { i in
                    Button { model.goToLayer(i) } label: {
                        HStack {
                            Text(String(format: "Layer %02d", i)).font(.body.monospacedDigit())
                            Text(notes(i, s)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            if i == current { Image(systemName: "checkmark").fontWeight(.bold) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(format: "Layer %02d", i) + (i == current ? ", current" : "") + notesSuffix(i, s))
                    .id(i)
                }
                .listStyle(.inset)
                .frame(height: 220) // inside the sidebar's scroll view, so a fixed height
                .onChange(of: current) { _, l in withAnimation { proxy.scrollTo(l, anchor: .center) } }
                .onAppear { proxy.scrollTo(current, anchor: .center) }
            }
        }
    }

    private func notes(_ i: Int, _ s: RoomState) -> String {
        var out: [String] = []
        let cubes = s.objects.filter { RoomMath.zToLayer($0.z, s.room, s.layerCount) == i }.count
        if cubes > 0 { out.append("\(cubes) cube\(cubes == 1 ? "" : "s")") }
        for lm in s.landmarks where RoomMath.layers(of: lm, s.room, s.layerCount).contains(i) { out.append(lm.name) }
        if let h = s.headset, h.connected, let head = h.head, RoomMath.zToLayer(head.pos.z, s.room, s.layerCount) == i {
            out.append("Headset")
        }
        if let c = s.chess {
            let zs = (0..<Xiangqi.ranks).flatMap { r in (0..<Xiangqi.files).map { c.board.intersectionToRoom(file: $0, rank: r).z } }
            if zs.contains(where: { RoomMath.zToLayer($0, s.room, s.layerCount) == i }) { out.append("Chessboard") }
        }
        if let t = s.tower {
            let zs = Tower.plateCorners(t.base, size: t.size).map(\.z)
            let lo = RoomMath.zToLayer(zs.min()!, s.room, s.layerCount), hi = RoomMath.zToLayer(zs.max()!, s.room, s.layerCount)
            if (lo...hi).contains(i) { out.append("Tower") }
        }
        for t in s.trees {
            let lo = RoomMath.zToLayer(t.base.z - t.foliageRadius, s.room, s.layerCount)
            let hi = RoomMath.zToLayer(t.base.z + t.foliageRadius, s.room, s.layerCount)
            if (lo...hi).contains(i) { out.append(t.name) }
        }
        let props = s.props.filter { RoomMath.zToLayer($0.z, s.room, s.layerCount) == i }.count
        if props > 0 { out.append("\(props) ball\(props == 1 ? "" : "s")/balloon\(props == 1 ? "" : "s")") }
        for d in s.dice where RoomMath.zToLayer(d.base.z, s.room, s.layerCount) == i { out.append(d.name) }
        for it in s.decor {
            let b = it.box(s.room)
            let lo = RoomMath.zToLayer(b.min.z, s.room, s.layerCount), hi = RoomMath.zToLayer(b.max.z, s.room, s.layerCount)
            if (lo...hi).contains(i) { out.append(it.name) }
        }
        if let b = s.browser {
            let zs = b.corners.map(\.z)
            let lo = RoomMath.zToLayer(zs.min()!, s.room, s.layerCount), hi = RoomMath.zToLayer(zs.max()!, s.room, s.layerCount)
            if (lo...hi).contains(i) { out.append("Browser") }
        }
        return out.joined(separator: " · ")
    }

    private func notesSuffix(_ i: Int, _ s: RoomState) -> String {
        let n = notes(i, s)
        return n.isEmpty ? "" : ", " + n
    }
}
