import Foundation
import Testing
@testable import RoomCore

/// `mjpeg-two-frames.bin` is the first 2712 bytes read from
/// `videotestsrc ! video/x-raw,width=160,height=90 ! jpegenc quality=50 ! multipartmux boundary=frame ! tcpserversink`
/// (GStreamer 1.28): two complete parts, each "--frame\r\nContent-Type: image/jpeg\r\nContent-Length: N\r\n\r\n<N>\r\n".
@Suite struct MJPEGStreamParserTests {
    private func fixture() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "mjpeg-two-frames", withExtension: "bin", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private func isJPEG(_ d: Data) -> Bool {
        d.count > 4 && d.prefix(2) == Data([0xFF, 0xD8]) && d.suffix(2) == Data([0xFF, 0xD9])
    }

    /// A small fake JPEG: SOI, some bytes (including "--" and CRLF), EOI.
    private func fakeJPEG(_ fill: UInt8, _ n: Int) -> Data {
        var d = Data([0xFF, 0xD8])
        d.append(Data(repeating: fill, count: n))
        d.append(contentsOf: Array("--x\r\n".utf8))
        d.append(contentsOf: [0xFF, 0xD9])
        return d
    }

    private func part(_ jpeg: Data, length: Bool = true) -> Data {
        var h = "--frame\r\nContent-Type: image/jpeg\r\n"
        if length { h += "Content-Length: \(jpeg.count)\r\n" }
        h += "\r\n"
        var d = Data(h.utf8)
        d.append(jpeg)
        d.append(contentsOf: Array("\r\n".utf8))
        return d
    }

    @Test func realBytesInOneChunkGiveTwoFrames() throws {
        let data = try fixture()
        var p = MJPEGStreamParser()
        let frames = p.append(data)
        #expect(frames.count == 2)
        #expect(frames.allSatisfy(isJPEG))
        #expect(p.droppedBytes == 0)
        #expect(p.bufferedBytes == 0)
    }

    @Test func realBytesSplitAcrossManyChunks() throws {
        let data = try fixture()
        for size in [1, 7, 64, 1000] {
            var p = MJPEGStreamParser()
            var frames: [Data] = []
            var i = 0
            while i < data.count {
                frames += p.append(data.subdata(in: i..<min(i + size, data.count)))
                i += size
            }
            #expect(frames.count == 2, "chunk size \(size)")
            #expect(frames.allSatisfy(isJPEG))
            #expect(p.droppedBytes == 0)
        }
    }

    @Test func frameCompletesOnlyWhenAllBytesArrive() {
        let j = fakeJPEG(0x11, 100)
        let all = part(j)
        var p = MJPEGStreamParser()
        #expect(p.append(all.prefix(30)).isEmpty)          // inside the header
        #expect(p.append(all.subdata(in: 30..<(all.count - 5))).isEmpty) // inside the body
        let frames = p.append(all.suffix(5))
        #expect(frames == [j])
    }

    @Test func twoFramesInOneChunk() {
        let a = fakeJPEG(0x22, 50), b = fakeJPEG(0x33, 80)
        var p = MJPEGStreamParser()
        #expect(p.append(part(a) + part(b)) == [a, b])
    }

    @Test func contentLengthWinsOverAnEarlyEOIMarker() {
        // FF D9 inside the data (an embedded thumbnail) must not cut the frame short.
        var j = Data([0xFF, 0xD8, 1, 2, 0xFF, 0xD9, 3, 4])
        j.append(contentsOf: [0xFF, 0xD9])
        var p = MJPEGStreamParser()
        #expect(p.append(part(j) + part(fakeJPEG(0x01, 5))).first == j)
    }

    @Test func missingContentLengthUsesSOIAndEOI() {
        let a = fakeJPEG(0x44, 40), b = fakeJPEG(0x55, 60)
        var p = MJPEGStreamParser()
        let both = part(a, length: false) + part(b, length: false)
        var frames = p.append(both.prefix(both.count / 2))
        frames += p.append(both.suffix(from: both.count / 2))
        #expect(frames == [a, b])
    }

    @Test func joiningMidFrameSkipsToTheNextBoundary() throws {
        let data = try fixture()
        var p = MJPEGStreamParser()
        // Start in the middle of the first JPEG, as a late tcpserversink client could.
        let frames = p.append(data.suffix(from: 500))
        #expect(frames.count == 1)
        #expect(frames.allSatisfy(isJPEG))
        #expect(p.droppedBytes > 0)
    }

    @Test func bareConcatenatedJPEGs() {
        let a = fakeJPEG(0x66, 10), b = fakeJPEG(0x77, 20)
        var p = MJPEGStreamParser()
        #expect(p.append(a + b) == [a, b])
    }

    @Test func contentLengthHeaderIsCaseInsensitive() {
        #expect(MJPEGStreamParser.contentLength("--frame\r\ncontent-length:  42\r\n") == 42)
        #expect(MJPEGStreamParser.contentLength("--frame\r\nContent-Type: image/jpeg") == nil)
    }
}
