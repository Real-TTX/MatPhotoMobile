import Foundation

/// How the camera roll is backed up (kept in the app group: the share extension takes the same library).
struct BackupSettings: Equatable, Sendable {
    var enabled = false
    var library: String?
    var album = String(localized: "Camera roll")
    var monthly = true
    var includeVideos = true
    var wifiOnly = true
    /// Only what was taken from this moment on; nil = every photo of the iPhone.
    var since: Date?

    private static let key = "backup.settings"

    private struct Stored: Codable {
        var enabled: Bool
        var library: String?
        var album: String
        var monthly: Bool
        var includeVideos: Bool
        var wifiOnly: Bool
        var since: Date?
    }

    static func load() -> BackupSettings {
        guard let data = AppGroup.defaults.data(forKey: key), let stored = try? JSONDecoder().decode(Stored.self, from: data) else {
            return BackupSettings()
        }

        return BackupSettings(enabled: stored.enabled, library: stored.library, album: stored.album, monthly: stored.monthly,
                              includeVideos: stored.includeVideos, wifiOnly: stored.wifiOnly, since: stored.since)
    }

    func save() {
        let stored = Stored(enabled: enabled, library: library, album: album, monthly: monthly, includeVideos: includeVideos, wifiOnly: wifiOnly, since: since)
        if let data = try? JSONEncoder().encode(stored) {
            AppGroup.defaults.set(data, forKey: Self.key)
        }
    }

    static func reset() {
        AppGroup.defaults.removeObject(forKey: key)
    }
}

/// What was backed up already, per server and library: an append-only list (one line per file and per finished photo, cheap to write after every upload),
/// the photos given up on with the reason, and the numbers.
final class BackupLedger: @unchecked Sendable {
    struct Numbers: Codable {
        var uploaded = 0
        var duplicates = 0
        var lastSuccess: Date?
    }

    let folder: URL
    private(set) var units: Set<String> = []
    private(set) var assets: Set<String> = []
    private(set) var skipped: [String: String] = [:]
    private(set) var numbers = Numbers()

    private var log: URL { folder.appendingPathComponent("done.log") }
    private var skippedFile: URL { folder.appendingPathComponent("skipped.json") }
    private var numbersFile: URL { folder.appendingPathComponent("numbers.json") }

    init(server: URL, library: String) {
        let name = String((server.absoluteString + "-" + library).map { $0.isLetter || $0.isNumber ? $0 : "-" })
        folder = AppGroup.container.appendingPathComponent("Backup").appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        load()
    }

    func isDone(asset: String) -> Bool { assets.contains(asset) }
    func isDone(unit: String) -> Bool { units.contains(unit) }

    func markUnit(_ unit: String, duplicate: Bool) {
        guard !units.contains(unit) else {
            return
        }

        units.insert(unit)
        append("u\t\(unit)\n")
        if duplicate {
            numbers.duplicates += 1
        } else {
            numbers.uploaded += 1
        }

        numbers.lastSuccess = Date()
        saveNumbers()
    }

    func markAsset(_ asset: String) {
        guard !assets.contains(asset) else {
            return
        }

        assets.insert(asset)
        append("a\t\(asset)\n")
    }

    func skip(_ asset: String, reason: String) {
        skipped[asset] = reason
        if let data = try? JSONEncoder().encode(skipped) {
            try? data.write(to: skippedFile, options: .atomic)
        }
    }

    /// Tries the photos given up on again.
    func retrySkipped() {
        skipped = [:]
        try? FileManager.default.removeItem(at: skippedFile)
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
            skipped = value
        }

        if let data = try? Data(contentsOf: numbersFile), let value = try? JSONDecoder().decode(Numbers.self, from: data) {
            numbers = value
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
        if let data = try? JSONEncoder().encode(numbers) {
            try? data.write(to: numbersFile, options: .atomic)
        }
    }
}
