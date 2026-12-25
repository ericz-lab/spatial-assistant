// ARKit head + hand tracking, plus plane detection and room tracking for the room scan, and scene
// reconstruction for the room mesh (RoomMeshCapture.swift builds it from the mesh anchors kept here).
// Only runs while the immersive space is open.
// In the simulator hand tracking (and possibly world tracking) is unsupported:
// we report that and the rest of the app keeps rendering state without poses.

import ARKit
import Foundation
import QuartzCore
import RoomCore
import simd

@MainActor
final class TrackingService {
    enum Availability: Equatable {
        case notStarted
        /// `note` says why plane detection or room tracking is not running (nil when both run).
        case running(hands: Bool, world: Bool, planes: Bool, room: Bool, note: String?)
        case unavailable(String)
    }

    private(set) var availability: Availability = .notStarted
    var onAvailability: ((Availability) -> Void)?
    /// World anchors reported by ARKit (persisted ones arrive again after relaunch): id, transform, tracked.
    var onWorldAnchor: ((UUID, simd_float4x4, Bool) -> Void)?
    private var anchorTask: Task<Void, Never>?

    private var session: ARKitSession?
    private var world: WorldTrackingProvider?
    private var hands: HandTrackingProvider?
    private var planes: PlaneDetectionProvider?
    private var room: RoomTrackingProvider?
    private var planeTask: Task<Void, Never>?
    /// Latest detected planes by anchor id, world space.
    private var planeByID: [UUID: ScannedPlane] = [:]
    private var reconstruction: SceneReconstructionProvider?
    private var meshTask: Task<Void, Never>?
    /// Latest mesh anchors of the scene reconstruction by id (world space through their transforms).
    private var meshByID: [UUID: MeshAnchor] = [:]
    /// Goes up on every mesh anchor added, updated or removed (the room mesh re-sends when it changed).
    private(set) var meshGeneration = 0
    /// Whether scene reconstruction runs, and why not when it does not.
    private(set) var meshRunning = false
    private(set) var meshNote: String?

    /// Whether plane detection runs, and whether room tracking runs too (for the room scan).
    private(set) var planesRunning = false
    private(set) var roomRunning = false

    static var handsSupported: Bool { HandTrackingProvider.isSupported }
    static var worldSupported: Bool { WorldTrackingProvider.isSupported }
    static var planesSupported: Bool { PlaneDetectionProvider.isSupported }
    static var roomSupported: Bool { RoomTrackingProvider.isSupported }
    static var meshSupported: Bool { SceneReconstructionProvider.isSupported }

    func start() async {
        guard session == nil else { return }
        let s = ARKitSession()
        session = s
        var wanted: [ARKitSession.AuthorizationType] = []
        if Self.worldSupported { wanted += WorldTrackingProvider.requiredAuthorizations }
        if Self.handsSupported { wanted += HandTrackingProvider.requiredAuthorizations }
        if Self.planesSupported { wanted += PlaneDetectionProvider.requiredAuthorizations }
        if Self.roomSupported { wanted += RoomTrackingProvider.requiredAuthorizations }
        if Self.meshSupported { wanted += SceneReconstructionProvider.requiredAuthorizations }
        wanted = Array(Set(wanted))
        let auth = wanted.isEmpty ? [:] : await s.requestAuthorization(for: wanted)
        func allowed(_ types: [ARKitSession.AuthorizationType]) -> Bool { types.allSatisfy { auth[$0] == .allowed } }

        let useWorld = Self.worldSupported && allowed(WorldTrackingProvider.requiredAuthorizations)
        let useHands = Self.handsSupported && allowed(HandTrackingProvider.requiredAuthorizations)
        let usePlanes = Self.planesSupported && allowed(PlaneDetectionProvider.requiredAuthorizations)
        let useRoom = usePlanes && Self.roomSupported && allowed(RoomTrackingProvider.requiredAuthorizations)
        let useMesh = Self.meshSupported && allowed(SceneReconstructionProvider.requiredAuthorizations)
        meshNote = !Self.meshSupported ? "not available on this device"
            : useMesh ? nil : "not allowed: Settings > Privacy > Surroundings"
        guard useWorld || useHands else {
            session = nil
            set(.unavailable(wanted.isEmpty
                ? "Head and hand tracking are not available here (simulator?). Rendering only."
                : "Tracking permission denied. Allow hand tracking / surroundings for this app in Settings > Privacy."))
            return
        }
        guard session === s else { return } // stopped while asking

        // One run call with every provider: a later run(_:) on the same session may replace the
        // running set and stop head and hand tracking. If it throws, retry with fresh providers
        // (a provider that was part of a failed run must not be reused): without scene reconstruction,
        // then without room tracking, then without plane detection too.
        var attempts: [(planes: Bool, room: Bool, mesh: Bool)] = [(usePlanes, useRoom, useMesh)]
        if useMesh { attempts.append((usePlanes, useRoom, false)) }
        if useRoom { attempts.append((true, false, false)) }
        if usePlanes { attempts.append((false, false, false)) }
        var scanNote: String?
        if !usePlanes {
            scanNote = !Self.planesSupported ? "surface detection not supported here"
                : "surface detection not allowed: Settings > Privacy > Surroundings"
        } else if !useRoom {
            scanNote = Self.roomSupported ? "room tracking not allowed" : "room tracking not supported here"
        }
        var lastError: Error?
        for attempt in attempts {
            let w = useWorld ? WorldTrackingProvider() : nil
            let h = useHands ? HandTrackingProvider() : nil
            let pl = attempt.planes ? PlaneDetectionProvider(alignments: [.horizontal, .vertical]) : nil
            let r = attempt.room ? RoomTrackingProvider() : nil
            let sr = attempt.mesh ? SceneReconstructionProvider(modes: [.classification]) : nil
            let providers: [any DataProvider] = [w as (any DataProvider)?, h, pl, r, sr].compactMap { $0 }
            do {
                try await s.run(providers)
            } catch {
                // Later failures overwrite the note: it names the last scan provider dropped.
                if attempt.mesh {
                    meshNote = "failed to start: \(error.localizedDescription)"
                    lastError = error
                    guard session === s else { s.stop(); return }
                    continue
                }
                if attempt.room {
                    scanNote = "room tracking failed to start: \(error.localizedDescription)"
                } else if attempt.planes {
                    scanNote = "surface detection failed to start: \(error.localizedDescription)"
                }
                lastError = error
                guard session === s else { s.stop(); return }
                continue
            }
            guard session === s else { s.stop(); return } // stopped while starting
            world = w
            hands = h
            planes = pl
            room = r
            planesRunning = pl != nil
            roomRunning = r != nil
            reconstruction = sr
            meshRunning = sr != nil
            self.scanNote = scanNote
            if let sr {
                meshTask = Task { [weak self] in
                    for await update in sr.anchorUpdates {
                        guard let self else { return }
                        let a = update.anchor
                        if update.event == .removed { self.meshByID[a.id] = nil } else { self.meshByID[a.id] = a }
                        self.meshGeneration += 1
                    }
                }
            }
            if let pl {
                planeTask = Task { [weak self] in
                    for await update in pl.anchorUpdates {
                        let a = update.anchor
                        if update.event == .removed {
                            self?.planeByID[a.id] = nil
                        } else {
                            self?.planeByID[a.id] = Self.plane(a)
                        }
                    }
                }
            }
            if let w {
                anchorTask = Task { [weak self] in
                    for await update in w.anchorUpdates {
                        let a = update.anchor
                        self?.onWorldAnchor?(a.id, a.originFromAnchorTransform, update.event != .removed && a.isTracked)
                    }
                }
            }
            eventTask = Task { [weak self] in
                for await event in s.events {
                    guard case .dataProviderStateChanged(let changed, let newState, let error) = event,
                          newState == .stopped else { continue }
                    self?.providersStopped(changed, error: error)
                }
            }
            publishRunning()
            return
        }
        session = nil
        set(.unavailable("Tracking failed to start: \(lastError?.localizedDescription ?? "unknown error")"))
    }

    /// Why plane detection or room tracking is not running (nil when both run).
    private(set) var scanNote: String?
    private var eventTask: Task<Void, Never>?

    private func publishRunning() {
        set(.running(hands: hands != nil, world: world != nil, planes: planesRunning, room: roomRunning, note: scanNote))
    }

    /// A provider stopped on its own (error, permission revoked): say so instead of going quiet.
    private func providersStopped(_ changed: [any DataProvider], error: ARKitSession.Error?) {
        let why = error.map { ": \($0.localizedDescription)" } ?? ""
        for p in changed {
            if let w = world, p === w { world = nil; scanNote = "head tracking stopped\(why)" }
            if let h = hands, p === h { hands = nil; scanNote = "hand tracking stopped\(why)" }
            if let pl = planes, p === pl {
                planes = nil; planesRunning = false
                scanNote = "surface detection stopped\(why)"
            }
            if let r = room, p === r {
                room = nil; roomRunning = false
                if planesRunning { scanNote = "room tracking stopped\(why)" }
            }
            if let sr = reconstruction, p === sr {
                reconstruction = nil; meshRunning = false
                meshNote = "scene reconstruction stopped\(why)"
            }
        }
        publishRunning()
    }

    func stop() {
        anchorTask?.cancel()
        anchorTask = nil
        planeTask?.cancel()
        planeTask = nil
        meshTask?.cancel()
        meshTask = nil
        meshByID = [:]
        reconstruction = nil
        meshRunning = false
        meshNote = nil
        eventTask?.cancel()
        eventTask = nil
        scanNote = nil
        planeByID = [:]
        planes = nil
        room = nil
        planesRunning = false
        roomRunning = false
        session?.stop()
        session = nil
        world = nil
        hands = nil
        set(.notStarted)
    }

    private func set(_ a: Availability) {
        availability = a
        onAvailability?(a)
    }

    /// Adds a (system-persisted) world anchor; returns its id.
    func addWorldAnchor(_ transform: simd_float4x4) async throws -> UUID? {
        guard let world, world.state == .running else { return nil }
        let anchor = WorldAnchor(originFromAnchorTransform: transform)
        try await world.addAnchor(anchor)
        return anchor.id
    }

    func removeWorldAnchor(_ id: UUID) async {
        guard let world, world.state == .running else { return }
        try? await world.removeAnchor(forID: id)
    }

    // MARK: room mesh

    /// The scene reconstruction's mesh anchors seen so far (sorted by id, so the same anchors build the same mesh).
    func meshAnchors() -> [MeshAnchor] {
        meshByID.values.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    // MARK: room scan

    /// Detected planes for the room scan. With room tracking, only those of the room the user
    /// is in (the room anchor's plane ids, or planes whose centre lies inside the room);
    /// `inRoom` says whether that filter was applied.
    func scannedPlanes() -> (planes: [ScannedPlane], inRoom: Bool) {
        let all = planeByID
        guard let room, room.state == .running, let current = room.currentRoomAnchor else {
            return (Array(all.values), false)
        }
        let ids = Set(current.planeAnchorIDs)
        let kept = all.filter { id, p in
            guard !ids.contains(id) else { return true }
            let c = p.points.reduce(SIMD3<Float>.zero, +) / Float(max(p.points.count, 1))
            return current.contains(c)
        }
        return kept.isEmpty ? (Array(all.values), false) : (Array(kept.values), true)
    }

    private static func plane(_ a: PlaneAnchor) -> ScannedPlane {
        let alignment: ScannedPlane.Alignment
        switch a.alignment {
        case .horizontal: alignment = .horizontal
        case .vertical: alignment = .vertical
        default: alignment = .slanted
        }
        let base = a.originFromAnchorTransform
        func world(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let w = base * SIMD4<Float>(p, 1)
            return SIMD3<Float>(w.x, w.y, w.z)
        }
        // The plane's mesh vertices (its outline); fall back to the extent rectangle.
        var points: [SIMD3<Float>] = []
        let v = a.geometry.meshVertices
        if v.format == .float3, v.count >= 3 {
            let raw = v.buffer.contents().advanced(by: v.offset)
            for i in 0..<v.count {
                let f = raw.advanced(by: i * v.stride).assumingMemoryBound(to: Float.self)
                points.append(world(SIMD3<Float>(f[0], f[1], f[2])))
            }
        } else {
            let e = a.geometry.extent
            let m = base * e.anchorFromExtentTransform
            let c = SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z)
            let u = simd_normalize(SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z)) * (e.width / 2)
            let w = simd_normalize(SIMD3<Float>(m.columns.1.x, m.columns.1.y, m.columns.1.z)) * (e.height / 2)
            points = [c - u - w, c + u - w, c + u + w, c - u + w]
        }
        return ScannedPlane(kind: kind(a), alignment: alignment, points: points)
    }

    private static func kind(_ a: PlaneAnchor) -> ScannedPlane.Kind {
        if #available(visionOS 26.0, *) {
            switch a.surfaceClassification {
            case .wall: return .wall
            case .floor: return .floor
            case .ceiling: return .ceiling
            case .table: return .table
            case .seat: return .seat
            case .door: return .door
            case .window: return .window
            default: return .other
            }
        }
        return legacyKind(a)
    }

    @available(visionOS, deprecated: 26.0)
    private static func legacyKind(_ a: PlaneAnchor) -> ScannedPlane.Kind {
        switch a.classification {
        case .wall: return .wall
        case .floor: return .floor
        case .ceiling: return .ceiling
        case .table: return .table
        case .seat: return .seat
        case .door: return .door
        case .window: return .window
        default: return .other
        }
    }

    /// World transform of the device, if tracked right now.
    func deviceTransform() -> simd_float4x4? {
        guard let world, world.state == .running else { return nil }
        guard let anchor = world.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()), anchor.isTracked else { return nil }
        return anchor.originFromAnchorTransform
    }

    /// Latest joints in world space for each hand (nil = not tracked).
    func handJoints() -> (left: HandJoints?, right: HandJoints?) {
        guard let hands, hands.state == .running else { return (nil, nil) }
        let latest = hands.latestAnchors
        return (latest.leftHand.flatMap(Self.joints), latest.rightHand.flatMap(Self.joints))
    }

    private static func joints(_ anchor: HandAnchor) -> HandJoints? {
        guard anchor.isTracked, let skeleton = anchor.handSkeleton else { return nil }
        let base = anchor.originFromAnchorTransform
        func p(_ name: HandSkeleton.JointName) -> SIMD3<Float> {
            let m = base * skeleton.joint(name).anchorFromJointTransform
            return SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z)
        }
        return HandJoints(
            wrist: p(.wrist),
            thumbTip: p(.thumbTip),
            index: FingerJoints(knuckle: p(.indexFingerKnuckle), tip: p(.indexFingerTip)),
            middle: FingerJoints(knuckle: p(.middleFingerKnuckle), tip: p(.middleFingerTip)),
            ring: FingerJoints(knuckle: p(.ringFingerKnuckle), tip: p(.ringFingerTip)),
            little: FingerJoints(knuckle: p(.littleFingerKnuckle), tip: p(.littleFingerTip)),
            middleMetacarpal: p(.middleFingerMetacarpal))
    }
}
