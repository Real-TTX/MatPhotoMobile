import Foundation

/// The bodies of the uploads as files: the upload session of the system reads them after the app was left.
///
/// In the app's OWN container, never the app group's. iOS ends an app at once (0xdead10cc) that is suspended with a file of a shared container open – the copy
/// of a video into its body ran on when the iPhone was locked, and the app was gone (9.12.2026). Application Support, not tmp or Caches: iOS empties those
/// when it needs room. Not in the iCloud backup of the iPhone.
enum BackupOutbox {
    static var folder: URL {
        var url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Outbox", isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }

        return url
    }

    /// Where the bodies lay before 9.12.2026: in the app group. Removed once the upload session has no task left that may read one.
    static var shared: URL { AppGroup.container.appendingPathComponent("Outbox", isDirectory: true) }

    static func bytes() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Removes the body of an upload that is over.
    static func remove(_ body: String) {
        for folder in [folder, shared] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(body))
        }
    }

    /// Removes the files nobody reads any more: iOS ended the app while it wrote them. Gigabytes of the iPhone after some large videos, and they count
    /// against what is prepared ahead, down to nothing. `keeping`: the bodies of the uploads on their way, and what is being written now. Whatever changed
    /// since `start`, the start of the app, stays too.
    static func clean(_ folder: URL = BackupOutbox.folder, keeping: Set<String>, olderThan start: Date) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where ["upload", "original"].contains(file.pathExtension) && !keeping.contains(file.lastPathComponent) {
            guard let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, changed < start else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
