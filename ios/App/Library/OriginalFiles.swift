import Foundation
import MatKit

/// Originals – what the camera made – loaded into the temporary folder to hand them on: to the share sheet (a video also as it was edited), or to another app
/// they are dragged into on the iPad. Each lies there under its own name, in a folder of its own. iOS empties the temporary folder only when it needs the room,
/// and a video takes gigabytes: so they go once they were handed on, and at a start of the app at the latest.
enum OriginalFiles {
    private static let prefix = "Original-"

    /// Loads the original of a photo. (An error says in MatPhoto's words what is wrong, where it has any.)
    static func load(_ item: PhotoItem, api: PhotoAPI, in root: URL = .temporaryDirectory) async throws -> URL {
        try await load(api.original(item.library, item.media.id), as: item.media.fileName, api: api, in: root)
    }

    /// Loads a video as it was edited in MatPhoto – without what was cut off or silenced there –, as soon as MatPhoto has made it (`waits` hears how far it is).
    static func loadEdited(_ item: PhotoItem, api: PhotoAPI, in root: URL = .temporaryDirectory, waits: @MainActor (VideoAnswer) -> Void) async throws -> URL {
        if case .failed(let words) = try await api.waitForVideo(item.library, item.media.id, .render, waits: waits) {
            throw NoEditedVideo(words: words)
        }

        var request = URLRequest(url: api.video(item.library, item.media.id, .render))
        api.client.authorize(&request)
        let name = (item.media.fileName as NSString).deletingPathExtension
        return try await load(request, as: String(localized: "\(name) (edited)") + ".mp4", api: api, in: root)
    }

    /// MatPhoto cannot make the edited video: why in its words, where it has any.
    struct NoEditedVideo: LocalizedError {
        let words: String?

        var errorDescription: String? { words ?? String(localized: "MatPhoto cannot make the edited video.") }
    }

    private static func load(_ request: URLRequest, as name: String, api: PhotoAPI, in root: URL) async throws -> URL {
        let (loaded, response) = try await api.client.session.download(for: request)
        // (moved away by then when all went well)
        defer { try? FileManager.default.removeItem(at: loaded) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw MatAPIError.from(status: status, data: (try? Data(contentsOf: loaded)) ?? Data())
        }

        try Task.checkCancellation()
        return try keep(loaded, as: name, in: root)
    }

    /// Takes a file just loaded over, under the name of its photo.
    static func keep(_ loaded: URL, as name: String, in root: URL = .temporaryDirectory) throws -> URL {
        let folder = root.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try FileManager.default.moveItem(at: loaded, to: file)
        return file
    }

    /// Removes one that was handed on – a while later: who got it may still be reading it (AirDrop goes on when its sheet is closed).
    @discardableResult
    static func remove(_ file: URL, after pause: Duration = .seconds(600)) -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: pause)
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
    }

    /// Removes those an earlier run of the app left: all older than an hour. (Until December 2026 what was shared last stayed in "Share", and everything ever
    /// dragged in a "Drag-<id>" of its own.)
    static func cleanUp(in root: URL = .temporaryDirectory, now: Date = Date()) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders {
            let name = folder.lastPathComponent
            guard name.hasPrefix(prefix) || name == "Share" || name.hasPrefix("Drag-") else { continue }
            let made = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(made) > 3600 {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }
}
