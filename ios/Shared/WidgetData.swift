import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// What the app hands its widgets through the app group (`Widgets/` in its container): the photos they may show (`feed.json`) with their pictures
// (`Pictures/`), and the state of the backup (`backup.json`). The widgets read only these files; just a photo of an album the app has not prepared yet is
// fetched by the widget itself (`WidgetPictures.fetch`).

/// A photo a widget may show: enough to find its picture and to open it in the app.
struct WidgetPhoto: Codable, Hashable, Sendable {
    let library: String
    let media: String
    /// `pictureVersion` of the media: a new development is a new picture.
    let version: String
    /// When it was taken, as MatPhoto has it (`2024-07-14T10:22:33`, the local time of the camera).
    let taken: String
    let video: Bool

    var day: String { String(taken.prefix(10)) }
    var year: Int? { Int(taken.prefix(4)) }

    /// The day it was taken (written with `CameraTime.style`).
    var date: Date? { CameraTime.day(taken) }
}

/// The photos of one day of the memories: taken on that day of the year in an earlier year (`exact`), or else in the week around it.
struct MemoryDay: Codable, Hashable, Sendable {
    /// `2026-12-10`: the day the widget shows them on.
    let day: String
    let exact: Bool
    let photos: [WidgetPhoto]
    /// How many photos the day (or week) has, of which `photos` are a few (nil from an app of before 10.12.2026).
    var count: Int? = nil
}

/// An album for the configuration of the photo widget, with a few of its photos (they change once a day).
struct WidgetAlbum: Codable, Hashable, Identifiable, Sendable {
    /// `<library>/<path>`
    let id: String
    let library: String
    let path: String
    /// The name of its library when the MatPhoto has more than one.
    let libraryName: String?
    let count: Int
    let photos: [WidgetPhoto]
    /// The photos at the top of a library are in no folder, so the path has no name: they are in the album of the library, called like it (nil: every other
    /// album, and one of an app of before 22.12.2026).
    var title: String? = nil

    var name: String { title ?? path.split(separator: "/").last.map(String.init) ?? path }
}

/// A named person of MatPhoto, for the configuration of the photo widget (only the name: their photos come with a selection that names them).
struct WidgetPerson: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let count: Int
}

/// A keyword of the photos (the marks) and how many photos have it.
struct WidgetKeyword: Codable, Hashable, Sendable {
    let name: String
    let count: Int
}

/// A list of MatPhoto (a plain or a smart one) for the configuration of the photo widget.
struct WidgetList: Codable, Hashable, Identifiable, Sendable {
    /// `<library>/<list id>`
    let id: String
    let name: String
    let libraryName: String?
    let count: Int
    let smart: Bool
}

/// What a photo widget with "People, albums and more" shows: the photos of ANY of its people, albums, keywords and lists – of all its people together
/// on one photo when `peopleTogether` –, only the favorites among them when `favoritesOnly`. The app makes its photos (`SelectionPhotos`), the widget
/// finds them by the selection itself: ids sorted, so the same choice is the same selection.
struct PhotoSelection: Codable, Hashable, Sendable {
    enum Pick: String, Codable, Sendable {
        /// Some of all of them, others every day.
        case byChance
        /// The newest of them.
        case newest
    }

    var people: [String] = []
    var albums: [String] = []
    var keywords: [String] = []
    var lists: [String] = []
    var peopleTogether = false
    var favoritesOnly = false
    var pick: Pick = .byChance

    init(people: [String] = [], albums: [String] = [], keywords: [String] = [], lists: [String] = [], peopleTogether: Bool = false,
         favoritesOnly: Bool = false, pick: Pick = .byChance) {
        self.people = Array(Set(people)).sorted()
        self.albums = Array(Set(albums)).sorted()
        self.keywords = Array(Set(keywords.map { $0.lowercased() })).sorted()
        self.lists = Array(Set(lists)).sorted()
        // together means something only with two people or more
        self.peopleTogether = peopleTogether && self.people.count > 1
        self.favoritesOnly = favoritesOnly
        self.pick = pick
    }

    /// Nothing chosen: no source and not even the favorites.
    var isEmpty: Bool { people.isEmpty && albums.isEmpty && keywords.isEmpty && lists.isEmpty && !favoritesOnly }

    /// Only the favorites (no source): all of them.
    var hasSources: Bool { !(people.isEmpty && albums.isEmpty && keywords.isEmpty && lists.isEmpty) }
}

/// The photos the app made for a selection: `count` of them match, `photos` are a few that change every day (or the newest).
struct SelectionPhotos: Codable, Hashable, Sendable {
    let selection: PhotoSelection
    let count: Int
    let photos: [WidgetPhoto]
}

/// The photos of the MatPhoto the app shows, for the widgets.
struct PhotoFeed: Codable, Sendable {
    var connection: String
    var connectionName: String
    var updated: Date
    /// Today and the days after (the widget goes on for a week without the app).
    var memories: [MemoryDay]
    var favorites: [WidgetPhoto]
    /// The MatPhoto knows hearts (an older one has none).
    var hasFavorites: Bool
    var random: [WidgetPhoto]
    var albums: [WidgetAlbum]
    /// The named people (nil from an app of before 10.12.2026, empty from a MatPhoto without people).
    var people: [WidgetPerson]? = nil
    var keywords: [WidgetKeyword]? = nil
    var lists: [WidgetList]? = nil
    /// The photos of the selections the widgets on the home screen show.
    var selections: [SelectionPhotos]? = nil

    func memory(on day: String) -> MemoryDay? {
        memories.first { $0.day == day }
    }

    func photos(of selection: PhotoSelection) -> SelectionPhotos? {
        selections?.first { $0.selection == selection }
    }

    /// The picture of a photo of this feed.
    func picture(_ photo: WidgetPhoto) -> URL {
        WidgetStore.picture(connection: connection, photo)
    }
}

/// The state of the backup for the widgets (written by the app whenever it changes).
struct BackupSummary: Codable, Equatable, Sendable {
    struct Target: Codable, Equatable, Sendable {
        let id: String
        let name: String
        let nas: Bool
        /// Photos of the iPhone not there yet; nil while they were not counted.
        var pending: Int?
        let done: Int
        /// Files going now.
        let running: Int
        let lastSuccess: Date?
        /// Why it stopped until the person does something.
        let blocked: String?
        let error: String?
        /// MatPhoto: backed up files waiting in its import folder to be sorted.
        var waiting: Int?
        /// Photos given up on: they are not there (nil: written by an older version).
        var skipped: Int?
        /// The photos in the choice (nil: not counted, or written by an older version). `done` is what went there ever, also of photos deleted since.
        var total: Int?
        /// Files read and not there yet, also those iOS sends only later: the last copies of photos deleted from the iPhone (nil: written by an older version).
        var sending: Int?
        /// Older photos are missing there, and the person went on without them (nil: written by an older version).
        var partial: Bool?
    }

    /// When the photos were counted last (of several targets the one counted longest ago): what is new on the iPhone since is not in it.
    var updated: Date
    /// The app may read the photos of the iPhone.
    var allowed: Bool
    /// It may read only those the person selected (nil: written by an older version).
    var limited: Bool?
    var targets: [Target]

    var pending: Int? {
        let counted = targets.compactMap(\.pending)
        return counted.isEmpty ? nil : counted.max()
    }

    /// The photos given up on, of the target with the most.
    var skipped: Int { targets.compactMap(\.skipped).max() ?? 0 }
    var sending: Int { targets.compactMap(\.sending).reduce(0, +) }
    var isPartial: Bool { targets.contains { $0.partial == true } }
    /// Not one target has a photo in its choice.
    var isEmpty: Bool { targets.allSatisfy { $0.total == 0 } }
    var running: Bool { targets.contains { $0.running > 0 } }
    var lastSuccess: Date? { targets.compactMap(\.lastSuccess).max() }
    var blocked: String? { targets.lazy.compactMap(\.blocked).first }
    var waiting: Int { targets.compactMap(\.waiting).reduce(0, +) }
}

/// The files of the widgets in the app group.
enum WidgetStore {
    static let photoKinds = ["MatPhotoMemories", "MatPhotoPhoto"]
    static let backupKind = "MatPhotoBackup"

    static var folder: URL { AppGroup.container.appendingPathComponent("Widgets", isDirectory: true) }
    static var pictures: URL { folder.appendingPathComponent("Pictures", isDirectory: true) }
    private static var feedFile: URL { folder.appendingPathComponent("feed.json") }
    private static var backupFile: URL { folder.appendingPathComponent("backup.json") }

    static func picture(connection: String, _ photo: WidgetPhoto) -> URL {
        let key = "\(connection)/\(photo.library)/\(photo.media)/\(photo.version)"
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return pictures.appendingPathComponent(hash + ".jpg")
    }

    static func feed() -> PhotoFeed? {
        read(PhotoFeed.self, feedFile)
    }

    static func save(_ feed: PhotoFeed?) {
        write(feed, feedFile)
    }

    static func backup() -> BackupSummary? {
        read(BackupSummary.self, backupFile)
    }

    static func save(_ summary: BackupSummary?) {
        write(summary, backupFile)
    }

    private static func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    private static func write<T: Encodable>(_ value: T?, _ file: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let value else {
            try? FileManager.default.removeItem(at: file)
            return
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(value) {
            try? data.write(to: file, options: .atomic)
        }
    }
}

/// The pictures of the widgets: a preview of MatPhoto made smaller (a large widget is some 1100 px wide) and kept as JPEG.
enum WidgetPictures {
    static let maxPixel: CGFloat = 1024

    /// Keeps the picture `data` at `file`, at most `maxPixel` on the long edge, upright. False when it is no picture.
    @discardableResult
    static func store(_ data: Data, at file: URL) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return false
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return false
        }

        // written in the own folder of the app and only then moved: iOS ends an app it suspends while a file of the app group is open (0xdead10cc)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return false
        }

        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: temporary)
            return false
        }

        try? FileManager.default.removeItem(at: file)
        do {
            try FileManager.default.moveItem(at: temporary, to: file)
            return true
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            return false
        }
    }

    /// Fetches the pictures of `photos` the widget does not have yet from the MatPhoto of the feed (a photo of an album the app has not prepared):
    /// at most `limit`, all of them within `seconds`. The token is the app's, in the keychain of the app group.
    static func fetch(_ photos: [WidgetPhoto], of feed: PhotoFeed, limit: Int = 6, seconds: TimeInterval = 8) async {
        let missing = Array(photos.filter { !FileManager.default.fileExists(atPath: feed.picture($0).path) }.prefix(limit))
        guard !missing.isEmpty, let connection = Connections.all().first(where: { $0.id == feed.connection }),
              let account = Connections.account(connection) else {
            return
        }

        let api = account.api
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = seconds
        configuration.timeoutIntervalForResource = seconds
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        await withTaskGroup(of: Void.self) { group in
            for photo in missing {
                group.addTask {
                    let request = api.picture(photo.library, photo.media, .preview)
                    guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse,
                          http.statusCode == 200, http.value(forHTTPHeaderField: "X-MatPhoto-Picture") != "undeveloped" else {
                        return
                    }

                    store(data, at: feed.picture(photo))
                }
            }
        }
    }
}

/// What a tap on a widget opens in the app: `matphoto://photo?connection=…&library=…&media=…`, `matphoto://backup`.
enum WidgetLink: Hashable, Sendable {
    case photo(connection: String, library: String, media: String)
    case backup

    static let scheme = "matphoto"

    var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case let .photo(connection, library, media):
            components.host = "photo"
            components.queryItems = [URLQueryItem(name: "connection", value: connection), URLQueryItem(name: "library", value: library),
                                     URLQueryItem(name: "media", value: media)]
        case .backup:
            components.host = "backup"
        }

        return components.url!
    }

    init?(_ url: URL) {
        guard url.scheme == Self.scheme, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        let query = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        switch components.host {
        case "photo":
            guard let connection = query["connection"], let library = query["library"], let media = query["media"], !media.isEmpty else {
                return nil
            }

            self = .photo(connection: connection, library: library, media: media)
        case "backup":
            self = .backup
        default:
            return nil
        }
    }

    static func photo(_ photo: WidgetPhoto, in feed: PhotoFeed) -> WidgetLink {
        .photo(connection: feed.connection, library: photo.library, media: photo.media)
    }
}

/// The days of the calendar here (`2024-07-14`, as MatPhoto writes those of its photos: `CameraTime`) and the memories of a day.
enum WidgetDays {
    static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    static func day(_ date: Date) -> String {
        formatter().string(from: date)
    }

    static func date(_ day: String) -> Date? {
        formatter().date(from: day)
    }

    /// How many years lie between a photo and the day it is remembered on (at least 1).
    static func yearsAgo(_ photo: WidgetPhoto, on day: String) -> Int {
        max(1, (Int(day.prefix(4)) ?? 0) - (photo.year ?? 0))
    }
}

/// A choice that stays the same all day and changes the next one: the photos with the smallest hash of the day and their id (FNV-1a, stable between
/// starts – Swift's `Hasher` is not).
enum DailyPick {
    static func hash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }

        return hash
    }

    static func pick<T>(_ items: [T], count: Int, seed: String, id: (T) -> String) -> [T] {
        guard items.count > count else {
            return items.sorted { hash(seed + id($0)) < hash(seed + id($1)) }
        }

        return Array(items.map { (hash(seed + id($0)), $0) }.sorted { $0.0 < $1.0 }.prefix(count).map(\.1))
    }
}
