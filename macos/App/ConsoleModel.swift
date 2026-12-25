// The app's model. It never changes room state locally: it sends intent
// messages and renders the latest `state` snapshot from the server.
// Local-only state is what the view shows: Front/Top, zoom, the selection.

import AppKit
import Foundation
import Observation
import RoomCore
import SceneKit

/// What the console's main area shows.
enum MainView: String, CaseIterable {
    case threeD = "3D"
    case front = "Front"
    case top = "Top"

    var gridMode: GridMode? {
        switch self {
        case .threeD: nil
        case .front: .front
        case .top: .top
        }
    }
}

@MainActor
@Observable
final class ConsoleModel {
    let server = ServerManager()
    /// The "Headset view" panel: UxPlay receiver and its JPEG frames.
    let headsetView = HeadsetViewManager()
    private var headsetViewStarted = false
    private let client = WebSocketClient()

    private(set) var state: RoomState?
    private(set) var connection: WebSocketClient.Status = .idle
    /// The server's last refusal, e.g. "Illegal move", shown as text until the next action.
    private(set) var lastRefusal: String?

    /// The main area: the 3D room view (default) or the grid in `mode`.
    var showing3D = true

    /// The top bar's `3D | Front | Top` switch.
    var mainView: MainView {
        get { showing3D ? .threeD : (mode == .front ? .front : .top) }
        set {
            showing3D = newValue == .threeD
            if let g = newValue.gridMode { mode = g } else { treeViewID = nil }
        }
    }
    /// The grid's view when the main area shows the grid (Front or Top).
    var mode: GridMode = .front {
        didSet { if mode != oldValue { treeViewID = nil } }
    }
    /// The tree shown "seen from where I stand" in place of the grid (the tree's zoom chip), or nil.
    var treeViewID: String?
    /// Per tree, the bearing (from the trunk) the console shows it from: follows the head with hysteresis
    /// (Tree.stableBearing) and is not re-aimed while a context menu is open. Missing: no head bearing.
    private(set) var viewBearings: [String: Double] = [:]
    /// True while a grid or tree-view context menu is open (the picture and its bearings hold still).
    var menuOpen = false {
        didSet { if !menuOpen, let s = state { updateBearings(s) } }
    }
    let menuTracker = MenuOpenTracker()
    /// The last time a hand pointed at a tree: which hand, the tree and spot (server's targetTree), and when.
    private(set) var recentTreePoint: (side: String, pointing: TreePointing, at: Date)?
    /// "Where I Pointed" menu items stay this long after the hand stops pointing at the tree.
    static let treePointMemory: TimeInterval = 15
    /// The Browser view's picture of the headset's page and the input sent to it (the headset's web view is the only browser).
    let browserMirror = BrowserMirrorModel()
    /// The frames' pictures (fetched from the server, decoded upright), the recent list and uploads.
    let pictures = PictureStore()
    /// The room mesh from the headset's scan (GET /mesh), ready for the 3D views.
    let roomMesh = RoomMeshStore()
    /// The 3D views draw the room mesh (the `Room mesh` toggle; on by default, remembered).
    var showRoomMesh: Bool = (UserDefaults.standard.object(forKey: "showRoomMesh") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(showRoomMesh, forKey: "showRoomMesh") }
    }
    /// What the 3D views draw as the room mesh: nil when there is none or the toggle is off.
    var meshGeometry: SCNGeometry? { showRoomMesh ? roomMesh.geometry : nil }
    /// `Fit landmarks to mesh`: the panel in the middle column and the orange boxes in the 3D view.
    let landmarkFit = LandmarkFitModel()
    /// Zoomed-in rectangle per view; nil = whole room.
    var zoom: [GridMode: PlaneRect] = [:]
    /// What `zoom` was set to by a "Zoom to" button, for the button's checked state.
    var zoomTarget: [GridMode: String] = [:]
    /// The selected chess piece (by square). Generic select-and-move is built on this.
    var selection: ChessSquare?

    init() {
        client.onStatus = { [weak self] s in self?.connection = s }
        client.onMessage = { [weak self] m in self?.handle(m) }
        client.onBinary = { [weak self] d in self?.browserMirror.received(d) }
        browserMirror.send = { [weak self] m in self?.send(m) }
        menuTracker.changed = { [weak self] open in self?.menuOpen = open }
    }

    func launch() async {
        // Snapshot runs against a test server pass -SnapshotNoReceiver YES: no second "Room View" AirPlay receiver.
        if !headsetViewStarted && !UserDefaults.standard.bool(forKey: "SnapshotNoReceiver") {
            headsetViewStarted = true
            Task { await headsetView.start() }
        }
        await server.start()
        if case .running = server.phase {
            client.connect(to: server.webSocketURL)
            pictures.server = server.webSocketURL
            pictures.refreshRecent()
            roomMesh.server = server.webSocketURL
        }
    }

    func retry() {
        Task { await launch() }
    }

    func shutdown() {
        client.disconnect()
        server.stopOwnedServer()
        headsetView.stopOwnedReceiver()
    }

    var connectionText: String {
        switch connection {
        case .idle: server.statusText
        case .connecting: "\(server.statusText) · connecting…"
        case .connected: "\(server.statusText) · connected"
        case .waiting(_, let n): "\(server.statusText) · disconnected, retrying in \(n) s"
        }
    }

    // MARK: messages

    func send(_ m: ClientMessage) {
        lastRefusal = nil
        client.send(m)
    }

    private func handle(_ m: ServerMessage) {
        switch m {
        case .state(let s):
            let first = state == nil
            state = s
            if first { server.log("state received: room \(s.room.width)x\(s.room.height)x\(s.room.depth), \(s.layerCount) layers, \(s.landmarks.count) landmarks") }
            validateSelection()
            updateBearings(s)
            updateTreePoint(s)
            if let id = treeViewID, s.tree(id: id) == nil { treeViewID = nil }
            browserMirror.update(browser: s.browser, headsetConnected: s.headset?.connected == true)
            pictures.want(s.decor.compactMap(\.image))
            roomMesh.update(s.mesh)
            refreshLandmarkFit()
        case .error(let reason, _):
            lastRefusal = reason
            server.log("server refused: \(reason)")
        case .browserInput, .other:
            break
        }
    }

    private func validateSelection() {
        guard let sel = selection else { return }
        guard let c = state?.chess, let p = c.piece(at: sel), p.side == c.turn, c.status == "playing" else {
            selection = nil
            return
        }
    }

    // MARK: trees seen from where I stand

    private func updateBearings(_ s: RoomState) {
        guard !menuOpen else { return }
        var next: [String: Double] = [:]
        for t in s.trees {
            if let b = Tree.stableBearing(current: viewBearings[t.id], raw: t.headBearing(in: s)) { next[t.id] = b }
        }
        if next != viewBearings { viewBearings = next }
    }

    private func updateTreePoint(_ s: RoomState) {
        guard let hs = s.headset, hs.connected, let hands = hs.hands else { return }
        for (side, h) in [("Right", hands.right), ("Left", hands.left)] {
            if h.pointing, let p = h.targetTree, s.tree(id: p.tree) != nil {
                recentTreePoint = (side, p, Date())
                return
            }
        }
    }

    /// The bearing the console shows this tree from, or nil (no headset head: the front of the room).
    func viewBearing(_ t: TreeState) -> Double? {
        guard state?.headset?.connected == true, state?.headset?.head != nil else { return nil }
        return viewBearings[t.id]
    }

    /// Where a hand points (or pointed within treePointMemory) on this tree: the hand, the spot, how many seconds
    /// ago (0 while it still points) and whether it still points.
    func treePointing(on treeID: String, now: Date = Date()) -> (side: String, spot: TreeSpot, ago: Int, live: Bool)? {
        guard let r = recentTreePoint, r.pointing.tree == treeID, state?.tree(id: treeID) != nil else { return nil }
        let live: Bool = {
            guard let hands = state?.headset?.hands, state?.headset?.connected == true else { return false }
            let h = r.side == "Right" ? hands.right : hands.left
            return h.pointing && h.targetTree?.tree == treeID
        }()
        let age = now.timeIntervalSince(r.at)
        guard live || age <= Self.treePointMemory else { return nil }
        return (r.side, r.pointing.spot, live ? 0 : max(1, Int(age.rounded())), live)
    }

    /// The tree's zoom chip: show it seen from where the headset user stands.
    func showTreeView(_ id: String) {
        guard state?.tree(id: id) != nil else { return }
        showing3D = false // only the grid zooms (and shows the tree view)
        treeViewID = id
    }

    // MARK: derived

    var layer: Int {
        guard let s = state else { return 1 }
        return RoomMath.zToLayer(s.cursor.z, s.room, s.layerCount)
    }

    func layerZ(_ l: Int) -> Double {
        guard let s = state else { return 0 }
        return RoomMath.layerCenterZ(l, s.room, s.layerCount)
    }

    // MARK: cursor

    func moveCursor(to p: Vec3) { send(.cursorSet(p)) }

    func goToLayer(_ l: Int) {
        guard let s = state else { return }
        let n = min(max(l, 1), s.layerCount)
        moveCursor(to: Vec3(s.cursor.x, s.cursor.y, layerZ(n)))
    }

    func setCursorHeight(_ y: Double) {
        guard let s = state else { return }
        moveCursor(to: Vec3(s.cursor.x, y, s.cursor.z))
    }

    var comeBackDisabledReason: String? {
        guard let hs = state?.headset, hs.connected else { return "Needs a connected headset" }
        return hs.head == nil ? "Headset connected, waiting for its pose" : nil
    }

    func comeBack() {
        guard let s = state, let head = s.headset?.head, s.headset?.connected == true else { return }
        moveCursor(to: RoomMath.pointInFront(head: head.pos, forward: head.forward, s.room))
    }

    // MARK: follow

    var follow: FollowMode { state?.follow ?? .off }

    /// Why following cannot start (same reasons as Come back to me); nil when it can.
    var followDisabledReason: String? { comeBackDisabledReason }

    /// Start following `mode`, or stop if it is already on.
    func toggleFollow(_ mode: FollowMode) {
        send(.followSet(follow == mode ? .off : mode))
    }

    func goToPointing() {
        guard let s = state, let p = RoomMath.pointingHand(s) else { return }
        moveCursor(to: p.target)
    }

    /// Nudge the cursor 0.30 m the way the pointing finger points (fingertip toward its target).
    func stepPointing() {
        guard let s = state, let p = RoomMath.pointingDirection(s) else { return }
        moveCursor(to: RoomMath.step(cursor: s.cursor, direction: p.direction, s.room))
    }

    /// One Nudge step (0.30 m) as the headset wearer sees it, or along room axes without a pose.
    func nudge(_ dir: RoomMath.NudgeDirection) {
        guard let s = state else { return }
        moveCursor(to: RoomMath.nudge(dir, cursor: s.cursor, head: RoomMath.nudgeHead(s), s.room))
    }

    /// Go to: 0.15 m above the chessboard's centre.
    func goToChessboard() {
        guard let b = state?.chess?.board else { return }
        moveCursor(to: RoomMath.chessboardHover(b))
    }

    /// Go to: 0.15 m above the top of the block tower.
    func goToTower() {
        guard let t = state?.tower else { return }
        moveCursor(to: RoomMath.towerHover(t))
    }

    // MARK: placements

    /// Title of the chessboard placement item. Menu: "Place Chessboard" / "Place Chessboard (move it
    /// here)"; Place at cursor button: "Chessboard" / "Chessboard (moves the board)".
    func chessboardPlaceTitle(menu: Bool) -> String {
        let exists = state?.chess != nil
        if menu { return exists ? "Place Chessboard (move it here)" : "Place Chessboard" }
        return exists ? "Chessboard (moves the board)" : "Chessboard"
    }

    /// Title of the tower placement item. Menu: "Place Block Tower Here" / "… (replaces the tower)";
    /// Place at cursor button: "Block Tower" / "Block Tower (replaces the tower)".
    func towerPlaceTitle(menu: Bool) -> String {
        let base = menu ? "Place Block Tower Here" : "Block Tower"
        return state?.tower != nil ? base + " (replaces the tower)" : base
    }

    /// Place at cursor: the same placements as the right-click menu, at the cursor.
    func placeCubeAtCursor() { if let c = state?.cursor { placeCube(at: c) } }
    func placeChessboardAtCursor() { if let c = state?.cursor { placeChessboard(at: c) } }
    func placeTowerAtCursor() { if let c = state?.cursor { placeTower(at: c) } }

    func placeCube(at p: Vec3) { send(.objectAdd(x: p.x, y: p.y, z: p.z)) }

    func placeChessboard(at p: Vec3) {
        if let b = state?.chess?.board {
            send(.chessPlace(x: p.x, y: p.y, z: p.z, yaw: b.yaw))
        } else {
            send(.chessStart(x: p.x, y: p.y, z: p.z, yaw: 0))
        }
    }

    /// A new block tower with its base plate's top centre here (replaces an existing one).
    func placeTower(at p: Vec3) {
        send(.towerStart(x: p.x, y: p.y, z: p.z, yaw: 0, levels: Tower.defaultLevels))
    }

    /// Put up another Christmas tree here; the server stands it on the floor or the table under it.
    func placeTree(at p: Vec3) { send(.treePlace(x: p.x, y: p.y, z: p.z)) }

    /// Move that tree here with its decorations.
    func moveTree(_ id: String, to p: Vec3) { send(.treeMove(tree: id, x: p.x, y: p.y, z: p.z)) }

    /// A ball of that kind dropped here (the server keeps it in the room and out of tables, then it falls).
    func addBall(_ v: BallVariant, at p: Vec3) { send(.prop(.addBall(at: p, variant: v))) }

    /// A balloon here: helium ones float up to the ceiling, air ones sink to the floor.
    func addBalloon(_ c: BalloonColor, shape: BalloonShape, gas: BalloonGas, at p: Vec3) {
        send(.prop(.addBalloon(at: p, color: c, shape: shape, gas: gas)))
    }

    /// A covered dice set with `count` dice on the table top under (x, z), or on the floor.
    func placeDice(count: Int, at p: Vec3) { send(.prop(.dicePlace(at: p, count: count))) }

    func dice(_ c: DiceCommand, _ set: String) {
        switch c {
        case .shake: send(.prop(.diceShake(set: set)))
        case .lift: send(.prop(.diceLift(set: set)))
        case .cover: send(.prop(.diceCover(set: set)))
        }
    }

    /// Hang a new item at the target, naming the wall so it lands where the menu said.
    func hang(_ kind: DecorKind, at t: DecorTarget, style: FrameStyle? = nil, mat: Bool? = nil) {
        guard let s = state else { return }
        send(.decor(.add(kind: kind, at: t.point(kind, .medium, s.room), wall: t.wall, style: style, mat: mat)))
    }

    /// Move an item to the target (keeping its size; the height is the click's in Front view, the default in Top).
    func moveDecor(_ it: DecorState, to t: DecorTarget) {
        guard let s = state else { return }
        send(.decor(.move(id: it.id, at: t.point(it.kind, it.size, s.room), wall: t.wall)))
    }

    func markRegion(name: String, center c: Vec3, w: Double, h: Double, d: Double) {
        send(.landmarkAdd(name: name.trimmingCharacters(in: .whitespaces), x: c.x, y: c.y, z: c.z, w: max(0, w), h: max(0, h), d: max(0, d)))
    }

    /// "Undo Last Placement" with what it would remove, e.g. "Undo Last Placement (Cube)".
    var undoTitle: String {
        guard let last = state?.placements.last else { return "Undo Last Placement" }
        switch last {
        case .cube: return "Undo Last Placement (Cube)"
        case .chess: return "Undo Last Placement (Chessboard)"
        case .tower: return "Undo Last Placement (Block Tower)"
        case .tree(let id):
            let name = state?.tree(id: id)?.name ?? "Christmas Tree"
            return "Undo Last Placement (\(name))"
        case .browser: return "Undo Last Placement (Browser)"
        case .prop(let id): return "Undo Last Placement (\(state?.prop(id: id)?.name ?? "Prop"))"
        case .dice(let id): return "Undo Last Placement (\(state?.diceSet(id: id)?.name ?? "Dice"))"
        case .decor(let id):
            let name = state?.decor.first { $0.id == id }?.name ?? "Decoration"
            return "Undo Last Placement (\(name))"
        case .landmark(let id):
            let name = state?.landmarks.first { $0.id == id }?.name ?? "Region"
            return "Undo Last Placement (\(name))"
        case .landmarkUpdate(let id):
            let name = state?.landmarks.first { $0.id == id }?.name ?? "Region"
            return "Undo Last Placement (Change to \(name))"
        }
    }

    // MARK: landmark fit

    /// Open the panel, with the 3D view in the main area (it draws the proposals).
    func openLandmarkFit() {
        mainView = .threeD
        landmarkFit.isOpen = true
        refreshLandmarkFit()
    }

    /// Work the fit out again (the panel does nothing when it is closed or nothing changed).
    func refreshLandmarkFit() {
        landmarkFit.refresh(state: state, mesh: roomMesh.mesh, meshID: roomMesh.loadedID)
    }

    /// Send each proposal's messages: its `landmark.update` and, for a split, a `landmark.add` per part (one placement
    /// record each, so Undo takes them back one by one).
    func applyFits(_ ps: [LandmarkFit.Proposal]) {
        for p in ps { p.messages.forEach(send) }
    }

    // MARK: browser

    /// Open the panel beside the user (on their right), or move the open one there.
    func openBrowserBeside() { send(.browserOpen()) }

    /// Right-click "Place Browser Here": open the panel there, or move it there.
    func placeBrowser(at p: Vec3) {
        send(state?.browser == nil ? .browserOpen(at: p) : .browserPlace(p))
    }

    /// Why "Move browser to where I'm pointing" cannot be used; nil when it can.
    var moveBrowserDisabledReason: String? {
        guard let s = state else { return "No state yet" }
        if s.browser == nil { return "Open the browser first" }
        if s.headset?.connected != true { return "Needs a connected headset" }
        return RoomMath.pointingHand(s) == nil ? RoomMath.notPointingText : nil
    }

    func moveBrowserToPointing() {
        guard let s = state, s.browser != nil, let p = RoomMath.pointingHand(s) else { return }
        send(.browserPlace(p.target))
    }

    /// The panel in the current grid view.
    func zoomToBrowser() {
        guard let b = state?.browser else { return }
        showing3D = false // only the grid zooms (and shows the tree view)
        treeViewID = nil
        let planes = b.corners.map { mode.plane($0) }
        let r = PlaneRect(minA: planes.map(\.a).min()!, minB: planes.map(\.b).min()!,
                          maxA: planes.map(\.a).max()!, maxB: planes.map(\.b).max()!)
        zoom[mode] = r.padded(0.2, minSize: 0.6)
        zoomTarget[mode] = "browser"
    }

    // MARK: chess

    /// Click on a board intersection: select a piece of the side to move, or move the selection there.
    /// Returns false when the click was not used by chess (the caller then moves the cursor).
    func chessClick(_ sq: ChessSquare) -> Bool {
        guard let c = state?.chess else { return false }
        if let sel = selection {
            if sel == sq { selection = nil; return true }
            if let p = c.piece(at: sq), p.side == c.turn, c.status == "playing" {
                selection = sq
                return true
            }
            // Legal or not, send it: the server is the referee and its reason is shown.
            send(.chessMove(from: sel, to: sq))
            selection = nil
            return true
        }
        if let p = c.piece(at: sq), p.side == c.turn, c.status == "playing" {
            selection = sq
            lastRefusal = nil
            return true
        }
        return false
    }

    var legalTargets: [ChessSquare] {
        guard let sel = selection, let c = state?.chess else { return [] }
        return XiangqiRules.legalMoves(c, from: sel)
    }

    var selectionText: String {
        guard let sel = selection, let c = state?.chess, let p = c.piece(at: sel) else {
            return "Selected: none"
        }
        let name = XiangqiRules.pieceNames[p.type] ?? p.type
        let n = legalTargets.count
        return "Selected: \(p.side.name) \(name) \(Xiangqi.glyph(type: p.type, side: p.side)) at \(XiangqiRules.squareName(sel)) · \(n) legal move\(n == 1 ? "" : "s") · click a dot to move"
    }

    func rotateBoard() {
        guard let b = state?.chess?.board else { return }
        send(.chessPlace(x: b.x, y: b.y, z: b.z, yaw: ChessBoardPose.nextQuarterTurn(after: b.yaw)))
    }

    // MARK: zoom

    func zoomWholeRoom() {
        showing3D = false // only the grid zooms (and shows the tree view)
        treeViewID = nil
        zoom[mode] = nil
        zoomTarget[mode] = nil
    }

    func zoom(toLandmark lm: Landmark) {
        guard state != nil else { return }
        showing3D = false // only the grid zooms (and shows the tree view)
        treeViewID = nil
        var r = mode.rect(of: lm)
        r = r.padded(max(0.15, max(r.width, r.height) * 0.25), minSize: 0.4)
        zoom[mode] = r
        zoomTarget[mode] = lm.id
    }

    /// The board lies flat, so its zoom shows it in Top view.
    func zoomToBoard() {
        guard let b = state?.chess?.board else { return }
        showing3D = false
        treeViewID = nil
        mode = .top
        let pts = RoomMath.boardCorners(b)
        let r = PlaneRect(minA: pts.map(\.x).min()!, minB: pts.map(\.z).min()!,
                          maxA: pts.map(\.x).max()!, maxB: pts.map(\.z).max()!)
        zoom[.top] = r.padded(b.cell * 1.5)
        zoomTarget[.top] = "chess"
    }

    /// The tower in the current view: its side in Front, its footprint in Top. The cursor stays put.
    func zoomToTower() {
        guard let t = state?.tower else { return }
        showing3D = false // only the grid zooms (and shows the tree view)
        treeViewID = nil
        var pts = Tower.plateCorners(t.base, size: t.size)
        for b in t.blocks { pts += Tower.blockCorners(b, size: t.size) }
        let planes = pts.map { mode.plane($0) }
        let r = PlaneRect(minA: planes.map(\.a).min()!, minB: planes.map(\.b).min()!,
                          maxA: planes.map(\.a).max()!, maxB: planes.map(\.b).max()!)
        zoom[mode] = r.padded(0.12, minSize: 0.4)
        zoomTarget[mode] = "tower"
    }

    /// That tree (nil: the first): shown seen from where I stand (treeViewID); the grid behind it is zoomed to its
    /// silhouette and star in Front, its footprint in Top, for when the tree view is left with the Front / Top picker.
    func zoomToTree(_ id: String? = nil) {
        guard let t = id.flatMap({ state?.tree(id: $0) }) ?? state?.trees.first else { return }
        showing3D = false // only the grid zooms (and shows the tree view)
        defer { treeViewID = t.id }
        let r = t.foliageRadius
        let rect: PlaneRect = switch mode {
        case .front: PlaneRect(minA: t.base.x - r, minB: t.base.y, maxA: t.base.x + r, maxB: t.starPosition.y + t.starRadius)
        case .top: PlaneRect(minA: t.base.x - r, minB: t.base.z - r, maxA: t.base.x + r, maxB: t.base.z + r)
        }
        zoom[mode] = rect.padded(0.15, minSize: 0.5)
        zoomTarget[mode] = "tree:" + t.id
    }

    /// A dice set close up in the current view (true size, pips readable): its side in Front, from above in Top.
    func zoomToDice(_ id: String) {
        guard let d = state?.diceSet(id: id) else { return }
        showing3D = false // only the grid zooms (and shows the tree view)
        treeViewID = nil
        let c = mode.plane(d.base.position)
        let rect: PlaneRect = switch mode {
        case .front: PlaneRect(minA: c.a - 0.2, minB: c.b - 0.03, maxA: c.a + 0.2, maxB: c.b + 0.17)
        case .top: PlaneRect(minA: c.a - 0.2, minB: c.b - 0.2, maxA: c.a + 0.2, maxB: c.b + 0.2)
        }
        zoom[mode] = rect
        zoomTarget[mode] = "dice:" + id
    }

    func setZoom(_ r: PlaneRect?) {
        zoom[mode] = r
        zoomTarget[mode] = nil
    }
}

/// Tells the model when a context menu opens and closes (the tree pictures hold still meanwhile).
@MainActor
final class MenuOpenTracker: NSObject, NSMenuDelegate {
    var changed: ((Bool) -> Void)?
    func menuWillOpen(_ menu: NSMenu) { changed?(true) }
    func menuDidClose(_ menu: NSMenu) { DispatchQueue.main.async { [weak self] in self?.changed?(false) } }
}
