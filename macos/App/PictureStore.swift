// The frames' pictures on the console side: fetched from the server's /images/<id> once, decoded upright into
// small images for the grid and the 3D preview, the server's list of recent pictures, and (PictureUpload) putting
// a new picture into a frame with its progress as text.

import AppKit
import Foundation
import Observation
import RoomCore
import UniformTypeIdentifiers

@MainActor
@Observable
final class PictureStore {
    /// The WebSocket URL of the server (the pictures are on the same host and port).
    @ObservationIgnored var server: URL?
    /// Decoded, upright, long side ≤ 640 px.
    private(set) var images: [String: CGImage] = [:]
    /// Upright pixel size of each picture seen (from the list, an upload or the fetched bytes).
    private(set) var sizes: [String: PictureInfo] = [:]
    /// `GET /images`, newest first.
    private(set) var recent: [PictureInfo] = []
    /// What the last picture action is doing or did, e.g. "Picture: uploading 1.4 MB for Frame 1…"; nil before any.
    var status: String?
    var statusIsError = false

    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private var failed: Set<String> = []

    /// Fetch the pictures not loaded yet (called on each state with the frames' image ids).
    func want(_ ids: [String]) {
        for id in Set(ids) where images[id] == nil && !loading.contains(id) && !failed.contains(id) { fetch(id) }
    }

    private func fetch(_ id: String) {
        guard let server, let url = Decor.imageURL(server: server, id: id) else { return }
        loading.insert(id)
        Task {
            defer { loading.remove(id) }
            guard let (data, resp) = try? await URLSession.shared.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { failed.insert(id); return }
            let decoded = await Task.detached { () -> (CGImage?, Int, Int) in
                let s = PictureUpload.uprightSize(data)
                return (PictureUpload.thumbnail(data, maxPixel: 640), s?.width ?? 0, s?.height ?? 0)
            }.value
            guard let img = decoded.0 else { failed.insert(id); return }
            images[id] = img
            if decoded.1 > 0 { sizes[id] = PictureInfo(id: id, width: decoded.1, height: decoded.2) }
        }
    }

    /// The picture's upright size, when known.
    func size(_ id: String) -> (width: Int, height: Int)? { sizes[id].map { ($0.width, $0.height) } }

    /// Reload the list of stored pictures (and their thumbnails, for the Recent Pictures menu).
    func refreshRecent() {
        guard let server, let url = Decor.imagesURL(server: server) else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
            let list = PictureUpload.parseList(data)
            recent = list
            for p in list { sizes[p.id] = p }
            want(list.prefix(12).map(\.id))
        }
    }

    /// Note a picture just uploaded (its size is known before it is fetched back).
    func remember(_ p: PictureInfo) {
        sizes[p.id] = p
        failed.remove(p.id)
        recent.removeAll { $0.id == p.id }
        recent.insert(p, at: 0)
    }
}

// MARK: - Putting a picture into a frame

extension PictureStore {
    /// Make an upright JPEG of whatever `load` gives (≤ 2048 px, < 8 MB), POST it to /images, then show it in the
    /// frame (`send` gets the decor.image message). Progress and failure are written to `status`.
    func put(name: String, into frame: DecorState, send: @escaping (ClientMessage) -> Void, load: @escaping @Sendable () throws -> Data) {
        guard let server, let url = Decor.imagesURL(server: server) else { return }
        status = "Picture: preparing \(name) for \(frame.name)…"
        statusIsError = false
        Task {
            do {
                let p = try await Task.detached { try PictureUpload.prepare(try load()) }.value
                let shrunk = p.width != p.sourceWidth ? " (from \(p.sourceWidth) × \(p.sourceHeight))" : ""
                status = "Picture: uploading \(PictureUpload.bytesText(p.data.count)), \(p.width) × \(p.height)\(shrunk), for \(frame.name)…"
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
                let (data, resp) = try await URLSession.shared.upload(for: req, from: p.data)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 || code == 201, let info = PictureUpload.parseUpload(data) else {
                    let why = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    throw UploadError(text: "the server answered \(code)\(why.isEmpty ? "" : ": \(why)")")
                }
                remember(info)
                send(.decor(.image(id: frame.id, image: info.id)))
                status = "Picture: \(frame.name) now shows \(name) (\(info.sizeText))"
            } catch {
                status = "Picture failed for \(frame.name): \(error.localizedDescription)"
                statusIsError = true
            }
        }
    }

    /// Show an already stored picture.
    func show(_ p: PictureInfo, in frame: DecorState, send: (ClientMessage) -> Void) {
        send(.decor(.image(id: frame.id, image: p.id)))
        status = "Picture: \(frame.name) now shows the picture \(p.sizeText) from Recent Pictures"
        statusIsError = false
    }

    /// Choose a picture file for the frame (JPEG, PNG, HEIC, TIFF, …).
    func choose(for frame: DecorState, send: @escaping (ClientMessage) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a picture for \(frame.name)"
        panel.prompt = "Put in \(frame.name)"
        panel.begin { [weak self] r in
            guard r == .OK, let u = panel.url else { return }
            MainActor.assumeIsolated { self?.put(file: u, into: frame, send: send) }
        }
    }

    func put(file u: URL, into frame: DecorState, send: @escaping (ClientMessage) -> Void) {
        put(name: u.lastPathComponent, into: frame, send: send) { try Data(contentsOf: u) }
    }

    /// Paste (or drop) whatever picture the pasteboard holds into the frame; false when it holds none.
    @discardableResult
    func put(pasteboard pb: NSPasteboard, into frame: DecorState, send: @escaping (ClientMessage) -> Void) -> Bool {
        if let u = PasteboardPicture.fileURL(pb) { put(file: u, into: frame, send: send); return true }
        guard let d = PasteboardPicture.data(pb) else { return false }
        put(name: "the pasted picture", into: frame, send: send) { d }
        return true
    }
}

struct UploadError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

/// Pictures on a pasteboard (the clipboard, or a drag from Finder or another app).
enum PasteboardPicture {
    static let types: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("public.heic")]
    private static var fileOptions: [NSPasteboard.ReadingOptionKey: Any] { [
        .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ] }

    static func fileURL(_ pb: NSPasteboard) -> URL? {
        (pb.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL])?.first
    }

    static func data(_ pb: NSPasteboard) -> Data? {
        for t in types { if let d = pb.data(forType: t) { return d } }
        return nil
    }

    static func available(_ pb: NSPasteboard) -> Bool {
        pb.canReadObject(forClasses: [NSURL.self], options: fileOptions) || pb.availableType(from: types) != nil
    }
}
