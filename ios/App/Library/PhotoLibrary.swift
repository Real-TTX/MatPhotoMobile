import Foundation
import MatKit
import Observation

/// A photo of one library (the app shows all libraries of the account together).
struct PhotoItem: Identifiable, Hashable, Sendable {
    let library: String
    let media: Media

    var id: String { "\(library)/\(media.id)" }
}

/// The photos of one day, newest first.
struct DaySection: Identifiable, Sendable {
    let id: String
    let date: Date?
    let items: [PhotoItem]
}

/// An album (a folder) of a library, with the photos of the folders below it counted in.
struct AlbumEntry: Identifiable, Hashable, Sendable {
    let library: String
    let path: String
    let photoCount: Int

    var id: String { "\(library)/\(path)" }
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var parent: String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}

/// What the app keeps of a library between starts: every photo and album and the revision of the change feed they are from.
struct LibrarySnapshot: Codable, Sendable {
    var revision: Int64 = 0
    var media: [String: Media] = [:]
    var albums: [Album] = []

    /// Takes the changes of the feed: changed and moved photos replace theirs, deleted ones go.
    mutating func apply(_ changes: Changes) {
        for item in changes.items {
            media[item.id] = item
        }

        for id in changes.deleted {
            media.removeValue(forKey: id)
        }

        revision = max(revision, changes.revision)
    }
}

/// What the views show, built from the snapshots off the main thread.
struct LibraryIndex: Sendable {
    var items: [PhotoItem] = []
    var sections: [DaySection] = []
    var albums: [AlbumEntry] = []
    var byAlbum: [String: [PhotoItem]] = [:]

    static func build(_ snapshots: [(library: String, snapshot: LibrarySnapshot)]) -> LibraryIndex {
        var items: [PhotoItem] = []
        var albums: [AlbumEntry] = []
        for (library, snapshot) in snapshots {
            items.append(contentsOf: snapshot.media.values.map { PhotoItem(library: library, media: $0) })
            albums.append(contentsOf: folders(of: library, albums: snapshot.albums))
        }

        // newest first; the same moment by file name, so the order never jumps
        items.sort { a, b in
            a.media.takenDate != b.media.takenDate ? a.media.takenDate > b.media.takenDate : a.media.fileName < b.media.fileName
        }

        var sections: [DaySection] = []
        var byAlbum: [String: [PhotoItem]] = [:]
        var start = 0
        while start < items.count {
            let day = items[start].media.day
            var end = start + 1
            while end < items.count && items[end].media.day == day {
                end += 1
            }

            sections.append(DaySection(id: day, date: Self.dayFormatter.date(from: day), items: Array(items[start..<end])))
            start = end
        }

        for item in items {
            byAlbum["\(item.library)/\(item.media.albumPath)", default: []].append(item)
        }

        albums.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return LibraryIndex(items: items, sections: sections, albums: albums, byAlbum: byAlbum)
    }

    /// Every album and every folder above one (a folder `2024` holding albums is shown even when it has no photos itself), with the photos below counted in.
    static func folders(of library: String, albums: [Album]) -> [AlbumEntry] {
        var counts: [String: Int] = [:]
        for album in albums where !album.path.isEmpty {
            let parts = album.path.split(separator: "/").map(String.init)
            for depth in 1...parts.count {
                counts[parts[0..<depth].joined(separator: "/"), default: 0] += album.photoCount
            }
        }

        return counts.map { AlbumEntry(library: library, path: $0.key, photoCount: $0.value) }
    }

    static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

/// The photos of the account: loaded once page by page, then kept up to date through the change feed of each library, kept on the device between starts.
@MainActor
@Observable
final class PhotoLibrary {
    private(set) var libraries: [Library] = []
    private(set) var index = LibraryIndex()
    private(set) var isSyncing = false
    private(set) var loadedCount = 0
    var error: String?

    /// Set when the server no longer accepts the token (the app was disconnected in MatPhoto).
    private(set) var needsSignIn = false

    @ObservationIgnored private let api: PhotoAPI
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var snapshots: [String: LibrarySnapshot] = [:]
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var restoreTask: Task<Void, Never>?

    init(account: Account) {
        api = account.api
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // one folder per server, named by its address (hashValue changes with every start)
        let name = String(account.server.absoluteString.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        let folder = support.appendingPathComponent("Libraries").appendingPathComponent(name)
        self.folder = folder
        restoreTask = Task { [weak self] in
            let restored = await Task.detached(priority: .userInitiated) { PhotoLibrary.restore(folder) }.value
            self?.take(restored)
        }
    }

    func items(inAlbum album: AlbumEntry) -> [PhotoItem] {
        index.byAlbum[album.id] ?? []
    }

    /// The albums right below a folder ("" = the top) of a library.
    func albums(in library: String, below parent: String) -> [AlbumEntry] {
        index.albums.filter { $0.library == library && $0.parent == parent }
    }

    /// Brings every library up to date; a sync already running is joined.
    func sync() async {
        if let syncTask {
            await syncTask.value
            return
        }

        let task = Task { await runSync() }
        syncTask = task
        await task.value
        syncTask = nil
    }

    /// Forgets what is kept on the device (signing out).
    func forget() {
        try? FileManager.default.removeItem(at: folder)
        snapshots = [:]
        index = LibraryIndex()
        libraries = []
    }

    private func runSync() async {
        await restoreTask?.value
        isSyncing = true
        defer { isSyncing = false }
        do {
            let libraries = try await api.libraries()
            self.libraries = libraries
            for library in libraries {
                var snapshot = snapshots[library.id] ?? LibrarySnapshot()
                if snapshot.revision == 0 {
                    snapshot = try await loadAll(library.id)
                    snapshot.albums = try await api.albums(library.id)
                } else {
                    let changes = try await api.changes(library.id, since: snapshot.revision)
                    snapshot.apply(changes)
                    if !changes.albums.isEmpty {
                        snapshot.albums = try await api.albums(library.id)
                    }
                }

                snapshots[library.id] = snapshot
            }

            // a library the account may no longer see is gone
            let ids = Set(libraries.map(\.id))
            snapshots = snapshots.filter { ids.contains($0.key) }
            error = nil
            await rebuild()
            save()
        } catch let failure as MatAPIError {
            if failure.needsSignIn {
                needsSignIn = true
            }

            error = failure.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Every photo of a library, page by page. The revision is the one of the first page: what changes while the pages are read comes again in the feed.
    private func loadAll(_ library: String) async throws -> LibrarySnapshot {
        var snapshot = LibrarySnapshot()
        var cursor: String?
        var first = true
        repeat {
            let page = try await api.media(library, cursor: cursor)
            if first {
                snapshot.revision = max(page.revision, 1)
                first = false
            }

            for item in page.items {
                snapshot.media[item.id] = item
            }

            loadedCount = snapshots.values.reduce(0) { $0 + $1.media.count } + snapshot.media.count
            cursor = page.next
        } while cursor != nil

        return snapshot
    }

    private func rebuild() async {
        let order = libraries.map(\.id)
        let input = order.compactMap { id in snapshots[id].map { (library: id, snapshot: $0) } }
        index = await Task.detached(priority: .userInitiated) { LibraryIndex.build(input) }.value
        loadedCount = index.items.count
    }

    struct Restored: Sendable {
        var libraries: [Library] = []
        var snapshots: [String: LibrarySnapshot] = [:]
        var index = LibraryIndex()
    }

    /// What was kept on the device, read and indexed off the main thread.
    nonisolated static func restore(_ folder: URL) -> Restored {
        var restored = Restored()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            return restored
        }

        if let data = try? Data(contentsOf: folder.appendingPathComponent("libraries.json")),
           let libraries = try? JSONDecoder().decode([Library].self, from: data) {
            restored.libraries = libraries
        }

        for name in names where name.hasPrefix("library-") && name.hasSuffix(".json") {
            let id = String(name.dropFirst("library-".count).dropLast(".json".count))
            if let data = try? Data(contentsOf: folder.appendingPathComponent(name)), let snapshot = try? JSONDecoder().decode(LibrarySnapshot.self, from: data) {
                restored.snapshots[id] = snapshot
            }
        }

        let snapshots = restored.snapshots
        restored.index = LibraryIndex.build(restored.libraries.compactMap { library in
            snapshots[library.id].map { (library: library.id, snapshot: $0) }
        })
        return restored
    }

    private func take(_ restored: Restored) {
        // a sync that finished first has the newer state
        guard snapshots.isEmpty else {
            return
        }

        libraries = restored.libraries
        snapshots = restored.snapshots
        index = restored.index
        loadedCount = index.items.count
    }

    private func save() {
        let folder = folder
        let snapshots = snapshots
        let libraries = libraries
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var url = folder
            try? url.setResourceValues(excluded)
            if let data = try? JSONEncoder().encode(libraries) {
                try? data.write(to: folder.appendingPathComponent("libraries.json"), options: .atomic)
            }

            for (id, snapshot) in snapshots {
                if let data = try? JSONEncoder().encode(snapshot) {
                    try? data.write(to: folder.appendingPathComponent("library-\(id).json"), options: .atomic)
                }
            }

            // the files of libraries the account no longer sees
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix("library-") && name.hasSuffix(".json") {
                let id = String(name.dropFirst("library-".count).dropLast(".json".count))
                if snapshots[id] == nil {
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
                }
            }
        }
    }
}
