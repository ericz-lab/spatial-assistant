// The headset's web view for the shared browser panel: the only browser there is (docs/protocol.md "浏览器镜像").
// The user sees, taps, scrolls and signs in here; the Mac console shows pictures of this page and sends input
// for it, which runs here.
//
// - A new `state.browser.seq` loads `state.browser.url`. Wherever the page goes after that (a link, a redirect,
//   the panel's address field, the console's clicks) is reported as browser.location with that seq, with the title.
// - While a console is connected and the panel is on screen, a picture of the page goes out a few times a second
//   (RoomCore BrowserFrameThrottle, BrowserFrame), as a binary frame.
// - The console's input (RoomCore BrowserInput) is run in the page: clicks and scrolls by BrowserInputScript,
//   typing and keys by the panel keyboard's own BrowserKeyboardScript. Typed text is never logged.

import ImageIO
import Observation
import RoomCore
import UIKit
import UniformTypeIdentifiers
import WebKit

@MainActor
@Observable
final class BrowserWebController: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    /// What this web view shows, for the panel's title bar.
    private(set) var pageTitle = ""
    private(set) var pageURL = ""
    private(set) var canGoBack = false
    private(set) var isLoading = false
    /// Whether a panel is open (the web view is in use).
    private(set) var active = false

    /// The panel's own keyboard (BrowserKeyboardView): shown or not, its shift / layer, and the address draft
    /// while the address field is being typed into (else keys go to the page's focused field).
    private(set) var keyboardShown = false
    private(set) var keyboard = BrowserKeyboard()
    private(set) var address: AddressDraft?

    @ObservationIgnored var send: (ClientMessage) -> Void = { _ in }
    /// Sends one binary frame (a picture of the page) to the server.
    @ObservationIgnored var sendFrame: (Data) -> Void = { _ in }

    /// The state seq whose page this is (loaded when it changed); nil while no panel is open.
    @ObservationIgnored private var seq: Int?
    /// A load started for a new seq has not committed yet: the old page is still showing, so nothing is reported.
    @ObservationIgnored private var stateLoadPending = false
    /// The state's url and title as last received, and the last report, so the same thing is not sent twice.
    @ObservationIgnored private var stateLocation: (url: String, title: String)?
    @ObservationIgnored private var lastReport: (url: String, title: String, seq: Int)?
    /// The main-frame URL of the last committed page: while another page is still loading, the web view may
    /// already show its URL next to the old page's title, which is not reported.
    @ObservationIgnored private var committedURL: URL?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    /// The keyboard came up by itself for a page field (so it goes away by itself when focus leaves it).
    @ObservationIgnored private var keyboardAutoShown = false
    /// The frame whose field last took focus (where keys are typed), and when.
    @ObservationIgnored private var focusFrame: WKFrameInfo?
    @ObservationIgnored private var lastFocusAt = -Double.infinity

    /// Pictures for the console: whether one is connected, the throttle, the timer that ticks it.
    @ObservationIgnored private var consolesPresent = true
    @ObservationIgnored private var frames = BrowserFrameThrottle()
    @ObservationIgnored private var frameTimer: Timer?
    /// Sub-frames that said hello (BrowserInputScript.frameReporter): their address and WebKit's handle, for
    /// clicks that land in a cross-origin frame. Cleared with every new main-frame page.
    @ObservationIgnored private var subframes: [(url: String, info: WKFrameInfo)] = []

    /// Pictures are this many pixels wide (the page's aspect ratio is kept).
    static let frameWidth = 960.0
    nonisolated static let jpegQuality = 0.6

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        // Says when an editable field in the page (any frame) gains or loses focus, for the panel's keyboard.
        config.userContentController.addUserScript(WKUserScript(source: BrowserKeyboardScript.watcher, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: false, in: .defaultClient))
        // Lets clicks from the console reach into cross-origin frames.
        config.userContentController.addUserScript(WKUserScript(source: BrowserInputScript.frameReporter, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: false, in: .defaultClient))
        config.allowsInlineMediaPlayback = true
        // Present as Safari, so sites serve their normal pages and Google sign-in does not turn the web view away as
        // an embedded browser. visionOS WebKit asks for desktop pages, so the default UA is the Mac one ("Macintosh;
        // Intel Mac OS X 10_15_7 … (KHTML, like Gecko)"); this completes it into exactly what Safari sends.
        config.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800), configuration: config)
        super.init()
        config.userContentController.add(WeakScriptHandler(self), contentWorld: .defaultClient, name: BrowserKeyboardScript.handlerName)
        config.userContentController.add(WeakScriptHandler(self), contentWorld: .defaultClient, name: BrowserInputScript.frameHandlerName)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.accessibilityLabel = "Web page"
        observations = [
            webView.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh(); self?.reportLocation() } },
            webView.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh(); self?.reportLocation() } },
            webView.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
            webView.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
        ]
        frameTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.frameTick() }
        }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: state

    /// Every snapshot: load the state's page when its seq is new, or go blank when the panel closed.
    /// `consoles`: how many consoles are connected (nil from an older server: assume one is).
    func update(_ b: BrowserState?, consoles: Int?) {
        let present = (consoles ?? 1) > 0
        if present && !consolesPresent { frames.forgetLastSent() }
        consolesPresent = present
        guard let b else {
            if active {
                active = false
                seq = nil
                stateLoadPending = false
                stateLocation = nil
                lastReport = nil
                subframes = []
                frames.forgetLastSent()
                hideKeyboard()
                webView.stopLoading()
                webView.loadHTMLString("", baseURL: nil)
            }
            return
        }
        active = true
        stateLocation = (b.url, b.title)
        guard b.seq != seq else { return }
        seq = b.seq
        guard let url = URL(string: b.url) else { return }
        stateLoadPending = true
        frames.forgetLastSent()
        webView.load(URLRequest(url: url))
    }

    /// Tell the server where the page is now and its title, unless it already knows or a state load is starting.
    private func reportLocation() {
        guard active, !stateLoadPending, let seq, let url = webView.url, url == committedURL || !webView.isLoading else { return }
        let u = url.absoluteString
        guard Browser.isAllowed(u) else { return }
        let title = (webView.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let s = stateLocation, s.url == u, s.title == title { return }
        if let r = lastReport, r.url == u, r.title == title, r.seq == seq { return }
        lastReport = (u, title, seq)
        send(.browserLocation(url: u, title: String(title.prefix(200)), seq: seq))
    }

    // MARK: title bar buttons

    func goBack() { webView.goBack() }
    func reload() { webView.reload() }

    // MARK: web view events

    private func refresh() {
        pageTitle = webView.title ?? ""
        pageURL = webView.url?.absoluteString ?? ""
        canGoBack = webView.canGoBack
        isLoading = webView.isLoading
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        stateLoadPending = false
        committedURL = webView.url
        // The new page has no focused field yet (its own autofocus brings the keyboard back).
        if keyboardAutoShown, address == nil { hideKeyboard() }
        focusFrame = nil
        subframes = []
        frames.forgetLastSent()
        refresh()
        reportLocation()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { refresh(); reportLocation() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // The state's page did not load (the old one stays): report where the web view really is.
        stateLoadPending = false
        refresh()
        reportLocation()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { refresh() }

    /// Links that open a new window (target=_blank, window.open) open here instead, as a link of this page.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, navigationAction.request.url != nil {
            webView.load(navigationAction.request)
        }
        return nil
    }
}

// MARK: - pictures for the console

extension BrowserWebController {
    /// Ten times a second: take a picture when the throttle says so (a console is there, the panel is on screen).
    fileprivate func frameTick() {
        let onScreen = webView.window != nil && webView.bounds.width > 10 && webView.bounds.height > 10
        guard frames.shouldCapture(now: now, active: active && consolesPresent && onScreen), let seq else { return }
        let config = WKSnapshotConfiguration()
        let scale = max(1, webView.traitCollection.displayScale)
        config.snapshotWidth = NSNumber(value: Self.frameWidth / scale)
        config.afterScreenUpdates = false
        let viewport = webView.bounds.size
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let cg = image?.cgImage else { _ = self.frames.captured(nil, now: self.now); return }
                nonisolated(unsafe) let picture = cg
                Task.detached(priority: .utility) {
                    let jpeg = Self.jpeg(picture, quality: Self.jpegQuality)
                    await MainActor.run {
                        guard self.frames.captured(jpeg, now: self.now), let jpeg, self.active, self.seq == seq else { return }
                        self.sendFrame(BrowserFrame.encode(.init(seq: seq, w: Double(viewport.width), h: Double(viewport.height)), jpeg: jpeg))
                    }
                }
            }
        }
    }

    nonisolated static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}

// MARK: - the console's input (RoomCore BrowserInput)

extension BrowserWebController {
    /// Runs one input from the console in the page.
    func perform(_ input: BrowserInput) {
        guard active else { return }
        switch input {
        case .click(let u, let v):
            run(BrowserInputScript.click(u: u, v: v), op: "click", in: nil, depth: 0)
        case .wheel(let u, let v, let dx, let dy):
            run(BrowserInputScript.wheel(u: u, v: v, dx: dx, dy: dy), op: "wheel", in: nil, depth: 0)
        case .type(let text):
            typeInPage(.insert(text))
        case .key(let k):
            typeInPage(k.action)
        case .history(.back):
            webView.goBack()
        case .history(.forward):
            webView.goForward()
        case .history(.reload):
            webView.reload()
        }
        // Show the result soon: the next tick may take a picture even if the last one was a moment ago.
        frames.forgetLastSent()
    }

    /// Runs a click / scroll script in a frame (nil: the main frame); a point inside a cross-origin frame is run
    /// again in that frame when it said hello.
    private func run(_ js: String, op: String, in frame: WKFrameInfo?, depth: Int) {
        webView.evaluateJavaScript(js, in: frame, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, case .success(let value) = result,
                      case .crossOrigin(let src, let x, let y, let dx, let dy)? = BrowserInputScript.outcome(value),
                      depth < 3,
                      let i = BrowserInputScript.frame(matching: src, in: self.subframes.map(\.url)) else { return }
                self.run(BrowserInputScript.inFrame(op, x: x, y: y, dx: dx, dy: dy), op: op, in: self.subframes[i].info, depth: depth + 1)
            }
        }
    }

    /// Types into the page's focused field with the panel keyboard's script (in the frame whose field has focus).
    fileprivate func typeInPage(_ action: KeyboardAction) {
        guard let js = BrowserKeyboardScript.script(for: action) else { return }
        webView.evaluateJavaScript(js, in: focusFrame, in: .defaultClient) { [weak self] result in
            // The field's frame went away: type into the main frame's field instead next time.
            if case .failure = result { MainActor.assumeIsolated { self?.focusFrame = nil } }
        }
    }
}

// MARK: - script messages

extension BrowserWebController: WKScriptMessageHandler {
    nonisolated func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            if message.name == BrowserKeyboardScript.handlerName {
                if let on = message.body as? Bool { fieldFocus(on, frame: message.frameInfo) }
            } else if message.name == BrowserInputScript.frameHandlerName, !message.frameInfo.isMainFrame {
                let href = (message.body as? String) ?? message.frameInfo.request.url?.absoluteString ?? ""
                subframes.removeAll { $0.info == message.frameInfo || $0.url == href }
                subframes.append((href, message.frameInfo))
                if let first = message.frameInfo.request.url?.absoluteString, first != href { subframes.append((first, message.frameInfo)) }
                if subframes.count > 64 { subframes.removeFirst(subframes.count - 64) }
            }
        }
    }
}

// MARK: - the panel's keyboard (RoomCore BrowserKeyboard)

extension BrowserWebController {
    /// A field in the page took focus (show the keyboard for it) or focus left the page's fields.
    fileprivate func fieldFocus(_ on: Bool, frame: WKFrameInfo) {
        let n = now
        guard active else { return }
        if on {
            focusFrame = frame
            lastFocusAt = n
            if address != nil { address = nil }
            if !keyboardShown {
                keyboard.reset()
                keyboardShown = true
                keyboardAutoShown = true
            }
        } else if keyboardAutoShown, address == nil, n - lastFocusAt > 0.3 {
            // (Focus moving from one frame's field to another's posts true there before false here.)
            hideKeyboard()
        }
    }

    /// The title bar's Keyboard button.
    func toggleKeyboard() {
        if keyboardShown {
            hideKeyboard()
        } else {
            keyboard.reset()
            keyboardShown = true
            keyboardAutoShown = false
        }
    }

    /// Tapping the address in the title bar: type a new address or search.
    func editAddress() {
        if address != nil { address = nil; return }
        address = AddressDraft(current: pageURL)
        keyboard.reset()
        keyboardShown = true
        keyboardAutoShown = false
    }

    func hideKeyboard() {
        keyboardShown = false
        keyboardAutoShown = false
        address = nil
        keyboard.reset()
    }

    /// A key of the panel's keyboard. Typed text goes only into the web view or the address draft: never to
    /// the server, never to a log.
    func press(_ key: KeyboardKey) {
        guard let action = keyboard.press(key) else { return }
        if action == .hide { hideKeyboard(); return }
        if var draft = address {
            switch draft.apply(action) {
            case .editing: address = draft
            case .cancel: address = nil; if !keyboardAutoShown { hideKeyboard() }
            case .open(let u): hideKeyboard(); open(u)
            }
            return
        }
        typeInPage(action)
    }

    /// Open an address typed on the panel (the page it lands on is reported as browser.location).
    private func open(_ u: String) {
        guard let url = URL(string: u) else { return }
        webView.load(URLRequest(url: url))
    }
}

/// Keeps WKUserContentController from retaining the controller.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ t: any WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}
