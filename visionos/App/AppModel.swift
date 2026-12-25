// App-wide state: settings, connection, latest server snapshot, room frame,
// calibration (two pinches or the automatic room scan) and the 20 Hz pose loop. Rendering lives in RoomRenderer.

import Foundation
import Observation
import RoomCore
import simd

@MainActor
@Observable
final class AppModel {
    // MARK: settings (persisted)

    var host: String = UserDefaults.standard.string(forKey: Keys.host) ?? "" {
        didSet { UserDefaults.standard.set(host, forKey: Keys.host) }
    }
    var port: Int = (UserDefaults.standard.object(forKey: Keys.port) as? Int) ?? 4517 {
        didSet { UserDefaults.standard.set(port, forKey: Keys.port) }
    }
    var showOutline: Bool = (UserDefaults.standard.object(forKey: Keys.outline) as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(showOutline, forKey: Keys.outline)
            renderer?.setOutlineVisible(showOutline)
        }
    }

    /// What a pinch on the Christmas tree's branches hangs (headset only, not sent to the server).
    var treeHang: TreeHang = TreeHang(rawValue: UserDefaults.standard.string(forKey: Keys.treeHang) ?? "") ?? .balls {
        didSet {
            UserDefaults.standard.set(treeHang.rawValue, forKey: Keys.treeHang)
            renderer?.tree.hang = treeHang
        }
    }

    // MARK: live state

    private(set) var connectionText = "Not connected"
    private(set) var isConnected = false
    private(set) var state: RoomState?
    private(set) var lastServerError: String?
    private(set) var trackingText = "Tracking starts when you enter the room."
    private(set) var handsAvailable = false
    private(set) var worldAvailable = false

    var immersiveOpen = false

    /// Calibrated frame, or nil while using the default.
    private(set) var calibratedFrame: RoomFrame? = AppModel.loadFrame()
    /// True once this session's ARKit reported the WorldAnchor saved at calibration.
    private(set) var frameAnchored = false
    private var anchorID: UUID? = UserDefaults.standard.string(forKey: Keys.anchor).flatMap(UUID.init(uuidString:)) {
        didSet { UserDefaults.standard.set(anchorID?.uuidString, forKey: Keys.anchor) }
    }

    var roomFrame: RoomFrame {
        calibratedFrame ?? RoomFrame.defaultFrame(size: state?.room ?? .default)
    }

    // MARK: calibration

    enum CalibrationPhase: Equatable {
        case off
        case firstCorner
        case secondCorner(corner: SIMD3<Float>, yaw: Float)
        case failed(String)
        case succeeded(RoomSize)
        /// Automatic scan running; the live proposal is `scanResult`.
        case scanning
        case scanned(RoomSize, furniture: Int, sent: Bool)
    }

    private(set) var calibration: CalibrationPhase = .off
    /// Latest proposal of the room scan (only while scanning).
    private(set) var scanResult: RoomScanResult?
    /// Whether the scan's planes were limited to the room ARKit says the user is in.
    private(set) var scanInRoom = false
    private var scanTick = 0
    private var scanForward: SIMD3<Float>?
    /// When the scan started, for the "no surfaces yet" hint.
    private var scanStartedAt = Date.distantPast
    /// Why the scan is not making progress right now (no head pose, no surfaces yet), set by the scan tick.
    private(set) var scanProblem: String?

    var calibrationInstructions: String? {
        switch calibration {
        case .off: return nil
        case .firstCorner:
            return "Step 1 of 2: stand at the front of the room area, face into it, and pinch (thumb + index) at the FRONT-LEFT corner on the FLOOR."
        case .secondCorner:
            return "Step 2 of 2: walk over and pinch at the BACK-RIGHT corner at CEILING height (or as high as the box should go). The preview box follows your fingers."
        case .failed(let why): return "Calibration failed: \(why) Press Scan room or Calibrate by hand to try again."
        case .succeeded(let s):
            return String(format: "Calibrated: %.2f m wide x %.2f m high x %.2f m deep. Sent to the server.", s.width, s.height, s.depth)
        case .scanning:
            var lines: [String] = []
            if let p = scanProblem { lines.append(p) }
            guard let r = scanResult else {
                lines.insert("Scanning… look around the room. Found: nothing yet.", at: 0)
                return lines.joined(separator: "\n")
            }
            lines.insert(contentsOf: ["Scanning… look around the room. Found: \(r.foundText).",
                                      "Proposed room: \(r.sizeText)."], at: 0)
            if let g = r.guessText { lines.append(g) }
            lines.append(scanInRoom ? "Using only the surfaces of the room you are in."
                                    : "Using every surface seen so far (room tracking not available).")
            lines.append("Stand at the front of the area, face into it, then press Use this room.")
            return lines.joined(separator: "\n")
        case .scanned(let s, let n, let sent):
            let size = String(format: "%.2f m wide x %.2f m high x %.2f m deep", s.width, s.height, s.depth)
            return sent
                ? "Room set from the scan: \(size). Sent to the server with \(n) furniture landmark\(n == 1 ? "" : "s")."
                : "Room set from the scan: \(size). Not connected, so the server did not get it: connect and scan again."
        }
    }

    // MARK: room mesh

    /// `Room mesh: not sent`, `Room mesh: sending 42,180 triangles…`, `Room mesh: sent 21:04, 38,512 triangles`, …
    private(set) var meshStatus = "Room mesh: not sent"
    private(set) var meshSending = false
    /// The tracking's mesh generation at the last send that worked (the automatic re-send waits for a change).
    private var meshSentGeneration = -1
    private var meshAttemptAt = Date.distantPast
    private var meshAutoTask: Task<Void, Never>?
    /// The automatic re-send happens at most this often (while the room is open, calibrated and the mesh changed).
    static let meshResendSeconds: TimeInterval = 60

    // MARK: collaborators

    let client = WebSocketClient()
    let tracking = TrackingService()
    private(set) var renderer: RoomRenderer?
    /// The headset's web view for the shared browser panel (kept for the app's life, so the page survives leaving the room).
    let browserWeb = BrowserWebController()

    private var poseTask: Task<Void, Never>?
    private var pinch = (left: PinchDetector(), right: PinchDetector())
    private var lastPoseJSON = ""
    private var lastPoseSentAt = Date.distantPast
    /// Cursor position as last pushed by a fingertip, used for ~0.5 s instead of the lagging snapshot.
    private var cursorPrediction = CursorPrediction()
    /// Fingertips of the previous tick (right, left), for the push direction when a tip sits on the centre.
    private var lastTips: [Vec3?] = []

    init() {
        client.onStatus = { [weak self] s in self?.apply(status: s) }
        client.onMessage = { [weak self] m in self?.handle(m) }
        tracking.onAvailability = { [weak self] a in self?.apply(tracking: a) }
        tracking.onWorldAnchor = { [weak self] id, m, tracked in self?.worldAnchor(id: id, transform: m, tracked: tracked) }
        browserWeb.send = { [weak self] m in self?.send(m) }
        browserWeb.sendFrame = { [weak self] d in self?.client.send(data: d) }
        connect()
    }

    // MARK: connection

    var serverURL: URL? {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, (1...65535).contains(port) else { return nil }
        let bracketed = h.contains(":") && !h.hasPrefix("[") ? "[\(h)]" : h // IPv6
        return URL(string: "ws://\(bracketed):\(port)/ws?role=headset")
    }

    func connect() {
        guard let url = serverURL else {
            client.disconnect()
            isConnected = false
            connectionText = "Enter the Mac's LAN IP above (the Mac running bun run dev)."
            return
        }
        client.connect(to: url)
    }

    private func apply(status: WebSocketClient.Status) {
        switch status {
        case .idle: isConnected = false; connectionText = "Not connected"
        case .connecting(let u): isConnected = false; connectionText = "Connecting to \(u) …"
        case .connected(let u): isConnected = true; connectionText = "Connected to \(u)"
        case .waiting(let u, let n): isConnected = false; connectionText = "Can't reach \(u). Retrying in \(n) s …"
        }
    }

    private func handle(_ message: ServerMessage) {
        switch message {
        case .state(let s):
            let roomChanged = s.room != state?.room
            state = s
            if roomChanged && calibratedFrame == nil { renderer?.update(frame: roomFrame) }
            renderer?.update(state: s)
            browserWeb.update(s.browser, consoles: s.consoles)
        case .error(let reason, let code):
            lastServerError = reason
            renderer?.serverError(reason, code: code)
        case .browserInput(let input):
            browserWeb.perform(input)
        case .other:
            break
        }
    }

    func send(_ m: ClientMessage) { client.send(m) }

    // MARK: immersive lifecycle

    func makeRenderer() -> RoomRenderer {
        if let renderer { return renderer }
        let r = RoomRenderer(send: { [weak self] m in self?.send(m) })
        renderer = r
        r.update(frame: roomFrame)
        r.setOutlineVisible(showOutline)
        r.tree.hang = treeHang
        r.decor.serverURL = { [weak self] in self?.serverURL }
        r.props.handJointsNow = { [weak self] in self?.tracking.handJoints() ?? (nil, nil) }
        if let state { r.update(state: state) }
        return r
    }

    func immersiveDidAppear() {
        immersiveOpen = true
        Task { await tracking.start() }
        meshAutoTask?.cancel()
        meshAutoTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                self?.autoSendRoomMesh()
            }
        }
        poseTask?.cancel()
        poseTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.poseTick()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func immersiveDidDisappear() {
        immersiveOpen = false
        poseTask?.cancel()
        poseTask = nil
        meshAutoTask?.cancel()
        meshAutoTask = nil
        tracking.stop()
        frameAnchored = false
        renderer = nil
        if case .firstCorner = calibration { calibration = .off }
        if case .secondCorner = calibration { calibration = .off }
        if case .scanning = calibration { calibration = .off; scanResult = nil }
        renderer?.setCalibrationPreview(nil, marker: nil)
    }

    private func apply(tracking a: TrackingService.Availability) {
        switch a {
        case .notStarted:
            handsAvailable = false; worldAvailable = false
            trackingText = "Tracking starts when you enter the room."
        case .running(let h, let w, let planes, let room, let note):
            handsAvailable = h; worldAvailable = w
            var on: [String] = []
            if w { on.append("head") }
            if h { on.append("hands") }
            if planes { on.append("surfaces") }
            if room { on.append("room") }
            var off: [String] = []
            if !w { off.append("head tracking not available") }
            if !h { off.append("hand tracking not available") }
            if !planes || !room { off.append(note ?? (planes ? "room tracking not available" : "surface detection not available")) }
            trackingText = "Tracking: \(on.isEmpty ? "nothing" : on.joined(separator: ", "))"
                + (off.isEmpty ? "." : " (\(off.joined(separator: "; "))).")
        case .unavailable(let why):
            handsAvailable = false; worldAvailable = false
            trackingText = why
        }
    }

    // MARK: calibration

    func startCalibration() {
        guard immersiveOpen, handsAvailable, worldAvailable else {
            calibration = .failed("Calibration needs hand and head tracking (enter the room on a real Vision Pro).")
            return
        }
        calibration = .firstCorner
        pinch = (PinchDetector(), PinchDetector())
    }

    func cancelCalibration() {
        calibration = .off
        scanResult = nil
        renderer?.setCalibrationPreview(nil, marker: nil)
    }

    // MARK: room scan

    func startScan() {
        guard immersiveOpen else {
            calibration = .failed("Enter the room first.")
            return
        }
        if tracking.availability == .notStarted {
            calibration = .failed("Tracking is still starting. Wait for the Tracking line to say surfaces, then press Scan room again.")
            return
        }
        guard worldAvailable else {
            calibration = .failed("Scanning needs head tracking, which is not running right now (see the Tracking line).")
            return
        }
        guard tracking.planesRunning else {
            let why = tracking.scanNote.map { " (\($0))" } ?? ""
            calibration = .failed("Scanning needs surface detection, which is not running\(why). Allow Surroundings for this app in Settings > Privacy, then leave and enter the room again.")
            return
        }
        scanResult = nil
        scanTick = 0
        scanForward = nil
        scanProblem = nil
        scanStartedAt = Date()
        calibration = .scanning
    }

    /// Re-fit about twice a second from the planes seen so far; depth follows where the user faces.
    private func handleScan(head: simd_float4x4?) {
        scanTick += 1
        guard scanTick % 10 == 1 else { return }
        guard tracking.planesRunning else {
            setScanProblem("Surface detection stopped\(tracking.scanNote.map { " (\($0))" } ?? ""), so the scan cannot see anything new.")
            return
        }
        guard let head else {
            setScanProblem("Scanning needs head tracking, which is not running right now.")
            return
        }
        let pos = SIMD3<Float>(head.columns.3.x, head.columns.3.y, head.columns.3.z)
        let fwd = -SIMD3<Float>(head.columns.2.x, head.columns.2.y, head.columns.2.z)
        if RoomFrame.yaw(facing: fwd) != nil { scanForward = fwd }
        let seen = tracking.scannedPlanes()
        scanInRoom = seen.inRoom
        setScanProblem(seen.planes.isEmpty && Date().timeIntervalSince(scanStartedAt) >= 5
            ? "No surfaces reported yet — keep looking around slowly." : nil)
        let r = RoomScanFitter.fit(planes: seen.planes, headPosition: pos, headForward: scanForward)
        guard r != scanResult else { return }
        scanResult = r
        renderer?.setScanPreview(r)
    }

    private func setScanProblem(_ p: String?) {
        if p != scanProblem { scanProblem = p }
    }

    /// Accept the scan: the same as a successful two-pinch calibration, then replace the
    /// auto-named furniture landmarks (`Table 1`, `Seat 2`, ...) with the scanned ones.
    func useScannedRoom() {
        guard case .scanning = calibration, let r = scanResult else { return }
        let frame = r.frame
        calibratedFrame = frame
        Self.save(frame)
        renderer?.setCalibrationPreview(nil, marker: nil)
        renderer?.update(frame: frame)
        let sent = client.isOpen
        // Messages are applied in order, so the landmarks are clamped against the new room size.
        send(.roomSet(frame.size))
        for lm in state?.landmarks ?? [] where RoomScanFitter.isAutoLandmarkName(lm.name) {
            send(.landmarkRemove(id: lm.id))
        }
        func mm(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        for f in r.furniture {
            send(.landmarkAdd(name: f.name, x: mm(f.center.x), y: mm(f.center.y), z: mm(f.center.z),
                              w: mm(f.w), h: mm(f.h), d: mm(f.d), kind: f.kind.rawValue))
        }
        calibration = .scanned(frame.size, furniture: r.furniture.count, sent: sent)
        scanResult = nil
        anchorFrame(frame)
        sendRoomMesh()
    }

    func resetCalibration() {
        if let id = anchorID { Task { await tracking.removeWorldAnchor(id) } }
        anchorID = nil
        frameAnchored = false
        calibratedFrame = nil
        UserDefaults.standard.removeObject(forKey: Keys.frame)
        calibration = .off
        renderer?.update(frame: roomFrame)
    }

    private func handleCalibration(pinchAt point: SIMD3<Float>?, livePoint: SIMD3<Float>?, head: simd_float4x4?) {
        switch calibration {
        case .firstCorner:
            renderer?.setCalibrationPreview(nil, marker: livePoint)
            guard let point, let head else { return }
            let fwd = -SIMD3<Float>(head.columns.2.x, head.columns.2.y, head.columns.2.z)
            guard let yaw = RoomFrame.yaw(facing: fwd) else {
                calibration = .failed(CalibrationError.headLooksVertical.description)
                return
            }
            calibration = .secondCorner(corner: point, yaw: yaw)
        case .secondCorner(let a, let yaw):
            if let live = livePoint {
                let s = Calibration.measure(frontLeftFloor: a, backRightTop: live, yaw: yaw)
                renderer?.setCalibrationPreview(RoomFrame(origin: a, yaw: yaw, size: s), marker: live)
            }
            guard let b = point else { return }
            let probe = Calibration.measure(frontLeftFloor: a, backRightTop: b, yaw: yaw)
            let m = Calibration.minimumSide
            guard probe.width >= m, probe.height >= m, probe.depth >= m else {
                calibration = .failed(CalibrationError.tooSmall(probe).description)
                renderer?.setCalibrationPreview(nil, marker: nil)
                return
            }
            let frame = RoomFrame(origin: a, yaw: yaw, size: probe)
            calibratedFrame = frame
            Self.save(frame)
            renderer?.setCalibrationPreview(nil, marker: nil)
            renderer?.update(frame: frame)
            send(.roomSet(probe))
            calibration = .succeeded(probe)
            anchorFrame(frame)
            sendRoomMesh()
        default:
            break
        }
    }

    /// Saves the calibrated origin as a WorldAnchor so it survives the immersive-space origin
    /// moving (it is re-set to the user's feet on every open) and app relaunches.
    private func anchorFrame(_ frame: RoomFrame) {
        let old = anchorID
        Task {
            if let old { await tracking.removeWorldAnchor(old) }
            do {
                anchorID = try await tracking.addWorldAnchor(frame.transform)
                frameAnchored = anchorID != nil
            } catch {
                anchorID = nil
                frameAnchored = false
            }
        }
    }

    private func worldAnchor(id: UUID, transform: simd_float4x4, tracked: Bool) {
        guard id == anchorID, tracked, let saved = calibratedFrame,
              let frame = RoomFrame(transform: transform, size: saved.size) else { return }
        frameAnchored = true
        if frame != calibratedFrame {
            calibratedFrame = frame
            Self.save(frame)
            renderer?.update(frame: frame)
        }
    }

    // MARK: room mesh

    /// Build the room mesh from the scene reconstruction seen so far (off the main actor) and upload it
    /// (POST /mesh). After a calibration it first waits for the server's room to be the new one, because the
    /// server refuses a mesh built for another room size. Progress and failures go to `meshStatus`.
    func sendRoomMesh() {
        guard !meshSending else { return }
        guard immersiveOpen else { meshStatus = "Room mesh: enter the room first"; return }
        guard tracking.meshRunning else {
            if !TrackingService.meshSupported {
                meshStatus = "Room mesh: not available on this device"
            } else {
                meshStatus = "Room mesh: scene reconstruction \(tracking.meshNote ?? "is not running")"
            }
            return
        }
        guard let server = serverURL, let url = RoomMesh.url(server: server) else {
            meshStatus = "Room mesh: not connected — enter the Mac's address above"
            return
        }
        let anchors = tracking.meshAnchors()
        guard !anchors.isEmpty else { meshStatus = "Room mesh: nothing scanned yet — look around the room"; return }
        let frame = roomFrame
        let room = frame.size
        let generation = tracking.meshGeneration
        meshSending = true
        meshAttemptAt = Date()
        meshStatus = "Room mesh: building from \(anchors.count) surface piece\(anchors.count == 1 ? "" : "s")…"
        Task {
            defer { meshSending = false }
            let result = await Task.detached(priority: .utility) { RoomMeshCapture.build(anchors: anchors, frame: frame, room: room) }.value
            let mesh = result.built.mesh
            guard mesh.triangleCount > 0 else {
                meshStatus = "Room mesh: nothing inside the room box yet — look around the room"
                return
            }
            // A calibration's room.set goes over the WebSocket; wait (up to 5 s) until the server has that room.
            for _ in 0..<50 where !(state.map { RoomMesh.sameRoom($0.room, room) } ?? false) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let s = state, RoomMesh.sameRoom(s.room, room) else {
                meshStatus = "Room mesh: not sent — the server's room is not this room yet. Press Send room mesh again."
                return
            }
            meshStatus = "Room mesh: sending \(RoomMeshText.count(mesh.triangleCount)) triangles…"
            let data = await Task.detached(priority: .utility) { mesh.encode() }.value
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.timeoutInterval = 30
            do {
                let (body, resp) = try await URLSession.shared.upload(for: req, from: data)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 || code == 201 else {
                    let why = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    meshStatus = "Room mesh: failed — the server answered \(code)\(why.isEmpty ? "" : ": \(why)")"
                    return
                }
                meshSentGeneration = generation
                meshStatus = "Room mesh: sent \(RoomMeshText.clock(Date())), \(RoomMeshText.count(mesh.triangleCount)) triangles"
            } catch {
                meshStatus = "Room mesh: failed — \(error.localizedDescription)"
            }
        }
    }

    /// Every 10 s while the room is open: re-send when the room is calibrated, the mesh changed since the last
    /// send that worked, and the last attempt is at least `meshResendSeconds` ago.
    private func autoSendRoomMesh() {
        guard immersiveOpen, !meshSending, calibratedFrame != nil, client.isOpen, tracking.meshRunning,
              tracking.meshGeneration != meshSentGeneration,
              Date().timeIntervalSince(meshAttemptAt) >= Self.meshResendSeconds else { return }
        if case .scanning = calibration { return }
        if case .firstCorner = calibration { return }
        if case .secondCorner = calibration { return }
        sendRoomMesh()
    }

    // MARK: chess

    /// Start a game on a board floating ~0.45 m in front of the user, Red facing them.
    func startChessHere() {
        let room = state?.room ?? .default
        var centre = Vec3(room.width / 2, 1.0, min(0.8, room.depth / 2))
        var yaw = 0.0
        if let head = state?.headset?.head {
            let f = head.forward
            let flat = (f.x * f.x + f.z * f.z).squareRoot()
            if flat > 0.1 {
                centre = Vec3(head.pos.x + f.x / flat * 0.45, max(0.3, head.pos.y - 0.5), head.pos.z + f.z / flat * 0.45)
                centre = RoomGeometry.clamp(centre, to: room)
                yaw = ChessBoardPose.yawFacingAway(from: head.pos, boardAt: centre) ?? 0
            }
        }
        send(.chessStart(x: centre.x, y: centre.y, z: centre.z, yaw: yaw))
    }

    // MARK: block tower

    /// Build a tower ~0.55 m in front of the user, its top surface ~0.75 m below their eyes.
    func startTowerHere() {
        let p = Tower.startPose(head: state?.headset?.head, room: state?.room ?? .default)
        func mm(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        send(.towerStart(x: mm(p.position.x), y: mm(p.position.y), z: mm(p.position.z), yaw: mm(p.yaw)))
    }

    // MARK: Christmas tree

    /// The tree the control panel's tree controls act on: the one picked there, else the newest.
    var selectedTreeID: String?
    var selectedTree: TreeState? {
        guard let s = state else { return nil }
        return selectedTreeID.flatMap { s.tree(id: $0) } ?? s.trees.last
    }

    /// Put up another tree 1.2 m ahead on the floor; the server stands it on a table or seat if one is there
    /// and picks the height (refused when there are 6 or it would overlap another tree). The new tree becomes
    /// the one the control panel acts on.
    func placeTreeHere() {
        let p = Tree.startPosition(head: state?.headset?.head, room: state?.room ?? .default)
        func mm(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        selectedTreeID = nil
        send(.treePlace(x: mm(p.x), y: 0, z: mm(p.z)))
    }

    /// Move that tree 1.2 m ahead, keeping its decorations.
    func moveTreeHere(_ id: String) {
        let p = Tree.startPosition(head: state?.headset?.head, room: state?.room ?? .default)
        func mm(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        send(.treeMove(tree: id, x: mm(p.x), y: 0, z: mm(p.z)))
    }

    /// Open the browser panel on my right (or bring it back there); the server works out the spot from my head.
    func openBrowserBeside() { send(.browserOpen()) }

    // MARK: 20 Hz pose loop

    private func poseTick() {
        let frame = roomFrame
        let room = state?.room ?? frame.size
        let head = tracking.deviceTransform()
        let joints = tracking.handJoints()

        // Pinches drive calibration.
        let leftPinch = pinch.left.update(thumbTip: joints.left?.thumbTip, indexTip: joints.left?.index.tip)
        let rightPinch = pinch.right.update(thumbTip: joints.right?.thumbTip, indexTip: joints.right?.index.tip)
        if calibration == .scanning {
            handleScan(head: head)
        } else if calibration != .off {
            let pinchPoint: SIMD3<Float>? =
                rightPinch ? joints.right.map(HandHeuristics.pinchPoint)
                : leftPinch ? joints.left.map(HandHeuristics.pinchPoint) : nil
            let live = joints.right.map(HandHeuristics.pinchPoint) ?? joints.left.map(HandHeuristics.pinchPoint)
            handleCalibration(pinchAt: pinchPoint, livePoint: live, head: head)
        }

        guard client.isOpen, let head else { return }
        let headPose = PoseBuilder.round(PoseBuilder.head(frame: frame, deviceTransform: head))
        let landmarks = state?.landmarks ?? []
        let left = PoseBuilder.hand(frame: frame, room: room, landmarks: landmarks, joints: joints.left)
        let right = PoseBuilder.hand(frame: frame, room: room, landmarks: landmarks, joints: joints.right)
        renderer?.headRoomPosition = headPose.pos

        let msg = ClientMessage.headsetPose(head: headPose, hands: Hands(left: left, right: right))
        let json = msg.json()
        let now = Date()
        if json != lastPoseJSON || now.timeIntervalSince(lastPoseSentAt) >= 1 {
            lastPoseJSON = json
            lastPoseSentAt = now
            client.send(msg)
        }

        // After the pose, so the server checks a grab against where the hand is now.
        renderer?.props.handsTick(left: joints.left, right: joints.right, enabled: calibration == .off || isCalibrationFinished)
        pushCursor(tips: [right.indexTip, left.indexTip], room: room)
    }

    /// Push the cursor like a ball with either fingertip (not while calibrating, dragging a piece or the
    /// browser panel, with a fingertip at the panel, or while the server makes the cursor follow the hand or head).
    /// Works from the position we last sent, because `state.cursor` is a round trip behind.
    private func pushCursor(tips: [Vec3?], room: RoomSize) {
        defer { lastTips = tips }
        let now = ProcessInfo.processInfo.systemUptime
        guard calibration == .off || isCalibrationFinished, renderer?.isDragging != true,
              state?.follow == .off, let server = state?.cursor else {
            cursorPrediction.reset()
            return
        }
        let cursor = cursorPrediction.cursor(server: server, now: now)
        var current: [Vec3] = [], previous: [Vec3?] = []
        let panel = state?.browser
        for (i, tip) in tips.enumerated() {
            // A fingertip at the browser panel (or its keyboard) is using the page, not pushing the cursor.
            guard let tip, panel?.isNear(tip, keyboardShown: browserWeb.keyboardShown) != true else { continue }
            current.append(tip)
            previous.append(i < lastTips.count ? lastTips[i] : nil)
        }
        guard let pushed = CursorPush.push(cursor: cursor, tips: current, previousTips: previous, room: room) else { return }
        let p = PoseBuilder.round(pushed)
        guard p != cursor else { return }
        client.send(.cursorSet(p))
        cursorPrediction.sent(p, at: now)
    }

    private var isCalibrationFinished: Bool {
        switch calibration {
        case .failed, .succeeded, .scanned: return true
        default: return false
        }
    }

    // MARK: persistence

    private enum Keys {
        static let host = "serverHost"
        static let port = "serverPort"
        static let treeHang = "treeHang"
        static let outline = "showOutline"
        static let frame = "roomFrame.v1"
        static let anchor = "roomAnchorID.v1"
    }

    private static func loadFrame() -> RoomFrame? {
        guard let data = UserDefaults.standard.data(forKey: Keys.frame) else { return nil }
        return try? JSONDecoder().decode(RoomFrame.self, from: data)
    }

    private static func save(_ frame: RoomFrame) {
        if let data = try? JSONEncoder().encode(frame) { UserDefaults.standard.set(data, forKey: Keys.frame) }
    }
}
