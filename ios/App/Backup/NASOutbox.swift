import Foundation

/// The files on their way to a NAS, once they were read. The connection breaks off, or iOS ends the app, and meanwhile the person deletes the photo to make
/// room: then the file here is its last copy. It stays, also over a new start of the app, and goes first the next time the NAS is there
/// (`BackupService.sendLastCopies`); one whose photo is still on the iPhone is read again and goes. (MatPhoto: `BackupUploads.keepsBody`.)
///
/// In the app's own container and not in the iCloud backup of the iPhone, as the bodies of the uploads (`BackupOutbox`).
struct NASOutbox {
    /// What a file is: enough to put it onto the NAS without its photo.
    struct Item: Codable, Equatable, Sendable {
        /// The file as it stands in the ledger, the photo it belongs to, and every file of that.
        let key: String
        let asset: String
        let all: [String]
        /// The folder on the NAS, and the name there.
        let folder: String
        let name: String
        /// The name of the file in this folder.
        let file: String
    }

    let folder: URL

    init(target: String) {
        let all = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("NASOutbox", isDirectory: true)
        self.init(folder: all.appendingPathComponent(target, isDirectory: true))
    }

    init(folder: URL) {
        self.folder = folder
    }

    /// Whether a file has to stay: nothing else has the photo. `isThere`: the NAS has the file. `isUnwanted`: it is never backed up by now.
    static func isLastCopy(isThere: Bool, onIPhone: @autoclosure () -> Bool, isUnwanted: @autoclosure () -> Bool = false) -> Bool {
        !isThere && !onIPhone() && !isUnwanted()
    }

    func url(of item: Item) -> URL { folder.appendingPathComponent(item.file) }

    /// Takes over a file that was read, before it goes to the NAS. Answers where it lies now: where it was when that did not work.
    func take(_ file: URL, as item: Item) -> URL {
        do {
            if !FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var folder = folder
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? folder.setResourceValues(values)
            }

            // (the note first: a file without one would lie here for good)
            try JSONEncoder().encode(item).write(to: note(of: item.file), options: .atomic)
            try FileManager.default.moveItem(at: file, to: url(of: item))
            return url(of: item)
        } catch {
            remove(item)
            return file
        }
    }

    /// The files that are here, in the order they came.
    func items() -> [Item] {
        let notes = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == Self.note }
        func date(_ file: URL) -> Date { (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return notes.map { (date($0), $0) }.sorted { ($0.0, $0.1.path) < ($1.0, $1.1.path) }.compactMap { _, file in
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Item.self, from: $0) }
        }.filter { FileManager.default.fileExists(atPath: url(of: $0).path) }
    }

    func remove(_ item: Item) {
        for file in [url(of: item), note(of: item.file)] {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Nothing goes to the target any more: it was switched off or removed.
    func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }

    private static let note = "json"

    private func note(of file: String) -> URL {
        folder.appendingPathComponent(file).appendingPathExtension(Self.note)
    }
}
