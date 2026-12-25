// Getting a picture ready for a frame (docs/protocol.md "图片"): whatever was chosen (JPEG, PNG, HEIC, TIFF,
// with any EXIF orientation, alpha or colour space) becomes an upright sRGB JPEG whose long side is at most
// 2048 px and which is under the server's 8 MB limit. Also the /images responses and thumbnails for drawing.
// ImageIO only, so it runs (and is tested) on the Mac and on visionOS.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One stored picture (`POST /images` answer, `GET /images` entry): its id and upright size in pixels.
public struct PictureInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var width: Int
    public var height: Int
    public init(id: String, width: Int, height: Int) { self.id = id; self.width = width; self.height = height }

    /// "1600 × 1200".
    public var sizeText: String { "\(width) × \(height)" }
}

public enum PictureUpload {
    /// The server's limit (server/images.ts).
    public static let maxBytes = 8 * 1024 * 1024
    /// Long side of what the console uploads.
    public static let maxLongSide = 2048

    public struct Prepared: Sendable {
        public var data: Data
        public var width: Int
        public var height: Int
        /// The original's upright size.
        public var sourceWidth: Int
        public var sourceHeight: Int
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case unreadable
        case encodeFailed
        case tooLarge

        public var errorDescription: String? {
            switch self {
            case .unreadable: "Not a picture this Mac can read"
            case .encodeFailed: "Could not make a JPEG of it"
            case .tooLarge: "Still over 8 MB after shrinking it"
            }
        }
    }

    /// A w × h size scaled down (never up) so the long side is at most `maxLong`.
    public static func fit(width w: Int, height h: Int, maxLong: Int = maxLongSide) -> (width: Int, height: Int) {
        let long = max(w, h)
        guard long > maxLong, long > 0 else { return (w, h) }
        let s = Double(maxLong) / Double(long)
        return (max(1, Int((Double(w) * s).rounded())), max(1, Int((Double(h) * s).rounded())))
    }

    /// The upright size of the first image in the data (EXIF orientations 5–8 swap width and height), or nil.
    public static func uprightSize(_ data: Data) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let o = (p[kCGImagePropertyOrientation] as? Int) ?? 1
        return (5...8).contains(o) ? (h, w) : (w, h)
    }

    /// The picture upright (EXIF orientation applied), its long side at most `maxPixel`, or nil.
    public static func uprightImage(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// A small upright picture for drawing in the console (frames, the Recent Pictures menu).
    public static func thumbnail(_ data: Data, maxPixel: Int = 512) -> CGImage? { uprightImage(data, maxPixel: maxPixel) }

    /// Flatten onto white in 8-bit sRGB (no alpha, any source colour space), at w × h.
    static func flatten(_ img: CGImage, width w: Int, height h: Int) -> CGImage? {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    static func jpeg(_ img: CGImage, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }

    /// The upload: an upright JPEG, long side ≤ `maxLongSide`, under `maxBytes` (lower quality first, then smaller).
    public static func prepare(_ data: Data, maxLongSide: Int = maxLongSide, maxBytes: Int = maxBytes) throws -> Prepared {
        guard let src = uprightSize(data), let up = uprightImage(data, maxPixel: min(max(src.width, src.height), maxLongSide)) else { throw Failure.unreadable }
        var size = fit(width: up.width, height: up.height, maxLong: maxLongSide)
        for _ in 0..<6 {
            guard let flat = flatten(up, width: size.width, height: size.height) else { throw Failure.encodeFailed }
            for q in [0.88, 0.78, 0.65] {
                guard let jpg = jpeg(flat, quality: q) else { throw Failure.encodeFailed }
                if jpg.count <= maxBytes {
                    return Prepared(data: jpg, width: size.width, height: size.height, sourceWidth: src.width, sourceHeight: src.height)
                }
            }
            size = (max(1, size.width * 3 / 4), max(1, size.height * 3 / 4))
        }
        throw Failure.tooLarge
    }

    /// `{ "id", "width", "height" }` from `POST /images`, or nil.
    public static func parseUpload(_ data: Data) -> PictureInfo? {
        guard let p = try? JSONDecoder().decode(PictureInfo.self, from: data), Decor.isImageId(p.id) else { return nil }
        return p
    }

    /// The `GET /images` list (newest first), dropping malformed entries.
    public static func parseList(_ data: Data) -> [PictureInfo] {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { o in
            guard let id = o["id"] as? String, Decor.isImageId(id), let w = o["width"] as? Int, let h = o["height"] as? Int else { return nil }
            return PictureInfo(id: id, width: w, height: h)
        }
    }

    /// "2.4 MB" / "340 KB".
    public static func bytesText(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1f MB", Double(n) / 1_000_000) : "\(max(1, n / 1000)) KB"
    }
}
