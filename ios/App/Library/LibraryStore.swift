import Foundation

/// What the app keeps of the libraries of a MatPhoto between starts: `Application Support/Libraries/<connection>/` with `libraries.json` and a file per
/// library – every photo it has, some 20 MB for tens of thousands.
///
/// Everything below `Libraries` is read, written and deleted one after the other, in the order it was asked for (one queue for all connections): what is
/// written for a connection just removed is deleted right after it, and a connection set up anew never reads what was there before.
final class LibraryStore: @unchecked Sendable {
    /// What was kept.
    struct State: Sendable {
        var libraries: [Library] = []
        var snapshots: [String: LibrarySnapshot] = [:]
    }

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Libraries")
    }

    private static let queue = DispatchQueue(label: "info.schmoldt.matphoto.libraries", qos: .utility)

    let connection: String
    let folder: URL
    /// How many libraries it wrote (on the queue; the tests count them).
    private var written = 0

    /// One folder per connection (two accounts of one server see different photos).
    init(connection: String, in root: URL = LibraryStore.root) {
        self.connection = connection
        folder = root.appendingPathComponent(Self.folderName(of: connection))
    }

    /// The name of the folder of a connection, here and below the pictures (`ImagePipeline`).
    static func folderName(of connection: String) -> String {
        String(connection.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    // MARK: - reading and writing

    /// What was kept. A file that does not open is left out: MatPhoto has everything, that library is loaded again.
    func read() async -> State {
        await withCheckedContinuation { continuation in
            // (the app shows nothing until then)
            Self.queue.async(qos: .userInitiated, flags: .enforceQoS) { continuation.resume(returning: self.kept()) }
        }
    }

    private func kept() -> State {
        var state = State()
        if let data = try? Data(contentsOf: folder.appendingPathComponent("libraries.json")),
           let libraries = try? JSONDecoder().decode([Library].self, from: data) {
            state.libraries = libraries
        }

        for id in keptIDs() {
            if let data = try? Data(contentsOf: file(of: id)), let snapshot = try? JSONDecoder().decode(LibrarySnapshot.self, from: data) {
                state.snapshots[id] = snapshot
            }
        }

        return state
    }

    /// Writes the libraries and the photos of those that changed; the files of libraries not among `all` go (the account no longer sees them).
    func write(_ libraries: [Library], changed: [String: LibrarySnapshot], all: Set<String>) {
        Self.queue.async { [self] in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var url = folder
            try? url.setResourceValues(excluded)
            if let data = try? JSONEncoder().encode(libraries) {
                try? data.write(to: folder.appendingPathComponent("libraries.json"), options: .atomic)
            }

            for (id, snapshot) in changed {
                autoreleasepool {
                    if let data = try? JSONEncoder().encode(snapshot) {
                        try? data.write(to: file(of: id), options: .atomic)
                        written += 1
                    }
                }
            }

            for id in keptIDs() where !all.contains(id) {
                try? FileManager.default.removeItem(at: file(of: id))
            }
        }
    }

    /// When everything asked for until now is on the disk, or gone from it.
    static func settled() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    var writes: Int {
        Self.queue.sync { written }
    }

    private func file(of library: String) -> URL {
        folder.appendingPathComponent("library-\(library).json")
    }

    private func keptIDs() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix("library-") && $0.hasSuffix(".json") }
            .map { String($0.dropFirst("library-".count).dropLast(".json".count)) }
    }

    // MARK: - a connection that is gone

    /// Removes what is kept of a connection.
    static func forget(_ connection: String, in root: URL = LibraryStore.root) {
        let folder = root.appendingPathComponent(folderName(of: connection))
        queue.async { try? FileManager.default.removeItem(at: folder) }
    }

    /// Removes what is kept of any other connection than these. Until December 2026 removing a MatPhoto that was not the one shown left the names, the places and
    /// the texts of its photos here for good.
    static func cleanUp(keeping connections: [String], in root: URL = LibraryStore.root) {
        let kept = Set(connections.map { folderName(of: $0) })
        queue.async {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where !kept.contains(name) {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
            }
        }
    }
}
