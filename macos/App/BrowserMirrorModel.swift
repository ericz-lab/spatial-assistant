// The console's side of the browser mirror (docs/protocol.md "浏览器镜像"): the only browser is the headset's
// web view. This keeps the latest picture of its page (binary frames, RoomCore BrowserFrame) and sends the
// input for the page (RoomCore BrowserInput: clicks, scrolls, typing, keys, Back / Forward / Reload). The
// picture is dropped as soon as the browser closes or the headset goes away. Typed text is never logged.

import CoreGraphics
import Foundation
import ImageIO
import Observation
import RoomCore

@MainActor
@Observable
final class BrowserMirrorModel {
    /// The latest picture of the page, and its frame header (seq, viewport in CSS pixels).
    private(set) var image: CGImage?
    private(set) var header: BrowserFrame.Header?
    /// When it arrived (systemUptime).
    private(set) var receivedAt: Double?
    /// Ticks twice a second while a browser is open, so "updated … ago" stays current.
    private(set) var now = ProcessInfo.processInfo.systemUptime
    /// Whether the picture has keyboard focus (typing goes to the page).
    var pictureFocused = false

    @ObservationIgnored var send: (ClientMessage) -> Void = { _ in }
    @ObservationIgnored private var open = false
    @ObservationIgnored private var headsetConnected = false
    @ObservationIgnored private var wheel = WheelAccumulator()
    @ObservationIgnored private var ticker: Timer?

    /// Every state snapshot.
    func update(browser: BrowserState?, headsetConnected: Bool) {
        self.headsetConnected = headsetConnected
        let isOpen = browser != nil
        if !isOpen || !headsetConnected { clear() }
        if isOpen != open {
            open = isOpen
            ticker?.invalidate()
            ticker = nil
            if isOpen {
                ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
            } else {
                pictureFocused = false
            }
        }
    }

    /// A binary frame from the server.
    func received(_ data: Data) {
        guard open, headsetConnected, let f = BrowserFrame.decode(data),
              let src = CGImageSourceCreateWithData(f.jpeg as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
        image = img
        header = f.header
        receivedAt = ProcessInfo.processInfo.systemUptime
        now = receivedAt!
    }

    private func clear() {
        guard image != nil || header != nil || receivedAt != nil else { return }
        image = nil
        header = nil
        receivedAt = nil
    }

    private func tick() {
        now = ProcessInfo.processInfo.systemUptime
        if let m = wheel.flush(now: now) { send(.browserInput(m)) }
    }

    // MARK: text

    var statusText: String {
        let page = header.map { CGSize(width: $0.w, height: $0.h) }
        return BrowserMirror.status(headsetConnected: headsetConnected, frameAge: receivedAt.map { now - $0 }, page: page)
    }

    var isLive: Bool { headsetConnected && receivedAt.map { now - $0 < BrowserMirror.staleAfter } == true }

    /// The picture's size in pixels (its aspect ratio is the page's).
    var pictureSize: CGSize? { image.map { CGSize(width: $0.width, height: $0.height) } }

    // MARK: input

    func click(u: Double, v: Double) { send(.browserInput(.click(u: u, v: v))) }

    func scroll(dx: Double, dy: Double, u: Double, v: Double) {
        if let m = wheel.add(dx: dx, dy: dy, u: u, v: v, now: ProcessInfo.processInfo.systemUptime) { send(.browserInput(m)) }
    }

    /// Page Up / Page Down buttons: most of a screenful, at the middle of the page.
    func page(down: Bool) {
        send(.browserInput(.wheel(u: 0.5, v: 0.5, dx: 0, dy: down ? BrowserMirror.pageFraction : -BrowserMirror.pageFraction)))
    }

    func type(_ text: String) {
        // In pieces the server accepts (it cuts browser.type at BrowserInput.maxTypeLength characters).
        var rest = Substring.UnicodeScalarView(text.unicodeScalars)
        while !rest.isEmpty {
            let piece = rest.prefix(BrowserInput.maxTypeLength)
            send(.browserInput(.type(String(String.UnicodeScalarView(piece)))))
            rest = rest.dropFirst(piece.count)
        }
    }

    func key(_ k: BrowserKey) { send(.browserInput(.key(k))) }
    func history(_ a: BrowserHistoryAction) { send(.browserInput(.history(a))) }
}
