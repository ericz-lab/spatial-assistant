// The 2D window: server address, connection status, enter/leave room, room scan and calibration, outline toggle.

import RoomCore
import SwiftUI

struct ControlPanelView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @State private var hostDraft = ""
    @State private var portDraft = ""
    @State private var busy = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Server") {
                TextField("Mac's LAN IP, e.g. 192.168.1.20", text: $hostDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.numbersAndPunctuation)
                    .onSubmit(apply)
                HStack {
                    Text("Port")
                    TextField("4517", text: $portDraft)
                        .keyboardType(.numberPad)
                        .onSubmit(apply)
                }
                Button("Connect", action: apply)
                Label(model.connectionText, systemImage: model.isConnected ? "checkmark.circle.fill" : "wifi.exclamationmark")
                    .foregroundStyle(model.isConnected ? .green : .secondary)
                if let err = model.lastServerError {
                    Text("Last server error: \(err)").font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section("Room") {
                Button(model.immersiveOpen ? "Leave room" : "Enter room") { Task { await toggleImmersive() } }
                    .disabled(busy)
                Toggle("Show room outline", isOn: $model.showOutline)
                Text(model.trackingText).font(.footnote).foregroundStyle(.secondary)
                Text(roomText).font(.footnote).foregroundStyle(.secondary)
            }

            Section("Calibration") {
                // One button per Form row: several buttons in one row act as a single tap target.
                if isScanning {
                    Button("Use this room") { model.useScannedRoom() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(model.scanResult == nil)
                        .accessibilityLabel("Use this room: apply the scanned room and furniture")
                    Button("Cancel", role: .cancel) { model.cancelCalibration() }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                } else if isCalibrating {
                    Button("Cancel", role: .cancel) { model.cancelCalibration() }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Button("Scan room") { model.startScan() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(!model.immersiveOpen)
                            .accessibilityLabel("Scan room: find the room box and furniture automatically")
                        Text("Finds the room and furniture by itself while you look around.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Button("Calibrate by hand") { model.startCalibration() }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .disabled(!model.immersiveOpen)
                            .accessibilityLabel("Calibrate by hand: pinch two room corners")
                        Text("Two pinches: front-left floor corner, then back-right top corner.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !isScanning {
                    Button("Use default room", role: .destructive) { model.resetCalibration() }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(model.calibratedFrame == nil)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Button("Send room mesh") { model.sendRoomMesh() }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(!model.immersiveOpen || model.meshSending)
                        .accessibilityLabel("Send room mesh: upload the room's real shape to the Mac's 3D view")
                    Text(model.meshStatus).font(.footnote).foregroundStyle(.secondary)
                }
                if let text = model.calibrationInstructions {
                    Text(text).font(.callout)
                } else if !model.immersiveOpen {
                    Text("Enter the room first. Scan room finds the room and furniture by itself while you look around; Calibrate by hand uses two pinches: front-left floor corner, then back-right top corner.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section("Chess") {
                Text(chessText).font(.footnote).foregroundStyle(.secondary)
                Button("New game in front of me") { model.startChessHere() }
                    .disabled(!model.isConnected)
            }

            Section("Block tower") {
                Text(towerText).font(.footnote).foregroundStyle(.secondary)
                Button("New tower in front of me") { model.startTowerHere() }
                    .disabled(!model.isConnected)
                if model.state?.tower != nil {
                    HStack {
                        Button("Rebuild tower") { model.send(.towerReset) }
                        Button("Remove tower") { model.send(.towerEnd) }
                    }
                    .disabled(!model.isConnected)
                }
            }

            Section("Christmas trees") {
                Text(treeText).font(.footnote).foregroundStyle(.secondary)
                let full = (model.state?.trees.count ?? 0) >= Tree.maxTrees
                Button(full ? "Christmas tree in front of me — \(Tree.maxTrees) trees is the most" : "Christmas tree in front of me") { model.placeTreeHere() }
                    .disabled(!model.isConnected || full)
                    .accessibilityLabel("Put another Christmas tree about 1.2 metres in front of me")
                if let t = model.selectedTree, let trees = model.state?.trees {
                    if trees.count > 1 {
                        Picker("Tree", selection: Binding(get: { t.id }, set: { model.selectedTreeID = $0 })) {
                            ForEach(trees) { Text($0.name).tag($0.id) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityLabel("Which tree the buttons below act on")
                    }
                    Button("Move \(t.name) in front of me") { model.moveTreeHere(t.id) }
                        .disabled(!model.isConnected)
                    Picker("\(t.name) lights", selection: Binding(get: { t.lights }, set: { model.send(.treeLights(tree: t.id, mode: $0)) })) {
                        Text("Off").tag(TreeLights.off)
                        Text("On").tag(TreeLights.on)
                        Text("Twinkle").tag(TreeLights.twinkle)
                    }
                    .pickerStyle(.segmented)
                    .disabled(!model.isConnected)
                    Picker("Pinch hangs", selection: $model.treeHang) {
                        ForEach(TreeHang.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("What a pinch on the branches hangs: balls, warm white lights or colour lights")
                    Toggle("\(t.name) star", isOn: Binding(get: { t.star }, set: { model.send(.treeStar(tree: t.id, on: $0)) }))
                        .disabled(!model.isConnected)
                    Button("Remove all lights from \(t.name)") { model.send(.treeOrnamentsClear(tree: t.id, kind: .light)) }
                        .disabled(!model.isConnected || t.hungLights.isEmpty)
                    Button("Remove all balls from \(t.name)") { model.send(.treeOrnamentsClear(tree: t.id, kind: .ball)) }
                        .disabled(!model.isConnected || t.balls.isEmpty)
                    Button("Remove \(t.name)", role: .destructive) { model.send(.treeRemove(tree: t.id)) }
                        .disabled(!model.isConnected)
                }
            }

            Section("Wall decorations") {
                Text(decorText).font(.footnote).foregroundStyle(.secondary)
            }

            Section("Balls, balloons and dice") {
                Text(propsText).font(.footnote).foregroundStyle(.secondary)
                Text(PropStatus.hint).font(.footnote).foregroundStyle(.secondary)
            }

            Section("Browser") {
                Text(browserText).font(.footnote).foregroundStyle(.secondary)
                Button(model.state?.browser == nil ? "Browser on my right" : "Move browser to my right") { model.openBrowserBeside() }
                    .disabled(!model.isConnected)
                    .accessibilityLabel("Open the web browser panel about 0.8 metres ahead, on my right")
                if model.state?.browser != nil {
                    Button("Close browser", role: .destructive) { model.send(.browserClose) }
                        .disabled(!model.isConnected)
                }
            }
        }
        .navigationTitle("3D-AI Room")
        .onAppear {
            hostDraft = model.host
            portDraft = String(model.port)
            // Debug: `-AutoEnterRoom YES` opens the room on launch (for simulator screenshots).
            if UserDefaults.standard.bool(forKey: "AutoEnterRoom"), !model.immersiveOpen {
                Task { await toggleImmersive() }
            }
        }
        .frame(minWidth: 560, minHeight: 640)
    }

    private var isCalibrating: Bool {
        switch model.calibration {
        case .firstCorner, .secondCorner: return true
        default: return false
        }
    }

    private var isScanning: Bool { model.calibration == .scanning }

    private var roomText: String {
        let f = model.roomFrame
        let s = model.state?.room ?? f.size
        let source = model.calibratedFrame == nil
            ? "default placement (you at the front centre when entering)"
            : model.frameAnchored ? "calibrated, world anchor found"
            : "calibrated (saved; may be offset until its world anchor is found, recalibrate if it looks wrong)"
        return String(format: "Room %.2f x %.2f x %.2f m, %@.", s.width, s.height, s.depth, source)
    }

    private var chessText: String {
        guard let c = model.state?.chess else { return "No game. Start one here or from the Mac app." }
        if c.status != "playing" { return "Game over: \(c.status)." }
        return c.turn == .red
            ? "Your move (Red): look at a red piece, pinch and drag it. Drag the blue bar to move the board."
            : "Black is thinking…"
    }

    private var towerText: String {
        guard let t = model.state?.tower else { return "No tower. Build one here or from the Mac app; you and the AI take turns pulling a block out and setting it down beside the tower. Whoever makes it fall loses." }
        return t.statusText
    }

    private var treeText: String {
        guard let s = model.state, !s.trees.isEmpty else {
            return "No trees. Put one here or from the Mac app (up to \(Tree.maxTrees)), then decorate them together with the AI."
        }
        return s.trees.map { $0.summary(s.landmarks) }.joined(separator: "\n")
            + "\nPinch a tree's branches to hang one \(hangWord) there; pinch a ball or light to take it off."
    }

    private var hangWord: String {
        switch model.treeHang {
        case .balls: "ball (the colours take turns)"
        case .warmLights: "warm white light (each joins the last one by a wire)"
        case .colourLights: "colour light (red, green, blue, yellow, pink in turn; each joins the last one by a wire)"
        }
    }

    private var decorText: String {
        guard let s = model.state, !s.decor.isEmpty else {
            return "Nothing on the walls. Hang picture frames, a clock, a wreath, a Chinese knot, a Fu sign, a stocking or bunting from the Mac app, or ask the AI."
        }
        let frames = s.decor.filter(\.isFrame).count
        return "\(s.decor.count) on the walls (\(frames) picture frame\(frames == 1 ? "" : "s")): " + s.decor.map(\.name).joined(separator: ", ") + "."
    }

    private var propsText: String {
        guard let s = model.state else { return "Not connected." }
        return ([PropStatus.propsLine(s)] + PropStatus.diceLines(s)).joined(separator: "\n")
    }

    private var browserText: String {
        guard let b = model.state?.browser else {
            return "No browser. Open one on your right, or ask the AI; it sees and clicks the same page on the Mac."
        }
        let page = b.title.isEmpty ? b.url : b.title
        return "\(page). Tap and scroll the page in the room; drag the blue bar under it to move it (it turns to face you)."
    }

    private func apply() {
        model.host = hostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = Int(portDraft.trimmingCharacters(in: .whitespaces)), (1...65535).contains(p) { model.port = p }
        portDraft = String(model.port)
        model.connect()
    }

    private func toggleImmersive() async {
        busy = true
        defer { busy = false }
        if model.immersiveOpen {
            await dismissImmersiveSpace()
        } else {
            switch await openImmersiveSpace(id: RoomHeadsetApp.immersiveID) {
            case .opened: break
            default: model.immersiveOpen = false
            }
        }
    }
}
