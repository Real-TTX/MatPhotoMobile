import Foundation
import Photos

/// Where the photos of this iPhone go: this device in a library of a MatPhoto (its import folder: MatPhoto's backup of devices), or the folder of a NAS.
/// Several targets may run side by side, each with its own choice of what is backed up, its own record of what is done (`BackupLedger`) and its own status.
struct BackupTarget: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var connectionID: String
    var enabled = true
    /// The library of a MatPhoto whose import folder takes the photos (nil for a NAS).
    var library: String?
    /// Its name, as last read: the list says it at once, also while another MatPhoto is shown or without a connection.
    var libraryName: String?
    /// Version 0.2 put the photos into an album (`Kamerarolle`, a folder per month); kept only to read older settings.
    var album = String(localized: "Camera roll")
    var monthly = true
    /// The albums of the iPhone that are backed up (their local identifiers); empty = every photo and video.
    var albums: [String] = []
    var includeVideos = true
    var includeScreenshots = true
    var wifiOnly = true
    /// Only what was taken from this moment on; nil = every photo of the iPhone.
    var since: Date?

    init(id: String = UUID().uuidString.lowercased(), connectionID: String, library: String? = nil) {
        self.id = id
        self.connectionID = connectionID
        self.library = library
    }

    /// The folder of a photo taken at `date` below the folder of a NAS: `Imports/Backup iPhone/2026/2026.12` – the layout of MatPhoto's import folders, so
    /// the folder of the NAS is sorted into albums by MatPhoto on a computer.
    func nasPath(for date: Date?, device: String = DeviceIdentity.name, calendar: Calendar = .folders) -> String {
        let root = "Imports/" + DeviceIdentity.folderName("Backup \(device)")
        guard let date else {
            return root
        }

        let parts = calendar.dateComponents([.year, .month], from: date)
        let year = String(format: "%04d", parts.year ?? 0)
        return "\(root)/\(year)/\(year).\(String(format: "%02d", parts.month ?? 0))"
    }

    /// What MatPhoto keeps of this device: its name, the library, what it backs up (the albums by their names in Photos) and what it never backs up.
    func deviceBody(albumNames: [String], notBackedUp: NotBackedUp = NotBackedUp.load()) -> BackupDeviceBody {
        BackupDeviceBody(name: DeviceIdentity.name, library: library ?? "",
                         selection: .init(albums: albums.isEmpty && albumNames.isEmpty ? nil : albumNames, videos: includeVideos,
                                          screenshots: includeScreenshots, since: since.map { ISO8601DateFormatter().string(from: $0) }, wifiOnly: wifiOnly,
                                          notBackedUp: .init(albums: notBackedUp.albumNames(), photos: Array(notBackedUp.photos.prefix(NotBackedUp.maxSent)),
                                                             photoCount: notBackedUp.photos.count)))
    }

    /// The names of the albums chosen, as Photos shows them (of those that are there).
    func albumNames() -> [String] {
        let titles = AlbumChoice.titles(of: albums)
        return albums.compactMap { titles[$0] }
    }
}

extension BackupTarget {
    /// Every field may be missing in a setting of an older version.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        connectionID = try container.decode(String.self, forKey: .connectionID)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        library = try container.decodeIfPresent(String.self, forKey: .library)
        libraryName = try container.decodeIfPresent(String.self, forKey: .libraryName)
        album = try container.decodeIfPresent(String.self, forKey: .album) ?? String(localized: "Camera roll")
        monthly = try container.decodeIfPresent(Bool.self, forKey: .monthly) ?? true
        albums = try container.decodeIfPresent([String].self, forKey: .albums) ?? []
        includeVideos = try container.decodeIfPresent(Bool.self, forKey: .includeVideos) ?? true
        includeScreenshots = try container.decodeIfPresent(Bool.self, forKey: .includeScreenshots) ?? true
        wifiOnly = try container.decodeIfPresent(Bool.self, forKey: .wifiOnly) ?? true
        since = try container.decodeIfPresent(Date.self, forKey: .since)
    }
}

/// What this iPhone never backs up, for every target (MatPhoto docs/INBOX-RULES.md, step 2): albums of Photos ("Nicht sichern aus Album …") and single photos
/// ("Nicht sichern"), by their local identifiers, kept in the app group. Photos hidden in Photos are never backed up anyway (they are never fetched).
/// A photo backed up before stays where it went.
struct NotBackedUp: Codable, Equatable, Sendable {
    /// The albums of Photos whose photos are never backed up.
    var albums: [String] = []
    /// Single photos never backed up, the newest mark first.
    var photos: [String] = []

    /// The most photo ids MatPhoto keeps in the device's selection.
    static let maxSent = 5000

    private static let key = "backup.notBackedUp"

    static func load() -> NotBackedUp {
        guard let data = AppGroup.defaults.data(forKey: key), let stored = try? JSONDecoder().decode(NotBackedUp.self, from: data) else { return NotBackedUp() }
        return stored
    }

    static func save(_ value: NotBackedUp) {
        if let data = try? JSONEncoder().encode(value) {
            AppGroup.defaults.set(data, forKey: key)
        }
    }

    var isEmpty: Bool { albums.isEmpty && photos.isEmpty }

    func contains(photo id: String) -> Bool { photos.contains(id) }

    /// Marks a photo (or takes the mark away); the newest mark first.
    mutating func toggle(photo id: String) {
        if let index = photos.firstIndex(of: id) {
            photos.remove(at: index)
        } else {
            photos.insert(id, at: 0)
        }
    }

    /// Every photo never backed up: the ones marked and those in the albums chosen (read from Photos now: an album changes).
    func assetIDs() -> Set<String> {
        var ids = Set(photos)
        guard !albums.isEmpty else { return ids }
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: albums, options: nil).enumerateObjects { collection, _, _ in
            PHAsset.fetchAssets(in: collection, options: nil).enumerateObjects { asset, _, _ in
                ids.insert(asset.localIdentifier)
            }
        }

        return ids
    }

    /// The names of the albums, as Photos shows them (MatPhoto shows them in Settings → Geräte).
    func albumNames() -> [String] {
        let titles = AlbumChoice.titles(of: albums)
        return albums.compactMap { titles[$0] }
    }
}

/// The targets of the backup, kept in the app group; and the settings that belong to all of them.
enum BackupTargets {
    private static let key = "backup.targets"
    private static let notifyKey = "backup.notify"
    private static let turboKey = "backup.turbo"
    private static let liveActivityKey = "backup.liveActivity"
    /// The pages change the list, and the backup when it finds an album again: one after the other, or one of the changes is lost.
    private static let lock = NSLock()

    static func all() -> [BackupTarget] {
        migrate()
        var list: [BackupTarget] = []
        if let data = AppGroup.defaults.data(forKey: key), let stored = try? JSONDecoder().decode([BackupTarget].self, from: data) {
            list = stored
        }

        #if DEBUG
        // tests back up onto the NAS of the test stack (MATPHOTO_NAS_BACKUP=1) and into a library of the test MatPhoto (MATPHOTO_BACKUP_LIBRARY=<id>)
        let environment = ProcessInfo.processInfo.environment
        // (a target of the test connections kept by an earlier run – also one switched off – is replaced by the one of the test)
        if environment["MATPHOTO_NAS_BACKUP"] == "1" {
            var target = BackupTarget(id: "test-nas-target", connectionID: Connections.testNASID)
            target.wifiOnly = false
            list.removeAll { $0.connectionID == Connections.testNASID }
            list.append(target)
        }

        if let library = environment["MATPHOTO_BACKUP_LIBRARY"], !library.isEmpty {
            var target = BackupTarget(id: "test-matphoto-target", connectionID: Connections.testMatPhotoID, library: library)
            target.wifiOnly = false
            // (the name of its library as the app has learned it)
            target.libraryName = list.first { $0.id == target.id && $0.library == library }?.libraryName
            list.removeAll { $0.connectionID == Connections.testMatPhotoID }
            list.insert(target, at: 0)
        }

        // `build.sh run`: kept, like the test connections (MATPHOTO_KEEP=1)
        if environment["MATPHOTO_KEEP"] == "1", environment["MATPHOTO_NAS_BACKUP"] == "1" || environment["MATPHOTO_BACKUP_LIBRARY"] != nil {
            save(list)
        }
        #endif

        // a target of a connection that is gone goes with it
        let connections = Set(Connections.all().map(\.id))
        return list.filter { connections.contains($0.connectionID) }
    }

    static func save(_ list: [BackupTarget]) {
        if let data = try? JSONEncoder().encode(list) {
            AppGroup.defaults.set(data, forKey: key)
        }
    }

    private static func change(_ work: (inout [BackupTarget]) -> Void) {
        lock.withLock {
            var list = all()
            work(&list)
            save(list)
        }
    }

    static func put(_ target: BackupTarget) {
        change { list in
            if let index = list.firstIndex(where: { $0.id == target.id }) {
                list[index] = target
            } else {
                list.append(target)
            }
        }
    }

    /// An album of Photos goes on under another identifier (`AlbumChoice.refound`: old → new).
    static func replace(albums refound: [String: String]) {
        change { list in
            for index in list.indices {
                list[index].albums = list[index].albums.map { refound[$0] ?? $0 }
            }
        }
    }

    /// A MatPhoto told the names of its libraries: the targets in them keep them. Only of that MatPhoto – the ids are mere numbers, "2" is another library in the
    /// next one.
    static func name(_ libraries: [Library], of connection: String) {
        let list = all()
        guard named(list, libraries, of: connection) != list else { return }
        change { $0 = named($0, libraries, of: connection) }
    }

    static func named(_ list: [BackupTarget], _ libraries: [Library], of connection: String) -> [BackupTarget] {
        list.map { target in
            guard target.connectionID == connection, let name = libraries.first(where: { $0.id == target.library })?.name else { return target }
            var target = target
            target.libraryName = name
            return target
        }
    }

    /// Removes a target and what it remembers.
    static func remove(_ id: String) {
        change { list in list.removeAll { $0.id == id } }
        try? FileManager.default.removeItem(at: BackupLedger.folder(of: id))
    }

    /// The targets of a connection go when it goes.
    static func removeAll(of connectionID: String) {
        for target in all() where target.connectionID == connectionID {
            remove(target.id)
        }
    }

    /// A message after a backup in the background ("23 photos backed up").
    static var notify: Bool {
        get { AppGroup.defaults.bool(forKey: notifyKey) }
        set { AppGroup.defaults.set(newValue, forKey: notifyKey) }
    }

    /// Turbo: everything the free space allows is handed to the upload of iOS at once (`BackupService.turboFiles`), which uploads it several files at a
    /// time while MatPhoto sleeps – also after the app was left. Off: `aheadFiles` ahead while the app is open, a few in a wake of the session.
    static var turbo: Bool {
        get { AppGroup.defaults.bool(forKey: turboKey) }
        set { AppGroup.defaults.set(newValue, forKey: turboKey) }
    }

    /// The backup as a Live Activity (`BackupLiveActivity`); on unless switched off.
    static var liveActivity: Bool {
        get { AppGroup.defaults.object(forKey: liveActivityKey) as? Bool ?? true }
        set { AppGroup.defaults.set(newValue, forKey: liveActivityKey) }
    }

    /// Version 0.1 had one backup into one library: it becomes the first target, and what it did stays done.
    private static func migrate() {
        let defaults = AppGroup.defaults
        guard defaults.data(forKey: key) == nil, let data = defaults.data(forKey: "backup.settings") else {
            return
        }

        struct Old: Codable {
            var enabled: Bool
            var library: String?
            var album: String
            var monthly: Bool
            var includeVideos: Bool
            var wifiOnly: Bool
            var since: Date?
        }

        defer { defaults.removeObject(forKey: "backup.settings") }
        guard let old = try? JSONDecoder().decode(Old.self, from: data), let library = old.library,
              let connection = Connections.all().first(where: { $0.kind == .matphoto }), let server = connection.server else {
            return
        }

        var target = BackupTarget(connectionID: connection.id, library: library)
        target.enabled = old.enabled
        target.album = old.album
        target.monthly = old.monthly
        target.includeVideos = old.includeVideos
        target.wifiOnly = old.wifiOnly
        target.since = old.since
        let name = String((server + "-" + library).map { $0.isLetter || $0.isNumber ? $0 : "-" })
        let oldFolder = AppGroup.container.appendingPathComponent("Backup").appendingPathComponent(name)
        try? FileManager.default.moveItem(at: oldFolder, to: BackupLedger.folder(of: target.id))
        save([target])
    }
}
