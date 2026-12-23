import CryptoKit
import Foundation
import ImageIO
import UIKit
import os

/// The pictures of the server (thumbnails and previews, both developed by MatPhoto): in memory, on the disk below Caches (a folder per connection) and else
/// from the network, decoded to the size they are shown at. The key carries the picture version, so a new development is a new picture.
///
/// A picture is loaded for those who wait for it: when the last of them is gone – a tile scrolled away – its loading ends. A drag through the years asked for
/// thousands, and those on the screen waited behind them until they timed out.
actor ImagePipeline {
    static let shared = ImagePipeline()

    /// Thumbnails and previews are kept apart: a few previews of 15 MB each would push out the thumbnails of the grid one comes back to.
    nonisolated(unsafe) private let thumbs = ImagePipeline.memory(megabytes: 96)
    nonisolated(unsafe) private let previews = ImagePipeline.memory(megabytes: 96)

    private let folder: URL
    private let session: URLSession
    /// How much the pictures on the disk may take.
    private let limit: Int64
    private var loads: [String: Load] = [:]

    /// A picture on its way and how many wait for it.
    private struct Load {
        let id = UUID()
        let task: Task<UIImage?, Never>
        var waiting = 0
    }

    init(folder: URL? = nil, session: URLSession? = nil, limit: Int64 = 1 << 30) {
        self.folder = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Pictures")
        self.limit = limit
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.httpMaximumConnectionsPerHost = 8
            configuration.urlCache = nil
            self.session = URLSession(configuration: configuration)
        }

        // (NSCache may let go of something by itself, but nothing says when: iOS warns once, and then ends the app)
        warning = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            self?.forgetMemory()
        }
    }

    nonisolated(unsafe) private var warning: NSObjectProtocol?

    deinit {
        if let warning {
            NotificationCenter.default.removeObserver(warning)
        }
    }

    /// The app is left: the large pictures go, some 15 MB each. Of the apps nobody looks at iOS ends those first that take the most. (The disk has them still.)
    nonisolated func forgetPreviews() {
        previews.removeAllObjects()
    }

    /// iOS runs out of memory: nothing is kept that can be read again.
    nonisolated func forgetMemory() {
        thumbs.removeAllObjects()
        previews.removeAllObjects()
    }

    private static func memory(megabytes: Int) -> NSCache<NSString, UIImage> {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = megabytes << 20
        return cache
    }

    /// The connection whose pictures are shown: two MatPhotos may both have a library "1" with a photo "47".
    static var namespace: String {
        get { shown.withLock { $0 } }
        set { shown.withLock { $0 = newValue } }
    }

    /// Read by every thread that loads a picture, while the page of another MatPhoto may write it.
    private static let shown = OSAllocatedUnfairLock(initialState: "")

    static func key(_ item: PhotoItem, _ kind: PictureKind) -> String {
        "\(namespace)/\(item.library)/\(item.media.id)/\(kind.rawValue)/\(item.media.pictureVersion ?? "")"
    }

    /// A picture already in memory (shown at once, no flicker).
    nonisolated func cached(_ key: String) -> UIImage? {
        thumbs.object(forKey: key as NSString) ?? previews.object(forKey: key as NSString)
    }

    /// The picture; nil when it cannot be loaded, or when the one who asked for it went away. `keep: false`: only in memory – the files of an import are
    /// looked at once.
    func image(_ request: URLRequest, key: String, maxPixel: CGFloat, keep: Bool = true) async -> UIImage? {
        if let image = cached(key) {
            return image
        }

        guard !Task.isCancelled else { return nil }
        var load = loads[key] ?? Load(task: loading(request, key: key, maxPixel: maxPixel, keep: keep))
        load.waiting += 1
        loads[key] = load
        let id = load.id
        let task = load.task
        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.leave(key, id) }
        }

        // (the first of those who waited keeps it. One forgotten meanwhile is not kept: its key may stand for another face now)
        guard loads[key]?.id == id else { return image }
        loads[key] = nil
        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            (maxPixel > 480 ? previews : thumbs).setObject(image, forKey: key as NSString, cost: cost)
        }

        return image
    }

    /// One of those who waited for a picture is gone.
    private func leave(_ key: String, _ id: UUID) {
        guard var load = loads[key], load.id == id else { return }
        load.waiting -= 1
        loads[key] = load.waiting > 0 ? load : nil
        if load.waiting <= 0 {
            load.task.cancel()
        }
    }

    private func loading(_ request: URLRequest, key: String, maxPixel: CGFloat, keep: Bool) -> Task<UIImage?, Never> {
        let file = file(of: key)
        let session = session
        return Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return nil }
            if keep, let data = try? Data(contentsOf: file), let image = Self.decode(data, maxPixel: maxPixel) {
                Self.touch(file)
                return image
            }

            guard !Task.isCancelled, let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse,
                  http.statusCode == 200, let image = Self.decode(data, maxPixel: maxPixel) else {
                return nil
            }

            // a picture the server could not develop now is shown, never kept
            if keep, !Self.isUndeveloped(http) {
                await self.write(data, to: file)
            }

            return image
        }
    }

    /// The bytes of a picture to keep somewhere else, as the widgets do (from the disk when it is there). None of one the server could not develop now: it would
    /// stay there as the developed one, and nobody would ask for that again.
    func data(_ request: URLRequest, key: String) async -> Data? {
        let file = file(of: key)
        if let data = try? Data(contentsOf: file) {
            Self.touch(file)
            return data
        }

        guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse, http.statusCode == 200,
              !Self.isUndeveloped(http) else {
            return nil
        }

        return data
    }

    /// MatPhoto could not develop the picture now and answers it as it is (its docs/APP-API.md): good enough to look at, not to keep.
    private static func isUndeveloped(_ response: HTTPURLResponse) -> Bool {
        response.value(forHTTPHeaderField: "X-MatPhoto-Picture") == "undeveloped"
    }

    // MARK: - on the disk

    /// `Pictures/<connection>/<sha of the key>.jpg`: the key begins with its connection. The faces lie in a folder of their own there (`forgetFaces`).
    nonisolated func file(of key: String) -> URL {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let connection = String(key.prefix { $0 != "/" })
        let folder = key.hasPrefix(Self.faces(of: connection)) ? faceFolder(of: connection) : folder(of: connection)
        return folder.appendingPathComponent(name + ".jpg")
    }

    /// What the keys of the faces of a connection begin with (`FaceImage.key`).
    private static func faces(of connection: String) -> String {
        connection + "/face/"
    }

    private nonisolated func faceFolder(of connection: String) -> URL {
        folder(of: connection).appendingPathComponent("faces")
    }

    private nonisolated func folder(of connection: String) -> URL {
        folder.appendingPathComponent(LibraryStore.folderName(of: connection))
    }

    /// What the pictures on the disk take, counted once and reckoned from then on; nil: not counted yet.
    private var size: Int64?
    private var lastCount = Date.distantPast

    private nonisolated func write(_ data: Data, to file: URL) async {
        if (try? data.write(to: file, options: .atomic)) == nil {
            // the first picture of this connection
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !Task.isCancelled, (try? data.write(to: file, options: .atomic)) != nil else { return }
        }

        await wrote(Int64(data.count))
    }

    /// At most once a minute: when the pictures take more than they may, those not looked at for the longest time go.
    private func wrote(_ bytes: Int64) {
        if let size {
            self.size = size + bytes
            guard size + bytes > limit else { return }
        }

        guard Date().timeIntervalSince(lastCount) > 60 else { return }
        lastCount = Date()
        let (folder, limit) = (folder, limit)
        Task.detached(priority: .utility) {
            let files = Self.files(in: folder)
            let surplus = Self.surplus(of: files, limit: limit)
            for file in surplus {
                try? FileManager.default.removeItem(at: file.url)
            }

            await self.take(size: files.reduce(0) { $0 + $1.bytes } - surplus.reduce(0) { $0 + $1.bytes })
        }
    }

    private func take(size: Int64) {
        self.size = size
    }

    /// A picture on the disk.
    struct KeptPicture: Equatable, Sendable {
        let url: URL
        let bytes: Int64
        /// When it was last looked at, to the day.
        let seen: Date
    }

    /// The pictures to delete so that the others take no more than `limit` (a tenth less, or the next one would be too much again): those not looked at for the
    /// longest time.
    static func surplus(of files: [KeptPicture], limit: Int64) -> [KeptPicture] {
        var total = files.reduce(0) { $0 + $1.bytes }
        guard total > limit else { return [] }
        var surplus: [KeptPicture] = []
        for file in files.sorted(by: { $0.seen < $1.seen }) where total > limit - limit / 10 {
            surplus.append(file)
            total -= file.bytes
        }

        return surplus
    }

    private static func files(in folder: URL) -> [KeptPicture] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))
        return (all?.compactMap { $0 as? URL } ?? []).compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return KeptPicture(url: url, bytes: Int64(values.fileSize ?? 0), seen: values.contentModificationDate ?? .distantPast)
        }
    }

    /// Notes that a picture was looked at – once a day is enough, or every look would write onto the disk.
    private static func touch(_ file: URL) {
        guard let seen = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              Date().timeIntervalSince(seen) > 86_400 else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    func clear() {
        thumbs.removeAllObjects()
        previews.removeAllObjects()
        try? FileManager.default.removeItem(at: folder)
        size = nil
    }

    /// The pictures of a connection that was removed: nothing of it stays, nor comes any more.
    func forget(_ connection: String) async {
        await forget(connection + "/", in: folder(of: connection))
    }

    /// The numbers of a MatPhoto stand for other faces now (it was set up anew, or restored from a backup). The key of a photo carries the version of its picture,
    /// that of a face only its number: the face of one person stood beside the name of another.
    func forgetFaces(_ connection: String) async {
        await forget(Self.faces(of: connection), in: faceFolder(of: connection))
        await FaceAge.shared.next()
    }

    private func forget(_ prefix: String, in folder: URL) async {
        let going = loads.filter { $0.key.hasPrefix(prefix) }
        for (key, load) in going {
            loads[key] = nil
            load.task.cancel()
        }

        for load in going.values {
            _ = await load.task.value
        }

        thumbs.removeAllObjects()
        previews.removeAllObjects()
        try? FileManager.default.removeItem(at: folder)
        size = nil
    }

    /// Removes the pictures of any other connection than these – also those of before December 2026, which lay side by side whatever connection they were of.
    func cleanUp(keeping connections: [String]) {
        let kept = Set(connections.map { LibraryStore.folderName(of: $0) })
        let folder = folder
        Task.detached(priority: .utility) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !kept.contains(name) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    /// How many bytes the pictures on the disk take.
    func diskSize() -> Int64 {
        Self.files(in: folder).reduce(0) { $0 + $1.bytes }
    }

    /// Decodes at most `maxPixel` on the long edge (a grid of 480 px thumbnails needs less), upright.
    nonisolated static func decode(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        return UIImage(cgImage: image)
    }
}

/// Counts how often faces were forgotten: those on the screen are asked for again then.
@MainActor
@Observable
final class FaceAge {
    static let shared = FaceAge()
    private(set) var count = 0

    func next() {
        count += 1
    }
}
