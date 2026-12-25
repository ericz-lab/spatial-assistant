// The shared browser panel in the room, drawn from `state.browser` (pose convention in docs/protocol.md
// "浏览器面板" and RoomCore Browser.swift). The page itself is a SwiftUI attachment (BrowserPanelView, a live
// WKWebView the user taps and scrolls) parented to `panel`; under it a blue grab bar (a RealityKit entity, like
// the chess board's) moves the panel: dragging sends browser.place about 10 times a second and once more on
// release, when the server turns it to face the user and keeps it off walls and tables. Below the grab bar, a
// second attachment holds the panel's own keyboard (BrowserKeyboardView) while it is shown.
//
// Lives in the room-local frame (room (x, y, z) → (x, y, −z)). The panel's yaw turns it about +y by `yaw`,
// so its local +z (the attachment's front) is the page normal (sin yaw, 0, −cos yaw) in room coordinates.

import RealityKit
import RoomCore
import UIKit

struct BrowserHandleTag: Component {}

@MainActor
final class BrowserRenderer {
    static let attachmentID = "browser"
    static let keyboardAttachmentID = "browserKeyboard"

    let root = Entity()
    private let panel = Entity()
    private let handle = ModelEntity()
    private let status: ModelEntity
    private var attachment: Entity?
    /// The panel's keyboard (BrowserKeyboardView), under the grab bar while it is shown.
    private var keyboard: Entity?
    private var keyboardShown = false

    /// World (scene) point → room point; set by RoomRenderer from the current RoomFrame.
    var worldToRoom: (SIMD3<Float>) -> Vec3 = { RoomFrame.localToRoom($0) }
    var language: PromptLanguage = .zh

    private let send: (ClientMessage) -> Void
    private(set) var browser: BrowserState?
    private var target: (pos: SIMD3<Float>, rot: simd_quatf)?
    private var builtSize: (Double, Double)?
    /// The grab in progress: start scene point, panel centre (scene) at the start, latest room point, last send.
    private var drag: (start: SIMD3<Float>, centre: SIMD3<Float>, room: Vec3?, sentAt: TimeInterval)?
    private(set) var lastSentAt: TimeInterval = -.infinity
    private var flashUntil: Date?

    /// browser.place while dragging at most this often (seconds).
    static let placeInterval = 0.1

    var isDragging: Bool { drag != nil }

    init(send: @escaping (ClientMessage) -> Void) {
        self.send = send
        status = Drawing.labelEntity("", lineHeight: 0.03)
        status.isEnabled = false
        root.addChild(panel)
        panel.addChild(handle)
        panel.addChild(status)
        handle.components.set(InputTargetComponent())
        handle.components.set(HoverEffectComponent())
        handle.components.set(BrowserHandleTag())
        root.isEnabled = false
    }

    static func owns(_ entity: Entity) -> Bool { entity.components[BrowserHandleTag.self] != nil }

    /// The SwiftUI page, once RealityView has made it.
    func setAttachment(_ e: Entity?) {
        guard let e, e !== attachment else { return }
        attachment?.removeFromParent()
        attachment = e
        e.position = .zero
        panel.addChild(e)
    }

    var hasAttachment: Bool { attachment != nil && keyboard != nil }

    /// The keyboard's SwiftUI view, once RealityView has made it.
    func setKeyboardAttachment(_ e: Entity?) {
        guard let e, e !== keyboard else { return }
        keyboard?.removeFromParent()
        keyboard = e
        panel.addChild(e)
        layoutKeyboard()
    }

    func setKeyboard(shown: Bool) {
        keyboardShown = shown
        layoutKeyboard()
    }

    /// Centred under the page, below the grab bar, a little in front of the page's plane.
    private func layoutKeyboard() {
        guard let keyboard else { return }
        let h = browser?.height ?? Browser.defaultHeight
        keyboard.position = SIMD3<Float>(0, Float(-h / 2 - BrowserKeyboard.gapBelowPanel - BrowserKeyboard.height / 2), 0.01)
        keyboard.isEnabled = keyboardShown && browser != nil
    }

    func update(_ b: BrowserState?) {
        browser = b
        guard let b else {
            root.isEnabled = false
            target = nil
            drag = nil
            layoutKeyboard()
            return
        }
        if builtSize.map({ $0 != (b.width, b.height) }) ?? true { buildHandle(b) }
        layoutKeyboard()
        let pos = RoomFrame.roomToLocal(b.pos)
        let rot = simd_quatf(angle: Float(b.yaw), axis: SIMD3<Float>(0, 1, 0))
        if target == nil || !root.isEnabled {
            panel.position = pos
            panel.orientation = rot
        }
        target = (pos, rot)
        root.isEnabled = true
    }

    func serverError(_ reason: String, code: String?) {
        guard let b = browser else { return }
        Drawing.setLabel(status, text: Prompts.refusal(code: code, reason: reason, language), lineHeight: 0.03,
                         style: .init(fontSize: 40, maxWidth: 900))
        // Under the page, or over it while the keyboard takes the space below.
        status.position = keyboardShown ? SIMD3<Float>(0, Float(b.height) / 2 + 0.06, 0.01)
                                        : SIMD3<Float>(0, -Float(b.height) / 2 - 0.10, 0.01)
        status.isEnabled = true
        flashUntil = Date().addingTimeInterval(2.5)
    }

    func sentRecently(_ now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool { now - lastSentAt < 1.5 }

    // MARK: dragging the grab bar (scene points from the gesture)

    func dragChanged(entity: Entity, start: SIMD3<Float>, current: SIMD3<Float>) {
        guard browser != nil else { return }
        if drag == nil {
            drag = (start, panel.position(relativeTo: nil), nil, -.infinity)
        }
        guard var d = drag else { return }
        let world = d.centre + (current - d.start)
        panel.setPosition(world, relativeTo: nil)
        let room = worldToRoom(world)
        d.room = room
        let now = ProcessInfo.processInfo.systemUptime
        if now - d.sentAt >= Self.placeInterval {
            d.sentAt = now
            place(room)
        }
        drag = d
    }

    /// Release: one last place; the server faces it to the user and the next snapshot turns it.
    func dragEnded() {
        defer { drag = nil }
        guard let room = drag?.room else { return }
        place(room)
    }

    private func place(_ p: Vec3) {
        func mm(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        lastSentAt = ProcessInfo.processInfo.systemUptime
        send(.browserPlace(Vec3(mm(p.x), mm(p.y), mm(p.z))))
    }

    // MARK: per frame

    func tick(_ dt: Float) {
        if let until = flashUntil, Date() > until {
            status.isEnabled = false
            flashUntil = nil
        }
        guard let t = target, drag == nil else { return }
        let k = 1 - exp(-dt * 12)
        panel.position = simd_mix(panel.position, t.pos, SIMD3<Float>(repeating: k))
        panel.orientation = panel.orientation.slerp(to: t.rot, t: k)
    }

    // MARK: building

    private func buildHandle(_ b: BrowserState) {
        builtSize = (b.width, b.height)
        let w = Float(min(0.3, b.width * 0.35))
        handle.model = ModelComponent(mesh: .generateBox(size: SIMD3<Float>(w, 0.016, 0.016), cornerRadius: 0.008),
                                      materials: [SimpleMaterial(color: UIColor(red: 0.16, green: 0.38, blue: 0.85, alpha: 1),
                                                                 roughness: 0.4, isMetallic: false)])
        handle.position = SIMD3<Float>(0, -Float(b.height) / 2 - 0.045, 0)
        handle.components.set(CollisionComponent(shapes: [.generateBox(size: SIMD3<Float>(w + 0.04, 0.06, 0.06))]))
    }
}

private extension simd_quatf {
    func slerp(to q: simd_quatf, t: Float) -> simd_quatf { simd_slerp(self, q, t) }
}
