import Foundation
import MatKit
import WidgetKit

/// Hands the widgets what they show: after every change of the photos shown (a sync, a heart, a move …) the feed of the MatPhoto shown – the memories of
/// the next days, favorites, photos by chance, the albums – and the pictures of what they will show, then their timelines are made again.
@MainActor
final class WidgetFeed {
    static let shared = WidgetFeed()

    /// How many days of memories the widgets get (they go on that long without the app).
    nonisolated static let days = 8
    nonisolated static let perDay = 6
    nonisolated static let perSet = 12
    nonisolated static let perAlbum = 8

    private var waiting: Task<Void, Never>?
    private var running: Task<Void, Never>?
    private var source: (connection: Connection, library: PhotoLibrary)?

    /// The photos shown changed: the feed is made again a few seconds later (a sync changes the index more than once).
    func changed(_ library: PhotoLibrary, of connection: Connection, delay: Duration = .seconds(3)) {
        source = (connection, library)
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

    /// No MatPhoto is shown any more: the widgets say so.
    func clear() {
        waiting?.cancel()
        waiting = nil
        source = nil
        WidgetStore.save(PhotoFeed?.none)
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: WidgetStore.pictures)
        }
        for kind in WidgetStore.photoKinds {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }

    private func update() {
        waiting = nil
        guard let source, !source.library.index.items.isEmpty || !source.library.libraries.isEmpty else { return }
        let (connection, library) = source
        let input = WidgetFeedBuilder.Input(connection: connection.id, connectionName: connection.name, items: library.index.sections.flatMap(\.items),
                                            all: library.index.items, albums: library.index.albums, hasFavorites: library.hasFavorites,
                                            libraryNames: library.libraries.count > 1 ? Dictionary(uniqueKeysWithValues: library.libraries.map { ($0.id, $0.name) }) : [:])
        let api = library.api
        let previous = running
        running = Task.detached(priority: .utility) {
            await previous?.value
            let configured = await Self.configuredAlbums()
            let feed = WidgetFeedBuilder.build(input, today: Date(), memoriesOf: Self.memoryDay, configured: configured)
            WidgetStore.save(feed)
            await Self.reload()
            await Self.prepare(feed, configured: configured, api: api)
            await Self.reload()
        }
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

    /// The albums the photo widgets on the home screen show.
    nonisolated private static func configuredAlbums() async -> Set<String> {
        // iOS 17 has only the variant with a completion
        let widgets: [WidgetInfo] = await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                continuation.resume(returning: (try? result.get()) ?? [])
            }
        }
        return Set(widgets.compactMap { widget in
            guard widget.kind == "MatPhotoPhoto", let intent = widget.widgetConfigurationIntent(of: PhotoWidgetIntent.self), intent.source == .album else {
                return nil
            }

            return intent.album?.id
        })
    }

    /// Fetches the pictures the widgets will show (from the pictures the app keeps, else from MatPhoto) and removes those no longer in the feed.
    nonisolated private static func prepare(_ feed: PhotoFeed, configured: Set<String>, api: PhotoAPI) async {
        var wanted: [WidgetPhoto] = feed.memories.flatMap(\.photos) + feed.favorites + feed.random
        wanted += feed.albums.filter { configured.contains($0.id) }.flatMap(\.photos)
        var seen: Set<URL> = []
        let missing = wanted.filter { seen.insert(feed.picture($0)).inserted && !FileManager.default.fileExists(atPath: feed.picture($0).path) }
        let namespace = feed.connection
        await withTaskGroup(of: Void.self) { group in
            // three at a time
            for (index, photo) in missing.enumerated() {
                if index >= 3 {
                    await group.next()
                }

                group.addTask {
                    let key = "\(namespace)/\(photo.library)/\(photo.media)/\(PictureKind.preview.rawValue)/\(photo.version)"
                    if let data = await ImagePipeline.shared.data(api.picture(photo.library, photo.media, .preview), key: key) {
                        WidgetPictures.store(data, at: feed.picture(photo))
                    }
                }
            }
        }

        // the pictures of every photo of the feed stay (those of an album the widget fetched itself too), the rest goes
        let kept = Set((feed.memories.flatMap(\.photos) + feed.favorites + feed.random + feed.albums.flatMap(\.photos)).map { feed.picture($0).lastPathComponent })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: WidgetStore.pictures.path)) ?? [] where !kept.contains(name) {
            try? FileManager.default.removeItem(at: WidgetStore.pictures.appendingPathComponent(name))
        }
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
        /// The names of the libraries when there are two or more.
        let libraryNames: [String: String]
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
        return PhotoFeed(connection: input.connection, connectionName: input.connectionName, updated: today, memories: memories,
                         favorites: favorites.map(photo), hasFavorites: input.hasFavorites, random: random.map(photo),
                         albums: albums(input, seed: todayKey, configured: configured))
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
        for item in input.all where !item.media.isRejected && !item.media.albumPath.isEmpty {
            // the photo counts in its album and in every folder above it
            let parts = item.media.albumPath.split(separator: "/")
            for depth in 1...parts.count {
                byPath["\(item.library)/\(parts[0..<depth].joined(separator: "/"))", default: []].append(item)
            }
        }

        return input.albums.compactMap { album in
            guard let items = byPath[album.id], !items.isEmpty else { return nil }
            let count = configured.contains(album.id) ? WidgetFeed.perSet : WidgetFeed.perAlbum
            return WidgetAlbum(id: album.id, library: album.library, path: album.path, libraryName: input.libraryNames[album.library],
                               count: items.count, photos: DailyPick.pick(items, count: count, seed: "album" + seed, id: \.id).map(photo))
        }
    }
}
