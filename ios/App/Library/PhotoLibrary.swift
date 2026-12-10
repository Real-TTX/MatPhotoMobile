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

/// A list of a library.
struct ListEntry: Identifiable, Hashable, Sendable {
    let library: String
    let list: PhotoList

    var id: String { "\(library)/\(list.id)" }
}

/// What the app keeps of a library between starts: every photo, album and list and the revision of the change feed they are from.
struct LibrarySnapshot: Codable, Sendable {
    var revision: Int64 = 0
    var media: [String: Media] = [:]
    var albums: [Album] = []
    var lists: [PhotoList] = []
    /// The lists were read once (a snapshot of an older version of the app has none yet).
    var listsLoaded = false
    /// What the app kept of each photo: a snapshot of an older version (without the heart of the account) is loaded again once.
    var schema = LibrarySnapshot.currentSchema

    static let currentSchema = 2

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

extension LibrarySnapshot {
    /// Reads a snapshot – also one an older version of the app kept, without lists.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(revision: try container.decode(Int64.self, forKey: .revision),
                  media: try container.decode([String: Media].self, forKey: .media),
                  albums: try container.decode([Album].self, forKey: .albums),
                  lists: try container.decodeIfPresent([PhotoList].self, forKey: .lists) ?? [],
                  listsLoaded: try container.decodeIfPresent(Bool.self, forKey: .listsLoaded) ?? false,
                  schema: try container.decodeIfPresent(Int.self, forKey: .schema) ?? 1)
    }
}

/// What the views show, built from the snapshots off the main thread.
struct LibraryIndex: Sendable {
    /// Every photo, the rejected ones too (albums, lists and the viewer find them by it).
    var items: [PhotoItem] = []
    /// The timeline: the days of the photos that are not rejected.
    var sections: [DaySection] = []
    /// The rejected photos, newest first (the view Rejected).
    var rejected: [PhotoItem] = []
    var albums: [AlbumEntry] = []
    var byAlbum: [String: [PhotoItem]] = [:]
    var byID: [String: PhotoItem] = [:]
    var lists: [ListEntry] = []

    static func build(_ snapshots: [(library: String, snapshot: LibrarySnapshot)]) -> LibraryIndex {
        var items: [PhotoItem] = []
        var albums: [AlbumEntry] = []
        var lists: [ListEntry] = []
        for (library, snapshot) in snapshots {
            items.append(contentsOf: snapshot.media.values.map { PhotoItem(library: library, media: $0) })
            albums.append(contentsOf: folders(of: library, albums: snapshot.albums))
            lists.append(contentsOf: snapshot.lists.map { ListEntry(library: library, list: $0) })
        }

        sort(&items)
        var byAlbum: [String: [PhotoItem]] = [:]
        var byID: [String: PhotoItem] = [:]
        for item in items {
            byAlbum["\(item.library)/\(item.media.albumPath)", default: []].append(item)
            byID[item.id] = item
        }

        albums.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        lists.sort { $0.list.name.localizedStandardCompare($1.list.name) == .orderedAscending }
        let rejected = items.filter(\.media.isRejected)
        let kept = rejected.isEmpty ? items : items.filter { !$0.media.isRejected }
        return LibraryIndex(items: items, sections: sections(of: kept), rejected: rejected, albums: albums, byAlbum: byAlbum, byID: byID, lists: lists)
    }

    /// The photos without the rejected ones (what the memories show: the favourites, a card of Explore, a person).
    static func memories(_ items: [PhotoItem]) -> [PhotoItem] {
        items.filter { !$0.media.isRejected }
    }

    /// Newest first; the same moment by file name, so the order never jumps.
    static func sort(_ items: inout [PhotoItem]) {
        items.sort { a, b in
            a.media.takenDate != b.media.takenDate ? a.media.takenDate > b.media.takenDate : a.media.fileName < b.media.fileName
        }
    }

    /// The days of photos sorted newest first.
    static func sections(of items: [PhotoItem]) -> [DaySection] {
        var sections: [DaySection] = []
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

        return sections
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

    @ObservationIgnored let api: PhotoAPI
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var snapshots: [String: LibrarySnapshot] = [:]
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    /// Called after the index changed (the widgets take the photos shown from it).
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    init(account: Account) {
        api = account.api
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // one folder per connection (two accounts of one server see different photos)
        let name = String(account.connectionID.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        let folder = support.appendingPathComponent("Libraries").appendingPathComponent(name)
        self.folder = folder
        restoreTask = Task { [weak self] in
            let restored = await Task.detached(priority: .userInitiated) { PhotoLibrary.restore(folder) }.value
            self?.take(restored)
        }
    }

    /// The library the app shows (`nil`: all of them together). Kept between starts.
    private(set) var filter: String? = UserDefaults.standard.string(forKey: PhotoLibrary.filterKey)

    nonisolated static let filterKey = "library.filter"

    /// The libraries the views show: the chosen one, or all.
    var shownLibraries: [Library] {
        libraries.filter { filter == nil || $0.id == filter }
    }

    /// The name the views put in their title for the chosen library (nil: all are shown).
    var filterName: String? {
        filter.flatMap { id in libraries.first { $0.id == id }?.name }
    }

    func choose(_ library: String?) {
        guard library != filter else { return }
        filter = library
        UserDefaults.standard.set(library, forKey: Self.filterKey)
        Task { await rebuild() }
    }

    func canWrite(_ library: String) -> Bool {
        libraries.first { $0.id == library }?.canWrite ?? false
    }

    /// The photo as the library has it now (after a change of its marks, a move …); nil when it is gone.
    func current(_ item: PhotoItem) -> PhotoItem? {
        index.byID[item.id]
    }

    func items(inAlbum album: AlbumEntry) -> [PhotoItem] {
        index.byAlbum[album.id] ?? []
    }

    /// The photos of a list: a plain list in its order, a smart list by its filter.
    func items(inList entry: ListEntry) -> [PhotoItem] {
        if let filter = entry.list.smartFilter {
            return index.items.filter { $0.library == entry.library && filter.matches($0.media) }
        }

        return entry.list.mediaIds.compactMap { index.byID["\(entry.library)/\($0)"] }
    }

    /// The photos of an answer of explore or of a person, as the library has them (those of a library not shown are left out).
    func items(_ refs: [MediaRef]) -> [PhotoItem] {
        refs.compactMap { index.byID[$0.key] }
    }

    /// The photos with the heart of the account, newest first – not the rejected ones (a heart on a rejected photo stays, it just shows nowhere here).
    var favorites: [PhotoItem] {
        index.items.filter { $0.media.favorite == true && !$0.media.isRejected }
    }

    /// Whether the MatPhoto knows hearts (a photo of an older one has no `favorite`).
    var hasFavorites: Bool {
        index.items.first?.media.favorite != nil
    }

    /// The list as the library has it now (after a change).
    func current(_ entry: ListEntry) -> ListEntry? {
        index.lists.first { $0.id == entry.id }
    }

    // ---- changes ----

    func setMarks(_ item: PhotoItem, _ marks: Marks) async throws {
        let media = try await api.setMarks(item.library, item.media.id, marks)
        await take([media], in: item.library)
    }

    /// Rejects a photo or takes the rejection away (`PUT …/marks` with every other mark as the library has it now).
    func setRejected(_ item: PhotoItem, _ rejected: Bool) async throws {
        let item = current(item) ?? item
        var marks = item.media.marks ?? Marks()
        guard marks.isRejected != rejected else { return }
        marks.setRejected(rejected)
        try await setMarks(item, marks)
    }

    func setFavorite(_ item: PhotoItem, _ favorite: Bool) async throws {
        let media = try await api.setFavorite(item.library, item.media.id, favorite)
        await take([media], in: item.library)
    }

    /// Moves photos into an album of their library (photos of several libraries each into the album of that path in theirs).
    func move(_ items: [PhotoItem], to albumPath: String) async throws {
        for (library, group) in Dictionary(grouping: items, by: \.library) {
            let moved = try await api.move(library, ids: group.map(\.media.id), to: albumPath)
            await take(moved, in: library)
        }

        await sync()
    }

    /// Moves photos of one library into an album of it – made first when it is not there (a new name typed in the picker).
    func move(_ items: [PhotoItem], toAlbum path: String, in library: String) async throws {
        if !index.albums.contains(where: { $0.library == library && $0.path == path }) {
            do {
                try await api.createAlbum(library, path: path)
            } catch let failure as MatAPIError where failure.status == 409 {
                // made meanwhile (by another device): it is there
            }
        }

        try await move(items, to: path)
        try await refreshAlbums(library)
    }

    func trash(_ items: [PhotoItem]) async throws {
        for (library, group) in Dictionary(grouping: items, by: \.library) {
            try await api.trash(library, ids: group.map(\.media.id))
            for item in group {
                snapshots[library]?.media.removeValue(forKey: item.media.id)
            }
        }

        await rebuild()
        save()
        await sync()
    }

    func createAlbum(in library: String, path: String) async throws {
        try await api.createAlbum(library, path: path)
        try await refreshAlbums(library)
    }

    func renameAlbum(_ album: AlbumEntry, to newPath: String) async throws {
        try await api.renameAlbum(album.library, path: album.path, to: newPath)
        await sync()
        try await refreshAlbums(album.library)
    }

    func trashAlbum(_ album: AlbumEntry) async throws {
        try await api.trashAlbum(album.library, path: album.path)
        await sync()
        try await refreshAlbums(album.library)
    }

    /// Makes a list or saves a changed one.
    func saveList(_ list: PhotoList, in library: String) async throws {
        try await api.saveList(library, list)
        var lists = snapshots[library]?.lists ?? []
        if let index = lists.firstIndex(where: { $0.id == list.id }) {
            lists[index] = list
        } else {
            lists.append(list)
        }

        snapshots[library]?.lists = lists
        await rebuild()
        save()
    }

    func deleteList(_ entry: ListEntry) async throws {
        try await api.deleteList(entry.library, id: entry.list.id)
        snapshots[entry.library]?.lists.removeAll { $0.id == entry.list.id }
        await rebuild()
        save()
    }

    /// Puts photos on a plain list (those it has already stay where they are).
    func add(_ items: [PhotoItem], to entry: ListEntry) async throws {
        var list = entry.list
        let ids = items.filter { $0.library == entry.library }.map(\.media.id)
        list.mediaIds += ids.filter { !list.mediaIds.contains($0) }
        try await saveList(list, in: entry.library)
    }

    func remove(_ items: [PhotoItem], from entry: ListEntry) async throws {
        var list = entry.list
        let ids = Set(items.map(\.media.id))
        list.mediaIds.removeAll { ids.contains($0) }
        try await saveList(list, in: entry.library)
    }

    func trashItems(of library: String) async throws -> [TrashItem] {
        try await api.trashItems(library)
    }

    func restore(_ ids: [String], in library: String) async throws {
        let restored = try await api.restore(library, ids: ids)
        await take(restored, in: library)
        await sync()
    }

    func emptyTrash(of library: String) async throws {
        try await api.emptyTrash(library)
    }

    private func take(_ media: [Media], in library: String) async {
        for item in media {
            snapshots[library]?.media[item.id] = item
        }

        await rebuild()
        save()
    }

    private func refreshAlbums(_ library: String) async throws {
        snapshots[library]?.albums = try await api.albums(library)
        await rebuild()
        save()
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
                if snapshot.schema < LibrarySnapshot.currentSchema {
                    snapshot = LibrarySnapshot()
                }
                var listsChanged = !snapshot.listsLoaded
                if snapshot.revision == 0 {
                    snapshot = try await loadAll(library.id)
                    snapshot.albums = try await api.albums(library.id)
                    listsChanged = true
                } else {
                    let changes = try await api.changes(library.id, since: snapshot.revision)
                    snapshot.apply(changes)
                    // the feed names albums new, renamed, moved or counted again; deleted photos may have emptied one
                    if !changes.albums.isEmpty || !changes.deleted.isEmpty {
                        snapshot.albums = try await api.albums(library.id)
                    }

                    listsChanged = listsChanged || changes.collectionsChanged == true
                }

                if listsChanged {
                    do {
                        snapshot.lists = try await api.lists(library.id)
                        snapshot.listsLoaded = true
                    } catch let failure as MatAPIError where failure.needsSignIn {
                        throw failure
                    } catch let failure as MatAPIError where failure.status == 404 {
                        // a MatPhoto without lists in its API
                        snapshot.listsLoaded = true
                    } catch {
                        // the photos count more than the lists: they are asked for again at the next sync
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
        if let filter, !libraries.isEmpty, !libraries.contains(where: { $0.id == filter }) {
            // the chosen library is gone (or may no longer be seen): all again
            self.filter = nil
            UserDefaults.standard.removeObject(forKey: Self.filterKey)
        }

        let order = shownLibraries.map(\.id)
        let input = order.compactMap { id in snapshots[id].map { (library: id, snapshot: $0) } }
        index = await Task.detached(priority: .userInitiated) { LibraryIndex.build(input) }.value
        loadedCount = index.items.count
        onChange?()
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
        let filter = UserDefaults.standard.string(forKey: filterKey)
        let shown = restored.libraries.filter { filter == nil || $0.id == filter }
        restored.index = LibraryIndex.build((shown.isEmpty ? restored.libraries : shown).compactMap { library in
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
        onChange?()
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
