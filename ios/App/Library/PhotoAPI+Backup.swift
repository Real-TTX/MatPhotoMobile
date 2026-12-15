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

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeLoose(.id) ?? ""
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
        /// Empty = every photo (sent as `null`).
        var albums: [String]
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
            if albums.isEmpty {
                try container.encodeNil(forKey: .albums)
            } else {
                try container.encode(albums, forKey: .albums)
            }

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

/// A file of the device by its own ids (the asset of Photos and which of its files); the answer says what MatPhoto knows of it.
struct BackupKnown: Codable, Equatable, Sendable {
    let asset: String
    let resource: String
    var state: String?
    var mediaId: String?

    init(asset: String, resource: String) {
        self.asset = asset
        self.resource = resource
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
    }

    /// MatPhoto has it (waiting in the import folder, imported, or there already): it is not uploaded.
    var isKnown: Bool { (state ?? "unknown") != "unknown" }

    private enum CodingKeys: String, CodingKey { case asset, resource, state, mediaId }
}

/// The answer to an uploaded file: `waiting` in the import folder, or `there` already (nothing was written).
struct BackupFileAnswer: Decodable, Sendable {
    let state: String
    let path: String?
    let mediaId: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decodeIfPresent(String.self, forKey: .state) ?? "waiting"
        path = try container.decodeIfPresent(String.self, forKey: .path)
        mediaId = try container.decodeLoose(.mediaId)
    }

    private enum CodingKeys: String, CodingKey { case state, path, mediaId }

    var isThereAlready: Bool { state == "there" }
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
    }

    private enum CodingKeys: String, CodingKey { case library, libraryName, path, name, kind, device, deviceName, count, bytes, owned, review, held }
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
        try await backupSend("backup/device", method: "PUT", body: MatClient.encoder.encode(body))
    }

    func setAutoSort(_ on: Bool) async throws -> BackupDevice {
        try await backupSend("backup/device", method: "PATCH", body: MatClient.encoder.encode(["autoSort": on]))
    }

    /// What MatPhoto knows of these files (at most 1000 a call).
    func backupKnown(_ items: [BackupKnown]) async throws -> [BackupKnown] {
        struct Body: Encodable { let items: [BackupKnown] }
        return try await backupSend("backup/known", method: "POST", body: MatClient.encoder.encode(Body(items: items)))
    }

    /// `POST backup/files` with a multipart body (asset, resource, takenDate, modified, file), for the upload session of the system.
    func backupFile(contentType: String) -> URLRequest {
        var request = backupRequest("backup/files", method: "POST")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        return request
    }

    /// Starts the import of what waits in the folder of this device (`import/{token}`); a review of this device left open is reopened instead.
    func sortBackup() async throws -> BackupSort {
        struct Body: Encodable {}
        return try await backupSend("backup/sort", method: "POST", body: MatClient.encoder.encode(Body()))
    }

    /// The import folders of the person with the files waiting in them.
    func importWaiting() async throws -> [ImportWaiting] {
        try await client.get("import/waiting")
    }
}
