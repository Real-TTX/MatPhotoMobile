import Foundation
import MatKit
import Observation

/// A photo of one library (the app shows all libraries of the account together). Its facts lie in the memory once, however many days, albums and views it
/// is in: half a kilobyte each, copied four times for every heart, were hundreds of MB in a library of tens of thousands.
struct PhotoItem: Identifiable, Hashable, Sendable {
    private let record: Record

    init(library: String, media: Media) {
        record = Record(library: library, media: media)
    }

    var id: String { record.id }
    var library: String { record.library }
    var media: Media { record.media }

    static func == (a: PhotoItem, b: PhotoItem) -> Bool {
        a.record === b.record || (a.record.id == b.record.id && a.record.media == b.record.media)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(record.id)
    }

    private final class Record: Sendable {
        let id: String
        let library: String
        let media: Media

        init(library: String, media: Media) {
            id = "\(library)/\(media.id)"
            self.library = library
            self.media = media
        }
    }
}

/// The photos of one day, newest first.
struct DaySection: Identifiable, Sendable {
    /// `2026-12-24`
    let id: String
    /// Written with `CameraTime.style`.
    let date: Date?
    let items: [PhotoItem]
}

/// An album (a folder) of a library, with the photos of the folders below it counted in.
struct AlbumEntry: Identifiable, Hashable, Sendable {
    let library: String
    let path: String
    let photoCount: Int
    /// False: a folder that only holds albums ("2024"). To MatPhoto it is none itself, and can neither be renamed nor go into the trash.
    var isAlbum = true

    /// The photos right in the folder of the library, in no album of their own. MatPhoto calls that album like the library (`PhotoLibrary.name(of:)`), and it
    /// stays what it is and where it is.
    var isTop: Bool { path.isEmpty }

    var id: String { "\(library)/\(path)" }
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var parent: String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}

extension AlbumPath {
    /// The path of `album` under a new name, in the folder it is in (whose own name stays as it is, whatever it is). The name it has gives the path it has.
    static func sibling(of album: AlbumEntry, named name: String) -> String {
        guard name.trimmingCharacters(in: .whitespaces) != album.name else { return album.path }
        let name = named(name)
        return album.parent.isEmpty ? name : "\(album.parent)/\(name)"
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
    /// What the app kept of each photo: a snapshot of an older version is loaded again once (1: without the heart of the account; 2: without what was cut off a
    /// video, muted or turned).
    var schema = LibrarySnapshot.currentSchema

    static let currentSchema = 3

    /// Takes the changes of the feed: changed and moved photos replace theirs, deleted ones go. Those in `except` stay as they are.
    mutating func apply(_ changes: Changes, except: Set<String> = []) {
        for item in changes.items where !except.contains(item.id) {
            media[item.id] = item
        }

        for id in changes.deleted where !except.contains(id) {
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
    /// The photos of the smart lists and the favourites.
    var choices = LibraryChoices()

    /// `elsewhere`: the libraries that are not shown (their favourites are).
    static func build(_ snapshots: [(library: String, snapshot: LibrarySnapshot)],
                      elsewhere: [(library: String, snapshot: LibrarySnapshot)] = []) -> LibraryIndex {
        var items: [PhotoItem] = []
        var albums: [AlbumEntry] = []
        for (library, snapshot) in snapshots {
            items.append(contentsOf: snapshot.media.values.map { PhotoItem(library: library, media: $0) })
            albums.append(contentsOf: folders(of: library, albums: snapshot.albums))
        }

        sort(&items)
        var byAlbum: [String: [PhotoItem]] = [:]
        var byID: [String: PhotoItem] = [:]
        for item in items {
            byAlbum["\(item.library)/\(item.media.albumPath)", default: []].append(item)
            byID[item.id] = item
        }

        sort(&albums)
        let rejected = items.filter(\.media.isRejected)
        let kept = rejected.isEmpty ? items : items.filter { !$0.media.isRejected }
        let lists = lists(of: snapshots)
        return LibraryIndex(items: items, sections: sections(of: kept), rejected: rejected, albums: albums, byAlbum: byAlbum, byID: byID, lists: lists,
                            choices: LibraryChoices(items: items, lists: lists, elsewhere: elsewhere))
    }

    static func lists(of snapshots: [(library: String, snapshot: LibrarySnapshot)]) -> [ListEntry] {
        snapshots.flatMap { library, snapshot in snapshot.lists.map { ListEntry(library: library, list: $0) } }
            .sorted { $0.list.name.localizedStandardCompare($1.list.name) == .orderedAscending }
    }

    /// Exchanges a photo where it stands – a heart, a star, a title: nothing is sorted or counted again. False (and nothing is changed): it belongs somewhere
    /// else now (another date, file name or album, a rejection) or is not here, and the index has to be built.
    mutating func replace(_ item: PhotoItem) -> Bool {
        guard let old = byID[item.id], old.media.takenDate == item.media.takenDate, old.media.fileName == item.media.fileName,
              old.media.albumPath == item.media.albumPath, old.media.isRejected == item.media.isRejected,
              let place = Self.place(of: item, in: items) else {
            return false
        }

        items[place] = item
        byID[item.id] = item
        choices.replace(item)
        let album = "\(item.library)/\(item.media.albumPath)"
        if let place = byAlbum[album].flatMap({ Self.place(of: item, in: $0) }) {
            byAlbum[album]?[place] = item
        }

        if item.media.isRejected {
            if let place = Self.place(of: item, in: rejected) {
                rejected[place] = item
            }
        } else if let day = sections.firstIndex(where: { $0.id == item.media.day }), let place = Self.place(of: item, in: sections[day].items) {
            var photos = sections[day].items
            photos[place] = item
            sections[day] = DaySection(id: sections[day].id, date: sections[day].date, items: photos)
        }

        return true
    }

    /// Where a photo stands among sorted ones.
    private static func place(of item: PhotoItem, in items: [PhotoItem]) -> Int? {
        let place = lowerBound(of: item, in: items)
        return place < items.count && items[place].id == item.id ? place : nil
    }

    /// Where it stands or would stand.
    static func lowerBound(of item: PhotoItem, in items: [PhotoItem]) -> Int {
        var low = 0
        var high = items.count
        while low < high {
            let middle = (low + high) / 2
            if precedes(items[middle], item) {
                low = middle + 1
            } else {
                high = middle
            }
        }

        return low
    }

    /// The photos without the rejected ones (what the memories show: the favourites, a card of Explore, a person).
    static func memories(_ items: [PhotoItem]) -> [PhotoItem] {
        items.filter { !$0.media.isRejected }
    }

    /// Newest first; the same moment by file name, the same file name by its id, so the order never jumps.
    static func sort(_ items: inout [PhotoItem]) {
        items.sort(by: precedes)
    }

    private static func precedes(_ a: PhotoItem, _ b: PhotoItem) -> Bool {
        if a.media.takenDate != b.media.takenDate { return a.media.takenDate > b.media.takenDate }
        if a.media.fileName != b.media.fileName { return a.media.fileName < b.media.fileName }
        return a.id < b.id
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

            sections.append(DaySection(id: day, date: CameraTime.day(day), items: Array(items[start..<end])))
            start = end
        }

        return sections
    }

    /// Every album and every folder above one (a folder `2024` holding albums is shown even when it has no photos itself), with the photos below counted in –
    /// and the album of the photos at the top of the library, when there are any (MatPhoto also names it without).
    static func folders(of library: String, albums: [Album]) -> [AlbumEntry] {
        var counts: [String: Int] = [:]
        for album in albums where !album.path.isEmpty {
            let parts = album.path.split(separator: "/").map(String.init)
            // (a path without a name in it, "/", has no parts and is no folder)
            for last in parts.indices {
                counts[parts[0...last].joined(separator: "/"), default: 0] += album.photoCount
            }
        }

        let own = Set(albums.map(\.path))
        let top = albums.filter { $0.path.isEmpty && $0.photoCount > 0 }.map { AlbumEntry(library: library, path: "", photoCount: $0.photoCount) }
        return top + counts.map { AlbumEntry(library: library, path: $0.key, photoCount: $0.value, isAlbum: own.contains($0.key)) }
    }

    /// The order of albums: the newest first (`AlbumOrder`).
    static func sort(_ albums: inout [AlbumEntry]) {
        albums = AlbumOrder.sorted(albums, path: \.path)
    }
}

/// How far a change of many photos is ("300 of 800").
struct WorkProgress: Equatable, Sendable {
    let done: Int
    let total: Int
}

/// Some of many photos did not make it.
struct WorkLeft: LocalizedError, Equatable {
    /// Those left (the ids of their `PhotoItem`s).
    let photos: Set<String>
    let total: Int
    /// What the last of them failed for, in the words for the person.
    let reason: String?

    var errorDescription: String? {
        [String(localized: "Still left: \(photos.count) of \(total) photos."), reason].compactMap { $0 }.joined(separator: " ")
    }
}

/// Files the storage did not delete when the trash was emptied.
struct TrashLeft: LocalizedError, Equatable {
    let count: Int

    /// Those of the trash before that are in it after; one put there meanwhile is none of them.
    init(of before: [TrashItem], in after: [TrashItem]) {
        let there = Set(after.map(\.id))
        count = before.filter { there.contains($0.id) }.count
    }

    var errorDescription: String? { String(localized: "MatPhoto could not delete \(count) files.") }
}

/// A list that is gone in MatPhoto (deleted elsewhere): saving it would make it again.
struct ListGone: LocalizedError {
    var errorDescription: String? { String(localized: "This list no longer exists.") }
}

/// The name of a list someone else shares stayed as it was: MatPhoto takes from others what is on it, no more.
struct ListOfSomeoneElse: LocalizedError {
    var errorDescription: String? { String(localized: "Only the person who made the list can rename it.") }
}

/// The photos of the account: loaded once page by page, then kept up to date through the change feed of each library, kept on the device between starts.
///
/// What is changed here goes to MatPhoto first, then into the library. A sync takes MatPhoto's answers over in one go, never over something changed here
/// meanwhile.
@MainActor
@Observable
final class PhotoLibrary {
    private(set) var libraries: [Library] = []
    private(set) var index = LibraryIndex()
    private(set) var isSyncing = false
    private(set) var loadedCount = 0
    var error: String?

    /// The libraries whose photos the index was built with: only of these it is known that there is nothing.
    private var known: Set<String> = []
    /// MatPhoto answered a sync to its end, so there may really be no library.
    private var hasSynced = false

    /// Why a page has nothing to show.
    enum Emptiness: Equatable {
        case loading
        case failed(String)
        case empty
    }

    /// What a page says that has nothing to show. It is empty only once the photos of every library it shows are known, from the iPhone or from MatPhoto.
    var emptiness: Emptiness {
        let shown = shownLibraries
        if !shown.isEmpty && shown.allSatisfy({ known.contains($0.id) }) { return .empty }
        if isSyncing { return .loading }
        if let error { return .failed(error) }
        return hasSynced && libraries.isEmpty ? .empty : .loading
    }

    /// Set when the server no longer accepts the token (the app was disconnected in MatPhoto).
    private(set) var needsSignIn = false

    /// The last sync did not reach the server.
    private var isOffline = false
    /// When everything was brought up to date the last time. Kept between starts, for each MatPhoto by itself.
    private(set) var syncedAt: Date?

    /// Why the photos shown may be old: the pages say it above them (`LibraryBanner`).
    enum Trouble: Equatable {
        case signedOut
        /// With the time of the last sync, when it is known.
        case offline(Date?)
    }

    /// Nil: they are up to date, or as far as the server let them be. Offline with nothing to show the page itself says so (`emptiness`).
    var trouble: Trouble? {
        if needsSignIn { return .signedOut }
        guard isOffline else { return nil }
        if case .failed = emptiness { return nil }
        return .offline(syncedAt)
    }

    /// Changes of the marks still on their way to MatPhoto, per photo in the order they were made.
    private var waitingMarks: [String: [MarksChange]] = [:]

    /// Counts the changes of photos in libraries that are not shown: no index has them, and a view shows them all the same (Explore is about all libraries).
    private var changesElsewhere = 0

    /// What is done with many photos at once, whatever page is shown meanwhile (`PhotoLibrary+Moves.swift`).
    let moves = PhotoMoves()

    @ObservationIgnored let api: PhotoAPI
    @ObservationIgnored let store: LibraryStore
    @ObservationIgnored private var snapshots: [String: LibrarySnapshot] = [:]
    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    /// Another MatPhoto is shown, or this one was removed: nothing is read, shown or kept any more.
    @ObservationIgnored private(set) var closed = false
    /// Called after the index changed (the widgets take the photos shown from it).
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    convenience init(account: Account) {
        self.init(api: account.api, store: LibraryStore(connection: account.connectionID))
    }

    /// `delay`: how long a change waits for others before it is written onto the disk.
    init(api: PhotoAPI, store: LibraryStore, delay: Duration = .seconds(2)) {
        self.api = api
        self.store = store
        self.delay = delay
        filter = Self.keptFilter(of: store.connection)
        syncedAt = UserDefaults.standard.object(forKey: Self.syncedKey(of: store.connection)) as? Date
        restoreTask = Task { [weak self] in
            let kept = await store.read()
            await self?.take(kept)
        }
    }

    /// The library the app shows (`nil`: all of them together). Kept between starts, for each MatPhoto by itself: the ids are mere numbers, and the "2" chosen in
    /// one was the only library shown in the next, or was forgotten where there is none.
    private(set) var filter: String?

    nonisolated private static let filterKey = "library.filter"

    nonisolated private static func filterKey(of connection: String) -> String {
        filterKey + "." + connection
    }

    /// The library chosen in a MatPhoto. (Until December 2026 one choice counted for all of them: it goes to the first one asked for, which is the one shown.)
    private static func keptFilter(of connection: String) -> String? {
        let key = filterKey(of: connection)
        if let old = UserDefaults.standard.string(forKey: filterKey) {
            UserDefaults.standard.removeObject(forKey: filterKey)
            if UserDefaults.standard.string(forKey: key) == nil {
                UserDefaults.standard.set(old, forKey: key)
            }
        }

        return UserDefaults.standard.string(forKey: key)
    }

    nonisolated private static let syncedKey = "library.synced"

    nonisolated private static func syncedKey(of connection: String) -> String {
        syncedKey + "." + connection
    }

    /// Everything of a MatPhoto is read anew: when it was up to date before says nothing any more.
    nonisolated static func forgetSync(of connection: String) {
        UserDefaults.standard.removeObject(forKey: syncedKey(of: connection))
    }

    /// Forgets the library chosen in any other MatPhoto than these, and when it was synced.
    nonisolated static func cleanUp(keeping connections: [String]) {
        let kept = Set(connections.flatMap { [filterKey(of: $0), syncedKey(of: $0)] })
        for key in UserDefaults.standard.dictionaryRepresentation().keys
        where (key.hasPrefix(filterKey + ".") || key.hasPrefix(syncedKey + ".")) && !kept.contains(key) {
            UserDefaults.standard.removeObject(forKey: key)
        }

        RecentAlbums.cleanUp(keeping: connections)
    }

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
        UserDefaults.standard.set(library, forKey: Self.filterKey(of: store.connection))
        Task { await rebuild() }
    }

    func canWrite(_ library: String) -> Bool {
        libraries.first { $0.id == library }?.canWrite ?? false
    }

    /// Whether a photo may be improved here: a photo (no video) of a library whose MatPhoto can.
    func canDevelop(_ item: PhotoItem) -> Bool {
        !item.media.isVideo && libraries.first { $0.id == item.library }?.canDevelop == true
    }

    /// The photo as the library has it now (after a change of its marks, a move …); nil when it is gone.
    func current(_ item: PhotoItem) -> PhotoItem? {
        photo(item.media.id, of: item.library)
    }

    /// A photo by its id, also one of a library that is not shown.
    private func photo(_ id: String, of library: String) -> PhotoItem? {
        _ = changesElsewhere
        return index.byID["\(library)/\(id)"] ?? snapshots[library]?.media[id].map { PhotoItem(library: library, media: $0) }
    }

    /// The photo with an id, as soon as the library has it: at a start what was kept on the iPhone is read first, and what is new comes with the sync. Nil
    /// when it is gone.
    func photo(_ id: String) async -> PhotoItem? {
        await restoreTask?.value
        if index.byID[id] == nil {
            await sync()
        }

        return index.byID[id]
    }

    func items(inAlbum album: AlbumEntry) -> [PhotoItem] {
        index.byAlbum[album.id] ?? []
    }

    /// The photos of a list: a plain list in its order, a smart list by its filter.
    func items(inList entry: ListEntry) -> [PhotoItem] {
        if entry.list.isSmart {
            // (a list changed just now, or one of a library that is not shown: looked for here once)
            return index.choices.smart[entry] ?? LibraryChoices.photos(of: entry, in: index.items)
        }

        return entry.list.mediaIds.compactMap { index.byID["\(entry.library)/\($0)"] }
    }

    /// The photos of an answer of explore or of a person, as the libraries have them: MatPhoto counts those of every library, whichever is shown here.
    func items(_ refs: [MediaRef]) -> [PhotoItem] {
        refs.compactMap { photo($0.id, of: $0.library) }
    }

    /// The photos with the heart of the account in every library (a card of Explore), newest first – not the rejected ones (a heart on a rejected photo stays, it
    /// just shows nowhere here).
    var favorites: [PhotoItem] { index.choices.favorites }

    /// Whether the MatPhoto knows hearts (a photo of an older one has no `favorite`).
    var hasFavorites: Bool {
        let photo = index.items.first?.media ?? snapshots.values.lazy.compactMap { $0.media.values.first }.first
        return photo?.favorite != nil
    }

    /// The list as the library has it now (after a change).
    func current(_ entry: ListEntry) -> ListEntry? {
        index.lists.first { $0.id == entry.id }
    }

    /// Every album of a library, also of one that is not shown (Explore shows photos of all of them, and each can be moved).
    func albums(of library: String) -> [AlbumEntry] {
        // (the index is read either way: what changes in any library has it built anew)
        let shown = index.albums.filter { $0.library == library }
        if shownLibraries.contains(where: { $0.id == library }) { return shown }
        var albums = LibraryIndex.folders(of: library, albums: snapshots[library]?.albums ?? [])
        LibraryIndex.sort(&albums)
        return albums
    }

    /// The lists of a library, also of one that is not shown.
    func lists(of library: String) -> [ListEntry] {
        let shown = index.lists.filter { $0.library == library }
        if shownLibraries.contains(where: { $0.id == library }) { return shown }
        return LibraryIndex.lists(of: snapshots[library].map { [(library: library, snapshot: $0)] } ?? [])
    }

    /// The albums at the top of a library: those in no other folder, and that of the photos in none.
    func topAlbums(of library: String) -> [AlbumEntry] {
        index.albums.filter { $0.library == library && $0.parent.isEmpty }
    }

    /// The albums in the folder of an album (the album of the photos at the top has none: the others there are beside it).
    func albums(below album: AlbumEntry) -> [AlbumEntry] {
        album.isTop ? [] : index.albums.filter { $0.library == album.library && $0.parent == album.path }
    }

    /// What an album is called: the photos at the top of a library are in the album of its name.
    func name(of album: AlbumEntry) -> String {
        album.isTop ? libraries.first { $0.id == album.library }?.name ?? album.name : album.name
    }

    /// Where a photo is: the path of its album, or the library whose top it is at.
    func albumText(of item: PhotoItem) -> String {
        item.media.albumPath.isEmpty ? name(of: AlbumEntry(library: item.library, path: "", photoCount: 1)) : item.media.albumPath
    }

    /// Whether the account may rename an album or move it into the trash.
    func canChange(_ album: AlbumEntry) -> Bool {
        album.isAlbum && !album.isTop && canWrite(album.library)
    }

    // MARK: - changes of one photo

    /// The marks of a photo with the changes still on their way: the info shows a star the moment it is tapped.
    func marks(of item: PhotoItem) -> Marks {
        var marks = (current(item) ?? item).media.marks ?? Marks()
        for change in waitingMarks[item.id] ?? [] {
            change.apply(&marks)
        }

        return marks
    }

    /// Changes marks of a photo: one change after the other, each of them on the photo as MatPhoto has it at that moment. `PUT …/marks` replaces every part –
    /// sent from what the app had read a while ago, a star took away the keywords someone had given the photo since, and a colour chosen right after a star
    /// took away the star.
    func changeMarks(_ item: PhotoItem, _ change: @escaping (inout Marks) -> Void) async throws {
        let waiting = MarksChange(apply: change)
        waitingMarks[item.id, default: []].append(waiting)
        defer {
            waitingMarks[item.id]?.removeAll { $0.id == waiting.id }
            if waitingMarks[item.id]?.isEmpty == true {
                waitingMarks[item.id] = nil
            }
        }

        try await exchange(item) { [self] in
            var media: Media
            do {
                media = try await api.photo(item.library, item.media.id)
            } catch let failure as MatAPIError where failure.status == 404 || failure.status == 405 {
                // an older MatPhoto gives no single photo: what the app has is all there is to go by (one that is gone is refused right below)
                media = snapshots[item.library]?.media[item.media.id] ?? item.media
            }

            var marks = media.marks ?? Marks()
            let before = marks
            change(&marks)
            if marks != before {
                media = try await api.setMarks(item.library, item.media.id, marks)
            }

            return media
        }
    }

    /// Rejects a photo or takes the rejection away.
    func setRejected(_ item: PhotoItem, _ rejected: Bool) async throws {
        try await changeMarks(item) { $0.setRejected(rejected) }
    }

    func setFavorite(_ item: PhotoItem, _ favorite: Bool) async throws {
        try await exchange(item) { [self] in try await api.setFavorite(item.library, item.media.id, favorite) }
    }

    /// Changes values of the development of a photo ("Improve"); answers the photo with the version of its new picture.
    func develop(_ item: PhotoItem, _ changes: [String: JSONValue]) async throws -> PhotoItem {
        try await exchange(item) { [self] in try await api.develop(item.library, item.media.id, changes) }
        return current(item) ?? item
    }

    /// One change of a photo after the other; what MatPhoto answers is the photo from then on.
    private func exchange(_ item: PhotoItem, _ change: @escaping () async throws -> Media) async throws {
        try await inLine("photo " + item.id) { [self] in
            do {
                let media = try await change()
                await take([media], in: item.library)
            } catch {
                // it is gone in MatPhoto: a sync takes it off the views
                if (error as? MatAPIError)?.status == 404 {
                    syncSoon()
                }

                throw error
            }
        }
    }

    /// The last thing asked for of each photo and of the lists of each library: the next waits for it.
    @ObservationIgnored private var lines: [String: Task<Void, Error>] = [:]

    /// Does something once all that was asked for the same photo (the lists of the same library) before is done.
    private func inLine(_ key: String, _ work: @escaping @MainActor () async throws -> Void) async throws {
        let before = lines[key]
        let task = Task { @MainActor in
            _ = await before?.result
            try await work()
        }
        lines[key] = task
        defer {
            if lines[key] == task {
                lines[key] = nil
            }
        }

        try await task.value
    }

    // MARK: - changes of many photos

    /// How many photos one request moves: MatPhoto moves one file after the other and answers when all of them are done.
    nonisolated static let piece = 100

    /// Moves photos into an album of their library (photos of several libraries each into the album of that path in theirs).
    func move(_ items: [PhotoItem], to albumPath: String, piece: Int = PhotoLibrary.piece, progress: ((WorkProgress) -> Void)? = nil) async throws {
        let failure = await inPieces(Self.ids(of: items), of: piece, progress) { [self] library, ids in
            let moved = try await api.move(library, ids: ids, to: albumPath)
            await take(moved, in: library)
        } left: { [self] library, ids in
            ids.filter { id in
                guard let photo = snapshots[library]?.media[id] else { return false }
                return photo.albumPath != albumPath
            }
        }

        await syncAnew()
        if let failure { throw failure }
    }

    /// Moves photos of one library into an album of it – made first when it is not there (a new name typed in the picker). "summer" typed is the album "Summer"
    /// when there is one: MatPhoto moves the photos to the letter where it is told, and would make a second album of them.
    func move(_ items: [PhotoItem], toAlbum path: String, in library: String, progress: ((WorkProgress) -> Void)? = nil) async throws {
        try await move(items, to: readyAlbum(path, in: library).path, progress: progress)
        await refreshAlbums(library)
    }

    /// The album of a path as MatPhoto spells it, made when it is not there.
    func readyAlbum(_ path: String, in library: String) async throws -> (path: String, isNew: Bool) {
        let known = snapshots[library]?.albums.map(\.path) ?? []
        let spelled = AlbumPath.spelled(path, like: known)
        if AlbumPath.isThere(spelled, among: known) { return (spelled, false) }
        let made = try await makeAlbum(spelled, in: library, orTake: true)
        return (made, !AlbumPath.isThere(made, among: snapshots[library]?.albums.map(\.path) ?? []))
    }

    /// Moves photos into the trash of their storage. They are gone here as soon as MatPhoto has moved them; the sync that counts the albums anew goes on by
    /// itself.
    func trash(_ items: [PhotoItem], piece: Int = PhotoLibrary.piece, progress: ((WorkProgress) -> Void)? = nil) async throws {
        let failure = await inPieces(Self.ids(of: items), of: piece, progress) { [self] library, ids in
            try await api.trash(library, ids: ids)
            await remove(ids, from: library)
        } left: { [self] library, ids in
            ids.filter { snapshots[library]?.media[$0] != nil }
        }

        syncSoon()
        if let failure { throw failure }
    }

    func trashItems(of library: String) async throws -> [TrashItem] {
        try await api.trashItems(library)
    }

    /// Puts photos back from the trash.
    func restore(_ ids: [String], in library: String, progress: ((WorkProgress) -> Void)? = nil) async throws {
        let failure = await inPieces([library: ids], progress) { [self] library, ids in
            let restored = try await api.restore(library, ids: ids)
            await take(restored, in: library)
            if restored.count < ids.count {
                // (MatPhoto leaves out what failed: the trash tells what is still in it)
                throw Incomplete()
            }
        } left: { [self] library, ids in
            guard let trash = try? await api.trashItems(library) else { return ids }
            let there = Set(trash.map(\.id))
            return ids.filter(there.contains)
        }

        await syncAnew()
        if let failure { throw failure }
    }

    /// Deletes everything in the trash of a library for good. MatPhoto answers the same whether its storage deleted all of it or not (no right to a file, one open
    /// somewhere): what of `items`, the trash as the person has seen it, is still there says so.
    func emptyTrash(of library: String, _ items: [TrashItem]) async throws {
        try await api.emptyTrash(library)
        guard let after = try? await api.trashItems(library) else { return }
        let left = TrashLeft(of: items, in: after)
        if left.count > 0 { throw left }
    }

    private struct Incomplete: Error {}

    private static func ids(of items: [PhotoItem]) -> [String: [String]] {
        Dictionary(grouping: items, by: \.library).mapValues { $0.map(\.media.id) }
    }

    /// Does something with many photos in pieces, one library after the other; what a piece did shows at once. One that fails may be done in part all the
    /// same – a single photo that is gone refuses the whole piece, and MatPhoto goes on when the app has stopped waiting –, so MatPhoto is asked for what
    /// there is now, and what is left of the piece is tried once more. Answers what is left in the end.
    private func inPieces(_ work: [String: [String]], of size: Int = PhotoLibrary.piece, _ progress: ((WorkProgress) -> Void)?,
                          _ change: (String, [String]) async throws -> Void, left: (String, [String]) async -> [String]) async -> Error? {
        var open = Set(work.flatMap { library, ids in ids.map { "\(library)/\($0)" } })
        let total = open.count
        var reason: Error?
        progress?(WorkProgress(done: 0, total: total))
        everything: for (library, ids) in work.sorted(by: { $0.key < $1.key }) {
            for start in stride(from: 0, to: ids.count, by: size) {
                let piece = Array(ids[start..<min(start + size, ids.count)])
                var rest = piece
                var stops = false
                for _ in 1...2 where !rest.isEmpty && !stops {
                    do {
                        try await change(library, rest)
                        rest = []
                    } catch {
                        reason = error
                        let status = (error as? MatAPIError)?.status
                        // only looking is allowed in this library, maybe not in the next
                        if status == 403 { break }
                        if status != 401 { await syncAnew() }
                        // signed out, or MatPhoto does not even answer what there is now: nothing else would go through either
                        stops = status == 401 || outdated.contains(library) || closed
                        if !stops { rest = await left(library, rest) }
                    }
                }

                open.subtract(Set(piece).subtracting(rest).map { "\(library)/\($0)" })
                progress?(WorkProgress(done: total - open.count, total: total))
                if stops { break everything }
                // not one photo of a piece went through: the rest of this library would fare no better
                if rest.count == piece.count { break }
            }
        }

        guard !open.isEmpty, let reason else { return nil }
        if total == 1 && !(reason is Incomplete) { return reason }
        return WorkLeft(photos: open, total: total, reason: reason is Incomplete ? nil : ErrorText.of(reason))
    }

    // MARK: - albums and lists

    /// Makes an album of the name typed (a `/` in it makes it inside a folder), at the top of a library or in the folder of an album.
    func createAlbum(_ typed: String, in library: String, below parent: AlbumEntry? = nil) async throws {
        let name = AlbumPath.named(typed)
        guard !name.isEmpty else { return }
        // (only the new part is made to fit: the folder is there under the name it has)
        let path = parent.map { $0.isTop ? name : "\($0.path)/\(name)" } ?? name
        try await makeAlbum(AlbumPath.spelled(path, like: snapshots[library]?.albums.map(\.path) ?? []), in: library, orTake: false)
        await refreshAlbums(library)
    }

    /// Makes an album and answers its path. MatPhoto refuses one that is there (409), and also a folder above it that is there in another spelling – made by
    /// another device since the app read the albums. So they are read again: the album that is there now is taken (`orTake`), or the album goes into the
    /// folder as it is spelt.
    @discardableResult
    private func makeAlbum(_ path: String, in library: String, orTake: Bool) async throws -> String {
        do {
            try await api.createAlbum(library, path: path)
            return path
        } catch let refusal as MatAPIError where refusal.status == 409 {
            guard let albums = try? await api.albums(library) else { throw refusal }
            await take(albums, in: library)
            let known = albums.map(\.path)
            let spelled = AlbumPath.spelled(path, like: known)
            if AlbumPath.isThere(spelled, among: known) {
                if orTake { return spelled }
                throw refusal
            }

            // (a folder MatPhoto has no album of: only its own words say so)
            guard !AlbumPath.isSame(spelled, path) else { throw refusal }
            try await api.createAlbum(library, path: spelled)
            return spelled
        }
    }

    func renameAlbum(_ album: AlbumEntry, to newPath: String) async throws {
        try await moves.afterOthers { [self] in try await placeAlbum(album, at: newPath) }
    }

    /// `renameAlbum` within a move of its own (`PhotoLibrary+Moves`): nothing before it is waited for.
    func placeAlbum(_ album: AlbumEntry, at newPath: String) async throws {
        moves.forgetDone()
        try await movingFiles { [self] in try await api.renameAlbum(album.library, path: album.path, to: newPath) }
        RecentAlbums.moved(album.path, to: newPath, of: album.library, in: store.connection)
        moves.went["\(album.library)/\(album.path)"] = "\(album.library)/\(newPath)"
        moves.follow(from: album.path, to: newPath, of: album.library, isRenamed: true)
        await refreshAlbums(album.library)
    }

    func trashAlbum(_ album: AlbumEntry) async throws {
        try await moves.afterOthers { [self] in try await dropAlbum(album) }
    }

    /// `trashAlbum` within a move of its own.
    func dropAlbum(_ album: AlbumEntry) async throws {
        moves.forgetDone()
        try await movingFiles { [self] in try await api.trashAlbum(album.library, path: album.path) }
        moves.trashCounts = [:]
        await refreshAlbums(album.library)
    }

    /// Something MatPhoto may have done in part when it fails, or after the app stopped waiting: a sync follows either way.
    private func movingFiles(_ work: () async throws -> Void) async throws {
        do {
            try await work()
        } catch {
            syncSoon()
            throw error
        }

        await syncAnew()
    }

    /// Makes a list with photos of a library on it.
    @discardableResult
    func createList(_ name: String, with items: [PhotoItem] = [], in library: String, id: String = UUID().uuidString.lowercased()) async throws -> ListEntry {
        let list = PhotoList(id: id, name: name, description: nil, mediaIds: items.filter { $0.library == library }.map(\.media.id),
                             smartFilter: nil, updateDate: nil)
        try await inLine("lists " + library) { [self] in
            try await api.saveList(library, list)
            take((snapshots[library]?.lists ?? []).filter { $0.id != id } + [list], in: library)
        }
        return ListEntry(library: library, list: list)
    }

    func renameList(_ entry: ListEntry, to name: String) async throws {
        try await changeList(entry) { $0.name = name }
    }

    /// Puts photos on a plain list (those it has already stay where they are).
    func add(_ items: [PhotoItem], to entry: ListEntry) async throws {
        let ids = items.filter { $0.library == entry.library }.map(\.media.id)
        try await changeList(entry) { list in list.mediaIds += ids.filter { !list.mediaIds.contains($0) } }
    }

    func remove(_ items: [PhotoItem], from entry: ListEntry) async throws {
        let ids = Set(items.filter { $0.library == entry.library }.map(\.media.id))
        try await changeList(entry) { $0.mediaIds.removeAll(where: ids.contains) }
    }

    func deleteList(_ entry: ListEntry) async throws {
        try await inLine("lists " + entry.library) { [self] in
            do {
                try await api.deleteList(entry.library, id: entry.list.id)
            } catch let failure as MatAPIError where failure.status == 404 {
                // gone already
            }

            take((snapshots[entry.library]?.lists ?? []).filter { $0.id != entry.list.id }, in: entry.library)
        }
    }

    /// Changes a list as MatPhoto has it at that moment: `PUT …/collections/{id}` replaces all of it – sent from what the app had read a while ago, it took
    /// off the list what had come onto it since.
    private func changeList(_ entry: ListEntry, _ change: @escaping (inout PhotoList) -> Void) async throws {
        try await inLine("lists " + entry.library) { [self] in
            let lists = try await api.lists(entry.library)
            take(lists, in: entry.library)
            guard var list = lists.first(where: { $0.id == entry.list.id }) else { throw ListGone() }
            let before = list
            change(&list)
            guard list != before else { return }
            try await api.saveList(entry.library, list)
            // Of a list someone else shares MatPhoto takes the photos on it and leaves the name as it is, without a word: after a new name it is asked what it has.
            let named = list.name != before.name
            let saved = named ? (try? await api.lists(entry.library)) : nil
            take(saved ?? lists.map { $0.id == list.id ? list : $0 }, in: entry.library)
            if named, saved?.first(where: { $0.id == list.id })?.name == before.name { throw ListOfSomeoneElse() }
        }
    }

    /// The albums after a change of them. The change is done also when they cannot be read now: the next sync brings them.
    func refreshAlbums(_ library: String) async {
        guard let albums = try? await api.albums(library) else { return }
        await take(albums, in: library)
    }

    private func take(_ albums: [Album], in library: String) async {
        guard !closed, snapshots[library] != nil else { return }
        touched[library, default: Touched()].albums = true
        guard snapshots[library]?.albums != albums else { return }
        snapshots[library]?.albums = albums
        save([library])
        await rebuild()
    }

    // MARK: - what changed here

    /// What was changed here since a sync began to read a library: the answer on its way may be older.
    private struct Touched {
        var photos: Set<String> = []
        var albums = false
        var lists = false

        var isEmpty: Bool { photos.isEmpty && !albums && !lists }
    }

    @ObservationIgnored private var touched: [String: Touched] = [:]

    /// Photos as MatPhoto answered them after a change.
    private func take(_ media: [Media], in library: String) async {
        guard !closed, snapshots[library] != nil, !media.isEmpty else { return }
        for item in media {
            snapshots[library]?.media[item.id] = item
            touched[library, default: Touched()].photos.insert(item.id)
        }

        save([library])
        guard shownLibraries.contains(where: { $0.id == library }) else {
            changesElsewhere += 1
            media.forEach { index.choices.replaceElsewhere(PhotoItem(library: library, media: $0)) }
            if building != nil {
                isStale = true
            }
            return
        }

        version += 1
        // an index being built has them as they were: it is built once more
        if media.allSatisfy({ index.replace(PhotoItem(library: library, media: $0)) }) && building == nil {
            onChange?()
        } else {
            await rebuild()
        }
    }

    /// Photos that are in the trash now.
    private func remove(_ ids: [String], from library: String) async {
        guard !closed, snapshots[library] != nil else { return }
        for id in ids {
            snapshots[library]?.media.removeValue(forKey: id)
            touched[library, default: Touched()].photos.insert(id)
        }

        save([library])
        await rebuild()
    }

    private func take(_ lists: [PhotoList], in library: String) {
        guard !closed, snapshots[library] != nil else { return }
        touched[library, default: Touched()].lists = true
        show(lists, in: library)
    }

    /// The lists of a library as MatPhoto has them now. (No photo is another one: nothing but the lists is built anew.)
    private func show(_ lists: [PhotoList], in library: String) {
        guard snapshots[library]?.lists != lists else { return }
        snapshots[library]?.lists = lists
        save([library])
        index.lists = LibraryIndex.lists(of: shown)
        let unknown = index.choices.keep(index.lists)
        if building != nil {
            isStale = true
        } else if !unknown.isEmpty {
            fill(unknown)
        }

        onChange?()
    }

    /// Looks for the photos of new or changed smart lists, off the main thread. The photos changed meanwhile: once more.
    private func fill(_ lists: [ListEntry]) {
        let items = index.items
        let version = version
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { LibraryChoices.photos(of: lists, in: items) }.value
            guard let self, !self.closed else { return }
            let wanted = lists.filter { self.index.lists.contains($0) && self.index.choices.smart[$0] == nil }
            guard !wanted.isEmpty else { return }
            if self.version == version {
                self.index.choices.add(found.filter { wanted.contains($0.key) })
            } else {
                self.fill(wanted)
            }
        }
    }

    // MARK: - the sync

    @ObservationIgnored private var syncTask: Task<Void, Never>?
    /// The sync running is followed by another: something was changed after it had asked.
    @ObservationIgnored private var again = false
    /// The libraries the last sync could not bring up to date.
    @ObservationIgnored private var outdated: Set<String> = []

    /// The first load of a library as far as it got.
    private struct FirstLoad {
        /// What was read. Its revision is the one of the first page: what changes while the pages are read comes again in the feed.
        var snapshot = LibrarySnapshot()
        /// The page to read next (nil: the first one).
        var cursor: String?
        /// Every page was read, the albums and the lists are left.
        var hasPhotos = false
    }

    /// First loads cut short: the next sync goes on there.
    @ObservationIgnored private var begun: [String: FirstLoad] = [:]

    /// Brings every library up to date; a sync already running is joined.
    func sync() async {
        if syncTask == nil {
            isSyncing = true
            syncTask = Task { [weak self] in
                repeat {
                    self?.again = false
                    await self?.runSync()
                } while self?.again == true
                self?.isSyncing = false
                self?.syncTask = nil
            }
        }

        await syncTask?.value
    }

    /// Brings every library up to date with what was changed until now (here, by an import …): a sync already running may have asked before.
    func syncAnew() async {
        again = syncTask != nil
        await sync()
    }

    private func syncSoon() {
        Task { await syncAnew() }
    }

    /// One library after the other. One that fails keeps none of the others from its photos, and what is new in one shows at once: the next may take minutes the
    /// first time.
    private func runSync() async {
        await restoreTask?.value
        guard !closed else { return }
        let fresh: [Library]
        do {
            fresh = try await api.libraries()
        } catch {
            again = false
            ended(leaving: libraries.map(\.id), error)
            return
        }

        guard !closed else { return }
        // MatPhoto takes the key: a refusal before came from somewhere else (a proxy with a sign-in of its own, a server just starting)
        if needsSignIn { needsSignIn = false }
        var changed = fresh != libraries
        if changed {
            libraries = fresh
            // a library the account may no longer see is gone
            snapshots = snapshots.filter { library, _ in fresh.contains { $0.id == library } }
            begun = begun.filter { library, _ in fresh.contains { $0.id == library } }
            save()
        }

        var left = fresh.map(\.id)
        var failure: Error?
        for library in fresh {
            do {
                if try await update(library.id) {
                    changed = false
                    await rebuild()
                }

                left.removeAll { $0 == library.id }
            } catch {
                failure = error
                if Self.endsSync(error) {
                    again = false
                    break
                }
            }

            guard !closed else { return }
        }

        ended(leaving: left, failure)
        if changed {
            await rebuild()
        }
    }

    /// The next library would fare no better: signed out, no connection, or the app stopped it.
    private static func endsSync(_ error: Error) -> Bool {
        switch MatProblem(error) {
        case .refused, .busy, .tooLarge, .otherService: false
        default: true
        }
    }

    /// The libraries a sync could not bring up to date, and why.
    private func ended(leaving libraries: [String], _ failure: Error?) {
        guard !closed else { return }
        outdated = Set(libraries)
        hasSynced = hasSynced || (failure == nil && libraries.isEmpty)
        error = failure.flatMap(ErrorText.of)
        let problem = failure.map(MatProblem.init)
        if problem != .cancelled { isOffline = problem == .unreachable }
        if failure == nil && libraries.isEmpty {
            syncedAt = Date()
            UserDefaults.standard.set(syncedAt, forKey: Self.syncedKey(of: store.connection))
        }

        if (failure as? MatAPIError)?.needsSignIn == true {
            needsSignIn = true
        }
    }

    /// Asks MatPhoto what changed in a library (everything the first time) and takes it over in one go. What is changed here until then stays: the answer may
    /// have been on its way already. The next one brings it again. Answers whether anything is different.
    private func update(_ library: String) async throws -> Bool {
        if begun[library] == nil {
            // (what was changed here since a first load began is newer than the pages it has read)
            touched[library] = nil
        }

        let revision = snapshots[library]?.revision ?? 0
        guard revision > 0, let schema = snapshots[library]?.schema, schema >= LibrarySnapshot.currentSchema else {
            return try await loadAll(library)
        }

        let changes = try await api.changes(library, since: revision)
        if max(changes.revision, 1) < revision {
            guard !closed else { return false }
            await wentBack(library)
            return try await loadAll(library)
        }

        // The feed names new and renamed albums, but neither one that was deleted nor the two a photo was moved between, whose numbers of photos change. Every change
        // moves its own number on, though: whenever that happened, the albums are read again (a small answer).
        let albums = changes.revision > revision ? try await api.albums(library) : nil
        // Nor does it say reliably that the lists changed: not when one is no longer shared, and not of photos put on a list on the pages of MatPhoto. They are read
        // each time.
        let lists = try await readLists(library)

        // (nothing is waited for from here on)
        guard !closed, snapshots[library] != nil else { return false }
        let mine = touched[library] ?? Touched()
        snapshots[library]?.apply(changes, except: mine.photos)
        var isDifferent = !changes.items.isEmpty || !changes.deleted.isEmpty
        if let albums, !mine.albums, snapshots[library]?.albums != albums {
            snapshots[library]?.albums = albums
            isDifferent = true
        }

        if !mine.lists {
            show(lists, in: library)
        }

        if !mine.isEmpty {
            snapshots[library]?.revision = revision
            again = true
        }

        guard isDifferent else { return false }
        save([library])
        return true
    }

    /// MatPhoto counts from a lower number than before: its database was restored from a backup, or set up anew. Its ids may be those of other photos now, so
    /// nothing of before is shown any more, and nothing is marked or deleted by it.
    private func wentBack(_ library: String) async {
        touched[library] = nil
        // (nor those of the same faces)
        await ImagePipeline.shared.forgetFaces(store.connection)
        guard snapshots.removeValue(forKey: library) != nil else { return }
        await rebuild()
    }

    /// The lists of a library; those known so far when they cannot be read now, or when the MatPhoto has none in its API: the photos count more, and the next
    /// sync asks again.
    private func readLists(_ library: String) async throws -> [PhotoList] {
        do {
            return try await api.lists(library)
        } catch let failure as MatAPIError where failure.needsSignIn {
            throw failure
        } catch {
            return snapshots[library]?.lists ?? []
        }
    }

    /// Every photo of a library. A load cut short goes on where it was: from the start again each time, a large library was never complete where the connection
    /// breaks every few minutes.
    private func loadAll(_ library: String) async throws -> Bool {
        var load = begun.removeValue(forKey: library) ?? FirstLoad()
        let goesOn = load.snapshot.revision > 0
        do {
            try await read(library, into: &load)
        } catch {
            // (what MatPhoto refuses it would refuse again: from the start then)
            let status = (error as? MatAPIError).flatMap { $0.isPassing ? nil : $0.status } ?? 0
            if !closed && !(400..<500).contains(status) {
                begun[library] = load
            }

            throw error
        }

        guard !closed else { return false }
        if let mine = touched[library], !mine.isEmpty, let here = snapshots[library] {
            for id in mine.photos {
                load.snapshot.media[id] = here.media[id]
            }

            if mine.albums { load.snapshot.albums = here.albums }
            if mine.lists { load.snapshot.lists = here.lists }
            again = true
        }

        if goesOn {
            // its first pages may be old: the feed says at once what changed since
            again = true
        }

        snapshots[library] = load.snapshot
        save([library])
        return true
    }

    /// Reads the pages of a library from where the load is, then its albums and lists.
    private func read(_ library: String, into load: inout FirstLoad) async throws {
        var goesOn = load.cursor != nil
        while !load.hasPhotos {
            let page = try await api.media(library, cursor: load.cursor)
            guard !closed else { return }
            let revision = max(page.revision, 1)
            if goesOn && revision < load.snapshot.revision {
                load = FirstLoad()
                goesOn = false
                await wentBack(library)
                continue
            }

            goesOn = false
            if load.snapshot.revision == 0 {
                load.snapshot.revision = revision
            }

            for item in page.items {
                load.snapshot.media[item.id] = item
            }

            load.cursor = page.next
            load.hasPhotos = page.next == nil
            loadedCount = snapshots.reduce(0) { $0 + ($1.key == library ? 0 : $1.value.media.count) } + load.snapshot.media.count
        }

        load.snapshot.albums = try await api.albums(library)
        load.snapshot.lists = try await readLists(library)
    }

    // MARK: - the index

    /// Raised with every change of the photos in the index.
    @ObservationIgnored private var version = 0
    @ObservationIgnored private var building: Task<Void, Never>?
    /// Something changed since the index being built was begun.
    @ObservationIgnored private var isStale = false

    /// The libraries shown, with their photos.
    private var shown: [(library: String, snapshot: LibrarySnapshot)] {
        shownLibraries.compactMap { library in snapshots[library.id].map { (library: library.id, snapshot: $0) } }
    }

    /// The other libraries.
    private var elsewhere: [(library: String, snapshot: LibrarySnapshot)] {
        let here = Set(shownLibraries.map(\.id))
        return snapshots.filter { !here.contains($0.key) }.map { (library: $0.key, snapshot: $0.value) }
    }

    /// Builds the index anew, off the main thread. One is built at a time: what changes meanwhile has it built once more, and one that is old by then is
    /// never shown.
    private func rebuild() async {
        if let filter, !libraries.isEmpty, !libraries.contains(where: { $0.id == filter }) {
            // the chosen library is gone (or may no longer be seen): all again
            self.filter = nil
            UserDefaults.standard.removeObject(forKey: Self.filterKey(of: store.connection))
        }

        isStale = true
        if building == nil {
            building = Task { [weak self] in
                while let self, self.isStale, !self.closed {
                    self.isStale = false
                    let input = self.shown
                    let others = self.elsewhere
                    let fresh = await Task.detached(priority: .userInitiated) { LibraryIndex.build(input, elsewhere: others) }.value
                    if !self.isStale && !self.closed {
                        self.show(fresh, of: input.map(\.library))
                    }
                }
                self?.building = nil
            }
        }

        await building?.value
    }

    private func show(_ index: LibraryIndex, of libraries: [String]) {
        self.index = index
        version += 1
        known = Set(libraries)
        loadedCount = index.items.count
        settleMoves()
        onChange?()
    }

    /// What was kept on the device, shown until MatPhoto has answered.
    private func take(_ kept: LibraryStore.State) async {
        let filter = filter
        let chosen = kept.libraries.filter { filter == nil || $0.id == filter }
        let input = (chosen.isEmpty ? kept.libraries : chosen).compactMap { library in kept.snapshots[library.id].map { (library: library.id, snapshot: $0) } }
        let here = Set(input.map(\.library))
        let others = kept.snapshots.filter { !here.contains($0.key) }.map { (library: $0.key, snapshot: $0.value) }
        let index = await Task.detached(priority: .userInitiated) { LibraryIndex.build(input, elsewhere: others) }.value
        guard !closed else { return }
        libraries = kept.libraries
        snapshots = kept.snapshots
        if filter == self.filter {
            show(index, of: input.map(\.library))
        } else {
            await rebuild()
        }
    }

    // MARK: - on the disk

    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private var writing: Task<Void, Never>?
    /// The libraries whose photos are not on the disk as they are now.
    @ObservationIgnored private var unsaved: Set<String> = []
    @ObservationIgnored private var isSaved = true

    /// Something to keep changed. It is written with what follows in the next seconds, one write after the other: a library is a file of many MB, and ten
    /// stars wrote every library ten times, all at once.
    private func save(_ changed: [String] = []) {
        guard !closed else { return }
        unsaved.formUnion(changed)
        isSaved = false
        guard writing == nil else { return }
        let delay = delay
        writing = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: delay)
                await self?.flush()
            } while self?.isSaved == false
            self?.writing = nil
        }
    }

    /// Writes what is not on the disk yet and waits until it is there (the app is left).
    func flush() async {
        write()
        await LibraryStore.settled()
    }

    private func write() {
        guard !closed, !isSaved else { return }
        store.write(libraries, changed: snapshots.filter { unsaved.contains($0.key) }, all: Set(snapshots.keys))
        unsaved = []
        isSaved = true
    }

    /// Another MatPhoto is shown, or this one was removed (`saving: false`): what is on its way ends, and its answers count nowhere any more. A change the
    /// person made still goes to MatPhoto.
    func stop(saving: Bool = true) {
        guard !closed else { return }
        if saving {
            write()
        }

        closed = true
        isSaved = true
        onChange = nil
        again = false
        begun = [:]
        restoreTask?.cancel()
        syncTask?.cancel()
        writing?.cancel()
    }
}

/// A change of the marks of a photo on its way to MatPhoto.
struct MarksChange: Identifiable {
    let id = UUID()
    let apply: (inout Marks) -> Void
}
