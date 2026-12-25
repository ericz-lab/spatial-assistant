// Reads the headset view: a multipart MJPEG stream on 127.0.0.1:<port>, written
// by UxPlay's GStreamer pipeline (`… ! jpegenc ! multipartmux ! tcpserversink`).
// Frames are split by RoomCore's MJPEGStreamParser, decoded off the main thread,
// and only the newest one is handed to the main actor (older ones are dropped
// when decoding or the UI falls behind). Reconnects with backoff (0.5 → 3 s),
// since UxPlay may only open the port once its pipeline starts.

import Foundation
import ImageIO
import Network
import RoomCore

/// A decoded frame. CGImage is immutable, so passing it across threads is safe.
struct HeadsetFrame: @unchecked Sendable {
    let image: CGImage
}

final class MJPEGClient: @unchecked Sendable {
    let port: Int
    /// Called on the main actor with the newest decoded frame.
    var onFrame: (@MainActor @Sendable (HeadsetFrame) -> Void)?
    /// Called on the main actor: true when the socket is open, false when it closed or could not open.
    var onConnection: (@MainActor @Sendable (Bool) -> Void)?

    // Everything below is touched only on `queue`, except the hand-off slot (guarded by `lock`).
    private let queue = DispatchQueue(label: "RoomConsole.mjpeg")
    private let decodeQueue = DispatchQueue(label: "RoomConsole.mjpeg.decode", qos: .userInitiated)
    private var connection: NWConnection?
    private var parser = MJPEGStreamParser()
    private var running = false
    private var generation = 0
    private var backoff = 0.5
    private var decoding = false
    private var pendingJPEG: Data?

    private let lock = NSLock()
    private var slot: HeadsetFrame?
    private var postScheduled = false

    init(port: Int) {
        self.port = port
    }

    func start() {
        queue.async {
            guard !self.running else { return }
            self.running = true
            self.backoff = 0.5
            self.open()
        }
    }

    func stop() {
        queue.async {
            self.running = false
            self.generation += 1
            self.connection?.cancel()
            self.connection = nil
        }
    }

    private func open() {
        guard running else { return }
        generation += 1
        let gen = generation
        parser = MJPEGStreamParser()
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
        connection = c
        c.stateUpdateHandler = { [weak self] st in
            guard let self, gen == self.generation else { return }
            switch st {
            case .ready:
                self.backoff = 0.5
                self.report(true)
                self.receive(on: c, gen: gen)
            case .waiting, .failed:
                // Nothing listening yet (connection refused) or the socket broke.
                self.closeAndRetry(c, gen: gen)
            default:
                break
            }
        }
        c.start(queue: queue)
    }

    private func receive(on c: NWConnection, gen: Int) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, gen == self.generation else { return }
            if let data, !data.isEmpty {
                let frames = self.parser.append(data)
                if let newest = frames.last { self.enqueueDecode(newest) }
            }
            if isComplete || error != nil {
                self.closeAndRetry(c, gen: gen)
            } else {
                self.receive(on: c, gen: gen)
            }
        }
    }

    private func closeAndRetry(_ c: NWConnection, gen: Int) {
        guard gen == generation else { return }
        generation += 1
        c.cancel()
        connection = nil
        report(false)
        guard running else { return }
        let delay = backoff
        backoff = min(backoff * 2, 3)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.open() }
    }

    private func report(_ open: Bool) {
        guard let cb = onConnection else { return }
        Task { @MainActor in cb(open) }
    }

    // MARK: decoding (newest frame wins)

    private func enqueueDecode(_ jpeg: Data) {
        if decoding { pendingJPEG = jpeg; return }
        decoding = true
        decodeQueue.async { [weak self] in self?.decode(jpeg) }
    }

    private func decode(_ jpeg: Data) {
        let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        if let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
           let img = CGImageSourceCreateImageAtIndex(src, 0, opts) {
            publish(HeadsetFrame(image: img))
        }
        queue.async {
            if let next = self.pendingJPEG {
                self.pendingJPEG = nil
                self.decodeQueue.async { self.decode(next) }
            } else {
                self.decoding = false
            }
        }
    }

    private func publish(_ f: HeadsetFrame) {
        lock.lock()
        slot = f
        let schedule = !postScheduled
        postScheduled = true
        lock.unlock()
        guard schedule else { return } // the main actor has not taken the previous one yet
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let f = self.slot
            self.slot = nil
            self.postScheduled = false
            self.lock.unlock()
            if let f, let cb = self.onFrame { MainActor.assumeIsolated { cb(f) } }
        }
    }
}
