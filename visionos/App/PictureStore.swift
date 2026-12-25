// Pictures for the frames (DecorRenderer): fetched from the server's picture store (`Decor.imageURL`), kept as
// textures in memory and as the original bytes in the app's caches folder, so a picture is downloaded once. Ids are
// content hashes, so a cached file is valid on any server. Decoding (EXIF orientation applied, so the picture is
// upright, downscaled to at most `maxPixels` on the long side) runs off the main thread. A failed fetch is retried
// with a growing delay (2, 4, 8 … 30 s) as long as some frame still shows that picture; textures no frame uses are
// dropped from memory, apart from the few most recent.

import CoreGraphics
import Foundation
import ImageIO
import RealityKit
import RoomCore

@MainActor
final class PictureStore {
    /// A picture's texture is ready.
    var onReady: (String) -> Void = { _ in }

    nonisolated static let maxPixels = 1280
    private static let keepUnused = 6

    private var textures: [String: TextureResource] = [:]
    private var materials: [String: RealityKit.Material] = [:]
    private var lastUsed: [String: TimeInterval] = [:]
    private var inFlight = Set<String>()
    private var retry: [String: (attempts: Int, at: TimeInterval)] = [:]
    private var wanted: [String: URL] = [:]

    /// The picture's material if it is in memory; otherwise nil, and it is fetched (from disk or the server).
    func material(_ id: String, server: URL?) -> RealityKit.Material? {
        lastUsed[id] = ProcessInfo.processInfo.systemUptime
        if let m = materials[id] { return m }
        guard let server, let url = Decor.imageURL(server: server, id: id) else { return nil }
        wanted[id] = url
        if !inFlight.contains(id), retry[id] == nil { fetch(id, url) }
        return nil
    }

    /// The pictures frames show right now: fetches for the others stop, unused textures beyond a few are dropped.
    func keep(_ ids: Set<String>) {
        for id in wanted.keys where !ids.contains(id) { wanted[id] = nil; retry[id] = nil }
        let unused = textures.keys.filter { !ids.contains($0) }.sorted { (lastUsed[$0] ?? 0) > (lastUsed[$1] ?? 0) }
        for id in unused.dropFirst(Self.keepUnused) { textures[id] = nil; materials[id] = nil; lastUsed[id] = nil }
    }

    /// Retries that are due.
    func tick(_ now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        for (id, r) in retry where r.at <= now {
            retry[id] = nil
            if let url = wanted[id], !inFlight.contains(id) { fetch(id, url, attempts: r.attempts) }
        }
    }

    private func fetch(_ id: String, _ url: URL, attempts: Int = 0) {
        inFlight.insert(id)
        Task { @MainActor in
            let img = await Task.detached(priority: .utility) { await Self.load(id, url) }.value
            self.inFlight.remove(id)
            guard let img, let tex = try? await TextureResource(image: img, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)) else {
                guard self.wanted[id] != nil else { return }
                let n = attempts + 1
                self.retry[id] = (n, ProcessInfo.processInfo.systemUptime + min(30, pow(2, Double(n))))
                print("PictureStore: could not load \(id) (attempt \(n)), retrying")
                return
            }
            self.textures[id] = tex
            self.materials[id] = DecorLibrary.pictureMaterial(tex)
            self.retry[id] = nil
            self.onReady(id)
        }
    }

    // MARK: off the main thread

    nonisolated static var cacheDir: URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("DecorPictures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The upright, downscaled picture: from the disk cache, else downloaded (and cached).
    nonisolated static func load(_ id: String, _ url: URL) async -> CGImage? {
        let file = cacheDir?.appendingPathComponent(id)
        if let file, let data = try? Data(contentsOf: file), let img = decode(data) { return img }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200, let img = decode(data) else { return nil }
        if let file { try? data.write(to: file, options: .atomic) }
        return img
    }

    /// JPEG / PNG bytes → an upright image at most `maxPixels` on the long side.
    nonisolated static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // apply the EXIF orientation
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}
