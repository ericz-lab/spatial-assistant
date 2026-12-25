// Native visionOS headset client for the 3D-AI room server.

import SwiftUI

@main
struct RoomHeadsetApp: App {
    static let immersiveID = "room"
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            NavigationStack { ControlPanelView() }
                .environment(model)
        }
        .defaultSize(width: 620, height: 760)

        ImmersiveSpace(id: Self.immersiveID) {
            ImmersiveView()
                .environment(model)
                // Hide the system hand indicator (Home circle on the palm, status on hand flip) while in the room.
                .persistentSystemOverlays(.hidden)
        }
        .immersionStyle(selection: .constant(.mixed), in: .mixed)
    }
}
