// Auto-reconnecting WebSocket client (URLSessionWebSocketTask): JSON text messages, plus binary frames for the
// browser mirror's pictures (RoomCore BrowserFrame).
// Same as visionos/App/WebSocketClient.swift.

import Foundation
import RoomCore

@MainActor
final class WebSocketClient {
    enum Status: Equatable {
        case idle
        case connecting(String)
        case connected(String)
        case waiting(String, retryIn: Int)
    }

    var onStatus: ((Status) -> Void)?
    var onMessage: ((ServerMessage) -> Void)?
    /// A binary frame (the headset's browser picture, sent to consoles).
    var onBinary: ((Data) -> Void)?

    private let session = URLSession(configuration: .default)
    private var task: URLSessionWebSocketTask?
    private var loop: Task<Void, Never>?
    private var url: URL?
    private(set) var isOpen = false

    func connect(to url: URL?) {
        guard url != self.url || loop == nil else { return }
        disconnect()
        self.url = url
        guard let url else { onStatus?(.idle); return }
        loop = Task { [weak self] in await self?.run(url) }
    }

    func disconnect() {
        loop?.cancel()
        loop = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        isOpen = false
        url = nil
    }

    func send(_ message: ClientMessage) {
        guard isOpen, let task else { return }
        task.send(.string(message.json())) { _ in }
    }

    /// Sends one binary frame (the headset's browser picture).
    func send(data: Data) {
        guard isOpen, let task else { return }
        task.send(.data(data)) { _ in }
    }

    private func run(_ url: URL) async {
        var backoff = 1
        while !Task.isCancelled {
            onStatus?(.connecting(url.absoluteString))
            let t = session.webSocketTask(with: url)
            task = t
            t.resume()
            var gotFirst = false
            do {
                while !Task.isCancelled {
                    let msg = try await t.receive()
                    if !gotFirst {
                        // The server sends a full state right after connecting, so the first frame = open.
                        gotFirst = true
                        isOpen = true
                        backoff = 1
                        onStatus?(.connected(url.absoluteString))
                    }
                    switch msg {
                    case .string(let s):
                        if let parsed = ServerMessage.parse(Data(s.utf8)) { onMessage?(parsed) }
                    case .data(let d):
                        onBinary?(d)
                    @unknown default:
                        break
                    }
                }
            } catch {
                // fall through to retry
            }
            isOpen = false
            t.cancel(with: .goingAway, reason: nil)
            if Task.isCancelled { break }
            for remaining in stride(from: backoff, to: 0, by: -1) {
                onStatus?(.waiting(url.absoluteString, retryIn: remaining))
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            backoff = min(backoff * 2, 5)
        }
    }
}
