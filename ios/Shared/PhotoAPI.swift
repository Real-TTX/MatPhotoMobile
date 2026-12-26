import Foundation
import MatKit
import UniformTypeIdentifiers

// The API for apps of MatPhoto (`/api/apps/v1`, MatPhotoDesktop's docs/MATPHOTO-API.md) as far as this app uses it. Every field the app does not need is left out;
// what the server may leave empty is optional.

struct Library: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let photoCount: Int
    let canWrite: Bool
    /// After how many days MatPhoto moves a rejected photo into the trash (0 = never; nil from a MatPhoto of before the inbox rules, December 2026).
    var rejectedTrashDays: Int? = nil
    /// The page "Improve" works on its photos: the account may change them, and this MatPhoto makes the pictures for it (nil from one of before 26.12.2026).
    var canDevelop: Bool? = nil
    /// How MatPhoto writes the date at the beginning of an album (`yyyy.MM.dd`).
    var albumDateFormat: String? = nil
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

/// A video and what was done to it in MatPhoto (nil from an older one). The file stays as the camera made it: whoever plays it has to go by this.
struct VideoFacts: Codable, Hashable, Sendable {
    /// How long the file is.
    let durationMs: Int?
    let play: String?
    /// The part that is left of it, in milliseconds.
    var trimStartMs: Int? = nil
    var trimEndMs: Int? = nil
    /// Its sound was taken away.
    var mute: Bool? = nil
    /// Quarter turns to the right (0 to 3); mirrored after that.
    var rotation: Int? = nil
    var flipHorizontal: Bool? = nil

    /// The part that is shown of a file of this length, as every page of MatPhoto reads it (`videoRange`): an end behind that of the file is none, and a part of
    /// less than a tenth of a second is all of it. No end: up to the end of a file nobody has measured.
    func part(of length: Int?) -> (start: Int, end: Int?) {
        let length = length.flatMap { $0 > 0 ? $0 : nil }
        let start = max(0, trimStartMs ?? 0)
        let end = trimEndMs.flatMap { $0 < length ?? .max ? $0 : nil } ?? length
        if let end, end - start < 100 { return (0, length) }
        return (start, end)
    }

    /// Turned or mirrored: the player of the iPhone can do neither, MatPhoto makes a file of its own for it.
    var isTurned: Bool { (rotation ?? 0) % 4 != 0 || flipHorizontal == true }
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

    /// How long it plays, in milliseconds: without what was cut off a video.
    var duration: Int? {
        let length = durationMs ?? video?.durationMs
        guard let part = video?.part(of: length), let end = part.end else { return length }
        return end - part.start
    }
}

struct MediaPage: Decodable, Sendable {
    let items: [Media]
    let next: String?
    let revision: Int64
}

/// What changed in a library since a revision. (`collectionsChanged` is left out: it does not name every change of a list – `PhotoLibrary.update`.)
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

/// The filter of a smart list (MatPhoto's and MatPhoto Desktop's `MarkFilter`). Every field is kept as it came – also those the app does not know.
struct SmartFilter: Codable, Hashable, Sendable {
    let fields: [String: JSONValue]
    private let asks: Asks

    init(from decoder: Decoder) throws {
        fields = try decoder.singleValueContainer().decode([String: JSONValue].self)
        asks = Asks(fields)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(fields)
    }

    /// A filter by flag *Abgelehnt* shows the rejected photos as they are (never dimmed, never hidden).
    var asksForRejected: Bool { asks.flag == "reject" }

    /// Whether a photo belongs to the list, as MatPhoto evaluates it (`LibraryService.Filter`): each word of the search anywhere in the album, the file name, the
    /// title, the caption, the creator, the camera, the lens or a keyword; a keyword that begins like that ("Family" finds "Family|Julius"); a camera with the
    /// last word asked for.
    func matches(_ media: Media) -> Bool {
        let marks = media.marks
        var camera: String { "\(media.cameraMake ?? "") \(media.cameraModel ?? "")" }
        if !asks.words.isEmpty {
            // (one text to look through: a word has no line break in it)
            let texts = [media.albumPath.isEmpty ? media.fileName : "\(media.albumPath)/\(media.fileName)", marks?.title ?? "", marks?.caption ?? "",
                         marks?.creator ?? "", camera, media.lensModel ?? ""] + (marks?.keywords ?? [])
            let text = texts.joined(separator: "\n").lowercased()
            guard asks.words.allSatisfy({ text.contains($0) }) else { return false }
        }

        if Double(marks?.rating ?? 0) < asks.minRating {
            return false
        }

        if let flag = asks.flag, (marks?.flag ?? "none") != flag {
            return false
        }

        if let label = asks.label, (marks?.label ?? "none") != label {
            return false
        }

        if let keyword = asks.keyword, !(marks?.keywords ?? []).contains(where: { $0.lowercased().hasPrefix(keyword) }) {
            return false
        }

        if let word = asks.camera, !camera.lowercased().contains(word) {
            return false
        }

        if let from = asks.from, media.day < from {
            return false
        }

        if let to = asks.to, media.day > to {
            return false
        }

        return true
    }

    /// What the fields ask for, read once: a filter is held against every photo of its library. Nil and 0 ask for nothing.
    private struct Asks: Hashable, Sendable {
        let words: [String]
        let minRating: Double
        let flag: String?
        let label: String?
        let keyword: String?
        let camera: String?
        let from: String?
        let to: String?

        init(_ fields: [String: JSONValue]) {
            func text(_ key: String) -> String? {
                guard case .string(let value) = fields[key] else { return nil }
                let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }

            func words(_ key: String) -> [String] {
                (text(key) ?? "").lowercased().split(separator: " ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }

            // (MatPhoto looks at no more than eight)
            self.words = Array(words("search").prefix(8))
            if case .number(let value) = fields["minRating"] {
                minRating = min(max(value, 0), 5)
            } else {
                minRating = 0
            }

            flag = text("flag")
            label = text("label")
            keyword = text("keyword")?.lowercased()
            camera = words("camera").last
            from = text("takenFrom").map { String($0.prefix(10)) }
            to = text("takenTo").map { String($0.prefix(10)) }
        }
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

/// The two ways MatPhoto gives a video.
enum VideoSource: String, Sendable {
    /// All of it as the camera made it – or what MatPhoto made of a file no browser plays.
    case play
    /// As it was edited in MatPhoto: cut, turned, without its sound. (A file of its own, made when somebody asks for it.)
    case render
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

    /// One photo as it is now (404: it is gone, or an older MatPhoto does not give a single one).
    func photo(_ library: String, _ media: String) async throws -> Media {
        try await client.get("libraries/\(library)/media/\(media)")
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

    /// A video as MatPhoto plays it.
    func video(_ library: String, _ media: String, _ source: VideoSource) -> URL {
        client.url("libraries/\(library)/media/\(media)/\(source.rawValue)")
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

    // What moves files is answered when the last of them is moved – a hundred onto a slow NAS take longer than the minute the other requests have.

    /// Moves photos into an album (made when it is not there); a name taken there gets " (2)".
    func move(_ library: String, ids: [String], to albumPath: String) async throws -> [Media] {
        struct Body: Encodable { let ids: [String]; let albumPath: String }
        return try MatClient.decoder.decode([Media].self, from: await work("libraries/\(library)/media/move", Body(ids: ids, albumPath: albumPath)))
    }

    /// Into the trash of their storage: all of them, or none when the library has one of them no more (404); a file that fails leaves the others moved (500).
    func trash(_ library: String, ids: [String]) async throws {
        try await work("libraries/\(library)/media/trash", ["ids": ids])
    }

    func trashItems(_ library: String) async throws -> [TrashItem] {
        try await client.get("libraries/\(library)/trash")
    }

    /// Puts photos back where they were and answers those that came back (a file that fails is left out, as long as another one came back).
    func restore(_ library: String, ids: [String]) async throws -> [Media] {
        try MatClient.decoder.decode([Media].self, from: await work("libraries/\(library)/trash/restore", ["ids": ids]))
    }

    func emptyTrash(_ library: String) async throws {
        try await work("libraries/\(library)/trash/empty", [String: String]())
    }

    /// A new album (409 when there is one).
    func createAlbum(_ library: String, path: String) async throws {
        try await client.call("libraries/\(library)/albums", method: "POST", body: ["path": path])
    }

    /// A new name or place of an album: the folder moves with everything in it.
    func renameAlbum(_ library: String, path: String, to newPath: String) async throws {
        try await work("libraries/\(library)/albums/rename", ["path": path, "newPath": newPath])
    }

    /// All photos of an album go into another one, and the empty album goes. (404 or 405 from an older MatPhoto.)
    func mergeAlbum(_ library: String, from path: String, into other: String) async throws {
        try await work("libraries/\(library)/albums/merge", ["from": path, "into": other])
    }

    /// The album and its photos into the trash.
    func trashAlbum(_ library: String, path: String) async throws {
        try await work("libraries/\(library)/albums/trash", ["path": path])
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

    // ---- requests that take their time ----

    private static let patience: TimeInterval = 10 * 60
    /// A session of its own: the stricter of the two limits counts, that of the request and that of its session.
    private static let patientSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = patience
        return URLSession(configuration: configuration)
    }()

    @discardableResult
    private func work(_ path: String, _ body: some Encodable) async throws -> Data {
        // (the tests bring their own session)
        let client = client.session === URLSession.shared ? MatClient(baseURL: client.baseURL, token: client.token, session: Self.patientSession) : client
        var request = client.request(path, method: "POST", json: try MatClient.encoder.encode(body))
        request.timeoutInterval = Self.patience
        return try await client.send(request).0
    }
}

/// The body of an upload into an album of MatPhoto.
enum UploadBody {
    static let duplicateHeader = "X-MatPhoto-Duplicate"

    /// Writes the multipart body for `file` (named `fileName` in the album) into `folder`; answers the body, its content type and the size of the file.
    static func make(file: URL, fileName: String, albumPath: String, modified: Date?, in folder: URL) throws
        -> (body: URL, contentType: String, bytes: Int64) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var fields: [(name: String, value: String)] = [("albumPath", albumPath)]
        if let modified {
            fields.append(("modified", ISO8601DateFormatter().string(from: modified)))
        }

        let multipart = MultipartBody()
        let body = folder.appendingPathComponent(UUID().uuidString + ".upload")
        let writer = try MultipartBody.Writer(multipart, output: body, fields: fields, fileField: "file", fileName: fileName, mimeType: mimeType(of: fileName))
        do {
            // (each piece is released at once: iOS ends an extension that takes more than about 120 MB, and a video is larger)
            let bytes = try writer.append(contentsOf: file)
            try writer.finish()
            return (body, multipart.contentType, bytes)
        } catch {
            writer.cancel()
            throw error
        }
    }

    /// The longest a request may stand still. A session with a stricter limit of its own would overrule its requests, so it gets this one.
    static let longestTimeout: TimeInterval = 3 * 60 * 60

    /// How long an upload may stand still before it is given up. MatPhoto checks and copies the whole file before it answers with the first byte, onto a slow
    /// storage for longer than the minute iOS grants: a video of gigabytes was given up there and sent anew from the start, for days.
    static func timeout(bytes: Int64) -> TimeInterval {
        min(max(Double(bytes) / 5_000_000, 5 * 60), longestTimeout)
    }

    /// When a shared file was made, for MatPhoto to go by when the file itself does not say when it was taken: the earlier of its two times. Nil for one not a
    /// minute old – the system has just made it to hand it over, and its times say nothing about the photo.
    static func date(of file: URL, now: Date = Date()) -> Date? {
        guard let times = try? FileManager.default.attributesOfItem(atPath: file.path) else { return nil }
        // (some file systems and services have no time and say 1970 or 1980)
        let dates = [times[.creationDate], times[.modificationDate]].compactMap { $0 as? Date }.filter { $0 > Date(timeIntervalSince1970: 631_152_000) }
        return dates.min().flatMap { now.timeIntervalSince($0) >= 60 ? $0 : nil }
    }

    static func mimeType(of fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    enum Outcome: Equatable {
        case saved
        /// The library had the photo already.
        case duplicate
    }

    /// What MatPhoto answered to an upload into an album. Nil = it did not say that it has the photo: an error, or – with a status of success – the page of
    /// a proxy, of a hotspot or about maintenance.
    static func outcome(_ response: HTTPURLResponse, _ data: Data) -> Outcome? {
        guard (200..<300).contains(response.statusCode) else { return nil }
        if response.value(forHTTPHeaderField: duplicateHeader)?.lowercased() == "true" {
            return .duplicate
        }

        // the photo as the library has it now
        let id = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["id"]
        return id is String || id is NSNumber ? .saved : nil
    }

    /// A folder below the album the person chose, e.g. `Kamerarolle/2026.12`.
    static func albumPath(base: String, monthly: Bool, date: Date?, calendar: Calendar = .folders) -> String {
        let root = base.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "/")
        guard monthly, let date else {
            return root
        }

        let parts = calendar.dateComponents([.year, .month], from: date)
        let month = String(format: "%04d.%02d", parts.year ?? 0, parts.month ?? 0)
        return root.isEmpty ? month : "\(root)/\(month)"
    }
}
