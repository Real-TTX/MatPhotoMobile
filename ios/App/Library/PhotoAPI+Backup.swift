import Foundation
import MatKit

/// MatPhoto's backup of devices (`/api/apps/v1/backup/…`, MatPhoto `docs/DEVICE-BACKUP.md`): this iPhone is a device of the person of the token, named by
/// the header `X-Mat-Device`; its photos go into the import folder of one library (`Imports/Backup <person> <device>/<YYYY>/<YYYY.MM>/`) and wait there until
/// they are sorted into albums by the import of MatPhoto (here, in the web, or by itself with `autoSort`).
struct BackupDevice: Decodable, Equatable, Sendable {
    struct Counts: Decodable, Equatable, Sendable {
        var backedUp = 0
        var waiting = 0
        var imported = 0

        init() {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            backedUp = try container.decodeIfPresent(Int.self, forKey: .backedUp) ?? 0
            waiting = try container.decodeIfPresent(Int.self, forKey: .waiting) ?? 0
            imported = try container.decodeIfPresent(Int.self, forKey: .imported) ?? 0
        }

        private enum CodingKeys: String, CodingKey { case backedUp, waiting, imported }
    }

    let id: String
    let name: String
    let library: String?
    /// The folder of its files below the storage (`Imports/Backup Matthias iPhone`).
    let folder: String?
    var counts: Counts
    let lastBackup: String?
    let autoSort: Bool

    /// Files of this iPhone went there before, whatever became of them (the counts leave out what was discarded).
    var hasFiles: Bool { lastBackup != nil || counts.backedUp > 0 }
    /// When MatPhoto took the last new file of this iPhone, by its clock.
    var lastBackupDate: Date? { lastBackup.flatMap(ISODate.parse) }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = try container.decodeLoose(.id), !id.isEmpty else {
            // something else answered: taken for another MatPhoto, everything would be backed up anew (`BackupLedger.isAnotherPlace`)
            throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "a device without an id")
        }

        self.id = id
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        library = try container.decodeLoose(.library)
        folder = try container.decodeIfPresent(String.self, forKey: .folder)
        counts = try container.decodeIfPresent(Counts.self, forKey: .counts) ?? Counts()
        lastBackup = try container.decodeIfPresent(String.self, forKey: .lastBackup)
        autoSort = try container.decodeIfPresent(Bool.self, forKey: .autoSort) ?? false
    }

    private enum CodingKeys: String, CodingKey { case id, name, library, folder, counts, lastBackup, autoSort }
}

/// What the device backs up, as MatPhoto keeps it to show it (the albums by their names).
struct BackupDeviceBody: Encodable, Equatable, Sendable {
    struct Selection: Encodable, Equatable, Sendable {
        /// Nil = every photo (sent as `null`); albums that are chosen but gone are none, never every photo.
        var albums: [String]?
        var videos: Bool
        var screenshots: Bool
        var since: String?
        var wifiOnly: Bool
        /// What this iPhone never backs up (MatPhoto docs/INBOX-RULES.md, step 2); nil sends nothing (as before).
        var notBackedUp: NotBackedUp?

        /// The albums of Photos by their names, the single photos by their ids in Photos (the newest marks first), how many, and that hidden photos never go.
        struct NotBackedUp: Encodable, Equatable, Sendable {
            var albums: [String]
            var photos: [String]?
            var photoCount: Int
            var hidden = true
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(albums, forKey: .albums)
            try container.encode(videos, forKey: .videos)
            try container.encode(screenshots, forKey: .screenshots)
            try container.encode(since, forKey: .since)
            try container.encode(wifiOnly, forKey: .wifiOnly)
            try container.encodeIfPresent(notBackedUp, forKey: .notBackedUp)
        }

        private enum CodingKeys: String, CodingKey { case albums, videos, screenshots, since, wifiOnly, notBackedUp }
    }

    /// The same without the list of single photos (an older MatPhoto takes at most 16,000 characters of a selection); the count stays.
    var withoutPhotoList: BackupDeviceBody {
        var copy = self
        copy.selection.notBackedUp?.photos = nil
        return copy
    }

    var name: String
    var app = "MatPhoto for iOS"
    var library: String
    var selection: Selection
}

/// The words MatPhoto has for a file it dealt with: it waits in the import folder, was imported, was there before, or the person discarded it while sorting.
/// Any other word, or none, is no proof that the file is safe there.
enum BackupFileState {
    static let known: Set<String> = ["waiting", "imported", "there", "discarded"]
}

/// A file of the device by its own ids (the asset of Photos and which of its files); the answer says what MatPhoto knows of it.
struct BackupKnown: Codable, Equatable, Sendable {
    let asset: String
    let resource: String
    /// What is in it (`OriginalHash`): MatPhoto also finds it under the ids of another iPhone.
    var hash: String?
    var size: Int64?
    var state: String?
    var mediaId: String?

    init(asset: String, resource: String, hash: String? = nil, size: Int64? = nil) {
        self.asset = asset
        self.resource = resource
        self.hash = hash
        self.size = size
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        asset = try container.decode(String.self, forKey: .asset)
        resource = try container.decode(String.self, forKey: .resource)
        state = try container.decodeIfPresent(String.self, forKey: .state)
        mediaId = try container.decodeLoose(.mediaId)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(asset, forKey: .asset)
        try container.encode(resource, forKey: .resource)
        try container.encodeIfPresent(hash, forKey: .hash)
        try container.encodeIfPresent(size, forKey: .size)
    }

    /// MatPhoto has it, or had it: it is not uploaded.
    var isKnown: Bool { state.map(BackupFileState.known.contains) ?? false }

    private enum CodingKeys: String, CodingKey { case asset, resource, hash, size, state, mediaId }
}

/// The answer to an uploaded file: `waiting` in the import folder, or one MatPhoto knew already (nothing was written).
struct BackupFileAnswer: Decodable, Sendable {
    let state: String
    let path: String?
    let mediaId: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(String.self, forKey: .state)
        path = try container.decodeIfPresent(String.self, forKey: .path)
        mediaId = try container.decodeLoose(.mediaId)
    }

    private enum CodingKeys: String, CodingKey { case state, path, mediaId }

    /// Reads the answer to an upload that a status of success came with. Nil = MatPhoto did not say that it has the file: a proxy that asks for a sign-in, a
    /// hotspot and a page about maintenance answer with such a status too, and the photo would count as backed up without being anywhere.
    static func accepted(_ data: Data) -> BackupFileAnswer? {
        guard let answer = try? MatClient.decoder.decode(BackupFileAnswer.self, from: data), BackupFileState.known.contains(answer.state) else { return nil }
        return answer
    }

    /// MatPhoto knew the file already and wrote nothing.
    var isDuplicate: Bool { state != "waiting" }
}

/// What waits in an import folder of the person (`GET import/waiting`): the backup of a device (`device`), the uploads of a day in the web (`web`), or –
/// for an administrator – a folder nobody owns (`other`). Its import is `POST import { storage: library, path, move: true }` (this device's own
/// folder: `POST backup/sort`); `review` is the token of an open review holding files of it (a folder whose files are all held comes with `count` 0).
struct ImportWaiting: Decodable, Identifiable, Hashable, Sendable {
    let library: String
    let libraryName: String?
    let folder: String
    let name: String
    let kind: String
    /// MatPhoto's id of the device of a backup folder (`BackupDevice.id`).
    let device: String?
    let deviceName: String?
    let count: Int
    let bytes: Int64?
    let owned: Bool?
    /// The token of an open review of the person that holds files of this folder (nil: none, or an older MatPhoto).
    let review: String?
    /// The files held by that review.
    let held: Int
    /// The years of a device's folder, the newest first (nil: another folder, or an older MatPhoto, which sorts everything at once).
    var periods: [ImportPeriod]?
    /// Whether MatPhoto sorts the folder of the device by itself (nil: another folder, or an older MatPhoto).
    var autoSort: Bool?

    var id: String { "\(library)|\(folder)" }

    /// Shown under "Waiting for you": files waiting, or a review left open (an older MatPhoto lists only folders with files).
    var isShown: Bool { count > 0 || review != nil }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        library = try container.decodeLoose(.library) ?? ""
        libraryName = try container.decodeIfPresent(String.self, forKey: .libraryName)
        folder = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? folder
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "web"
        device = try container.decodeLoose(.device)
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName)
        count = try container.decodeIfPresent(Int.self, forKey: .count) ?? 0
        bytes = try container.decodeIfPresent(Int64.self, forKey: .bytes)
        owned = try container.decodeIfPresent(Bool.self, forKey: .owned)
        review = try container.decodeIfPresent(String.self, forKey: .review)
        held = try container.decodeIfPresent(Int.self, forKey: .held) ?? 0
        periods = try container.decodeIfPresent([ImportPeriod].self, forKey: .periods)
        autoSort = try container.decodeIfPresent(Bool.self, forKey: .autoSort)
    }

    private enum CodingKeys: String, CodingKey {
        case library, libraryName, path, name, kind, device, deviceName, count, bytes, owned, review, held, periods, autoSort
    }
}

/// A year of what waits in the folder of a device (`import/waiting`, `periods`): sorted for itself with `backup/sort { year }`; `review` the open review of
/// that year alone.
struct ImportPeriod: Decodable, Identifiable, Hashable, Sendable {
    let year: Int
    /// The photos and videos waiting (a Live Photo once).
    let count: Int
    var review: String?
    var held = 0

    var id: Int { year }

    init(year: Int, count: Int, review: String? = nil, held: Int = 0) {
        self.year = year
        self.count = count
        self.review = review
        self.held = held
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(year: try container.decode(Int.self, forKey: .year), count: try container.decodeIfPresent(Int.self, forKey: .count) ?? 0,
                  review: try container.decodeIfPresent(String.self, forKey: .review), held: try container.decodeIfPresent(Int.self, forKey: .held) ?? 0)
    }

    private enum CodingKeys: String, CodingKey { case year, count, review, held }
}

/// The answer of `POST backup/sort`: the import started – or, `reopened`, the review of this device left open.
struct BackupSort: Decodable, Equatable, Sendable {
    let token: String
    let reopened: Bool

    init(token: String, reopened: Bool = false) {
        self.token = token
        self.reopened = reopened
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        token = try container.decode(String.self, forKey: .token)
        reopened = try container.decodeIfPresent(Bool.self, forKey: .reopened) ?? false
    }

    private enum CodingKeys: String, CodingKey { case token, reopened }
}

extension KeyedDecodingContainer {
    /// An id MatPhoto may send as a string or a number.
    func decodeLoose(_ key: Key) throws -> String? {
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            return text
        }

        return try decodeIfPresent(Int64.self, forKey: key).map(String.init)
    }
}

extension PhotoAPI {
    /// A request of the backup API with the device header.
    private func backupRequest(_ path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var request = client.request(path, method: method, json: body)
        request.setValue(DeviceIdentity.id, forHTTPHeaderField: DeviceIdentity.header)
        return request
    }

    private func backupSend<T: Decodable>(_ path: String, method: String = "GET", body: Data? = nil) async throws -> T {
        let (data, _) = try await client.send(backupRequest(path, method: method, body: body))
        return try MatClient.decoder.decode(T.self, from: data)
    }

    /// The device as MatPhoto knows it; 404 = not registered yet (or a MatPhoto without the backup of devices).
    func backupDevice() async throws -> BackupDevice {
        try await backupSend("backup/device")
    }

    /// Registers this device (made at its first call) or changes it: the library and what it backs up.
    func registerDevice(_ body: BackupDeviceBody) async throws -> BackupDevice {
        do {
            return try await backupSend("backup/device", method: "PUT", body: MatClient.encoder.encode(body))
        } catch let error as MatAPIError where error.status == 400 && (error.field ?? "").hasPrefix("selection") && body.selection.notBackedUp?.photos != nil {
            // an older MatPhoto takes at most 16,000 characters of a selection: without the list of single photos (the count stays)
            return try await registerDevice(body.withoutPhotoList)
        }
    }

    func setAutoSort(_ on: Bool) async throws -> BackupDevice {
        try await backupSend("backup/device", method: "PATCH", body: MatClient.encoder.encode(["autoSort": on]))
    }

    /// What MatPhoto knows of these files (at most 1000 a call). `within`: not worth waiting for any longer.
    func backupKnown(_ items: [BackupKnown], within seconds: TimeInterval? = nil) async throws -> [BackupKnown] {
        struct Body: Encodable { let items: [BackupKnown] }
        var request = try backupRequest("backup/known", method: "POST", body: MatClient.encoder.encode(Body(items: items)))
        if let seconds {
            request.timeoutInterval = seconds
        }

        let (data, _) = try await client.send(request)
        return try MatClient.decoder.decode([BackupKnown].self, from: data)
    }

    /// `POST backup/files` with a multipart body (asset, resource, takenDate, modified, file), for the upload session of the system.
    func backupFile(contentType: String) -> URLRequest {
        var request = backupRequest("backup/files", method: "POST")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        return request
    }

    /// Starts the import of what waits in the folder of this device (`import/{token}`); a review of this device left open is reopened instead. `year`: only
    /// that year – only where MatPhoto names the years (`ImportWaiting.periods`): an older one would sort everything.
    func sortBackup(year: Int? = nil) async throws -> BackupSort {
        struct Body: Encodable { let year: Int? }
        return try await backupSend("backup/sort", method: "POST", body: MatClient.encoder.encode(Body(year: year)))
    }

    /// The import folders of the person with the files waiting in them.
    func importWaiting() async throws -> [ImportWaiting] {
        try await client.get("import/waiting")
    }
}
