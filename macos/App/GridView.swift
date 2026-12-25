// The grid: a SwiftUI Canvas drawn by GridPainter, with an AppKit overlay for
// mouse input (left-click, right-click menu at the click point, drag-pan,
// scroll/pinch zoom).

import AppKit
import RoomCore
import SwiftUI

struct RegionDraft: Identifiable {
    let id = UUID()
    var name = ""
    var center: Vec3
    var w = 0.8
    var h = 0.8
    var d = 0.8
}

struct GridView: View {
    @Bindable var model: ConsoleModel
    @Binding var regionDraft: RegionDraft?

    var body: some View {
        GeometryReader { geo in
            if let s = model.state {
                let vp = viewport(s, geo.size)
                let painter = GridPainter(state: s, mode: model.mode, vp: vp,
                                          selection: model.selection, legal: model.legalTargets, pictures: model.pictures.images)
                ZStack {
                    Canvas { ctx, size in painter.draw(&ctx, size: size) }
                    GridInput(
                        onClick: { p in click(p, painter) },
                        onPan: { dx, dy in model.setZoom(currentVP(geo.size)?.panned(dx: dx, dy: dy)) },
                        onZoom: { f, p in
                            guard let v = currentVP(geo.size) else { return }
                            model.setZoom(v.zoomed(by: f, aboutX: p.x, y: p.y))
                        },
                        menu: { p in menu(at: p, painter) },
                        canDrop: { p in frame(at: p, painter) != nil },
                        onDrop: { pb, p in
                            guard let f = frame(at: p, painter) else { return false }
                            return model.pictures.put(pasteboard: pb, into: f) { m in model.send(m) }
                        }
                    )
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Room grid, \(model.mode.rawValue) view")
                .accessibilityValue(accessibilitySummary(s))
                .accessibilityHint("Click to move the cursor. Right-click to place things.")
            } else {
                ZStack {
                    Palette.page
                    Text("Waiting for the server's state…").font(.title3).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func viewport(_ s: RoomState, _ size: CGSize) -> GridViewport {
        let visible = model.zoom[model.mode] ?? model.mode.roomRect(s.room).padded(0.08)
        return GridViewport(width: size.width, height: size.height, visible: visible)
    }

    private func currentVP(_ size: CGSize) -> GridViewport? {
        guard let s = model.state else { return nil }
        return viewport(s, size)
    }

    private func roomPoint(_ p: CGPoint, _ painter: GridPainter) -> Vec3 {
        let s = painter.state
        let plane = painter.vp.toPlane(x: p.x, y: p.y)
        return model.mode.roomPoint(plane, layerZ: model.layerZ(model.layer), keepY: s.cursor.y, s.room)
    }

    /// The picture frame under a screen point (where a dragged picture goes).
    private func frame(at p: CGPoint, _ painter: GridPainter) -> DecorState? {
        guard case .decor(let id) = painter.hit(p), let it = painter.state.decor.first(where: { $0.id == id }), it.isFrame else { return nil }
        return it
    }

    private func click(_ p: CGPoint, _ painter: GridPainter) {
        if case .square(let sq) = painter.hit(p), model.chessClick(sq) { return }
        if model.selection != nil {
            model.selection = nil
            return
        }
        model.moveCursor(to: roomPoint(p, painter))
    }

    func menu(at p: CGPoint, _ painter: GridPainter) -> NSMenu {
        let s = painter.state
        let at = roomPoint(p, painter)
        let m = NSMenu()
        m.delegate = model.menuTracker
        let hit = painter.hit(p)
        switch hit {
        case .cube(let id):
            m.addItem(ClosureMenuItem("Remove Cube") { model.send(.objectRemove(id: id)) })
            m.addItem(.separator())
        case .landmark(let id):
            let name = s.landmarks.first { $0.id == id }?.name ?? "Region"
            m.addItem(ClosureMenuItem("Remove “\(name)”") { model.send(.landmarkRemove(id: id)) })
            m.addItem(.separator())
        case .ornament(let tree, _), .tree(let tree):
            if let t = s.tree(id: tree) {
                let spot = painter.treeSpot(p)
                var ornament: String?
                if case .ornament(_, let id) = hit { ornament = id }
                TreeMenu(model: model).add(m, t, ornament: ornament, spot: spot?.tree.id == tree ? spot?.spot : nil)
                m.addItem(.separator())
            }
        case .browser:
            m.addItem(ClosureMenuItem("Close Browser") { model.send(.browserClose) })
            m.addItem(.separator())
        case .prop(let id):
            if let p = s.prop(id: id) {
                ThingsMenu(model: model).addProp(m, p, s)
                m.addItem(.separator())
            }
        case .dice(let id):
            if let d = s.diceSet(id: id) {
                ThingsMenu(model: model).addDice(m, d)
                m.addItem(.separator())
            }
        case .decor(let id):
            if let it = s.decor.first(where: { $0.id == id }) {
                ThingsMenu(model: model).addDecor(m, it, s)
                m.addItem(.separator())
            }
        default:
            break
        }
        m.addItem(ClosureMenuItem("Place Cube") { model.placeCube(at: at) })
        m.addItem(ClosureMenuItem(model.chessboardPlaceTitle(menu: true)) {
            model.placeChessboard(at: at)
        })
        addTowerItems(m, s, at: at)
        if !Self.isTree(hit) { addPlaceTreeItems(m, s, at: at) }
        m.addItem(ClosureMenuItem(s.browser == nil ? "Place Browser Here" : "Place Browser Here (moves it)") {
            model.placeBrowser(at: at)
        })
        m.addItem(.separator())
        ThingsMenu(model: model).addPlaceItems(m, s, at: at, target: painter.decorTarget(at))
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Mark Region Here…") {
            regionDraft = RegionDraft(center: at)
        })
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(model.undoTitle, enabled: !s.placements.isEmpty) { model.send(.placementUndo) })
        m.addItem(.separator())
        let n = s.objects.count
        m.addItem(ClosureMenuItem(n == 0 ? "Clear Scene" : "Clear Scene (\(n) cube\(n == 1 ? "" : "s"))", enabled: n > 0) {
            model.send(.objectsClear)
        })
        ThingsMenu(model: model).addClearItems(m, s)
        return m
    }

    /// Block tower items: start one here; while one exists, Pull Block (only the blocks that can be
    /// taken now, as a submenu, enabled only on the AI's turn), Reset Tower, Remove Tower.
    private func addTowerItems(_ m: NSMenu, _ s: RoomState, at: Vec3) {
        m.addItem(ClosureMenuItem(model.towerPlaceTitle(menu: true)) {
            model.placeTower(at: at)
        })
        guard let t = s.tower else { return }
        if let why = t.aiPullUnavailableReason {
            m.addItem(ClosureMenuItem("Pull Block — \(why)", enabled: false) {})
        } else {
            let item = NSMenuItem(title: "Pull Block — AI's turn", action: nil, keyEquivalent: "")
            let sub = NSMenu(title: "Pull Block")
            sub.autoenablesItems = false
            for c in t.pullChoices {
                sub.addItem(ClosureMenuItem(c.title) { model.send(.towerPull(id: c.id)) })
            }
            item.submenu = sub
            m.addItem(item)
        }
        m.addItem(ClosureMenuItem("Reset Tower") { model.send(.towerReset) })
        m.addItem(ClosureMenuItem("Remove Tower") { model.send(.towerEnd) })
    }

    /// Off the trees: "Place Christmas Tree Here" (disabled with the reason when the server would refuse it:
    /// 6 trees already, or too close to another tree) and, with trees, moving one of them here
    /// ("Move Tree 1 Here", or a "Move a Christmas Tree Here" submenu naming each tree when there are several).
    private func addPlaceTreeItems(_ m: NSMenu, _ s: RoomState, at: Vec3) {
        if let why = Tree.placeRefusal(x: at.x, z: at.z, in: s) {
            m.addItem(ClosureMenuItem("Place Christmas Tree Here — \(why)", enabled: false) {})
        } else {
            let title = s.trees.isEmpty ? "Place Christmas Tree Here" : "Place Christmas Tree Here (Tree \(Self.nextTreeNumber(s)))"
            m.addItem(ClosureMenuItem(title) { model.placeTree(at: at) })
        }
        func moveItem(_ t: TreeState, _ title: String) -> NSMenuItem {
            if let why = Tree.moveRefusal(t, x: at.x, z: at.z, in: s) {
                return ClosureMenuItem("\(title) — \(why)", enabled: false) {}
            }
            return ClosureMenuItem(title) { model.moveTree(t.id, to: at) }
        }
        if s.trees.count == 1, let t = s.trees.first {
            m.addItem(moveItem(t, "Move \(t.name) Here"))
        } else if s.trees.count > 1 {
            let item = NSMenuItem(title: "Move a Christmas Tree Here", action: nil, keyEquivalent: "")
            let sub = NSMenu(title: "Move a Christmas Tree Here")
            sub.autoenablesItems = false
            for t in s.trees { sub.addItem(moveItem(t, "Move \(t.name) Here")) }
            item.submenu = sub
            m.addItem(item)
        }
    }

    /// The number the next tree gets (shared/tree.ts treeName: the smallest one no tree has).
    private static func nextTreeNumber(_ s: RoomState) -> Int {
        let used = Set(s.trees.map(\.name))
        var n = 1
        while used.contains("Tree \(n)") { n += 1 }
        return n
    }

    private static func isTree(_ h: GridHit) -> Bool {
        switch h {
        case .ornament, .tree: true
        default: false
        }
    }

    private func accessibilitySummary(_ s: RoomState) -> String {
        let c = s.cursor
        var parts = [String(format: "Cursor at x %.2f, y %.2f, z %.2f m", c.x, c.y, c.z), "Layer \(model.layer) of \(s.layerCount)"]
        parts.append("\(s.objects.count) cubes")
        if let ch = s.chess { parts.append("Chess: \(XiangqiRules.statusText(ch))") }
        if let t = s.tower { parts.append("\(t.neutralStatusText). Map: \(t.occupancyMap). \(t.removableSummary)") }
        if s.trees.isEmpty { parts.append("No Christmas trees") }
        for t in s.trees { parts.append("\(t.summary(s.landmarks)). \(t.sidesText(bearing: model.viewBearing(t)))") }
        if let b = s.browser { parts.append(b.statusLine(s)) }
        for p in s.props { parts.append(p.statusText(s)) }
        for d in s.dice { parts.append(d.statusText(s.landmarks)) }
        for it in s.decor { parts.append(it.statusText(pictureSize: it.image.flatMap { model.pictures.size($0) })) }
        return parts.joined(separator: ", ")
    }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, enabled: Bool = true, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: enabled ? #selector(fire) : nil, keyEquivalent: "")
        target = self
        isEnabled = enabled
    }
    required init(coder: NSCoder) { fatalError("unused") }
    @objc private func fire() { run() }
}

/// Transparent overlay that turns mouse events into grid actions.
struct GridInput: NSViewRepresentable {
    var onClick: (CGPoint) -> Void
    var onPan: (Double, Double) -> Void
    var onZoom: (Double, CGPoint) -> Void
    var menu: (CGPoint) -> NSMenu
    /// Whether a picture dragged here would go into a frame, and putting it there.
    var canDrop: (CGPoint) -> Bool = { _ in false }
    var onDrop: (NSPasteboard, CGPoint) -> Bool = { _, _ in false }

    func makeNSView(context: Context) -> InputView {
        let v = InputView()
        v.handlers = self
        v.registerForDraggedTypes([.fileURL] + PasteboardPicture.types)
        return v
    }

    func updateNSView(_ v: InputView, context: Context) { v.handlers = self }

    final class InputView: NSView {
        var handlers: GridInput?
        private var downAt: CGPoint?
        private var lastDrag: CGPoint?
        private var dragging = false

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private func local(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

        override func mouseDown(with e: NSEvent) {
            downAt = local(e)
            lastDrag = downAt
            dragging = false
        }

        override func mouseDragged(with e: NSEvent) {
            let p = local(e)
            guard let start = downAt, let last = lastDrag else { return }
            if !dragging && hypot(p.x - start.x, p.y - start.y) > 5 { dragging = true }
            if dragging {
                handlers?.onPan(p.x - last.x, p.y - last.y)
                NSCursor.closedHand.set()
            }
            lastDrag = p
        }

        override func mouseUp(with e: NSEvent) {
            defer { downAt = nil; lastDrag = nil; dragging = false; NSCursor.arrow.set() }
            if !dragging { handlers?.onClick(local(e)) }
        }

        override func menu(for e: NSEvent) -> NSMenu? { handlers?.menu(local(e)) }

        override func scrollWheel(with e: NSEvent) {
            if e.hasPreciseScrollingDeltas && !e.modifierFlags.contains(.command) {
                handlers?.onPan(e.scrollingDeltaX, e.scrollingDeltaY)
            } else {
                let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 50 : e.scrollingDeltaY / 5
                handlers?.onZoom(pow(1.25, dy), local(e))
            }
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(sender) }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(sender) }

        private func dragOperation(_ sender: NSDraggingInfo) -> NSDragOperation {
            let p = convert(sender.draggingLocation, from: nil)
            return PasteboardPicture.available(sender.draggingPasteboard) && handlers?.canDrop(p) == true ? .copy : []
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            handlers?.onDrop(sender.draggingPasteboard, convert(sender.draggingLocation, from: nil)) ?? false
        }

        override func magnify(with e: NSEvent) {
            handlers?.onZoom(1 + e.magnification, local(e))
        }
    }
}
