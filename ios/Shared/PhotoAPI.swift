import Foundation
import MatKit
import UniformTypeIdentifiers

// The API for apps of MatPhoto (`/api/apps/v1`, ThixPhoto's docs/MATPHOTO-API.md) as far as this app uses it. Every field the app does not need is left out;
// what the server may leave empty is optional.

struct Library: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let photoCount: Int
    let canWrite: Bool
}

struct Marks: Codable, Hashable, Sendable {
    let rating: Int?
    let flag: String?
    let label: String?
    let keywords: [String]?
    let title: String?
    let caption: String?
}

struct VideoFacts: Codable, Hashable, Sendable {
    let durationMs: Int?
    let play: String?
}

struct Media: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let albumPath: String
    let fileName: String
    let kind: String
    let isRaw: Bool?
    let size: Int64?
    let takenDate: String
    let width: Int?
    let height: Int?
    let cameraMake: String?
    let cameraModel: String?
    let lensModel: String?
    let fNumber: Double?
    let exposureTime: Double?
    let iso: Int?
    let focalLength: Double?
    let latitude: Double?
    let longitude: Double?
    let marks: Marks?
    let pictureVersion: String?
    let durationMs: Int?
    let video: VideoFacts?

    var isVideo: Bool { kind == "video" }

    /// The day it was taken (`2024-07-14`), as MatPhoto has it: the local time of the camera, no zone.
    var day: String { String(takenDate.prefix(10)) }

    var duration: Int? { durationMs ?? video?.durationMs }
}

struct MediaPage: Decodable, Sendable {
    let items: [Media]
    let next: String?
    let revision: Int64
}

struct Changes: Decodable, Sendable {
    let items: [Media]
    let deleted: [String]
    let albums: [String]
    let revision: Int64
}

struct Album: Codable, Hashable, Sendable {
    let path: String
    let photoCount: Int
}

enum PictureKind: String, Sendable {
    case thumb
    case preview
}

struct PhotoAPI: Sendable {
    let client: MatClient

    func libraries() async throws -> [Library] {
        try await client.get("libraries")
    }

    func media(_ library: String, cursor: String?) async throws -> MediaPage {
        var query = [URLQueryItem(name: "limit", value: "1000")]
        if let cursor {
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }

        return try await client.get("libraries/\(library)/media", query: query)
    }

    func changes(_ library: String, since revision: Int64) async throws -> Changes {
        try await client.get("libraries/\(library)/changes", query: [URLQueryItem(name: "since", value: String(revision))])
    }

    func albums(_ library: String) async throws -> [Album] {
        try await client.get("libraries/\(library)/albums")
    }

    func picture(_ library: String, _ media: String, _ kind: PictureKind) -> URLRequest {
        var request = URLRequest(url: client.url("libraries/\(library)/media/\(media)/\(kind.rawValue)"))
        client.authorize(&request)
        return request
    }

    /// The video as the server plays it (the original or its rendition).
    func play(_ library: String, _ media: String) -> URL {
        client.url("libraries/\(library)/media/\(media)/play")
    }

    func original(_ library: String, _ media: String) -> URLRequest {
        var request = URLRequest(url: client.url("libraries/\(library)/media/\(media)/original"))
        client.authorize(&request)
        return request
    }

    /// `POST libraries/{lib}/media` with a multipart body (albumPath, modified, file); a duplicate is answered with the photo there and `X-MatPhoto-Duplicate`.
    func upload(_ library: String, contentType: String) -> URLRequest {
        var request = URLRequest(url: client.url("libraries/\(library)/media"))
        request.httpMethod = "POST"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        client.authorize(&request)
        return request
    }

    var authorizationHeaders: [String: String] { client.authorizationHeaders }
}

/// The body of an upload into an album of MatPhoto.
enum UploadBody {
    static let duplicateHeader = "X-MatPhoto-Duplicate"

    /// Writes the multipart body for `file` (named `fileName` in the album) into `folder`; answers the body and its content type.
    static func make(file: URL, fileName: String, albumPath: String, modified: Date?, in folder: URL) throws -> (body: URL, contentType: String) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var fields: [(name: String, value: String)] = [("albumPath", albumPath)]
        if let modified {
            fields.append(("modified", ISO8601DateFormatter().string(from: modified)))
        }

        let multipart = MultipartBody()
        let body = folder.appendingPathComponent(UUID().uuidString + ".upload")
        try multipart.write(fields: fields, fileField: "file", fileName: fileName, mimeType: mimeType(of: fileName), file: file, to: body)
        return (body, multipart.contentType)
    }

    static func mimeType(of fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// Whether the answer of an upload was a photo the library had already.
    static func isDuplicate(_ response: HTTPURLResponse) -> Bool {
        (response.value(forHTTPHeaderField: duplicateHeader) ?? "").lowercased() == "true"
    }

    /// A folder below the album the person chose, e.g. `Kamerarolle/2026.12`.
    static func albumPath(base: String, monthly: Bool, date: Date?, calendar: Calendar = .current) -> String {
        let root = base.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "/")
        guard monthly, let date else {
            return root
        }

        let parts = calendar.dateComponents([.year, .month], from: date)
        let month = String(format: "%04d.%02d", parts.year ?? 0, parts.month ?? 0)
        return root.isEmpty ? month : "\(root)/\(month)"
    }
}
