// The browser mirror (see shared/browserMirror.ts and docs/protocol.md "浏览器镜像"): the headset's web view is
// the only browser. The headset sends pictures of its page as binary frames (`BrowserFrame`), at most a few a
// second (`BrowserFrameThrottle`); the console shows the latest one (`BrowserMirror`: where it sits, which page
// point a click hits, the status line) and sends input for the page (`BrowserInput`), which the headset runs in
// its web view (`BrowserInputScript`; typing reuses BrowserKeyboardScript). Pure; tested in BrowserMirrorTests.
//
// Typed text is never logged, on any side.

import CoreGraphics
import Foundation

// MARK: - Input (console -> server -> headset)

/// Keys the console can press in the page.
public enum BrowserKey: String, Codable, Sendable, CaseIterable {
    case `return`, backspace, left, right

    /// What the panel keyboard's typing script does for it.
    public var action: KeyboardAction {
        switch self {
        case .return: .enter
        case .backspace: .deleteBackward
        case .left: .moveCaret(-1)
        case .right: .moveCaret(1)
        }
    }
}

public enum BrowserHistoryAction: String, Codable, Sendable, CaseIterable {
    case back, forward, reload
}

/// Input for the page in the headset. `u`, `v`: a point in the page's viewport as fractions (0,0 top left);
/// `dx`, `dy`: how far to scroll in viewport widths / heights (dy 1 = one screenful down).
public enum BrowserInput: Sendable, Equatable {
    case click(u: Double, v: Double)
    case wheel(u: Double, v: Double, dx: Double, dy: Double)
    case type(String)
    case key(BrowserKey)
    case history(BrowserHistoryAction)

    /// Mirrors shared/browserMirror.ts.
    public static let maxTypeLength = 500
    public static let maxWheel = 5.0

    public var type: String {
        switch self {
        case .click: "browser.click"
        case .wheel: "browser.wheel"
        case .type: "browser.type"
        case .key: "browser.key"
        case .history: "browser.history"
        }
    }

    public func json() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data: Data?
        func r(_ x: Double) -> Double { (x * 10000).rounded() / 10000 }
        switch self {
        case .click(let u, let v):
            struct M: Encodable { let type = "browser.click"; let u, v: Double }
            data = try? enc.encode(M(u: r(u), v: r(v)))
        case .wheel(let u, let v, let dx, let dy):
            struct M: Encodable { let type = "browser.wheel"; let u, v, dx, dy: Double }
            data = try? enc.encode(M(u: r(u), v: r(v), dx: r(dx), dy: r(dy)))
        case .type(let text):
            struct M: Encodable { let type = "browser.type"; let text: String }
            data = try? enc.encode(M(text: text))
        case .key(let k):
            struct M: Encodable { let type = "browser.key"; let key: BrowserKey }
            data = try? enc.encode(M(key: k))
        case .history(let a):
            struct M: Encodable { let type = "browser.history"; let action: BrowserHistoryAction }
            data = try? enc.encode(M(action: a))
        }
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// The same checks as the server's parseBrowserInput (points in 0...1, deltas clamped, text cut).
    public static func parse(_ data: Data) -> BrowserInput? {
        struct M: Decodable {
            var type: String
            var u, v, dx, dy: Double?
            var text: String?
            var key: String?
            var action: String?
        }
        guard let m = try? JSONDecoder().decode(M.self, from: data) else { return nil }
        func unit(_ x: Double?) -> Double? { x.flatMap { $0.isFinite && $0 >= 0 && $0 <= 1 ? $0 : nil } }
        func wheel(_ x: Double?) -> Double? { x.flatMap { $0.isFinite ? min(maxWheel, max(-maxWheel, $0)) : nil } }
        switch m.type {
        case "browser.click":
            guard let u = unit(m.u), let v = unit(m.v) else { return nil }
            return .click(u: u, v: v)
        case "browser.wheel":
            guard let u = unit(m.u), let v = unit(m.v), let dx = wheel(m.dx), let dy = wheel(m.dy) else { return nil }
            return .wheel(u: u, v: v, dx: dx, dy: dy)
        case "browser.type":
            guard let t = m.text, !t.isEmpty else { return nil }
            return .type(String(t.unicodeScalars.prefix(maxTypeLength).map(Character.init)))
        case "browser.key":
            return m.key.flatMap(BrowserKey.init(rawValue:)).map(BrowserInput.key)
        case "browser.history":
            return m.action.flatMap(BrowserHistoryAction.init(rawValue:)).map(BrowserInput.history)
        default:
            return nil
        }
    }
}

// MARK: - Frames (headset -> server -> console)

/// One picture of the headset's page: "RBF1", the header length (UInt32 big-endian), the JSON header, the JPEG.
public enum BrowserFrame {
    public static let magic = Data("RBF1".utf8)
    public static let maxBytes = 2 * 1024 * 1024
    public static let maxHeaderBytes = 1024

    public struct Header: Codable, Sendable, Equatable {
        /// `state.browser.seq` the page belongs to.
        public var seq: Int
        /// The page viewport in CSS pixels.
        public var w: Double
        public var h: Double
        public init(seq: Int, w: Double, h: Double) { self.seq = seq; self.w = w; self.h = h }
    }

    public static func encode(_ header: Header, jpeg: Data) -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let json = (try? enc.encode(header)) ?? Data("{}".utf8)
        var out = magic
        let n = UInt32(json.count).bigEndian
        withUnsafeBytes(of: n) { out.append(contentsOf: $0) }
        out.append(json)
        out.append(jpeg)
        return out
    }

    public static func decode(_ data: Data) -> (header: Header, jpeg: Data)? {
        let d = Data(data) // indices from 0
        guard d.count >= 8, d.count <= maxBytes, d.prefix(4) == magic else { return nil }
        let n = d[4..<8].reduce(0) { $0 << 8 | Int($1) }
        guard n <= maxHeaderBytes, 8 + n + 2 <= d.count,
              let h = try? JSONDecoder().decode(Header.self, from: d[8..<(8 + n)]),
              h.w > 0, h.h > 0, h.w.isFinite, h.h.isFinite else { return nil }
        let jpeg = d[(8 + n)...]
        guard jpeg[jpeg.startIndex] == 0xFF, jpeg[jpeg.startIndex + 1] == 0xD8 else { return nil }
        return (h, Data(jpeg))
    }
}

/// When the headset takes and sends a picture: at most every `interval`, one at a time, only while it is useful
/// (a browser is open, a console is connected, the panel is on screen); a picture equal to the last one sent is
/// skipped unless `keepAlive` passed (so the console's "updated … ago" stays honest on a still page).
public struct BrowserFrameThrottle: Sendable, Equatable {
    public static let interval = 1.0 / 3
    public static let keepAlive = 2.0

    public private(set) var lastCaptureAt = -Double.infinity
    public private(set) var lastSentAt = -Double.infinity
    public private(set) var inFlight = false
    private var lastSent: Data?

    public init() {}

    /// A tick: whether to take a picture now (then `captured` must follow).
    public mutating func shouldCapture(now: Double, active: Bool) -> Bool {
        guard active, !inFlight, now - lastCaptureAt >= Self.interval else { return false }
        inFlight = true
        lastCaptureAt = now
        return true
    }

    /// The picture taken (nil: it failed); whether to send it.
    public mutating func captured(_ jpeg: Data?, now: Double) -> Bool {
        inFlight = false
        guard let jpeg else { return false }
        if jpeg == lastSent && now - lastSentAt < Self.keepAlive { return false }
        lastSent = jpeg
        lastSentAt = now
        return true
    }

    /// A new page, the browser closed or the consoles went away: the next picture goes out whatever it shows.
    public mutating func forgetLastSent() { lastSent = nil }
}

// MARK: - The console's picture

public enum BrowserMirror {
    /// A picture older than this counts as stale ("no new picture for …").
    public static let staleAfter = 4.0
    /// One click of a mouse wheel without precise deltas scrolls this much of the page's height.
    public static let wheelLineFraction = 0.06
    /// The Page Up / Page Down buttons scroll this many screenfuls.
    public static let pageFraction = 0.85
    /// Wheel input goes out at most this often (seconds).
    public static let wheelInterval = 0.05

    /// `content` fitted into `box` keeping its aspect ratio, centred (zero when either is empty).
    public static func fit(_ content: CGSize, in box: CGRect) -> CGRect {
        guard content.width > 0, content.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let s = min(box.width / content.width, box.height / content.height)
        let w = content.width * s, h = content.height * s
        return CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    }

    /// The page point (u, v from the top left, 0...1) under `p` in a view where the picture fills `picture`;
    /// `flipped`: the view's y grows downward (SwiftUI, a flipped NSView). nil outside the picture.
    public static func pagePoint(_ p: CGPoint, picture: CGRect, flipped: Bool) -> (u: Double, v: Double)? {
        guard picture.width > 0, picture.height > 0, picture.contains(p) || p.x == picture.maxX || p.y == picture.maxY else { return nil }
        let u = (p.x - picture.minX) / picture.width
        let fromTop = flipped ? p.y - picture.minY : picture.maxY - p.y
        let v = fromTop / picture.height
        return (min(1, max(0, Double(u))), min(1, max(0, Double(v))))
    }

    /// A scroll-wheel or trackpad event over the picture as page scroll in viewports. `deltaX/Y` are NSEvent's
    /// scrollingDelta (positive: content moves right / down, i.e. scrolling back / up); `precise` deltas are in
    /// points of the picture shown `pictureSize` big, others are wheel clicks.
    public static func wheel(deltaX: Double, deltaY: Double, precise: Bool, pictureSize: CGSize) -> (dx: Double, dy: Double) {
        if precise {
            let w = max(1, Double(pictureSize.width)), h = max(1, Double(pictureSize.height))
            return (-deltaX / w, -deltaY / h)
        }
        return (-deltaX * wheelLineFraction, -deltaY * wheelLineFraction)
    }

    /// The status line under the picture.
    public static func status(headsetConnected: Bool, frameAge: Double?, page: CGSize?) -> String {
        guard headsetConnected else { return "No picture: headset not connected. The browser cannot be used until it is." }
        guard let age = frameAge else { return "No picture yet: waiting for the headset (it sends the page while the room is open there)." }
        if age >= staleAfter { return "No new picture for \(Int(age)) s: is the room still open in the headset?" }
        let size = page.map { String(format: " · page %.0f × %.0f", $0.width, $0.height) } ?? ""
        return String(format: "Live from headset · updated %.1f s ago", max(0, age)) + size
    }

    /// The line that says where typing goes.
    public static func typingLine(focused: Bool) -> String {
        focused ? "Typing goes to the page (Esc to stop)"
                : "Click the picture to click the page; after clicking a field, type to type into it"
    }
}

/// Wheel events come many a second; they are summed and sent at most every `BrowserMirror.wheelInterval`.
public struct WheelAccumulator: Sendable, Equatable {
    public private(set) var dx = 0.0
    public private(set) var dy = 0.0
    public private(set) var at: (u: Double, v: Double)?
    public private(set) var lastSentAt = -Double.infinity

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.dx == b.dx && a.dy == b.dy && a.at?.u == b.at?.u && a.at?.v == b.at?.v && a.lastSentAt == b.lastSentAt
    }

    /// Adds a wheel event at page point (u, v); returns the input to send now, if the interval allows.
    public mutating func add(dx: Double, dy: Double, u: Double, v: Double, now: Double) -> BrowserInput? {
        self.dx += dx
        self.dy += dy
        at = (u, v)
        return flush(now: now)
    }

    /// Sends what was held back once the interval passed (call a few times a second, or on the next event).
    public mutating func flush(now: Double) -> BrowserInput? {
        guard let at, dx != 0 || dy != 0, now - lastSentAt >= BrowserMirror.wheelInterval else { return nil }
        let m = BrowserInput.wheel(u: at.u, v: at.v, dx: min(BrowserInput.maxWheel, max(-BrowserInput.maxWheel, dx)),
                                   dy: min(BrowserInput.maxWheel, max(-BrowserInput.maxWheel, dy)))
        dx = 0
        dy = 0
        lastSentAt = now
        return m
    }
}

// MARK: - Running the input in the headset's web view

/// The JavaScript that clicks and scrolls at a point of the page, run in WebKit's client content world (the page
/// cannot see or replace it). It finds the element under the point (`document.elementFromPoint`), going down
/// into same-origin frames and open shadow roots. A cross-origin frame cannot be entered from its parent: the
/// script then answers with the frame's address and the point inside it, and the app runs the script again in
/// that frame (`frame(matching:)`), when WebKit has told it about the frame (`frameReporter`).
///
/// Click: pointerover, mouseover, pointerdown, mousedown, focus (the nearest focusable element, or the editing
/// host; else the focused element is blurred), pointerup, mouseup, click. The events are synthetic (untrusted):
/// links, buttons, labels, checkboxes and most page scripts react to them; native controls (a `<select>`'s list,
/// a file picker) do not open.
/// Scroll: the nearest scrollable ancestor that can still move that way, else the frame's window, else its
/// parent's (same origin).
public enum BrowserInputScript {
    public static let frameHandlerName = "roomFrame"

    /// Injected at document start in sub-frames only: tells the app the frame exists (its WKFrameInfo comes
    /// with the message), so a click on a cross-origin frame can be run inside it.
    public static let frameReporter = #"""
    (function(){
    if(window===window.top){return;}
    function post(){try{webkit.messageHandlers.roomFrame.postMessage(String(location.href));}catch(e){}}
    post();document.addEventListener('DOMContentLoaded',post);
    })();
    """#

    static let pointScript = #"""
    (function(op,px,py,pdx,pdy,frac){
    var w=window,d=document;
    var x=frac?px*w.innerWidth:px,y=frac?py*w.innerHeight:py;
    var dx=frac?pdx*w.innerWidth:pdx,dy=frac?pdy*w.innerHeight:pdy;
    var chain=[],el=d.elementFromPoint(x,y);
    while(el&&(el.tagName==='IFRAME'||el.tagName==='FRAME')&&chain.length<8){
      var r=el.getBoundingClientRect(),ix=x-r.left-el.clientLeft,iy=y-r.top-el.clientTop,cd=null;
      try{cd=el.contentDocument;}catch(e){}
      if(!cd){return JSON.stringify({frame:String(el.src||''),x:ix,y:iy,dx:dx,dy:dy});}
      chain.push({el:el,w:w});w=el.contentWindow;d=cd;x=ix;y=iy;el=d.elementFromPoint(x,y);
    }
    while(el&&el.shadowRoot&&el.shadowRoot.elementFromPoint){var inner=el.shadowRoot.elementFromPoint(x,y);if(!inner||inner===el){break;}el=inner;}
    if(!el){return JSON.stringify({none:true});}
    function up(t){return t.parentElement||(t.parentNode&&t.parentNode.host)||null;}
    if(op==='click'){
      var o={bubbles:true,cancelable:true,composed:true,view:w,clientX:x,clientY:y,screenX:x,screenY:y,button:0,detail:1};
      function pe(t,b){try{el.dispatchEvent(new w.PointerEvent(t,Object.assign({},o,{buttons:b,pointerId:1,pointerType:'mouse',isPrimary:true})));}catch(e){}}
      function me(t,b){return el.dispatchEvent(new w.MouseEvent(t,Object.assign({},o,{buttons:b})));}
      pe('pointerover',0);me('mouseover',0);pe('pointerdown',1);
      if(me('mousedown',1)){
        var f=el;
        while(f&&f.nodeType===1&&!(f.isContentEditable||(f.tabIndex>=0&&!f.disabled))){f=up(f);}
        if(f&&f.nodeType===1&&f.isContentEditable){while(up(f)&&up(f).isContentEditable){f=up(f);}}
        if(f&&f.nodeType===1&&f.focus){
          try{f.focus({preventScroll:true});}catch(e){}
          try{if((f.tagName==='INPUT'||f.tagName==='TEXTAREA')&&typeof f.selectionStart==='number'&&d.activeElement===f){var n=f.value.length;f.setSelectionRange(n,n);}}catch(e){}
        }else{try{var a=d.activeElement;if(a&&a!==d.body&&a.blur){a.blur();}}catch(e){}}
      }
      pe('pointerup',0);me('mouseup',0);me('click',0);
      return JSON.stringify({ok:el.tagName.toLowerCase()});
    }
    var vert=Math.abs(dy)>=Math.abs(dx);
    function can(t){
      var s=w.getComputedStyle(t),ov=vert?s.overflowY:s.overflowX;
      if(ov!=='auto'&&ov!=='scroll'&&ov!=='overlay'){return false;}
      if(vert){return dy>0?t.scrollTop+t.clientHeight<t.scrollHeight-1:t.scrollTop>0;}
      return dx>0?t.scrollLeft+t.clientWidth<t.scrollWidth-1:t.scrollLeft>0;
    }
    for(;;){
      for(var t=el;t&&t.nodeType===1&&t!==d.body&&t!==d.documentElement;t=up(t)){
        if(can(t)){t.scrollBy({left:dx,top:dy,behavior:'instant'});return JSON.stringify({ok:'element'});}
      }
      var bx=w.scrollX,by=w.scrollY;w.scrollBy({left:dx,top:dy,behavior:'instant'});
      if(w.scrollX!==bx||w.scrollY!==by||!chain.length){return JSON.stringify({ok:'window'});}
      var c=chain.pop();el=c.el;w=c.w;d=w.document;
    }
    })
    """#

    /// Click at page point (u, v), fractions of the main frame's viewport.
    public static func click(u: Double, v: Double) -> String { call("click", u, v, 0, 0, fraction: true) }
    /// Scroll by (dx, dy) viewports at page point (u, v).
    public static func wheel(u: Double, v: Double, dx: Double, dy: Double) -> String { call("wheel", u, v, dx, dy, fraction: true) }
    /// The same inside a (cross-origin) frame, at a point and by deltas in that frame's CSS pixels.
    public static func inFrame(_ op: String, x: Double, y: Double, dx: Double, dy: Double) -> String {
        call(op == "click" ? "click" : "wheel", x, y, dx, dy, fraction: false)
    }

    static func call(_ op: String, _ x: Double, _ y: Double, _ dx: Double, _ dy: Double, fraction: Bool) -> String {
        func n(_ v: Double) -> String { v.isFinite ? String(v) : "0" }
        return pointScript + "(" + BrowserKeyboardScript.jsString(op) + "," + n(x) + "," + n(y) + "," + n(dx) + "," + n(dy) + ","
            + (fraction ? "true" : "false") + ");"
    }

    public enum Outcome: Sendable, Equatable {
        /// Done, on this kind of element ("a", "input", …) or "element" / "window" for a scroll.
        case done(String)
        /// Nothing under the point.
        case nothing
        /// The point is in a cross-origin frame at `src`: run again there at (x, y) by (dx, dy) CSS pixels.
        case crossOrigin(src: String, x: Double, y: Double, dx: Double, dy: Double)
    }

    /// What the script answered (nil: not its answer).
    public static func outcome(_ result: Any?) -> Outcome? {
        guard let s = result as? String, let data = s.data(using: .utf8) else { return nil }
        struct R: Decodable { var ok: String?; var none: Bool?; var frame: String?; var x, y, dx, dy: Double? }
        guard let r = try? JSONDecoder().decode(R.self, from: data) else { return nil }
        if let ok = r.ok { return .done(ok) }
        if let src = r.frame { return .crossOrigin(src: src, x: r.x ?? 0, y: r.y ?? 0, dx: r.dx ?? 0, dy: r.dy ?? 0) }
        if r.none == true { return .nothing }
        return nil
    }

    /// Which of the frames the app knows (their current or first-loaded addresses) is the cross-origin frame at
    /// `src`: the same page (`Browser.same`), else the same address without the query, else nil.
    public static func frame(matching src: String, in addresses: [String]) -> Int? {
        guard !src.isEmpty else { return nil }
        if let i = addresses.lastIndex(where: { Browser.same($0, src) }) { return i }
        func base(_ s: String) -> String { Browser.normalized(String(s.prefix { $0 != "?" && $0 != "#" })) }
        let b = base(src)
        return addresses.lastIndex(where: { base($0) == b })
    }
}
