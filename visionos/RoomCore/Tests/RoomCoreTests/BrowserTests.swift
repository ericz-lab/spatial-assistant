import Foundation
import Testing
@testable import RoomCore

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) < eps }

@Suite struct BrowserTests {
    // MARK: protocol

    @Test func decodesTheBrowserAndEncodesItsMessages() throws {
        let json = """
        {"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":1,"y":1,"z":1},
         "browser":{"pos":{"x":2.55,"y":1.45,"z":1.3},"yaw":5.68,"width":1,"height":0.65,"url":"https://www.google.com/","title":"Google","seq":3},
         "placements":[{"kind":"browser"}]}
        """
        let s = try JSONDecoder().decode(RoomState.self, from: Data(json.utf8))
        #expect(s.browser == BrowserState(pos: Vec3(2.55, 1.45, 1.3), yaw: 5.68, url: "https://www.google.com/", title: "Google", seq: 3))
        #expect(s.placements == [.browser])
        let bare = try JSONDecoder().decode(RoomState.self, from: Data(#"{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":1,"y":1,"z":1},"browser":{"pos":{"x":1,"y":1,"z":1},"url":"https://a.b/","width":-1}}"#.utf8))
        #expect(bare.browser?.width == Browser.defaultWidth && bare.browser?.title == "" && bare.browser?.seq == 0)
        let none = try JSONDecoder().decode(RoomState.self, from: Data(#"{"room":{"width":4,"height":2.5,"depth":4},"cursor":{"x":1,"y":1,"z":1},"browser":{"pos":1}}"#.utf8))
        #expect(none.browser == nil)

        #expect(ClientMessage.browserOpen().json() == #"{"type":"browser.open"}"#)
        #expect(ClientMessage.browserOpen(url: "https://a.b", at: Vec3(1, 2, 3)).json() == #"{"type":"browser.open","url":"https:\/\/a.b","x":1,"y":2,"z":3}"#)
        #expect(ClientMessage.browserNavigate(url: "https://a.b").json() == #"{"type":"browser.navigate","url":"https:\/\/a.b"}"#)
        #expect(ClientMessage.browserPlace(Vec3(1, 2, 3)).json() == #"{"type":"browser.place","x":1,"y":2,"z":3}"#)
        #expect(ClientMessage.browserClose.json() == #"{"type":"browser.close"}"#)
        #expect(Prompts.refusal(code: "no_browser", reason: "No browser", .zh) == "现在没有打开浏览器")
        #expect(Prompts.refusal(code: "bad_url", reason: "Only http and https addresses can be opened", .en) == "Only http and https addresses can be opened")
    }

    // MARK: geometry

    @Test func frameMatchesTheServer() {
        #expect(near(Browser.normal(yaw: 0).z, -1) && near(Browser.normal(yaw: .pi / 2).x, 1))
        #expect(near(Browser.right(yaw: 0).x, 1) && near(Browser.right(yaw: .pi / 2).z, 1))
        let b = BrowserState(pos: Vec3(2, 1, 2))
        #expect(b.corners[0] == Vec3(1.5, 0.675, 2))
        #expect(near(b.corners[2].x, 2.5) && near(b.corners[2].y, 1.325))
    }

    @Test func fingertipNearThePanel() {
        let b = BrowserState(pos: Vec3(2, 1.2, 2), yaw: 0)
        #expect(b.isNear(Vec3(2.3, 1.3, 1.95)))       // just in front of the page
        #expect(b.isNear(Vec3(2.55, 1.2, 2.05)))      // a little past the right edge, behind
        #expect(!b.isNear(Vec3(2, 1.2, 1.7)))         // 0.3 m in front
        #expect(!b.isNear(Vec3(2.7, 1.2, 2)))         // well past the edge
        let side = BrowserState(pos: Vec3(2, 1.2, 2), yaw: .pi / 2) // faces +x, spans z 1.5...2.5
        #expect(side.isNear(Vec3(2.05, 1.2, 2.4)))
        #expect(!side.isNear(Vec3(2.4, 1.2, 2)))
    }

    @Test func statusLine() {
        var s = RoomState()
        s.browser = BrowserState(pos: Vec3(2.55, 1.45, 1.4), yaw: 0, url: "https://www.google.com/", title: "Google", seq: 1)
        // No headset: the room direction.
        #expect(s.browser!.statusLine(s) == "Browser: Google — https://www.google.com/ · panel 1.00 × 0.65 m at Layer 12, facing front")
        // Head in front of the page (low z): facing you; behind it: away.
        s.headset = HeadsetState(connected: true, head: HeadPose(pos: Vec3(2, 1.6, 0.5), forward: Vec3(0, 0, 1)))
        #expect(s.browser!.statusLine(s).hasSuffix("Layer 12, facing you"))
        s.headset?.head?.pos = Vec3(2, 1.6, 3.5)
        #expect(s.browser!.statusLine(s).hasSuffix("facing front (away from you)"))
        s.browser!.title = ""
        s.browser!.url = "https://example.com/" + String(repeating: "a", count: 80)
        let line = s.browser!.statusLine(s)
        #expect(line.hasPrefix("Browser: (loading) — https://example.com/aaa"))
        #expect(line.contains("a… · panel"))
    }

    // MARK: URL or search

    @Test func addressOrSearch() {
        let r = Browser.resolveAddress
        #expect(r("") == nil && r("   ") == nil)
        #expect(r("https://www.apple.com/mac") == "https://www.apple.com/mac")
        #expect(r("HTTP://Example.com") == "HTTP://Example.com")
        #expect(r("apple.com") == "https://apple.com")
        #expect(r("www.apple.com/mac?x=1") == "https://www.apple.com/mac?x=1")
        #expect(r("bbc.co.uk") == "https://bbc.co.uk")
        #expect(r("github.io") == "https://github.io")
        #expect(r("example.dev:8443/a") == "https://example.dev:8443/a")
        #expect(r("localhost:3000") == "http://localhost:3000")
        #expect(r("localhost:3000/api") == "http://localhost:3000/api")
        #expect(r("192.168.1.20:4517/health") == "http://192.168.1.20:4517/health")
        #expect(r("mymac.local:8080") == "http://mymac.local:8080")
        let search = "https://www.google.com/search?q="
        #expect(r("weather tomorrow") == search + "weather+tomorrow")
        #expect(r("北京天气") == search + "%E5%8C%97%E4%BA%AC%E5%A4%A9%E6%B0%94")
        #expect(r("what is node.js") == search + "what+is+node.js")
        #expect(r("node.js") == search + "node.js")
        #expect(r("3.14") == search + "3.14")
        #expect(r("c++ & rust?") == search + "c%2B%2B+%26+rust%3F")
        #expect(r("google") == search + "google")
        #expect(r("ftp://x.org") == search + "ftp%3A%2F%2Fx.org")
        #expect(r("https://") == search + "https%3A%2F%2F")
        #expect(r("localhost:abc") == search + "localhost%3Aabc")
        #expect(r("999.1.1.1") == search + "999.1.1.1")
    }

    @Test func allowedAndNormalised() {
        #expect(Browser.isAllowed("https://a.b/c") && Browser.isAllowed("http://localhost:3000"))
        #expect(!Browser.isAllowed("file:///etc/hosts") && !Browser.isAllowed("about:blank") && !Browser.isAllowed("javascript:x"))
        #expect(!Browser.isAllowed("https://a.b/" + String(repeating: "x", count: 2100)))
        #expect(Browser.same("https://www.google.com", "https://www.google.com/"))
        #expect(Browser.same("HTTPS://WWW.Google.com:443/a/#top", "https://www.google.com/a"))
        #expect(Browser.same("https://a.b/?", "https://a.b"))
        #expect(!Browser.same("https://a.b/?q=1", "https://a.b/?q=2"))
        #expect(!Browser.same("https://a.b/x", "https://a.b/y"))
        #expect(!Browser.same("http://a.b/", "https://a.b/"))
    }
}
