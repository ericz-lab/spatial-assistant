// Mixed-immersion space: hosts the RoomRenderer, the browser panel's page and keyboard (SwiftUI attachments) and routes
// drag gestures to the chess board, the block tower, the Christmas tree and the browser panel's grab bar.

import RealityKit
import RoomCore
import SwiftUI

struct ImmersiveView: View {
    @Environment(AppModel.self) private var model
    @State private var updates: EventSubscription?
    /// True while a drag gesture is active; resets on end AND on cancel (onEnded is not called on cancel).
    @GestureState private var dragging = false

    var body: some View {
        RealityView { content, attachments in
            let renderer = model.makeRenderer()
            content.add(renderer.root)
            renderer.browser.setAttachment(attachments.entity(for: BrowserRenderer.attachmentID))
            renderer.browser.setKeyboardAttachment(attachments.entity(for: BrowserRenderer.keyboardAttachmentID))
            renderer.browser.setKeyboard(shown: model.browserWeb.keyboardShown)
            updates = content.subscribe(to: SceneEvents.Update.self) { event in
                let dt = Float(event.deltaTime)
                MainActor.assumeIsolated { renderer.tick(dt) }
            }
        } update: { _, attachments in
            if model.renderer?.browser.hasAttachment == false {
                model.renderer?.browser.setAttachment(attachments.entity(for: BrowserRenderer.attachmentID))
                model.renderer?.browser.setKeyboardAttachment(attachments.entity(for: BrowserRenderer.keyboardAttachmentID))
            }
            // Reading it here makes RealityView call this again when the keyboard is shown or hidden.
            model.renderer?.browser.setKeyboard(shown: model.browserWeb.keyboardShown)
        } attachments: {
            Attachment(id: BrowserRenderer.attachmentID) {
                BrowserPanelView().environment(model)
            }
            Attachment(id: BrowserRenderer.keyboardAttachmentID) {
                BrowserKeyboardView().environment(model)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .targetedToAnyEntity()
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { value in
                    let start = value.convert(value.startLocation3D, from: .local, to: .scene)
                    let current = value.convert(value.location3D, from: .local, to: .scene)
                    model.renderer?.dragChanged(entity: value.entity, start: start, current: current)
                }
                .onEnded { value in
                    model.renderer?.dragEnded(entity: value.entity)
                }
        )
        .onChange(of: dragging) { _, now in
            if !now { model.renderer?.dragFinished() }
        }
        .onAppear { model.immersiveDidAppear() }
        .onDisappear {
            updates?.cancel()
            updates = nil
            model.immersiveDidDisappear()
        }
    }
}
