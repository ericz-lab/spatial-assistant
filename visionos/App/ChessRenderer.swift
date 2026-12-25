// Xiangqi board + pieces, diffed by piece id, with look-and-pinch dragging of Red pieces
// and of the board itself (by the handle on its right edge).
//
// Board entity: positioned at the board centre (room-local), rotated by -yaw about +y;
// its children use (lx, height, -lz) — see ChessBoardPose.entityPosition.

import RealityKit
import RoomCore
import UIKit

@MainActor
final class ChessRenderer {
    let root = Entity()
    private let board = Entity()
    private let slab = ModelEntity()
    private let grid = ModelEntity()
    private let handle = ModelEntity()
    private let pieceRoot = Entity()
    private let highlightFrom = ModelEntity()
    private let highlightTo = ModelEntity()
    private let status: ModelEntity

    var worldToRoom: (SIMD3<Float>) -> Vec3 = { Vec3(Double($0.x), Double($0.y), Double(-$0.z)) }
    var roomToWorld: (Vec3) -> SIMD3<Float> = { RoomFrame.roomToLocal($0) }
    var headRoomPosition: Vec3?

    private let send: (ClientMessage) -> Void
    private var chess: ChessState?
    private var builtCell: Double = 0
    private var statusText = ""
    /// Language of the label (`state.language`); set by RoomRenderer before each update.
    var language: PromptLanguage = .zh {
        didSet { if language != oldValue { updateStatus() } }
    }
    private var topMaterials: [String: UnlitMaterial] = [:]
    private var bodyMaterial = SimpleMaterial(color: UIColor(red: 0.93, green: 0.83, blue: 0.62, alpha: 1), roughness: 0.6, isMetallic: false)

    @MainActor private final class Piece {
        let entity = Entity()
        var model: ChessPiece
        var anim: (from: SIMD3<Float>, to: SIMD3<Float>, t: Float, duration: Float, arc: Float)?
        init(model: ChessPiece) { self.model = model }
    }
    private var pieces: [String: Piece] = [:]

    private enum Drag {
        case piece(id: String, from: ChessSquare, startWorld: SIMD3<Float>, startPieceWorld: SIMD3<Float>)
        case board(startWorld: SIMD3<Float>, startCentreWorld: SIMD3<Float>)
    }
    private var drag: Drag?
    var isDragging: Bool { drag != nil }

    private struct PendingMove { let id: String; let from: ChessSquare; let movesCount: Int; let deadline: Date }
    private var pendingMove: PendingMove?
    private struct PendingPlace { let before: ChessBoardPose; let deadline: Date }
    private var pendingPlace: PendingPlace?
    /// Board pose currently shown (state pose, or the one being dragged / awaiting confirmation).
    private var shownBoard: ChessBoardPose?

    init(send: @escaping (ClientMessage) -> Void) {
        self.send = send
        status = Drawing.labelEntity("", lineHeight: 0.03)
        root.addChild(board)
        board.addChild(slab)
        board.addChild(grid)
        board.addChild(handle)
        board.addChild(pieceRoot)
        board.addChild(highlightFrom)
        board.addChild(highlightTo)
        board.addChild(status)
        root.isEnabled = false
    }

    private var cell: Float { Float(chess?.board.cell ?? ChessBoardPose.defaultCell) }
    private var pieceHeight: Float { cell * 0.35 }

    // MARK: state

    func update(_ new: ChessState?) {
        guard let new else {
            chess = nil
            root.isEnabled = false
            for p in pieces.values { p.entity.removeFromParent() }
            pieces = [:]
            drag = nil; pendingMove = nil; pendingPlace = nil; shownBoard = nil
            return
        }
        let old = chess
        chess = new
        root.isEnabled = true
        if builtCell != new.board.cell { buildBoard(cell: new.board.cell) }

        // Board pose: keep the local one while dragging or until the server confirms a placement.
        if let p = pendingPlace, new.board == p.before { /* not applied yet */ }
        else { pendingPlace = nil }
        if !isDraggingBoard && pendingPlace == nil { setBoard(new.board) }

        // Pending piece move resolves once the move list changes.
        if let pm = pendingMove, new.moves.count != pm.movesCount { pendingMove = nil }

        var seen = Set<String>()
        for m in new.pieces {
            seen.insert(m.id)
            if let p = pieces[m.id] {
                let moved = p.model.square != m.square
                p.model = m
                if isBeingDragged(m.id) || pendingMove?.id == m.id { continue }
                if moved || old?.board.cell != new.board.cell { animate(p, to: m.square) }
            } else {
                let p = Piece(model: m)
                buildPiece(p)
                p.entity.position = Self.pos(m.square, cell: Double(cell), height: 0)
                pieceRoot.addChild(p.entity)
                pieces[m.id] = p
            }
        }
        for (id, p) in pieces where !seen.contains(id) {
            p.entity.removeFromParent()
            pieces[id] = nil
        }

        // Last move highlight.
        if let lm = new.lastMove {
            highlightFrom.position = Self.pos(lm.from, cell: Double(cell), height: 0.0012)
            highlightTo.position = Self.pos(lm.to, cell: Double(cell), height: 0.0012)
            highlightFrom.isEnabled = true
            highlightTo.isEnabled = true
        } else {
            highlightFrom.isEnabled = false
            highlightTo.isEnabled = false
        }

        updateInteractivity()
        updateStatus()
    }

    func serverError(_ reason: String, code: String?) {
        if let pm = pendingMove {
            pendingMove = nil
            if let p = pieces[pm.id] { animate(p, to: p.model.square) }
            updateInteractivity()
        }
        if let pp = pendingPlace {
            pendingPlace = nil
            setBoard(chess?.board ?? pp.before)
        }
        flashStatus(Prompts.refusal(code: code, reason: reason, language))
    }

    // MARK: per frame

    func tick(_ dt: Float) {
        let now = Date()
        if let pm = pendingMove, now > pm.deadline {
            pendingMove = nil
            if let p = pieces[pm.id] { animate(p, to: p.model.square) }
            updateInteractivity()
        }
        if let pp = pendingPlace, now > pp.deadline {
            pendingPlace = nil
            if let b = chess?.board { setBoard(b) }
        }
        if let until = flashUntil, now > until { flashUntil = nil; updateStatus() }
        for p in pieces.values {
            guard var a = p.anim else { continue }
            a.t = min(1, a.t + dt / a.duration)
            let s = a.t * a.t * (3 - 2 * a.t)
            var pos = simd_mix(a.from, a.to, SIMD3<Float>(repeating: s))
            pos.y += a.arc * 4 * s * (1 - s)
            p.entity.position = pos
            p.anim = a.t >= 1 ? nil : a
        }
    }

    // MARK: dragging (scene/world points from the gesture)

    func dragChanged(entity: Entity, start: SIMD3<Float>, current: SIMD3<Float>) {
        guard let chess else { return }
        if drag == nil {
            if let tag = entity.components[PieceTag.self], let p = pieces[tag.id] {
                guard p.model.side == .red, chess.isUsersTurn, pendingMove == nil else { return }
                p.anim = nil
                drag = .piece(id: tag.id, from: p.model.square, startWorld: start, startPieceWorld: p.entity.position(relativeTo: nil))
            } else if entity.components[BoardHandleTag.self] != nil {
                drag = .board(startWorld: start, startCentreWorld: board.position(relativeTo: nil))
            } else {
                return
            }
        }
        switch drag {
        case .piece(let id, _, let s0, let p0)?:
            guard let p = pieces[id], let pose = shownBoard else { return }
            let room = worldToRoom(p0 + (current - s0))
            var l = pose.roomToLocal(room)
            let c = Double(cell)
            l.x = min(max(l.x, -4.6 * c), 4.6 * c)
            l.y = min(max(l.y, -5.1 * c), 5.1 * c)
            p.entity.position = ChessBoardPose.entityPosition(lx: l.x, lz: l.y, height: Double(pieceHeight) * 0.8)
        case .board(let s0, let c0)?:
            guard var pose = shownBoard else { return }
            let room = worldToRoom(c0 + (current - s0))
            pose.x = room.x; pose.y = max(0, room.y); pose.z = room.z
            setBoard(pose, keepState: true)
        case nil:
            break
        }
    }

    func dragEnded() {
        defer { drag = nil; updateInteractivity() }
        switch drag {
        case .piece(let id, let from, _, _)?:
            guard let p = pieces[id], let chess else { return }
            let l = ChessBoardPose.boardLocal(fromEntityPosition: p.entity.position)
            guard let to = shownBoard?.nearestIntersection(lx: l.x, lz: l.y), to != from else {
                animate(p, to: from)
                return
            }
            animate(p, to: to, duration: 0.12, arc: 0)
            pendingMove = PendingMove(id: id, from: from, movesCount: chess.moves.count, deadline: Date().addingTimeInterval(1))
            send(.chessMove(from: from, to: to))
        case .board?:
            guard var pose = shownBoard, let before = chess?.board else { return }
            if let head = headRoomPosition,
               let yaw = ChessBoardPose.yawFacingAway(from: head, boardAt: Vec3(pose.x, pose.y, pose.z)) {
                pose.yaw = yaw
            }
            setBoard(pose, keepState: true)
            pendingPlace = PendingPlace(before: before, deadline: Date().addingTimeInterval(1))
            // snap false: the hand sets the height, the server does not put it back on the table top.
            send(.chessPlace(x: pose.x, y: pose.y, z: pose.z, yaw: pose.yaw, snap: false))
        case nil:
            break
        }
    }

    // MARK: helpers

    private var isDraggingBoard: Bool { if case .board? = drag { return true } else { return false } }
    private func isBeingDragged(_ id: String) -> Bool {
        if case .piece(let d, _, _, _)? = drag { return d == id } else { return false }
    }

    private static func pos(_ sq: ChessSquare, cell: Double, height: Double) -> SIMD3<Float> {
        let l = ChessBoardPose.local(file: sq.file, rank: sq.rank, cell: cell)
        return ChessBoardPose.entityPosition(lx: l.x, lz: l.y, height: height)
    }

    private func animate(_ p: Piece, to sq: ChessSquare, duration: Float = 0.3, arc: Float? = nil) {
        let target = Self.pos(sq, cell: Double(cell), height: 0)
        let from = p.entity.position
        if simd_distance(from, target) < 1e-4 { p.entity.position = target; p.anim = nil; return }
        p.anim = (from, target, 0, duration, arc ?? cell * 0.8)
    }

    private func setBoard(_ pose: ChessBoardPose, keepState: Bool = false) {
        shownBoard = pose
        board.position = RoomFrame.roomToLocal(Vec3(pose.x, pose.y, pose.z))
        board.orientation = pose.localRotation
    }

    private func updateInteractivity() {
        let interactive = (chess?.isUsersTurn ?? false) && pendingMove == nil
        for p in pieces.values where p.model.side == .red {
            p.entity.components[InputTargetComponent.self]?.isEnabled = interactive
        }
    }

    private var flashUntil: Date?
    private func flashStatus(_ text: String) {
        flashUntil = Date().addingTimeInterval(2.5)
        setStatus(text)
    }

    private func updateStatus() {
        guard flashUntil == nil, let c = chess else { return }
        setStatus(Prompts.chessStatus(c, language))
    }

    private func setStatus(_ text: String) {
        guard text != statusText else { return }
        statusText = text
        Drawing.setLabel(status, text: text, lineHeight: 0.03, style: .init(fontSize: 40, maxWidth: 800))
    }

    // MARK: building

    private func buildBoard(cell c: Double) {
        builtCell = c
        let cf = Float(c)
        let thickness: Float = 0.02
        slab.model = ModelComponent(
            mesh: .generateBox(size: SIMD3<Float>(10 * cf, thickness, 11 * cf), cornerRadius: 0.003),
            materials: [SimpleMaterial(color: UIColor(red: 0.72, green: 0.52, blue: 0.30, alpha: 1), roughness: 0.7, isMetallic: false)])
        slab.position = SIMD3<Float>(0, -thickness / 2 - 0.0005, 0)
        slab.components.set(GroundingShadowComponent(castsShadow: true))

        if let img = Drawing.boardImage(), let tex = Drawing.texture(img) {
            var m = UnlitMaterial()
            m.color = .init(tint: .white, texture: .init(tex))
            grid.model = ModelComponent(mesh: .generatePlane(width: 10 * cf, depth: 11 * cf), materials: [m])
        }
        grid.position = SIMD3<Float>(0, 0.0003, 0)

        let hl = Shapes.unlitColor(UIColor(red: 1, green: 0.85, blue: 0.2, alpha: 1), opacity: 0.55)
        for h in [highlightFrom, highlightTo] {
            h.model = ModelComponent(mesh: .generateCylinder(height: 0.0008, radius: cf * 0.5), materials: [hl])
        }

        // Handle: a blue grip bar beyond the right edge (Red's right), with its own collision.
        handle.model = ModelComponent(mesh: .generateBox(size: SIMD3<Float>(0.022, 0.016, 3 * cf), cornerRadius: 0.006),
                                      materials: [SimpleMaterial(color: .systemBlue, roughness: 0.3, isMetallic: false)])
        handle.position = SIMD3<Float>(5 * cf + 0.025, 0, 0)
        handle.components.set(CollisionComponent(shapes: [.generateBox(size: SIMD3<Float>(0.04, 0.04, 3 * cf + 0.02))]))
        handle.components.set(InputTargetComponent())
        handle.components.set(HoverEffectComponent())
        handle.components.set(BoardHandleTag())

        status.position = SIMD3<Float>(0, 0.06, -6.2 * cf)

        // Rebuild pieces at the new size.
        for p in pieces.values { buildPiece(p); p.entity.position = Self.pos(p.model.square, cell: c, height: 0) }
    }

    private func buildPiece(_ p: Piece) {
        Shapes.removeChildren(p.entity)
        let c = cell
        let r = c * 0.425
        let h = pieceHeight
        let body = ModelEntity(mesh: .generateCylinder(height: h, radius: r), materials: [bodyMaterial])
        body.position.y = h / 2
        p.entity.addChild(body)

        let key = "\(p.model.side.rawValue)-\(p.model.type)"
        if topMaterials[key] == nil,
           let img = Drawing.pieceTopImage(glyph: Xiangqi.glyph(type: p.model.type, side: p.model.side), side: p.model.side),
           let tex = Drawing.texture(img) {
            topMaterials[key] = Drawing.unlit(texture: tex)
        }
        if let mat = topMaterials[key] {
            // XY plane (image top = +y) tipped back so the image top points away from Red (entity -z).
            let top = ModelEntity(mesh: .generatePlane(width: r * 2, height: r * 2), materials: [mat])
            top.orientation = simd_quatf(angle: -.pi / 2, axis: SIMD3<Float>(1, 0, 0))
            top.position.y = h + 0.0006
            p.entity.addChild(top)
        }

        p.entity.name = "piece:\(p.model.id)"
        p.entity.components.set(PieceTag(id: p.model.id))
        p.entity.components.set(GroundingShadowComponent(castsShadow: true))
        p.entity.components.set(CollisionComponent(shapes: [
            ShapeResource.generateBox(size: SIMD3<Float>(r * 2, h * 1.6, r * 2)).offsetBy(translation: SIMD3<Float>(0, h * 0.8, 0)),
        ]))
        if p.model.side == .red {
            p.entity.components.set(InputTargetComponent())
            p.entity.components.set(HoverEffectComponent())
        }
    }
}
