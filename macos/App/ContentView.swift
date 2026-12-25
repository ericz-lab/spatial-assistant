// Window layout, after Slice. Columns, left to right: the main area (the `3D | Front | Top` switch and, for
// the grid, the Zoom to row on top; the strips; then the 3D room view with camera presets (the default), or
// the grid (map and fallback for clicking an exact point or right-clicking things) with the layer or height
// slider under it; always at least half the window), a middle column only while needed (the Browser view while
// a browser panel is open, the enlarged Headset view above it), and the sidebar on the right (a quarter of
// the window).

import RoomCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: ConsoleModel
    @State private var regionDraft: RegionDraft?
    @State private var camera = CameraRequest(preset: .overview)

    /// Smallest window that keeps all three columns usable (each side column 320 pt, the grid 640).
    static let minWidth = 1280.0
    static let minHeight = 780.0

    /// Column widths for a window this wide: (grid, middle, sidebar). The sidebar and the middle column
    /// are a quarter of the window each; the grid gets the rest, so it never has less than half.
    static func columns(width w: Double, middle: Bool) -> (grid: Double, middle: Double, sidebar: Double) {
        let side = (w / 4).rounded()
        let mid = middle ? side : 0
        return (w - side - mid, mid, side)
    }

    var body: some View {
        GeometryReader { geo in
            let middle = model.state?.browser != nil || model.headsetView.enlarged || model.landmarkFit.isOpen
            let cols = Self.columns(width: geo.size.width, middle: middle)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    ServerBanner(model: model)
                    TopBar(model: model)
                    if model.state?.chess != nil { ChessStrip(model: model) }
                    if model.state?.tower != nil { TowerStrip(model: model) }
                    if model.state?.trees.isEmpty == false { TreeStrip(model: model) }
                    if model.state?.dice.isEmpty == false { DiceStrip(model: model) }
                    if model.state.map({ !$0.props.isEmpty || !$0.decor.isEmpty }) == true { ThingsStrip(model: model) }
                    if model.state?.browser != nil { BrowserStrip(model: model) }
                    MessageLine(model: model)
                    if model.showing3D {
                        VStack(alignment: .leading, spacing: 6) {
                            CameraBar(model: model, camera: $camera)
                            Preview3DView(state: model.state, camera: camera, large: true, mesh: model.meshGeometry,
                                          fit: model.landmarkFit.overlay)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.12)))
                    } else if let id = model.treeViewID, let t = model.state?.tree(id: id) {
                        TreeSideView(model: model, tree: t)
                    } else {
                        GridView(model: model, regionDraft: $regionDraft)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.12)))
                    }
                    if !model.showing3D { UnderGrid(model: model) }
                }
                .padding(12)
                .frame(width: cols.grid)
                .frame(maxHeight: .infinity, alignment: .top)
                if middle {
                    Divider()
                    MiddleColumn(model: model)
                        .padding(12)
                        .frame(width: cols.middle - 1)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                Divider()
                Sidebar(model: model)
                    .frame(width: cols.sidebar - 1)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(minWidth: Self.minWidth, minHeight: Self.minHeight)
        .sheet(item: $regionDraft) { draft in
            MarkRegionSheet(draft: draft) { d in
                model.markRegion(name: d.name, center: d.center, w: d.w, h: d.h, d: d.d)
            }
        }
    }
}

/// The middle column: the enlarged Headset view on top (at the picture's aspect ratio) and the Browser
/// view below it, or whichever of the two is there. The `Fit landmarks to mesh` panel, while open, takes the whole
/// column (Close gives it back to the other two).
struct MiddleColumn: View {
    let model: ConsoleModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.landmarkFit.isOpen {
                LandmarkFitPanel(model: model, fit: model.landmarkFit)
                    .onChange(of: model.roomMesh.loadedID) { model.refreshLandmarkFit() }
            } else if model.headsetView.enlarged {
                EnlargedHeadsetView(view: model.headsetView)
            }
            if model.landmarkFit.isOpen {
                EmptyView()
            } else if model.state?.browser != nil {
                BrowserPane(model: model, mirror: model.browserMirror)
            } else {
                Spacer(minLength: 0)
            }
        }
    }
}

/// The Headset view moved out of the sidebar into the middle column; Shrink puts it back.
struct EnlargedHeadsetView: View {
    @Bindable var view: HeadsetViewManager

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Headset view").font(.headline)
                Spacer()
                if view.canRetry {
                    Button("Retry") { view.retry() }
                        .accessibilityLabel("Retry starting the headset view receiver")
                }
                Button("Shrink") { view.enlarged = false }
                    .controlSize(.large)
                    .accessibilityLabel("Shrink the headset view back into the sidebar")
            }
            HeadsetPicture(view: view)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
            HeadsetStatusLine(view: view)
        }
    }
}

// MARK: - Server status

struct ServerBanner: View {
    let model: ConsoleModel

    var body: some View {
        let failed: Bool = { if case .failed = model.server.phase { return true } else { return false } }()
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle().fill(dotColor).frame(width: 9, height: 9)
                Text(model.connectionText).font(.callout).textSelection(.enabled)
                    .accessibilityLabel("Server status: \(model.connectionText)")
                Spacer()
                if failed {
                    Button("Retry") { model.retry() }.controlSize(.large)
                }
            }
            if failed, !model.server.output.isEmpty {
                Text("Last server output:\n" + model.server.output.suffix(8).joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var dotColor: Color {
        switch (model.server.phase, model.connection) {
        case (.failed, _): .red
        case (.running, .connected): .green
        default: .orange
        }
    }
}

// MARK: - Top bar

struct TopBar: View {
    @Bindable var model: ConsoleModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("View", selection: $model.mainView) {
                    ForEach(MainView.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .accessibilityLabel("Main view: 3D room, Front grid or Top grid")
                Spacer()
            }
            if let s = model.state, !model.showing3D {
                HStack(spacing: 6) {
                    Text("Zoom to").font(.callout).foregroundStyle(.secondary)
                    Chip(title: "Whole room", selected: model.zoom[model.mode] == nil && model.treeViewID == nil) { model.zoomWholeRoom() }
                    ForEach(s.landmarks) { lm in
                        Chip(title: lm.name, selected: model.treeViewID == nil && model.zoomTarget[model.mode] == lm.id) { model.zoom(toLandmark: lm) }
                            .accessibilityLabel("Zoom to \(lm.name)")
                    }
                    if s.chess != nil {
                        Chip(title: "Chessboard", selected: model.treeViewID == nil && model.zoomTarget[model.mode] == "chess") { model.zoomToBoard() }
                            .accessibilityLabel("Zoom to the chessboard (Top view)")
                    }
                    if s.tower != nil {
                        Chip(title: "Tower", selected: model.treeViewID == nil && model.zoomTarget[model.mode] == "tower") { model.zoomToTower() }
                            .accessibilityLabel("Zoom to the block tower")
                    }
                    ForEach(s.trees) { t in
                        Chip(title: t.name, selected: model.treeViewID == t.id) { model.zoomToTree(t.id) }
                            .accessibilityLabel("Show the Christmas tree \(t.name) seen from where I stand")
                    }
                    ForEach(s.dice) { d in
                        Chip(title: d.name, selected: model.treeViewID == nil && model.zoomTarget[model.mode] == "dice:" + d.id) { model.zoomToDice(d.id) }
                            .accessibilityLabel("Zoom in on \(d.name) to read the dice")
                    }
                    if s.browser != nil {
                        Chip(title: "Browser", selected: model.treeViewID == nil && model.zoomTarget[model.mode] == "browser") { model.zoomToBrowser() }
                            .accessibilityLabel("Zoom to the browser panel")
                    }
                    Spacer()
                }
            }
        }
    }
}

struct Chip: View {
    let title: String
    var detail: String? = nil
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).fontWeight(.semibold)
                if let detail { Text(detail).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? Color.accentColor.opacity(0.2) : Color.black.opacity(0.06), in: Capsule())
            .overlay(Capsule().stroke(selected ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 3D camera presets

/// Over the main 3D view: camera presets. Drag in the view orbits; these put the camera back.
struct CameraBar: View {
    @Bindable var model: ConsoleModel
    @Binding var camera: CameraRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            buttons
            HStack(spacing: 10) {
                Toggle("Room mesh", isOn: $model.showRoomMesh)
                    .toggleStyle(.checkbox)
                    .accessibilityLabel(model.showRoomMesh ? "Room mesh shown: the grey shapes are the real room and furniture. Click to hide them"
                                                           : "Room mesh hidden. Click to show the real room's shapes")
                FitLandmarksButton(model: model)
                Text(model.roomMesh.statusText)
                    .font(.callout)
                    .foregroundStyle(model.roomMesh.failure != nil && model.roomMesh.info != nil ? .red : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer()
            }
            .padding(.horizontal, 6)
        }
    }

    private var buttons: some View {
        let noPose = model.state.map { RoomMath.nudgeHead($0) == nil } ?? true
        return HStack(spacing: 8) {
            Text("Camera").font(.headline)
            presetButton("Reset view", .overview, label: "Reset the 3D view camera to the overview: the whole room from the front right, above")
            presetButton("From the front", .front, label: "Show the room from the front, slightly above")
            presetButton("From above", .above, label: "Show the room from above, front wall at the bottom")
            presetButton("From behind you", .behindUser,
                         label: noPose ? "Show the room from behind the user: needs a headset pose"
                             : "Show the room from behind and above the user, looking the way they face")
                .disabled(noPose)
            if noPose {
                Text("From behind you needs a headset pose").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).layoutPriority(-1)
            }
            Spacer()
            Text("Drag: orbit").font(.callout).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
        }
        .controlSize(.large)
        .padding(.horizontal, 6)
        .padding(.top, 6)
    }

    private func presetButton(_ title: String, _ preset: CameraRequest.Preset, label: String) -> some View {
        Button(title) { camera = CameraRequest(preset: preset, token: camera.token + 1) }
            .fixedSize()
            .accessibilityLabel(label)
    }
}

// MARK: - Messages

struct MessageLine: View {
    let model: ConsoleModel

    var body: some View {
        if let r = model.lastRefusal {
            Label("Refused by server: \(r)", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.callout.weight(.medium))
                .accessibilityLabel("Refused by server: \(r)")
        } else if model.showing3D {
            Text("3D view — move with Go to and Nudge, place with Place at cursor · Switch to Front or Top to right-click things or click an exact point")
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        } else if model.selection != nil {
            Text(model.selectionText).font(.callout.weight(.medium)).foregroundStyle(Palette.select)
        } else {
            Text("Use Go to and Nudge first · Grid click (fallback): move the cursor to any point · Right-click: place things · Drag/scroll: pan · Pinch/⌘-scroll: zoom")
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}

// MARK: - Chess strip

struct ChessStrip: View {
    let model: ConsoleModel

    var body: some View {
        if let c = model.state?.chess {
            HStack(spacing: 10) {
                Text("Chess").font(.headline)
                Text(XiangqiRules.statusText(c) + (c.status == "playing" ? (c.turn == .black ? " (AI, here)" : " (You, headset)") : ""))
                    .fontWeight(.medium)
                    .foregroundStyle(c.inCheck ? Palette.red : .primary)
                Text("Last: \(c.moves.last ?? "none") · \(c.moves.count) move\(c.moves.count == 1 ? "" : "s")")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Undo Move") { model.send(.chessUndo) }.disabled(c.moves.isEmpty)
                Button("Reset Game") { model.send(.chessReset) }
                Button("End Game") { model.send(.chessEnd) }
                Button("Rotate Board 90°") { model.rotateBoard() }
            }
            .controlSize(.large)
            .padding(8)
            .background(Palette.wood.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Chess")
        }
    }
}

// MARK: - Tower strip

/// The block tower as text, for the AI reading screenshots: whose move, the occupancy map (top
/// level first), what can be taken and the last move. Moves are made from the right-click menu.
struct TowerStrip: View {
    let model: ConsoleModel

    var body: some View {
        if let t = model.state?.tower {
            let who = t.status == .playing && t.phase == .idle
                ? (t.turn == .ai ? " (AI, here: right-click → Pull Block)" : " (Human, headset — wait)") : ""
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text("Block Tower").font(.headline)
                    Text(t.neutralStatusText + who)
                        .fontWeight(.medium)
                        .foregroundStyle(t.status == .playing ? Color.primary : Palette.red)
                    Spacer()
                }
                Text("Map, top first: " + t.occupancyMap)
                    .font(.system(size: 13, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(t.removableSummary) · \(t.lastMoveText)")
                    .foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.towerWood.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Block Tower: \(t.neutralStatusText). Map, top first: \(t.occupancyMap). \(t.removableSummary). \(t.lastMoveText)")
        }
    }
}

// MARK: - Tree strip

/// The Christmas trees as text, one line each: name, height, what it stands on, where, lights, star and
/// the balls and lights by colour, plus how many are on my side and the far side (front and back halves without a
/// headset) and where a hand points on it. Decorating is in the right-click menu on each tree.
struct TreeStrip: View {
    let model: ConsoleModel

    var body: some View {
        if let s = model.state, !s.trees.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(s.trees) { t in
                    let line = t.summary(s.landmarks)
                    let sides = t.sidesText(bearing: model.viewBearing(t))
                    let pointing = model.treePointing(on: t.id).map {
                        "Pointing at \(t.name): \(Tree.spotWords($0.spot, bearing: model.viewBearing(t))) (\($0.side.lowercased()) hand\($0.live ? "" : ", \($0.ago) s ago"))"
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(line).fontWeight(.medium)
                        Text(sides).foregroundStyle(.secondary)
                        if let pointing { Text("◎ " + pointing).fontWeight(.bold) }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(line). \(sides)\(pointing.map { ". \($0)" } ?? "")")
                }
                Text(s.trees.count >= Tree.maxTrees
                     ? "\(s.trees.count) trees (the most) · right-click a tree to decorate it"
                     : "\(s.trees.count) tree\(s.trees.count == 1 ? "" : "s") · right-click a tree to decorate it")
                    .foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.treeGreen.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

// MARK: - Dice strip

/// Each dice set as one line of text (covered, shaking, or the values and total once the cup is off and the dice
/// rest) with buttons for a round: Shake, then Lift Cup to read the values, then Cover for the next round.
struct DiceStrip: View {
    let model: ConsoleModel

    var body: some View {
        if let s = model.state, !s.dice.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(s.dice) { d in
                    let line = d.statusText(s.landmarks)
                    HStack(spacing: 10) {
                        Text(line).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                            .accessibilityLabel(line)
                        Spacer()
                        button("Shake", d, .shake)
                        if d.covered || d.action != nil { button("Lift Cup", d, .lift) } else { button("Cover", d, .cover) }
                        Button("Zoom In") { model.zoomToDice(d.id) }
                            .accessibilityLabel("Zoom in on \(d.name) to read the dice")
                    }
                }
                Text("Dice round: Shake → Lift Cup → read the total here → Cover")
                    .foregroundStyle(.secondary)
            }
            .controlSize(.large)
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((Color(hex: DiceSpec.trayFeltColor) ?? .green).opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func button(_ title: String, _ d: DiceSet, _ c: DiceCommand) -> some View {
        Button(title) { model.dice(c, d.id) }
            .disabled(d.refusal(c) != nil)
            .accessibilityLabel("\(title) \(d.name)")
            .accessibilityValue(d.refusal(c) ?? "")
    }
}

// MARK: - Balls, balloons and wall decor

/// The balls and balloons (kind, where, who holds it) and the wall decorations (wall, place, finish, picture) as
/// text, and what the last picture upload is doing. Everything is done from the right-click menu.
struct ThingsStrip: View {
    let model: ConsoleModel

    var body: some View {
        if let s = model.state {
            VStack(alignment: .leading, spacing: 3) {
                if !s.props.isEmpty {
                    let line = s.props.map { p in
                        "\(p.name) \(p.kind == .ball ? (p.variant ?? .soccer).title : p.kindTitle), \(p.whereText(s)), Layer \(RoomMath.zToLayer(p.z, s.room, s.layerCount))"
                    }.joined(separator: " · ")
                    Text("Balls and balloons (\(s.props.count)): ").fontWeight(.semibold) + Text(line)
                }
                if !s.decor.isEmpty {
                    let line = s.decor.map { Self.decorText($0, model.pictures.size) }.joined(separator: " · ")
                    Text("Wall decor (\(s.decor.count)): ").fontWeight(.semibold) + Text(line)
                }
                if let st = model.pictures.status {
                    Text(st).fontWeight(.semibold).foregroundStyle(model.pictures.statusIsError ? Palette.red : Palette.head)
                }
                Text("Right-click a ball or balloon to toss it to me · right-click a frame for its picture, size and style")
                    .foregroundStyle(.secondary)
            }
            .lineLimit(3)
            .font(.callout)
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.62, green: 0.46, blue: 0.12).opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .combine)
        }
    }

    /// "Frame 1 (back wall x 0.80, 1.50 m up, medium, gold, mat, picture 1600 × 1000)".
    static func decorText(_ it: DecorState, _ size: (String) -> (width: Int, height: Int)?) -> String {
        var parts = ["\(it.wall.label) \(it.alongText)", String(format: "%.2f m up", it.y), it.size.rawValue]
        if it.isFrame {
            parts.append(it.style.rawValue)
            if it.mat { parts.append("mat") }
            if let id = it.image {
                parts.append(size(id).map { "picture \($0.width) × \($0.height)" } ?? "picture")
            } else {
                parts.append("no picture")
            }
        }
        return "\(it.name) (\(parts.joined(separator: ", ")))"
    }
}

// MARK: - Browser strip

/// The browser panel as one line of text: the page, its size, layer and which way it faces.
struct BrowserStrip: View {
    let model: ConsoleModel

    var body: some View {
        if let s = model.state, let b = s.browser {
            let line = b.statusLine(s)
            HStack(spacing: 10) {
                Text(line).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text("· its live picture is in Browser view")
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer()
            }
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.browser.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(line)
        }
    }
}

// MARK: - Under the grid

struct UnderGrid: View {
    let model: ConsoleModel

    var body: some View {
        if let s = model.state {
            HStack(spacing: 10) {
                switch model.mode {
                case .front:
                    let layer = model.layer
                    Button { model.goToLayer(layer - 1) } label: { Image(systemName: "chevron.left").frame(width: 24, height: 20) }
                        .disabled(layer <= 1).accessibilityLabel("Previous layer")
                    Slider(value: Binding(get: { Double(layer) }, set: { v in
                        let l = Int(v.rounded())
                        if l != model.layer { model.goToLayer(l) }
                    }), in: 1...Double(max(2, s.layerCount)), step: 1)
                    .accessibilityLabel("Layer")
                    .accessibilityValue("Layer \(layer) of \(s.layerCount)")
                    Button { model.goToLayer(layer + 1) } label: { Image(systemName: "chevron.right").frame(width: 24, height: 20) }
                        .disabled(layer >= s.layerCount).accessibilityLabel("Next layer")
                    Text("Layer \(layer) / \(s.layerCount)").font(.title3.monospacedDigit()).frame(width: 130, alignment: .leading)
                case .top:
                    let y = s.cursor.y
                    Button { model.setCursorHeight(max(0, y - 0.05)) } label: { Image(systemName: "chevron.down").frame(width: 24, height: 20) }
                        .accessibilityLabel("Lower the cursor 5 cm")
                    Slider(value: Binding(get: { y }, set: { v in
                        let snapped = (v * 100).rounded() / 100
                        if abs(snapped - model.state!.cursor.y) >= 0.005 { model.setCursorHeight(snapped) }
                    }), in: 0...s.room.height)
                    .accessibilityLabel("Cursor height")
                    .accessibilityValue(String(format: "%.2f metres", y))
                    Button { model.setCursorHeight(min(s.room.height, y + 0.05)) } label: { Image(systemName: "chevron.up").frame(width: 24, height: 20) }
                        .accessibilityLabel("Raise the cursor 5 cm")
                    Text(String(format: "Height %.2f m", y)).font(.title3.monospacedDigit()).frame(width: 130, alignment: .leading)
                }
            }
            .controlSize(.large)
        }
    }
}

// MARK: - Mark region sheet

struct MarkRegionSheet: View {
    @State var draft: RegionDraft
    let onAdd: (RegionDraft) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mark Region").font(.title2.bold())
            Text("A named box in the room (furniture, a switch…). The centre starts where you right-clicked.")
                .foregroundStyle(.secondary)
            Form {
                TextField("Name", text: $draft.name, prompt: Text("e.g. Sofa"))
                number("Width (x), m", $draft.w)
                number("Height (y), m", $draft.h)
                number("Depth (z), m", $draft.d)
                number("Centre x, m", $draft.center.x)
                number("Centre y, m", $draft.center.y)
                number("Centre z, m", $draft.center.z)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Region") {
                    onAdd(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 380)
    }

    private func number(_ label: String, _ v: Binding<Double>) -> some View {
        TextField(label, value: v, format: .number.precision(.fractionLength(0...3)))
    }
}
