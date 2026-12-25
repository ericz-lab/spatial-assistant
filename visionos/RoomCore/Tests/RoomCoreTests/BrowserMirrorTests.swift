import CoreGraphics
import Foundation
import Testing
@testable import RoomCore

@Suite struct BrowserMirrorTests {
    @Test func inputJSONMatchesTheServer() {
        #expect(BrowserInput.click(u: 0.25, v: 0.123456).json() == #"{"type":"browser.click","u":0.25,"v":0.1235}"#)
        #expect(BrowserInput.wheel(u: 0.5, v: 0.5, dx: 0, dy: 0.85).json() == #"{"dx":0,"dy":0.85,"type":"browser.wheel","u":0.5,"v":0.5}"#)
        #expect(BrowserInput.type("a\"b").json() == #"{"text":"a\"b","type":"browser.type"}"#)
        #expect(BrowserInput.key(.return).json() == #"{"key":"return","type":"browser.key"}"#)
        #expect(BrowserInput.history(.reload).json() == #"{"action":"reload","type":"browser.history"}"#)
        #expect(ClientMessage.browserInput(.key(.backspace)).json() == BrowserInput.key(.backspace).json())
        #expect(ClientMessage.browserLocation(url: "https://a.b/", title: "T", seq: 3).json()
            == #"{"seq":3,"title":"T","type":"browser.location","url":"https:\/\/a.b\/"}"#)
    }

    @Test func headsetParsesRelayedInput() {
        func parse(_ s: String) -> BrowserInput? {
            if case .browserInput(let i)? = ServerMessage.parse(Data(s.utf8)) { return i }
            return nil
        }
        for i: BrowserInput in [.click(u: 0.1, v: 0.9), .wheel(u: 0.5, v: 0.5, dx: -0.2, dy: 1), .type("héllo 字"), .key(.left), .history(.back)] {
            #expect(parse(i.json()) == i)
        }
        #expect(parse(#"{"type":"browser.click","u":1.5,"v":0}"#) == nil)
        #expect(parse(#"{"type":"browser.wheel","u":0,"v":0,"dx":0,"dy":40}"#) == .wheel(u: 0, v: 0, dx: 0, dy: 5))
        #expect(parse(#"{"type":"browser.key","key":"tab"}"#) == nil)
        #expect(parse(#"{"type":"browser.type","text":""}"#) == nil)
        // Not input: a state or another browser message stays what it was.
        if case .other("browser.navigate")? = ServerMessage.parse(Data(#"{"type":"browser.navigate","url":"x"}"#.utf8)) {} else { Issue.record("navigate") }
        #expect(BrowserKey.return.action == .enter)
        #expect(BrowserKey.backspace.action == .deleteBackward)
    }

    @Test func framesRoundTripInTheServersFormat() throws {
        let jpeg = Data([0xFF, 0xD8, 1, 2, 0xFF, 0xD9])
        let f = BrowserFrame.encode(.init(seq: 3, w: 1280, h: 720), jpeg: jpeg)
        let json = #"{"h":720,"seq":3,"w":1280}"#
        #expect(Array(f.prefix(8)) == [0x52, 0x42, 0x46, 0x31, 0, 0, 0, UInt8(json.utf8.count)])
        #expect(String(decoding: f[8..<(8 + json.utf8.count)], as: UTF8.self) == json)
        let d = try #require(BrowserFrame.decode(f))
        #expect(d.header == .init(seq: 3, w: 1280, h: 720))
        #expect(d.jpeg == jpeg)
        // A slice that does not start at index 0 decodes too.
        let padded = Data([9]) + f
        #expect(BrowserFrame.decode(padded[1...])?.jpeg == jpeg)
        #expect(BrowserFrame.decode(Data("RBF2".utf8) + f.dropFirst(4)) == nil)
        #expect(BrowserFrame.decode(f.prefix(f.count - jpeg.count) + Data([0, 0])) == nil)
        #expect(BrowserFrame.decode(BrowserFrame.encode(.init(seq: 1, w: 0, h: 1), jpeg: jpeg)) == nil)
    }

    @Test func throttle() {
        var t = BrowserFrameThrottle()
        let a = Data([1]), b = Data([2])
        do { let r = t.shouldCapture(now: 0, active: false); #expect(!r) }
        do { let r = t.shouldCapture(now: 0, active: true); #expect(r) }
        do { let r = t.shouldCapture(now: 1, active: true); #expect(!r) } // one at a time
        do { let r = t.captured(a, now: 0.1); #expect(r) }
        do { let r = t.shouldCapture(now: 0.2, active: true); #expect(!r) } // interval
        do { let r = t.shouldCapture(now: 0.34, active: true); #expect(r) }
        do { let r = t.captured(a, now: 0.4); #expect(!r) } // same picture
        do { let r = t.shouldCapture(now: 0.7, active: true); #expect(r) }
        do { let r = t.captured(b, now: 0.7); #expect(r) }
        do { let r = t.shouldCapture(now: 1.1, active: true); #expect(r) }
        do { let r = t.captured(nil, now: 1.1); #expect(!r) } // failed
        do { let r = t.shouldCapture(now: 2.8, active: true); #expect(r) }
        do { let r = t.captured(b, now: 2.8); #expect(r) } // same, but keep-alive passed
        t.forgetLastSent()
        do { let r = t.shouldCapture(now: 3.2, active: true); #expect(r) }
        do { let r = t.captured(b, now: 3.2); #expect(r) }
    }

    @Test func pictureGeometry() {
        let box = CGRect(x: 0, y: 0, width: 400, height: 400)
        let r = BrowserMirror.fit(CGSize(width: 1000, height: 500), in: box)
        #expect(r == CGRect(x: 0, y: 100, width: 400, height: 200))
        #expect(BrowserMirror.fit(.zero, in: box) == .zero)
        let flipped = BrowserMirror.pagePoint(CGPoint(x: 100, y: 150), picture: r, flipped: true)
        #expect(flipped?.u == 0.25 && flipped?.v == 0.25)
        let unflipped = BrowserMirror.pagePoint(CGPoint(x: 100, y: 150), picture: r, flipped: false)
        #expect(unflipped?.v == 0.75)
        #expect(BrowserMirror.pagePoint(CGPoint(x: 100, y: 50), picture: r, flipped: true) == nil)
        let corner = BrowserMirror.pagePoint(CGPoint(x: 400, y: 300), picture: r, flipped: true)
        #expect(corner?.u == 1 && corner?.v == 1)
    }

    @Test func wheel() {
        let p = BrowserMirror.wheel(deltaX: 0, deltaY: -50, precise: true, pictureSize: CGSize(width: 400, height: 200))
        #expect(p.dx == 0 && p.dy == 0.25) // fingers up: the page goes down
        let w = BrowserMirror.wheel(deltaX: 0, deltaY: 2, precise: false, pictureSize: .zero)
        #expect(w.dy == -2 * BrowserMirror.wheelLineFraction)
        var acc = WheelAccumulator()
        do { let r = acc.add(dx: 0, dy: 0.1, u: 0.5, v: 0.5, now: 0) == .wheel(u: 0.5, v: 0.5, dx: 0, dy: 0.1); #expect(r) }
        do { let r = acc.add(dx: 0, dy: 0.1, u: 0.5, v: 0.6, now: 0.01); #expect(r == nil) }
        do { let r = acc.add(dx: 0, dy: 0.2, u: 0.5, v: 0.6, now: 0.02); #expect(r == nil) }
        do { let r = acc.flush(now: 0.03); #expect(r == nil) }
        let m = acc.flush(now: 0.06)
        if case .wheel(let u, let v, let dx, let dy)? = m {
            #expect(u == 0.5 && v == 0.6 && dx == 0 && abs(dy - 0.3) < 1e-9)
        } else { Issue.record("no wheel") }
        do { let r = acc.flush(now: 1); #expect(r == nil) }
    }

    @Test func statusLines() {
        #expect(BrowserMirror.status(headsetConnected: false, frameAge: 0.1, page: nil).hasPrefix("No picture: headset not connected"))
        #expect(BrowserMirror.status(headsetConnected: true, frameAge: nil, page: nil).hasPrefix("No picture yet"))
        #expect(BrowserMirror.status(headsetConnected: true, frameAge: 0.34, page: CGSize(width: 1360, height: 790))
            == "Live from headset · updated 0.3 s ago · page 1360 × 790")
        #expect(BrowserMirror.status(headsetConnected: true, frameAge: 12.5, page: nil) == "No new picture for 12 s: is the room still open in the headset?")
        #expect(BrowserMirror.typingLine(focused: true).hasPrefix("Typing goes to the page"))
    }

    @Test func scripts() {
        let c = BrowserInputScript.click(u: 0.5, v: 0.25)
        #expect(c.hasSuffix(#"("click",0.5,0.25,0.0,0.0,true);"#))
        #expect(BrowserInputScript.wheel(u: 0.5, v: 0.5, dx: 0, dy: .nan).hasSuffix(#"("wheel",0.5,0.5,0.0,0,true);"#))
        #expect(BrowserInputScript.inFrame("click", x: 10, y: 20, dx: 0, dy: 0).hasSuffix(#"("click",10.0,20.0,0.0,0.0,false);"#))
        #expect(BrowserInputScript.outcome(#"{"ok":"a"}"#) == .done("a"))
        #expect(BrowserInputScript.outcome(#"{"none":true}"#) == .nothing)
        #expect(BrowserInputScript.outcome(#"{"frame":"https://x.y/f","x":3,"y":4,"dx":0,"dy":10}"#)
            == .crossOrigin(src: "https://x.y/f", x: 3, y: 4, dx: 0, dy: 10))
        #expect(BrowserInputScript.outcome(nil) == nil)
        #expect(BrowserInputScript.outcome("nope") == nil)
        let frames = ["https://ads.example/a?x=1", "https://login.example/frame?id=2", "https://login.example/frame?id=3"]
        #expect(BrowserInputScript.frame(matching: "https://LOGIN.example/frame?id=2#top", in: frames) == 1)
        #expect(BrowserInputScript.frame(matching: "https://login.example/frame?id=9", in: frames) == 2)
        #expect(BrowserInputScript.frame(matching: "https://other.example/", in: frames) == nil)
        #expect(BrowserInputScript.frame(matching: "", in: frames) == nil)
    }

    @Test func consolesInState() throws {
        let s = try JSONDecoder().decode(RoomState.self, from: Data(#"{"room":{"width":4,"height":2.5,"depth":5},"cursor":{"x":1,"y":1,"z":1},"consoles":2}"#.utf8))
        #expect(s.consoles == 2)
        let old = try JSONDecoder().decode(RoomState.self, from: Data(#"{"room":{"width":4,"height":2.5,"depth":5},"cursor":{"x":1,"y":1,"z":1}}"#.utf8))
        #expect(old.consoles == nil)
    }
}
