// Splits a multipart MJPEG byte stream into JPEG frames. The Mac console reads
// the headset view this way: UxPlay's GStreamer pipeline ends in
// `jpegenc ! multipartmux boundary=frame ! tcpserversink`, which writes
//
//   --frame\r\nContent-Type: image/jpeg\r\nContent-Length: N\r\n\r\n<N bytes>\r\n--frame…
//
// Feed it whatever chunks the socket delivers; it returns every complete frame.
// It is tolerant: without Content-Length it takes the JPEG from SOI (FF D8) to
// EOI (FF D9); a bare stream of concatenated JPEGs works too; bytes it cannot
// place (joining mid-frame) are skipped until the next boundary or SOI.

import Foundation

public struct MJPEGStreamParser: Sendable {
    /// Bytes skipped while resynchronising (diagnostics).
    public private(set) var droppedBytes = 0
    /// Bytes waiting for the rest of a frame.
    public var bufferedBytes: Int { buf.count }

    private var buf: [UInt8] = []
    private let maxBuffer: Int

    /// `maxBuffer` caps memory: a frame (or header) bigger than this is dropped.
    public init(maxBuffer: Int = 8 << 20) {
        self.maxBuffer = maxBuffer
    }

    private static let cr: UInt8 = 0x0D
    private static let lf: UInt8 = 0x0A
    private static let dash: UInt8 = 0x2D
    private static let headerEnd: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]
    private static let soi: [UInt8] = [0xFF, 0xD8]
    private static let eoi: [UInt8] = [0xFF, 0xD9]
    private static let lineBoundary: [UInt8] = [0x0A, 0x2D, 0x2D] // "\n--"
    /// A part header longer than this is not a header: resynchronise.
    private static let maxHeader = 16 * 1024

    /// Appends a chunk and returns the JPEG frames it completed, oldest first.
    public mutating func append(_ chunk: Data) -> [Data] {
        buf.append(contentsOf: chunk)
        var frames: [Data] = []
        var pos = 0
        parse: while pos < buf.count {
            // Line breaks between parts.
            while pos < buf.count, buf[pos] == Self.cr || buf[pos] == Self.lf { pos += 1 }
            guard pos < buf.count else { break }

            if starts(with: [Self.dash, Self.dash], at: pos) || (buf.count - pos == 1 && buf[pos] == Self.dash) {
                // A part: boundary line and headers, then the body. A "--" inside
                // image data (joined mid-frame) is not a boundary: its line is not text.
                switch boundaryLineLooksValid(at: pos) {
                case .no: pos = skip(from: pos + 1); continue parse
                case .needMore: break parse
                case .yes: break
                }
                guard let he = find(Self.headerEnd, from: pos) else {
                    if buf.count - pos > Self.maxHeader { pos = skip(from: pos + 1); continue parse }
                    break parse // wait for the rest of the header
                }
                let header = String(decoding: buf[pos..<he], as: UTF8.self)
                let body = he + Self.headerEnd.count
                if let n = Self.contentLength(header), n >= 0, n <= maxBuffer {
                    guard buf.count - body >= n else { break parse }
                    frames.append(Data(buf[body..<(body + n)]))
                    pos = body + n
                } else {
                    // No usable length: the JPEG runs from SOI to EOI.
                    guard let s = find(Self.soi, from: body) else {
                        if buf.count - body > maxBuffer { pos = skip(from: body); continue parse }
                        break parse
                    }
                    guard let e = find(Self.eoi, from: s + 2) else { break parse }
                    frames.append(Data(buf[s..<(e + 2)]))
                    pos = e + 2
                }
            } else if starts(with: Self.soi, at: pos) {
                // A bare JPEG with no multipart header.
                guard let e = find(Self.eoi, from: pos + 2) else { break parse }
                frames.append(Data(buf[pos..<(e + 2)]))
                pos = e + 2
            } else {
                let next = skip(from: pos)
                if next == pos { break parse } // only a possible start left: wait
                pos = next
            }
        }
        buf.removeFirst(min(pos, buf.count))
        if buf.count > maxBuffer + Self.maxHeader {
            droppedBytes += buf.count
            buf.removeAll()
        }
        return frames
    }

    /// Skips unplaceable bytes up to the next "\n--" boundary or SOI. When there
    /// is neither, keeps the last two bytes (they may start one) and drops the rest.
    private mutating func skip(from pos: Int) -> Int {
        let nextBoundary = find(Self.lineBoundary, from: pos).map { $0 + 1 }
        let nextSOI = find(Self.soi, from: pos)
        let next = [nextBoundary, nextSOI].compactMap { $0 }.min() ?? max(pos, buf.count - 2)
        droppedBytes += next - pos
        return next
    }

    private enum Check { case yes, no, needMore }

    /// The boundary line must be printable ASCII ending in CRLF within 256 bytes.
    private func boundaryLineLooksValid(at pos: Int) -> Check {
        var i = pos
        while i < buf.count, i - pos < 256 {
            let b = buf[i]
            if b == Self.cr { return i + 1 < buf.count ? (buf[i + 1] == Self.lf ? .yes : .no) : .needMore }
            if b < 0x20 || b > 0x7E { return .no }
            i += 1
        }
        return i - pos >= 256 ? .no : .needMore
    }

    static func contentLength(_ header: String) -> Int? {
        for line in header.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" else { continue }
            return Int(parts[1].trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private func starts(with p: [UInt8], at i: Int) -> Bool {
        guard i + p.count <= buf.count else { return false }
        for k in 0..<p.count where buf[i + k] != p[k] { return false }
        return true
    }

    private func find(_ p: [UInt8], from start: Int) -> Int? {
        guard !p.isEmpty, start >= 0, buf.count >= p.count else { return nil }
        var i = start
        let last = buf.count - p.count
        while i <= last {
            if buf[i] == p[0], starts(with: p, at: i) { return i }
            i += 1
        }
        return nil
    }
}
