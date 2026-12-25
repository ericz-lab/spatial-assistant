// The shared browser panel: its frame in the room (mirrors shared/browser.ts), the console's one-line
// text, the address field's URL-or-search rule and URL comparison. Pure; tested in BrowserTests. See
// docs/protocol.md, "浏览器面板"; the picture and input between the two apps are in BrowserMirror.swift.

import Foundation

public enum Browser {
    public static let defaultURL = "https://www.google.com/"
    public static let defaultWidth = 1.0
    public static let defaultHeight = 0.65
    public static let maxURLLength = 2048
    /// A fingertip this close to the panel (metres, in front of or behind it, or past its edges) is
    /// touching the page, so it does not push the cursor.
    public static let touchMargin = 0.12

    /// The way the page faces: (sin yaw, 0, −cos yaw). yaw 0 faces the front of the room (−z).
    public static func normal(yaw: Double) -> Vec3 { Vec3(sin(yaw), 0, -cos(yaw)) }
    /// The page's left-to-right direction as its reader sees it: (cos yaw, 0, sin yaw).
    public static func right(yaw: Double) -> Vec3 { Vec3(cos(yaw), 0, sin(yaw)) }

    /// An address the server accepts: http or https with a host, at most `maxURLLength` characters.
    public static func isAllowed(_ s: String) -> Bool {
        guard s.count <= maxURLLength, let c = URLComponents(string: s),
              let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, !host.isEmpty else { return false }
        return true
    }

    /// `s` with the differences that do not change the page taken out: scheme and host lower-cased, the
    /// default port, the fragment, trailing slashes of the path and an empty query dropped.
    public static func normalized(_ s: String) -> String {
        guard var c = URLComponents(string: s.trimmingCharacters(in: .whitespaces)) else { return s }
        c.scheme = c.scheme?.lowercased()
        if let h = c.percentEncodedHost { c.percentEncodedHost = h.lowercased() }
        if (c.scheme == "http" && c.port == 80) || (c.scheme == "https" && c.port == 443) { c.port = nil }
        c.fragment = nil
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        c.percentEncodedPath = path
        if c.percentEncodedQuery == "" { c.percentEncodedQuery = nil }
        return c.string ?? s
    }

    /// Whether two addresses show the same page (`normalized` equal).
    public static func same(_ a: String, _ b: String) -> Bool { normalized(a) == normalized(b) }

    // MARK: URL or search

    /// Two-letter endings that are much more often a file name than a country (`node.js`, `main.py`).
    static let fileLikeEndings: Set<String> = ["js", "ts", "py", "rb", "md", "sh", "cs", "go"]
    /// Longer endings taken as a web address; other words after a dot mean a search.
    static let knownEndings: Set<String> = [
        "com", "net", "org", "edu", "gov", "mil", "int", "info", "biz", "name", "pro", "app", "dev", "xyz", "top",
        "site", "online", "store", "tech", "blog", "cloud", "shop", "news", "live", "wiki", "art", "design", "club",
        "space", "website", "page", "link", "mobi", "asia", "local",
    ]

    /// What the address field opens for `input`: the address itself when it is http(s); `http://` + it for
    /// `localhost`, an IPv4 address or a `.local` name (optionally with a port and a path); `https://` + it for
    /// a bare domain like `apple.com` or `www.apple.com/mac` (ASCII labels, a two-letter or well-known ending);
    /// otherwise a Google search for it. nil for empty input.
    public static func resolveAddress(_ input: String) -> String? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return isAllowed(s) ? s : searchURL(s)
        }
        if s.contains(where: { $0.isWhitespace }) || s.contains("://") { return searchURL(s) }
        let hostPort = String(lower.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        var host = hostPort
        if let colon = hostPort.firstIndex(of: ":") {
            host = String(hostPort[..<colon])
            let port = hostPort[hostPort.index(after: colon)...]
            guard (1...5).contains(port.count), port.allSatisfy({ $0.isASCII && $0.isNumber }) else { return searchURL(s) }
        }
        if host == "localhost" || isIPv4(host) { return "http://" + s }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, labels.allSatisfy(isLabel), let tld = labels.last, tld.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return searchURL(s)
        }
        if tld == "local" { return "http://" + s }
        if (tld.count == 2 && !fileLikeEndings.contains(tld)) || knownEndings.contains(tld) { return "https://" + s }
        return searchURL(s)
    }

    /// `https://www.google.com/search?q=…` with the query percent-encoded as UTF-8 (spaces as `+`).
    public static func searchURL(_ query: String) -> String {
        var q = ""
        for b in query.utf8 {
            switch b {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"):
                q.append(Character(UnicodeScalar(b)))
            case UInt8(ascii: " "):
                q.append("+")
            default:
                q += String(format: "%%%02X", b)
            }
        }
        return "https://www.google.com/search?q=" + q
    }

    static func isLabel(_ l: String) -> Bool {
        guard !l.isEmpty, l.count <= 63, !l.hasPrefix("-"), !l.hasSuffix("-") else { return false }
        return l.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    static func isIPv4(_ h: String) -> Bool {
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { p in
            (1...3).contains(p.count) && p.allSatisfy { $0.isASCII && $0.isNumber } && (Int(p) ?? 999) <= 255
        }
    }

    /// `s` cut to `max` characters with "…" at the end when longer.
    static func shortened(_ s: String, max: Int) -> String {
        s.count <= max ? s : String(s.prefix(max - 1)) + "…"
    }
}

public extension BrowserState {
    var normal: Vec3 { Browser.normal(yaw: yaw) }
    var right: Vec3 { Browser.right(yaw: yaw) }

    /// Bottom-left, bottom-right, top-right, top-left as the reader sees them.
    var corners: [Vec3] {
        let r = right, hw = width / 2, hh = height / 2
        func at(_ s: Double, _ t: Double) -> Vec3 { Vec3(pos.x + s * hw * r.x, pos.y + t * hh, pos.z + s * hw * r.z) }
        return [at(-1, -1), at(1, -1), at(1, 1), at(-1, 1)]
    }

    /// Whether `p` is within `margin` of the panel (in front of or behind its plane, and no more than `margin`
    /// past its edges): a fingertip there is using the page.
    func isNear(_ p: Vec3, margin: Double = Browser.touchMargin) -> Bool {
        let d = Vec3(p.x - pos.x, p.y - pos.y, p.z - pos.z)
        let r = right, n = normal
        let u = d.x * r.x + d.z * r.z, w = d.x * n.x + d.z * n.z
        return abs(u) <= width / 2 + margin && abs(d.y) <= height / 2 + margin && abs(w) <= margin
    }

    /// "facing you" when the page faces within 45° of the head; otherwise (or without a head pose) the room
    /// direction it faces, e.g. "facing back left (away from you)" / "facing front".
    func facingText(head: HeadPose?) -> String {
        let n = normal
        let word = "facing \(RoomMath.facingLabel(n))"
        guard let head else { return word }
        let dx = head.pos.x - pos.x, dz = head.pos.z - pos.z
        let l = (dx * dx + dz * dz).squareRoot()
        guard l > 1e-6 else { return word }
        let cosA = (n.x * dx + n.z * dz) / l
        return cosA >= cos(Double.pi / 4) - 1e-9 ? "facing you" : "\(word) (away from you)"
    }

    /// The console's one line, e.g. `Browser: Google — https://www.google.com/ · panel 1.00 × 0.65 m at Layer 12,
    /// facing you`. The title is "(loading)" until the headset's web view reports it; the address is cut to 60 characters.
    func statusLine(_ s: RoomState) -> String {
        let title = self.title.isEmpty ? "(loading)" : Browser.shortened(self.title, max: 60)
        let layer = RoomMath.zToLayer(pos.z, s.room, s.layerCount)
        let size = String(format: "%.2f × %.2f m", width, height)
        return "Browser: \(title) — \(Browser.shortened(url, max: 60)) · panel \(size) at Layer \(layer), \(facingText(head: s.headset?.connected == true ? s.headset?.head : nil))"
    }
}
