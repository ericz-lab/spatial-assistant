// Room Console: the Mac control surface for the 3D-AI room. One window, one
// grid. On launch it starts (or finds) the bun state server and connects as
// role=console. See macos/README.md.

import AppKit
import RoomCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = ConsoleModel()
    private var sigterm: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // `kill <pid>` quits like Cmd-Q, so a server this app started is stopped too.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { NSApp.terminate(nil) }
        src.resume()
        sigterm = src
        Task {
            await model.launch()
            if let path = UserDefaults.standard.string(forKey: "SnapshotPath") { await snapshot(to: path) }
        }
    }

    /// Debug aid: `-SnapshotPath /tmp/x` writes x-front.png and x-top.png of the window
    /// once the first state has arrived (drawn in-process, no screen-recording permission needed).
    private func snapshot(to base: String) async {
        for _ in 0..<50 where model.state == nil { try? await Task.sleep(for: .milliseconds(100)) }
        // The room mesh, when the server has one, is fetched and decoded first (up to 10 s).
        for _ in 0..<100 where model.state?.mesh != nil && model.roomMesh.loadedID != model.state?.mesh?.id {
            try? await Task.sleep(for: .milliseconds(100))
        }
        model.server.log("snapshot: \(model.roomMesh.statusText)")
        let zoomBoard = UserDefaults.standard.bool(forKey: "SnapshotZoomBoard")
        let zoomTree = UserDefaults.standard.bool(forKey: "SnapshotZoomTree")
        // The grid snapshots first (every option below draws the grid or the tree view); the 3D main view last.
        model.showing3D = false
        for mode in [GridMode.front, .top] {
            model.mode = mode
            if mode == .top && zoomBoard { model.zoomToBoard() }
            if zoomTree { model.zoomToTree() }
            try? await Task.sleep(for: .milliseconds(1200))
            guard let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let url = URL(fileURLWithPath: "\(base)-\(mode.rawValue.lowercased()).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            model.server.log("snapshot written to \(url.path)")
        }
        if UserDefaults.standard.bool(forKey: "SnapshotThings") { await snapshotThings(to: base) }
        if UserDefaults.standard.bool(forKey: "SnapshotBrowser") { await snapshotBrowser(to: base) }
        if UserDefaults.standard.bool(forKey: "SnapshotTreeView") { await snapshotTreeView(to: base) }
        await snapshotMain3D(to: base)
        if UserDefaults.standard.bool(forKey: "SnapshotFit") { await snapshotFit(to: base) }
        if UserDefaults.standard.bool(forKey: "SnapshotQuit") { NSApp.terminate(nil) }
    }

    /// The window with the 3D main view (x-main3d.png): the window drawn in-process, with the 3D view's area filled
    /// by an offscreen render of the same scene from the same camera preset (the window snapshot leaves SceneKit
    /// blank). Also the main view's scene alone from the front and from above (x-3d-main-front.png, x-3d-main-above.png).
    private func snapshotMain3D(to base: String) async {
        model.zoomWholeRoom()
        model.mode = .front
        model.showing3D = true
        try? await Task.sleep(for: .milliseconds(1500))
        guard let s = model.state, let rep = windowWith3D(s, fit: nil) else { return }
        // The Go to targets of the things (their buttons draw blank in this kind of snapshot).
        let f = { (p: Vec3) in String(format: "(%.2f, %.2f, %.2f)", p.x, p.y, p.z) }
        for t in s.trees { model.server.log("Go to \(t.name), \(RoomMath.goToSubtitle("tree", z: t.base.z, s)) → \(f(RoomMath.treeGoTo(t, s)))") }
        for d in s.dice { model.server.log("Go to \(d.name), \(RoomMath.goToSubtitle("dice", z: d.base.z, s)) → \(f(RoomMath.diceGoTo(d, s.room)))") }
        if let b = s.browser { model.server.log("Go to Browser, \(RoomMath.goToSubtitle("browser", z: b.pos.z, s)) → \(f(RoomMath.browserGoTo(b, s.room)))") }
        let path = "\(base)-main3d.png"
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        model.server.log("snapshot written to \(path)")
        for (name, preset) in [("overview", CameraRequest.Preset.overview), ("front", .front), ("above", .above), ("behind-you", .behindUser)] {
            guard let img = Preview3DView.renderImage(s, pictures: model.pictures.images, large: true, preset: preset,
                                                      size: CGSize(width: 1600, height: 1000), mesh: model.meshGeometry) else { continue }
            let p = "\(base)-3d-main-\(name).png"
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: p))
            model.server.log("snapshot written to \(p)")
        }
        // The default view without the room mesh (x-3d-main-overview-nomesh.png), when there is one.
        if model.meshGeometry != nil,
           let img = Preview3DView.renderImage(s, pictures: model.pictures.images, large: true, preset: .overview,
                                               size: CGSize(width: 1600, height: 1000), mesh: nil) {
            let p = "\(base)-3d-main-overview-nomesh.png"
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: p))
            model.server.log("snapshot written to \(p)")
        }
    }

    /// The window drawn in-process with the 3D view's area filled by an offscreen render of the same scene from the
    /// overview (the window snapshot leaves SceneKit blank).
    private func windowWith3D(_ s: RoomState, fit: FitOverlay?) -> NSBitmapImageRep? {
        guard let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let scn = Self.largestSceneView(in: view) {
            // Window coordinates have their origin at the bottom left, like the bitmap's graphics context.
            let rect = scn.convert(scn.bounds, to: nil)
            let scale = rep.size.width > 0 ? Double(rep.pixelsWide) / rep.size.width : 2
            if let img = Preview3DView.renderImage(s, pictures: model.pictures.images, large: true, preset: .overview,
                                                   size: CGSize(width: rect.width * scale, height: rect.height * scale),
                                                   mesh: model.meshGeometry, fit: fit),
               let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = ctx
                ctx.cgContext.draw(img, in: rect)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        return rep
    }

    /// `-SnapshotFit YES`: the `Fit landmarks to mesh` panel open over the 3D view (x-fit.png), with the first split
    /// (else the first big change, else the first row) highlighted, and its orange boxes from the overview and from above
    /// (x-fit-3d-overview.png, x-fit-3d-above.png). The panel's text goes to the log too.
    private func snapshotFit(to base: String) async {
        model.openLandmarkFit()
        for _ in 0..<100 where model.landmarkFit.result == nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard let r = model.landmarkFit.result else { model.server.log("snapshot fit: no result (\(model.roomMesh.statusText))"); return }
        model.server.log("snapshot fit: \(LandmarkFitText.summary(r))")
        for p in r.proposals { model.server.log("fit \(p.name): \(LandmarkFitText.change(p) ?? "-") | \(LandmarkFitText.tag(p))") }
        for n in r.newSurfaces { model.server.log("fit new \(n.name): \(LandmarkFitText.newSurface(n))") }
        model.landmarkFit.selected = (r.proposals.first { !$0.parts.isEmpty } ?? r.proposals.first { $0.change == .big }
            ?? r.proposals.first { $0.change != .none })?.id
        for p in r.proposals { for line in LandmarkFitText.parts(p) { model.server.log("fit \(p.name) \(line)") } }
        try? await Task.sleep(for: .milliseconds(1500))
        guard let s = model.state, let rep = windowWith3D(s, fit: model.landmarkFit.overlay) else { return }
        let path = "\(base)-fit.png"
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        model.server.log("snapshot written to \(path)")
        for (name, preset) in [("overview", CameraRequest.Preset.overview), ("above", .above)] {
            guard let img = Preview3DView.renderImage(s, pictures: model.pictures.images, large: true, preset: preset,
                                                      size: CGSize(width: 1600, height: 1000), mesh: model.meshGeometry,
                                                      fit: model.landmarkFit.overlay) else { continue }
            let p = "\(base)-fit-3d-\(name).png"
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: p))
            model.server.log("snapshot written to \(p)")
        }
    }

    private static func largestSceneView(in v: NSView) -> NSView? {
        var best: NSView?
        func walk(_ n: NSView) {
            if n.className.contains("SCNView"), n.bounds.width * n.bounds.height > (best.map { $0.bounds.width * $0.bounds.height } ?? 0) { best = n }
            n.subviews.forEach(walk)
        }
        walk(v)
        return best
    }

    /// `-SnapshotThings YES`: each dice set close up in both views (x-dice1-front.png, x-dice1-top.png, …).
    private func snapshotThings(to base: String) async {
        // -SnapshotPicture <file>: put that file into the first empty frame through the console's own conversion and upload.
        if let file = UserDefaults.standard.string(forKey: "SnapshotPicture"),
           let frame = model.state?.decor.first(where: { $0.isFrame && $0.image == nil }) {
            model.pictures.put(file: URL(fileURLWithPath: file), into: frame) { [model] m in model.send(m) }
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(100))
                let st = model.pictures.status ?? ""
                if st.contains("now shows") || st.contains("failed") { break }
            }
            model.server.log("snapshot picture: \(model.pictures.status ?? "-")")
            try? await Task.sleep(for: .milliseconds(1500))
        }
        logMenus()
        for (i, d) in (model.state?.dice ?? []).enumerated() {
            for mode in [GridMode.front, .top] {
                model.mode = mode
                model.zoomToDice(d.id)
                await writeWindow("\(base)-dice\(i + 1)-\(mode.rawValue.lowercased()).png")
            }
        }
        // The back wall's decorations close up (Front view, upper part of the room).
        if let s = model.state, !s.decor.isEmpty {
            model.mode = .front
            model.setZoom(PlaneRect(minA: 0, minB: s.room.height * 0.38, maxA: s.room.width, maxB: s.room.height))
            await writeWindow("\(base)-decor-front.png")
        }
        // The 3D preview's scene, rendered offscreen (the window snapshot leaves SceneKit blank).
        if let s = model.state {
            for (name, eye, look) in Preview3DView.snapshotCameras(s.room) {
                Preview3DView.render(s, pictures: model.pictures.images, eye: eye, look: look, to: "\(base)-3d-\(name).png")
            }
        }
        model.zoomWholeRoom()
        model.mode = .front
    }

    /// The right-click menus on a ball, a balloon, a dice set, a frame, a side-wall item and empty space, in both
    /// views, written to the log (built on a 1200 × 800 grid; nothing is clicked or sent).
    private func logMenus() {
        guard let s = model.state else { return }
        let grid = GridView(model: model, regionDraft: .constant(nil))
        for mode in [GridMode.front, .top] {
            model.mode = mode
            let vp = GridViewport(width: 1200, height: 800, visible: mode.roomRect(s.room).padded(0.08))
            let painter = GridPainter(state: s, mode: mode, vp: vp, selection: nil, legal: [], pictures: model.pictures.images)
            var spots: [(String, Vec3)] = []
            if let b = s.props.first(where: { $0.kind == .ball }) { spots.append((b.name, b.position)) }
            if let b = s.props.first(where: { $0.kind == .balloon }) { spots.append((b.name, b.position)) }
            if let d = s.dice.first { spots.append((d.name, d.base.position)) }
            if let f = s.decor.first(where: { $0.isFrame && $0.wall == .back }) {
                spots.append((f.name, mode == .front ? f.center(s.room) : Decor.point(f.wall, u: f.u, y: f.y, s.room, out: 0.03)))
            }
            if let w = s.decor.first(where: { $0.wall == .left }) {
                spots.append((w.name + " (left wall)", Decor.point(.left, u: w.u, y: w.y, s.room, out: 0.02)))
            }
            spots.append(("empty space", Vec3(1.2, 1.9, s.cursor.z)))
            spots.append(("near the left edge", Vec3(0.05, 1.5, s.cursor.z)))
            for (name, v) in spots {
                let sp = vp.toScreen(mode.plane(v))
                let m = grid.menu(at: CGPoint(x: sp.x, y: sp.y), painter)
                let back = mode.roomPoint(vp.toPlane(x: sp.x, y: sp.y), layerZ: model.layerZ(model.layer), keepY: s.cursor.y, s.room)
                let t = painter.decorTarget(back)
                model.server.log(String(format: "%@ view menu on %@ (room %.2f, %.2f, %.2f → %@ at %.2f, %@):\n", mode.rawValue, name, back.x, back.y, back.z,
                                        t.wall.label, t.u, t.y.map { String(format: "%.2f m", $0) } ?? "eye level")
                                 + ThingsMenu.titles(m).joined(separator: "\n"))
            }
        }
    }

    /// The window as a PNG, after the grid has had time to draw.
    private func writeWindow(_ path: String) async {
        try? await Task.sleep(for: .milliseconds(1200))
        guard let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        model.server.log("snapshot written to \(path)")
    }

    /// `-SnapshotTreeView YES`: the first tree seen from where I stand (x-treeview.png), and the right-click menu
    /// titles on its centre in that view and in the Front view logged (nothing is clicked or sent).
    private func snapshotTreeView(to base: String) async {
        guard let t = model.state?.trees.first else { model.server.log("snapshot: no tree"); return }
        model.mode = .front
        model.zoomToTree(t.id)
        try? await Task.sleep(for: .milliseconds(1500))
        guard let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = URL(fileURLWithPath: "\(base)-treeview.png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        model.server.log("snapshot written to \(url.path)")
        guard let s = model.state, let tree = s.tree(id: t.id) else { return }
        let b = model.viewBearing(tree)
        let mid = tree.y(at: 0.5), r = tree.radius(at: 0.5)
        if let spot = tree.spot(sideU: -0.5 * r, y: mid, bearing: b ?? 0) {
            let m = NSMenu()
            TreeMenu(model: model).add(m, tree, ornament: nil, spot: spot)
            model.server.log("tree view menu (click on my left, middle):\n" + TreeMenu.titles(m).joined(separator: "\n"))
        }
        if let spot = tree.spot(frontX: tree.base.x - 0.5 * r, y: mid) {
            let m = NSMenu()
            TreeMenu(model: model).add(m, tree, ornament: nil, spot: spot)
            model.server.log("Front view menu (click left of the trunk, middle):\n" + TreeMenu.titles(m).joined(separator: "\n"))
        }
    }

    /// `-SnapshotBrowser YES` (only against a test server: it opens and closes the browser panel itself; the
    /// picture needs a headset, e.g. the visionOS simulator, connected to the same server with the room open):
    /// the window in the four layouts, x-layout-none.png (no browser), x-layout-browser.png (Browser view in the
    /// middle column), x-layout-headset-browser.png (enlarged Headset view above it) and x-layout-headset.png
    /// (browser closed, enlarged Headset view alone; the picture must be gone), then reopens the browser
    /// (x-layout-reopened.png). Also x-browser-page.jpg (the latest picture as the headset sent it). The column
    /// widths of each layout are logged.
    private func snapshotBrowser(to base: String) async {
        model.mode = .front
        model.headsetView.enlarged = false
        if model.state?.browser != nil {
            model.send(.browserClose)
            for _ in 0..<50 where model.state?.browser != nil { try? await Task.sleep(for: .milliseconds(100)) }
        }
        try? await Task.sleep(for: .milliseconds(1500))
        await writeLayout(base, "none")

        model.send(.browserOpen(at: nil))
        if let u = UserDefaults.standard.string(forKey: "SnapshotBrowserURL") {
            for _ in 0..<50 where model.state?.browser == nil { try? await Task.sleep(for: .milliseconds(100)) }
            model.send(.browserNavigate(url: u))
        }
        guard await waitForPicture() else { model.server.log("snapshot: no picture from the headset (is one connected with the room open?)"); return }
        await writeLayout(base, "browser")
        if let img = model.browserMirror.image {
            let rep = NSBitmapImageRep(cgImage: img)
            try? rep.representation(using: .jpeg, properties: [:])?.write(to: URL(fileURLWithPath: "\(base)-browser-page.jpg"))
        }

        model.headsetView.enlarged = true
        try? await Task.sleep(for: .milliseconds(1500))
        await writeLayout(base, "headset-browser")

        model.send(.browserClose)
        for _ in 0..<50 where model.state?.browser != nil { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(1500))
        model.server.log("snapshot: after close, picture \(model.browserMirror.image == nil ? "gone" : "STILL THERE")")
        await writeLayout(base, "headset")

        model.headsetView.enlarged = false
        model.send(.browserOpen(at: nil))
        guard await waitForPicture() else { model.server.log("snapshot: no picture after reopening"); return }
        model.server.log("snapshot: reopened, state url \(model.state?.browser?.url ?? "-")")
        await writeLayout(base, "reopened")
        let n = NSApp.windows.first(where: { $0.isVisible })?.windowNumber ?? 0
        model.server.log("layout snapshots written to \(base)-layout-*.png (window number \(n))")
    }

    /// Waits (up to 30 s) for an open panel whose page has a title and a picture of it.
    private func waitForPicture() async -> Bool {
        let ready = { [model] in model.state?.browser.map { !$0.title.isEmpty } == true && model.browserMirror.image != nil }
        for _ in 0..<300 where !ready() { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(1500))
        return ready()
    }

    /// One layout snapshot, with the column widths logged.
    private func writeLayout(_ base: String, _ name: String) async {
        let w = Double(NSApp.windows.first(where: { $0.isVisible })?.contentView?.bounds.width ?? 0)
        let c = ContentView.columns(width: w, middle: model.state?.browser != nil || model.headsetView.enlarged)
        let pic = model.browserMirror.pictureSize.map { String(format: "%.0f × %.0f px", $0.width, $0.height) } ?? "none"
        model.server.log(String(format: "layout %@: window %.0f pt · grid %.0f (%.0f%%) · middle %.0f (%.0f%%) · sidebar %.0f (%.0f%%) · picture %@",
                                name, w, c.grid, 100 * c.grid / w, c.middle, 100 * c.middle / w, c.sidebar, 100 * c.sidebar / w, pic))
        guard let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let path = "\(base)-layout-\(name).png"
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        model.server.log("snapshot written to \(path)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct RoomConsoleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Room Console", id: "main") {
            ContentView(model: delegate.model)
                .background(WindowFrameSaver(name: "RoomConsoleMainWindow"))
        }
        .defaultSize(width: 1440, height: 960)
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

/// Gives the hosting NSWindow a frame autosave name so its size and position are remembered.
struct WindowFrameSaver: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        // Snapshot runs leave the saved window frame alone.
        if UserDefaults.standard.string(forKey: "SnapshotPath") != nil { return v }
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.setFrameUsingName(name)
            w.setFrameAutosaveName(name)
            w.titlebarAppearsTransparent = false
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
