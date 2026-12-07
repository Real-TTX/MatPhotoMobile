import Foundation

/// Where the camera roll goes: a library of a MatPhoto, or the folder of a NAS. Several targets may run side by side (MatPhoto and the NAS), each with its own
/// settings, its own record of what is done (`BackupLedger`) and its own status.
struct BackupTarget: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var connectionID: String
    var enabled = true
    /// The library of a MatPhoto (nil for a NAS).
    var library: String?
    /// The album (MatPhoto) or folder (NAS) below which the photos go: `Kamerarolle`.
    var album = String(localized: "Camera roll")
    /// A folder per month below it (`Kamerarolle/2026.12`).
    var monthly = true
    var includeVideos = true
    var wifiOnly = true
    /// Only what was taken from this moment on; nil = every photo of the iPhone.
    var since: Date?

    init(id: String = UUID().uuidString.lowercased(), connectionID: String, library: String? = nil) {
        self.id = id
        self.connectionID = connectionID
        self.library = library
    }

    /// The folder of a photo taken at `date`, below the library or the folder of the NAS.
    func albumPath(for date: Date?, calendar: Calendar = .current) -> String {
        UploadBody.albumPath(base: album, monthly: monthly, date: date, calendar: calendar)
    }
}

/// The targets of the backup, kept in the app group; and the settings that belong to all of them.
enum BackupTargets {
    private static let key = "backup.targets"
    private static let notifyKey = "backup.notify"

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

    static func put(_ target: BackupTarget) {
        var list = all()
        if let index = list.firstIndex(where: { $0.id == target.id }) {
            list[index] = target
        } else {
            list.append(target)
        }

        save(list)
    }

    /// Removes a target and what it remembers.
    static func remove(_ id: String) {
        save(all().filter { $0.id != id })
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

/// What was backed up already to one target: an append-only list (one line per file and per finished photo, cheap to write after every upload), the photos
/// given up on with the reason, and the numbers.
final class BackupLedger: @unchecked Sendable {
    struct Numbers: Codable {
        var uploaded = 0
        var duplicates = 0
        var bytes: Int64 = 0
        var lastSuccess: Date?
    }

    let folder: URL
    private let lock = NSLock()
    private var units: Set<String> = []
    private var assets: Set<String> = []
    private var skippedAssets: [String: String] = [:]
    private var counted = Numbers()

    private var log: URL { folder.appendingPathComponent("done.log") }
    private var skippedFile: URL { folder.appendingPathComponent("skipped.json") }
    private var numbersFile: URL { folder.appendingPathComponent("numbers.json") }

    static func folder(of target: String) -> URL {
        AppGroup.container.appendingPathComponent("Backup").appendingPathComponent(target)
    }

    init(target: String) {
        folder = Self.folder(of: target)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        load()
    }

    var numbers: Numbers { lock.withLock { counted } }
    var skipped: [String: String] { lock.withLock { skippedAssets } }
    var doneAssets: Int { lock.withLock { assets.count } }

    func isDone(asset: String) -> Bool { lock.withLock { assets.contains(asset) } }
    func isDone(unit: String) -> Bool { lock.withLock { units.contains(unit) } }
    func isSkipped(_ asset: String) -> Bool { lock.withLock { skippedAssets[asset] != nil } }

    func markUnit(_ unit: String, duplicate: Bool, bytes: Int64 = 0) {
        lock.withLock {
            guard !units.contains(unit) else {
                return
            }

            units.insert(unit)
            append("u\t\(unit)\n")
            if duplicate {
                counted.duplicates += 1
            } else {
                counted.uploaded += 1
                counted.bytes += bytes
            }

            counted.lastSuccess = Date()
            saveNumbers()
        }
    }

    func markAsset(_ asset: String) {
        lock.withLock {
            guard !assets.contains(asset) else {
                return
            }

            assets.insert(asset)
            append("a\t\(asset)\n")
        }
    }

    func skip(_ asset: String, reason: String) {
        lock.withLock {
            skippedAssets[asset] = reason
            if let data = try? JSONEncoder().encode(skippedAssets) {
                try? data.write(to: skippedFile, options: .atomic)
            }
        }
    }

    /// Tries the photos given up on again.
    func retrySkipped() {
        lock.withLock {
            skippedAssets = [:]
            try? FileManager.default.removeItem(at: skippedFile)
        }
    }

    private func load() {
        if let text = try? String(contentsOf: log, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 1)
                guard parts.count == 2 else { continue }
                if parts[0] == "u" {
                    units.insert(String(parts[1]))
                } else if parts[0] == "a" {
                    assets.insert(String(parts[1]))
                }
            }
        }

        if let data = try? Data(contentsOf: skippedFile), let value = try? JSONDecoder().decode([String: String].self, from: data) {
            skippedAssets = value
        }

        if let data = try? Data(contentsOf: numbersFile), let value = try? JSONDecoder().decode(Numbers.self, from: data) {
            counted = value
        }
    }

    private func append(_ line: String) {
        let data = Data(line.utf8)
        if let handle = try? FileHandle(forWritingTo: log) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: log)
        }
    }

    private func saveNumbers() {
        if let data = try? JSONEncoder().encode(counted) {
            try? data.write(to: numbersFile, options: .atomic)
        }
    }
}
