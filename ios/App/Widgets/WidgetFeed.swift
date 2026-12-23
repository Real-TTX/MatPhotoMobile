import Foundation
import MatKit
import WidgetKit

/// Hands the widgets what they show: after every change of the photos shown (a sync, a heart, a move …) the feed of the MatPhoto shown – the memories of
/// the next days, favorites, photos by chance, the albums – and the pictures of what they will show, then their timelines are made again.
///
/// One feed is made at a time, and what changes meanwhile makes one more in the end, however often it changed. That of a MatPhoto no longer shown is broken
/// off; what the widgets have of one that was removed goes after that, so nothing of it is written once more.
@MainActor
final class WidgetFeed {
    static let shared = WidgetFeed()

    /// How many days of memories the widgets get (they go on that long without the app).
    nonisolated static let days = 8
    nonisolated static let perDay = 6
    nonisolated static let perSet = 12
    nonisolated static let perAlbum = 8
    /// The photos of a selection the widget turns through (every quarter of an hour: one each six hours).
    nonisolated static let perSelection = 24

    /// Makes the feed and its pictures.
    typealias Making = @Sendable (WidgetFeedBuilder.Input, PhotoAPI) async -> Void
    /// Removes the feed and its pictures when the closure says so of its connection.
    typealias Removing = @Sendable (@Sendable (String) -> Bool) async -> Void

    private let make: Making
    private let remove: Removing

    /// The MatPhoto the widgets show.
    private(set) var source: (connection: Connection, library: PhotoLibrary)?
    /// A change waits for others.
    private var waiting: Task<Void, Never>?
    /// Works off what is to be done, one after the other.
    private var worker: Task<Void, Never>?
    private var making: Task<Void, Never>?
    /// The photos are others than those of the last feed begun.
    private var isStale = false
    private var removals: [@Sendable (String) -> Bool] = []
    /// iOS ended the time before the last feed and its pictures were ready: the next background task makes them.
    private(set) var isCut = false
    /// Opens the photos where nobody looks at the app (`AppModel.showPhotos`).
    var wantsPhotos: () -> Void = {}

    init(make: Making? = nil, remove: Removing? = nil) {
        self.make = make ?? { await Self.make($0, $1) }
        self.remove = remove ?? { await Self.remove($0) }
    }

    /// The MatPhoto whose photos the widgets show from now on. Nil: the app shows none – the widgets keep what they have, for it may only be unreadable until
    /// the iPhone is unlocked for the first time.
    func show(_ library: PhotoLibrary?, of connection: Connection?) {
        waiting?.cancel()
        waiting = nil
        isStale = false
        making?.cancel()
        source = library.flatMap { library in connection.map { (connection: $0, library: library) } }
    }

    /// The photos shown changed: the feed is made again a few seconds later (a sync changes the index more than once).
    func changed(_ library: PhotoLibrary, delay: Duration = .seconds(3)) {
        guard source?.library === library else { return }
        waiting?.cancel()
        waiting = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.update()
        }
    }

    /// The app is left: what waits is done now.
    func flush() {
        guard waiting != nil else { return }
        waiting?.cancel()
        update()
    }

    /// The app is left: what waits is done now, and this returns once the widgets have it – the pictures are files of the app group, and iOS ends an app it
    /// suspends while one of those is open.
    func finish() async {
        flush()
        await worker?.value
    }

    /// iOS ends the time: no picture is begun any more.
    func breakOff() {
        waiting?.cancel()
        guard waiting != nil || worker != nil else { return }
        waiting = nil
        isStale = false
        isCut = true
        making?.cancel()
    }

    /// The part of the widgets in a background task: once a day, or when the last feed was cut short, the photos are read and a feed is made of them – at once,
    /// for nobody changes anything more here. Returns when the widgets have it. `needed`: nil = it looks for itself.
    func renew(needed: Bool? = nil) async {
        var needed = needed ?? isCut
        if !needed {
            needed = await Self.needsPhotos()
        }

        guard needed else { return }
        isCut = false
        wantsPhotos()
        guard let library = source?.library else { return }
        await library.sync()
        guard !isCut, source?.library === library else { return }
        waiting?.cancel()
        update()
        await worker?.value
    }

    /// The app came to the front: a widget may have been set to other photos meanwhile (the app hears nothing of it) – the feed is made again.
    func activated() {
        guard let source else { return }
        changed(source.library, delay: .seconds(1))
    }

    /// Whether the widgets need the photos although nobody opens the app: what they have ends after a few days (`days`), and a photo taken since is not in it.
    nonisolated static func needsPhotos() async -> Bool {
        guard let feed = WidgetStore.feed() else { return false }
        return await needsPhotos(updated: feed.updated, kinds: widgets().map(\.kind))
    }

    /// Once a day, for a feed made at `updated`, and only when one of them is on a screen. (A time ahead: the clock was set back.)
    nonisolated static func needsPhotos(updated: Date, kinds: [String], now: Date = Date()) -> Bool {
        kinds.contains { WidgetStore.photoKinds.contains($0) } && !(0..<24 * 60 * 60).contains(now.timeIntervalSince(updated))
    }

    /// Removes what the widgets have of any other MatPhoto than these: they say that none is connected until there is another feed.
    func cleanUp(keeping connections: [String]) {
        if let source, !connections.contains(source.connection.id) {
            show(nil, of: nil)
        }

        removals.append { !connections.contains($0) }
        work()
    }

    private func update() {
        waiting = nil
        isStale = true
        work()
    }

    private func work() {
        guard worker == nil else { return }
        worker = Task {
            while !removals.isEmpty || isStale {
                if !removals.isEmpty {
                    await remove(removals.removeFirst())
                    continue
                }

                isStale = false
                guard let (input, api) = photosNow() else { continue }
                let feed = Task.detached(priority: .utility) { [make] in await make(input, api) }
                making = feed
                await feed.value
                making = nil
                if !feed.isCancelled {
                    isCut = false
                }
            }
            worker = nil
        }
    }

    /// The photos as they are at this moment; nil when the app does not know them yet. A server connected again, or set back to a backup of its own, has its photos
    /// read anew: a feed made meanwhile had none, and the widgets lost their pictures until the next day. What they have stays until the photos are there.
    private func photosNow() -> (WidgetFeedBuilder.Input, PhotoAPI)? {
        guard let (connection, library) = source, !library.index.items.isEmpty || library.emptiness == .empty else { return nil }
        let names = Dictionary(library.libraries.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var input = WidgetFeedBuilder.Input(connection: connection.id, connectionName: connection.name, items: library.index.sections.flatMap(\.items),
                                            all: library.index.items, albums: library.index.albums, hasFavorites: library.hasFavorites, libraryNames: names)
        input.lists = library.index.lists
        return (input, library.api)
    }

    nonisolated private static let people = WidgetPeople()

    nonisolated private static func make(_ input: WidgetFeedBuilder.Input, _ api: PhotoAPI) async {
        let configured = await Self.configured()
        var input = input
        input.selections = configured.selections
        input.previous = WidgetStore.feed().flatMap { $0.connection == input.connection ? $0.selections : nil } ?? []
        input.people = await people.named(api, connection: input.connection)
        input.personMedia = await people.media(Set(configured.selections.flatMap(\.people)), api: api, connection: input.connection)
        // broken off: another MatPhoto is shown, or this one was removed
        guard !Task.isCancelled else { return }
        let feed = WidgetFeedBuilder.build(input, today: Date(), memoriesOf: memoryDay, configured: configured.albums)
        guard !Task.isCancelled else { return }
        WidgetStore.save(feed)
        await reload()
        await prepare(feed, configured: configured.albums, api: api)
        guard !Task.isCancelled else { return }
        await reload()
    }

    nonisolated private static func remove(_ isGone: @Sendable (String) -> Bool) async {
        guard let feed = WidgetStore.feed(), isGone(feed.connection) else { return }
        WidgetStore.save(PhotoFeed?.none)
        try? FileManager.default.removeItem(at: WidgetStore.pictures)
        await reload()
    }

    /// Screenshots (DEBUG): `MATPHOTO_WIDGET_DAY=2026-12-24` gives the memories of that day as those of today (a test MatPhoto has no photo of every day).
    nonisolated private static var memoryDay: Date? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["MATPHOTO_WIDGET_DAY"].flatMap(WidgetDays.date)
        #else
        return nil
        #endif
    }

    nonisolated private static func reload() async {
        await MainActor.run {
            for kind in WidgetStore.photoKinds {
                WidgetCenter.shared.reloadTimelines(ofKind: kind)
            }
        }
    }

    /// The widgets of the app on the screens of this iPhone.
    nonisolated private static func widgets() async -> [WidgetInfo] {
        // (iOS 17 has only the variant with a completion)
        await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                continuation.resume(returning: (try? result.get()) ?? [])
            }
        }
    }

    /// What the photo widgets on the home screen show: an album, or a selection of people, albums and more.
    nonisolated private static func configured() async -> (albums: Set<String>, selections: [PhotoSelection]) {
        let intents = await widgets().compactMap { widget in
            widget.kind == "MatPhotoPhoto" ? widget.widgetConfigurationIntent(of: PhotoWidgetIntent.self) : nil
        }
        let albums = Set(intents.compactMap { $0.source == .album ? $0.album?.id : nil })
        var selections: [PhotoSelection] = []
        for intent in intents where intent.source == .chosen {
            let selection = intent.selection
            if !selection.isEmpty && !selections.contains(selection) {
                selections.append(selection)
            }
        }

        return (albums, selections)
    }

    /// Fetches the pictures the widgets will show (from the pictures the app keeps, else from MatPhoto) and removes those no longer in the feed.
    nonisolated private static func prepare(_ feed: PhotoFeed, configured: Set<String>, api: PhotoAPI) async {
        var wanted: [WidgetPhoto] = feed.memories.flatMap(\.photos) + feed.favorites + feed.random
        wanted += feed.albums.filter { configured.contains($0.id) }.flatMap(\.photos)
        wanted += (feed.selections ?? []).flatMap(\.photos)
        var seen: Set<URL> = []
        let missing = wanted.filter { seen.insert(feed.picture($0)).inserted && !FileManager.default.fileExists(atPath: feed.picture($0).path) }
        let namespace = feed.connection
        await withTaskGroup(of: Void.self) { group in
            // three at a time
            for (index, photo) in missing.enumerated() {
                if index >= 3 {
                    await group.next()
                }

                guard !Task.isCancelled else { break }
                group.addTask {
                    let key = "\(namespace)/\(photo.library)/\(photo.media)/\(PictureKind.preview.rawValue)/\(photo.version)"
                    if let data = await ImagePipeline.shared.data(api.picture(photo.library, photo.media, .preview), key: key), !Task.isCancelled {
                        WidgetPictures.store(data, at: feed.picture(photo))
                    }
                }
            }
        }

        guard !Task.isCancelled else { return }
        // the pictures of every photo of the feed stay (those of an album the widget fetched itself too), the rest goes
        let shown = feed.memories.flatMap(\.photos) + feed.favorites + feed.random + feed.albums.flatMap(\.photos) + (feed.selections ?? []).flatMap(\.photos)
        let kept = Set(shown.map { feed.picture($0).lastPathComponent })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: WidgetStore.pictures.path)) ?? [] where !kept.contains(name) {
            try? FileManager.default.removeItem(at: WidgetStore.pictures.appendingPathComponent(name))
        }
    }
}

/// The people of MatPhoto for the widgets: the named ones (read again after an hour) and the photos of those a widget shows (after ten minutes) – a
/// sync makes the feed again often, MatPhoto is not asked each time. A MatPhoto without people (404) or offline: none, or what was read before.
actor WidgetPeople {
    private var cached: (connection: String, read: Date, people: [WidgetPerson])?
    private var read: [String: (read: Date, refs: [MediaRef])] = [:]

    func named(_ api: PhotoAPI, connection: String) async -> [WidgetPerson] {
        if let cached, cached.connection == connection, Date().timeIntervalSince(cached.read) < 3600 {
            return cached.people
        }

        do {
            let people = try await api.people()
                .filter { $0.hidden != true && !($0.name ?? "").trimmingCharacters(in: .whitespaces).isEmpty && $0.photoCount > 0 }
                .sorted { ($0.photoCount, $1.name ?? "") > ($1.photoCount, $0.name ?? "") }
                .prefix(300)
                .map { WidgetPerson(id: $0.id, name: $0.name ?? "", count: $0.photoCount) }
            cached = (connection, Date(), Array(people))
            return Array(people)
        } catch {
            return cached?.connection == connection ? cached?.people ?? [] : []
        }
    }

    /// The photos of each person; one that could not be read is missing.
    func media(_ ids: Set<String>, api: PhotoAPI, connection: String) async -> [String: [MediaRef]] {
        var result: [String: [MediaRef]] = [:]
        for id in ids {
            let key = "\(connection)/\(id)"
            if let kept = read[key], Date().timeIntervalSince(kept.read) < 600 {
                result[id] = kept.refs
            } else if let refs = try? await api.personMedia(id) {
                read[key] = (Date(), refs)
                result[id] = refs
            } else if let kept = read[key] {
                result[id] = kept.refs
            }
        }

        return result
    }
}

/// Makes the feed of the widgets from the index of the library (pure: tested in MatPhotoTests).
enum WidgetFeedBuilder {
    struct Input: Sendable {
        let connection: String
        let connectionName: String
        /// The photos of the timeline (no rejected ones), newest first.
        let items: [PhotoItem]
        /// Every photo (the albums take theirs from it, without the rejected ones).
        let all: [PhotoItem]
        let albums: [AlbumEntry]
        let hasFavorites: Bool
        /// The names of all libraries.
        let libraryNames: [String: String]
        var lists: [ListEntry] = []
        /// The named people of MatPhoto (none from a MatPhoto without people).
        var people: [WidgetPerson] = []
        /// The photos of the people the selections name (`people/{id}/media`); a person missing here could not be read.
        var personMedia: [String: [MediaRef]] = [:]
        /// What the widgets on the home screen show.
        var selections: [PhotoSelection] = []
        /// The selections of the feed before: kept when a person of theirs could not be read now (offline).
        var previous: [SelectionPhotos] = []

        /// The name of a library where there is more than one.
        func nameAmongOthers(_ library: String) -> String? {
            libraryNames.count > 1 ? libraryNames[library] : nil
        }
    }

    /// `memoriesOf`: the memories of the days from then, shown on the days from today (the screenshots).
    static func build(_ input: Input, today: Date, memoriesOf: Date? = nil, configured: Set<String> = [], calendar: Calendar = .current) -> PhotoFeed {
        let todayKey = WidgetDays.day(today)
        var memories = memories(of: input.items, from: memoriesOf ?? today, calendar: calendar)
        if memoriesOf != nil {
            memories = memories.enumerated().map { offset, memory in
                MemoryDay(day: WidgetDays.day(calendar.date(byAdding: .day, value: offset, to: today) ?? today), exact: memory.exact, photos: memory.photos, count: memory.count)
            }
        }
        let favorites = DailyPick.pick(input.items.filter { $0.media.favorite == true }, count: WidgetFeed.perSet, seed: "favorites" + todayKey, id: \.id)
        let random = DailyPick.pick(input.items.filter { !$0.media.isVideo }, count: WidgetFeed.perSet, seed: "random" + todayKey, id: \.id)
        var feed = PhotoFeed(connection: input.connection, connectionName: input.connectionName, updated: today, memories: memories,
                             favorites: favorites.map(photo), hasFavorites: input.hasFavorites, random: random.map(photo),
                             albums: albums(input, seed: todayKey, configured: configured))
        feed.people = input.people
        feed.keywords = keywords(of: input.all)
        let byID = Dictionary(input.all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        feed.lists = input.lists.map { entry in
            WidgetList(id: entry.id, name: entry.list.name, libraryName: input.nameAmongOthers(entry.library),
                       count: listItems(entry, in: input.all, byID: byID).count, smart: entry.list.isSmart)
        }
        feed.selections = input.selections.compactMap { selection in
            let unread = selection.people.contains { input.personMedia[$0] == nil }
            if unread, let kept = input.previous.first(where: { $0.selection == selection }) {
                return kept
            }

            return photos(of: selection, input, byID: byID, seed: todayKey)
        }
        return feed
    }

    /// The keywords of the photos (not the rejected ones), the most used first – the widget offers them to choose from.
    static func keywords(of items: [PhotoItem], limit: Int = 500) -> [WidgetKeyword] {
        var counts: [String: (name: String, count: Int)] = [:]
        for item in items where !item.media.isRejected {
            for keyword in Set((item.media.marks?.keywords ?? []).map { $0.trimmingCharacters(in: .whitespaces) }) where !keyword.isEmpty {
                counts[keyword.lowercased(), default: (keyword, 0)].count += 1
            }
        }

        return counts.values.sorted { ($0.count, $1.name) > ($1.count, $0.name) }.prefix(limit).map { WidgetKeyword(name: $0.name, count: $0.count) }
    }

    /// The photos of a list: a plain one by its ids, a smart one by its filter.
    private static func listItems(_ entry: ListEntry, in all: [PhotoItem], byID: [String: PhotoItem]) -> [PhotoItem] {
        if let filter = entry.list.smartFilter {
            return all.filter { $0.library == entry.library && filter.matches($0.media) }
        }

        return entry.list.mediaIds.compactMap { byID["\(entry.library)/\($0)"] }
    }

    /// The photos of a selection: those of any of its sources (people together: those all of them are on), the rejected ones left out, only the
    /// favorites when it says so; `perSelection` of them – by chance, others every day, or the newest.
    static func photos(of selection: PhotoSelection, _ input: Input, byID: [String: PhotoItem], seed: String) -> SelectionPhotos {
        var matched: [String: PhotoItem] = [:]
        func add(_ items: some Sequence<PhotoItem>) {
            for item in items {
                matched[item.id] = item
            }
        }

        if !selection.people.isEmpty {
            let sets = selection.people.map { Set((input.personMedia[$0] ?? []).map(\.key)) }
            let keys = selection.peopleTogether ? sets.dropFirst().reduce(sets[0]) { $0.intersection($1) } : sets.reduce(Set()) { $0.union($1) }
            add(keys.compactMap { byID[$0] })
        }

        if !selection.albums.isEmpty {
            let albums = Set(selection.albums)
            // the photo is in the album or in a folder below it
            add(input.all.filter { item in Self.albums(of: item).contains(where: albums.contains) })
        }

        if !selection.keywords.isEmpty {
            let keywords = Set(selection.keywords)
            add(input.all.filter { item in (item.media.marks?.keywords ?? []).contains { keywords.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) } })
        }

        for id in selection.lists {
            if let entry = input.lists.first(where: { $0.id == id }) {
                add(listItems(entry, in: input.all, byID: byID))
            }
        }

        if !selection.hasSources {
            add(input.all)
        }

        let items = matched.values.filter { !$0.media.isRejected && (!selection.favoritesOnly || $0.media.favorite == true) }
        let picked: [PhotoItem]
        switch selection.pick {
        case .byChance:
            picked = DailyPick.pick(items, count: WidgetFeed.perSelection, seed: "selection" + seed, id: \.id)
        case .newest:
            picked = Array(items.sorted { ($0.media.takenDate, $0.id) > ($1.media.takenDate, $1.id) }.prefix(WidgetFeed.perSelection))
        }

        return SelectionPhotos(selection: selection, count: items.count, photos: picked.map(photo))
    }

    /// The ids of the albums a photo counts in: its album and every folder above it. One at the top of the library is in the album of the library alone.
    private static func albums(of item: PhotoItem) -> [String] {
        let parts = item.media.albumPath.split(separator: "/")
        guard !parts.isEmpty else { return ["\(item.library)/"] }
        return (1...parts.count).map { "\(item.library)/\(parts[0..<$0].joined(separator: "/"))" }
    }

    static func photo(_ item: PhotoItem) -> WidgetPhoto {
        WidgetPhoto(library: item.library, media: item.media.id, version: item.media.pictureVersion ?? "", taken: item.media.takenDate, video: item.media.isVideo)
    }

    /// The memories of `days` days from `today`: photos taken on that day of the year in an earlier year; a day without any takes those of the week
    /// around it (three days before and after). At most `perDay`, spread over the years, the favorites and the best rated first, photos before videos.
    static func memories(of items: [PhotoItem], from today: Date, days: Int = WidgetFeed.days, calendar: Calendar = .current) -> [MemoryDay] {
        var byMonthDay: [String: [PhotoItem]] = [:]
        for item in items {
            byMonthDay[String(item.media.day.dropFirst(5).prefix(5)), default: []].append(item)
        }

        return (0..<days).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            let day = WidgetDays.day(date)
            let year = Int(day.prefix(4)) ?? 0
            let earlier = { (date: Date) -> [PhotoItem] in
                (byMonthDay[String(WidgetDays.day(date).dropFirst(5))] ?? []).filter { (Int($0.media.day.prefix(4)) ?? year) < year }
            }

            var candidates = earlier(date)
            var exact = true
            if candidates.isEmpty {
                exact = false
                for shift in [-3, -2, -1, 1, 2, 3] {
                    if let near = calendar.date(byAdding: .day, value: shift, to: date) {
                        candidates += earlier(near)
                    }
                }
            }

            guard !candidates.isEmpty else { return MemoryDay(day: day, exact: false, photos: []) }
            return MemoryDay(day: day, exact: exact, photos: spread(candidates, seed: day).map(photo), count: candidates.count)
        }
    }

    /// The best of each year in turn: favorites, then by stars, photos before videos; the day decides between equals.
    private static func spread(_ candidates: [PhotoItem], seed: String) -> [PhotoItem] {
        func score(_ item: PhotoItem) -> Int {
            (item.media.favorite == true ? 100 : 0) + (item.media.marks?.rating ?? 0) * 10 - (item.media.isVideo ? 50 : 0)
        }

        let years = Dictionary(grouping: candidates) { String($0.media.day.prefix(4)) }
            .mapValues { group in group.sorted { (score($0), DailyPick.hash(seed + $1.id)) > (score($1), DailyPick.hash(seed + $0.id)) } }
            .sorted { (score($0.value[0]), $1.key) > (score($1.value[0]), $0.key) }
            .map(\.value)
        var picked: [PhotoItem] = []
        var round = 0
        while picked.count < WidgetFeed.perDay {
            let next = years.compactMap { round < $0.count ? $0[round] : nil }
            if next.isEmpty { break }
            picked += next.prefix(WidgetFeed.perDay - picked.count)
            round += 1
        }

        return picked
    }

    /// Every album with photos and a few of them (those of the folders below counted in; the rejected ones left out).
    private static func albums(_ input: Input, seed: String, configured: Set<String>) -> [WidgetAlbum] {
        var byPath: [String: [PhotoItem]] = [:]
        for item in input.all where !item.media.isRejected {
            for album in Self.albums(of: item) {
                byPath[album, default: []].append(item)
            }
        }

        return input.albums.compactMap { album in
            guard let items = byPath[album.id], !items.isEmpty else { return nil }
            let count = configured.contains(album.id) ? WidgetFeed.perSet : WidgetFeed.perAlbum
            // (that of the photos at the top has the name of its library already)
            return WidgetAlbum(id: album.id, library: album.library, path: album.path, libraryName: album.isTop ? nil : input.nameAmongOthers(album.library),
                               count: items.count, photos: DailyPick.pick(items, count: count, seed: "album" + seed, id: \.id).map(photo),
                               title: album.isTop ? input.libraryNames[album.library] : nil)
        }
    }
}
