// swift-tools-version: 6.0
// Pure logic shared by the visionOS app: protocol models, room/world coordinate
// conversion, calibration, xiangqi board math, hand heuristics.
// No RealityKit/ARKit here, so `swift test` runs it on the Mac.

import PackageDescription

let package = Package(
    name: "RoomCore",
    platforms: [.macOS(.v14), .visionOS(.v2)],
    products: [
        .library(name: "RoomCore", targets: ["RoomCore"]),
    ],
    targets: [
        .target(name: "RoomCore"),
        .testTarget(name: "RoomCoreTests", dependencies: ["RoomCore"], resources: [.copy("Fixtures")]),
    ]
)
