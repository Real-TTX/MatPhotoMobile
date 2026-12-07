import CryptoKit
import Foundation
import ImageIO
import UIKit

/// The pictures of the server (thumbnails and previews, both developed by MatPhoto): in memory, on the disk below Caches and else from the network, decoded
/// to the size they are shown at. The key carries the picture version, so a new development is a new picture.
actor ImagePipeline {
    static let shared = ImagePipeline()

    nonisolated(unsafe) private let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 192 << 20
        return cache
    }()

    private let folder: URL
    private let session: URLSession
    private var running: [String: Task<UIImage?, Never>] = [:]

    init() {
        folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Pictures")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    /// The connection whose pictures are shown: two MatPhotos may both have a library "1" with a photo "47".
    nonisolated(unsafe) static var namespace = ""

    static func key(_ item: PhotoItem, _ kind: PictureKind) -> String {
        "\(namespace)/\(item.library)/\(item.media.id)/\(kind.rawValue)/\(item.media.pictureVersion ?? "")"
    }

    /// A picture already in memory (shown at once, no flicker).
    nonisolated func cached(_ key: String) -> UIImage? {
        memory.object(forKey: key as NSString)
    }

    func image(_ request: URLRequest, key: String, maxPixel: CGFloat) async -> UIImage? {
        if let image = cached(key) {
            return image
        }

        if let task = running[key] {
            return await task.value
        }

        let file = folder.appendingPathComponent(Self.fileName(key))
        let session = session
        let task = Task<UIImage?, Never>.detached(priority: .userInitiated) {
            if let data = try? Data(contentsOf: file), let image = Self.decode(data, maxPixel: maxPixel) {
                return image
            }

            guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let image = Self.decode(data, maxPixel: maxPixel) else {
                return nil
            }

            // a picture the server could not develop now is shown, never kept (MatPhoto says so in a header)
            if http.value(forHTTPHeaderField: "X-MatPhoto-Picture") != "undeveloped" {
                try? data.write(to: file, options: .atomic)
            }

            return image
        }

        running[key] = task
        let image = await task.value
        running[key] = nil
        if let image {
            memory.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        }

        return image
    }

    /// The bytes of a picture for sharing or saving (from the disk when it is there).
    func data(_ request: URLRequest, key: String) async -> Data? {
        let file = folder.appendingPathComponent(Self.fileName(key))
        if let data = try? Data(contentsOf: file) {
            return data
        }

        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else {
            return nil
        }

        return data
    }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// How many bytes the pictures on the disk take.
    func diskSize() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    private static func fileName(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".jpg"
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
