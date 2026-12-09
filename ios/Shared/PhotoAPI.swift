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
    /// After how many days MatPhoto moves a rejected photo into the trash (0 = never; nil from a MatPhoto of before the inbox rules, December 2026).
    var rejectedTrashDays: Int? = nil
}

/// The marks of a photo (its XMP sidecar in MatPhoto). `PUT …/marks` takes every part – what is left out is emptied –, so a change sends all of them
/// as they came, with the one part changed (the faces stay on the server: an app sends none).
struct Marks: Codable, Hashable, Sendable {
    var rating: Int?
    var flag: String?
    var label: String?
    var keywords: [String]?
    var title: String?
    var caption: String?
    var creator: String?
    var copyright: String?
    /// When the photo was rejected (ISO 8601 UTC, `thixphoto:RejectedAt` of the sidecar; MatPhoto's timer counts from it). Nil for a reject of Lightroom or
    /// of before, and from a MatPhoto of before the inbox rules. Only kept – and sent back – while the flag is `reject`.
    var rejectedAt: String?

    static let flags = ["none", "pick", "reject"]
    static let labels = ["red", "yellow", "green", "blue", "purple"]

    /// A rejected photo is "not kept": it leaves the timeline, the favourites, Explore and the people (MatPhoto docs/INBOX-RULES.md).
    var isRejected: Bool { flag == "reject" }

    /// Rejected or not any more – every other part as it is. The moment of a new rejection is MatPhoto's to set.
    mutating func setRejected(_ rejected: Bool) {
        guard rejected != isRejected else { return }
        flag = rejected ? "reject" : "none"
        rejectedAt = nil
    }

    private enum CodingKeys: String, CodingKey {
        case rating, flag, label, keywords, title, caption, creator, copyright, rejectedAt
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(rating, forKey: .rating)
        try container.encodeIfPresent(flag, forKey: .flag)
        try container.encodeIfPresent(label, forKey: .label)
        try container.encodeIfPresent(keywords, forKey: .keywords)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(caption, forKey: .caption)
        try container.encodeIfPresent(creator, forKey: .creator)
        try container.encodeIfPresent(copyright, forKey: .copyright)
        // the moment of a rejection never outlives it (a flag changed in the marks of the info leaves it behind)
        if isRejected {
            try container.encodeIfPresent(rejectedAt, forKey: .rejectedAt)
        }
    }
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
    /// The heart of the account (a MatPhoto with favorites in its API; nil from an older one).
    let favorite: Bool?

    var isVideo: Bool { kind == "video" }

    /// Rejected: out of the memories (the timeline, the favourites, Explore, the people, the covers), dimmed in albums and lists.
    var isRejected: Bool { marks?.isRejected ?? false }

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
    /// A list of the library was made, changed or deleted (by anyone).
    var collectionsChanged: Bool? = nil
}

struct Album: Codable, Hashable, Sendable {
    let path: String
    let photoCount: Int
}

/// A list of MatPhoto (the API calls it a collection): photos of any album of one library, or a smart list – a filter MatPhoto and the app evaluate.
struct PhotoList: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var description: String?
    var mediaIds: [String]
    /// Sent back as it came, so a change of the name never turns a smart list into a plain one.
    var smartFilter: SmartFilter?
    var updateDate: String?

    var isSmart: Bool { smartFilter != nil }
}

/// The filter of a smart list (ThixPhoto's and MatPhoto's `MarkFilter`). Every field is kept as it came – also those the app does not know.
struct SmartFilter: Codable, Hashable, Sendable {
    let fields: [String: JSONValue]

    init(from decoder: Decoder) throws {
        fields = try decoder.singleValueContainer().decode([String: JSONValue].self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(fields)
    }

    private func text(_ key: String) -> String? {
        if case .string(let value) = fields[key], !value.isEmpty { return value }
        return nil
    }

    /// A filter by flag *Abgelehnt* shows the rejected photos as they are (never dimmed, never hidden).
    var asksForRejected: Bool { text("flag") == "reject" }

    private func number(_ key: String) -> Double? {
        if case .number(let value) = fields[key] { return value }
        return nil
    }

    /// Whether a photo belongs to the list – as MatPhoto evaluates it: the search in file name, album, keywords, title, caption and camera.
    func matches(_ media: Media) -> Bool {
        let marks = media.marks
        if let search = text("search")?.lowercased() {
            let haystack = [media.fileName, media.albumPath, marks?.title ?? "", marks?.caption ?? "", media.cameraMake ?? "", media.cameraModel ?? ""]
                + (marks?.keywords ?? [])
            guard haystack.contains(where: { $0.lowercased().contains(search) }) else { return false }
        }

        if let minimum = number("minRating"), minimum > 0, Double(marks?.rating ?? 0) < minimum {
            return false
        }

        if let flag = text("flag"), (marks?.flag ?? "none") != flag {
            return false
        }

        if let label = text("label"), (marks?.label ?? "none") != label {
            return false
        }

        if let keyword = text("keyword")?.lowercased(), !(marks?.keywords ?? []).contains(where: { $0.lowercased() == keyword || $0.lowercased().hasPrefix(keyword + "|") }) {
            return false
        }

        if let camera = text("camera")?.lowercased(), !"\(media.cameraMake ?? "") \(media.cameraModel ?? "")".lowercased().contains(camera) {
            return false
        }

        if let from = text("takenFrom"), media.day < String(from.prefix(10)) {
            return false
        }

        if let to = text("takenTo"), media.day > String(to.prefix(10)) {
            return false
        }

        return true
    }
}

/// Any JSON value, to keep what the app does not read as it came.
enum JSONValue: Codable, Hashable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

/// A photo in the trash of a library (its record is gone; only these facts are left).
struct TrashItem: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let originalPath: String
    let fileName: String
    let size: Int64
    let deletedDate: String
    let kind: String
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

    // ---- changes (an Editor of the library; a Viewer gets 403) ----

    func setMarks(_ library: String, _ media: String, _ marks: Marks) async throws -> Media {
        try await client.put("libraries/\(library)/media/\(media)/marks", body: marks)
    }

    /// The heart of the account (a MatPhoto with favorites in its API).
    func setFavorite(_ library: String, _ media: String, _ favorite: Bool) async throws -> Media {
        try await client.put("libraries/\(library)/media/\(media)/favorite", body: ["favorite": favorite])
    }

    /// Moves photos into an album (made when it is not there); a name taken there gets " (2)".
    func move(_ library: String, ids: [String], to albumPath: String) async throws -> [Media] {
        struct Body: Encodable { let ids: [String]; let albumPath: String }
        return try await client.post("libraries/\(library)/media/move", body: Body(ids: ids, albumPath: albumPath))
    }

    func trash(_ library: String, ids: [String]) async throws {
        try await client.call("libraries/\(library)/media/trash", method: "POST", body: ["ids": ids])
    }

    func trashItems(_ library: String) async throws -> [TrashItem] {
        try await client.get("libraries/\(library)/trash")
    }

    func restore(_ library: String, ids: [String]) async throws -> [Media] {
        try await client.post("libraries/\(library)/trash/restore", body: ["ids": ids])
    }

    func emptyTrash(_ library: String) async throws {
        try await client.call("libraries/\(library)/trash/empty", method: "POST", body: [String: String]())
    }

    /// A new album (409 when there is one).
    func createAlbum(_ library: String, path: String) async throws {
        try await client.call("libraries/\(library)/albums", method: "POST", body: ["path": path])
    }

    /// A new name or place of an album: the folder moves with everything in it.
    func renameAlbum(_ library: String, path: String, to newPath: String) async throws {
        try await client.call("libraries/\(library)/albums/rename", method: "POST", body: ["path": path, "newPath": newPath])
    }

    /// The album and its photos into the trash.
    func trashAlbum(_ library: String, path: String) async throws {
        try await client.call("libraries/\(library)/albums/trash", method: "POST", body: ["path": path])
    }

    func lists(_ library: String) async throws -> [PhotoList] {
        try await client.get("libraries/\(library)/collections")
    }

    /// Makes or replaces a list (its id comes from the app, a GUID).
    func saveList(_ library: String, _ list: PhotoList) async throws {
        struct Body: Encodable {
            let id: String
            let name: String
            let description: String?
            let mediaIds: [String]
            let smartFilter: SmartFilter?
        }

        let body = Body(id: list.id, name: list.name, description: list.description, mediaIds: list.mediaIds, smartFilter: list.smartFilter)
        try await client.call("libraries/\(library)/collections/\(list.id)", method: "PUT", body: body)
    }

    func deleteList(_ library: String, id: String) async throws {
        try await client.delete("libraries/\(library)/collections/\(id)")
    }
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
