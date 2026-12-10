import AppIntents
import SwiftUI
import WidgetKit


struct MemoriesProvider: TimelineProvider {
    func placeholder(in context: Context) -> PhotoEntry {
        .placeholder(.memories(day: WidgetDays.day(Date()), exact: true, count: 0))
    }

    func getSnapshot(in context: Context, completion: @escaping (PhotoEntry) -> Void) {
        let feed = WidgetStore.feed()
        completion(feed == nil && context.isPreview ? placeholder(in: context) : PhotoTimeline.memories(at: Date(), step: 0, feed: feed))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PhotoEntry>) -> Void) {
        let feed = WidgetStore.feed()
        completion(PhotoTimeline.hourly(from: Date()) { date, step in PhotoTimeline.memories(at: date, step: step, feed: feed) })
    }
}

struct PhotoProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> PhotoEntry {
        .placeholder(.random)
    }

    func snapshot(for configuration: PhotoWidgetIntent, in context: Context) async -> PhotoEntry {
        guard let feed = WidgetStore.feed() else {
            return context.isPreview ? placeholder(in: context) : PhotoEntry(date: Date(), kind: .random, message: .notConnected)
        }

        return entry(configuration, feed: feed, at: Date())
    }

    func timeline(for configuration: PhotoWidgetIntent, in context: Context) async -> Timeline<PhotoEntry> {
        guard let feed = WidgetStore.feed() else {
            return Timeline(entries: [PhotoEntry(date: Date(), kind: .random, message: .notConnected)], policy: .never)
        }

        // the photos of an album the app has not prepared (it was chosen since): a few fetched now, the rest at the next timeline
        if configuration.source == .album, let id = configuration.album?.id, let album = feed.albums.first(where: { $0.id == id }) {
            await WidgetPictures.fetch(album.photos, of: feed)
        }

        let first = entry(configuration, feed: feed, at: Date())
        guard first.message == nil else {
            return Timeline(entries: [first], policy: .atEnd)
        }

        return PhotoTimeline.hourly(from: Date()) { date, _ in entry(configuration, feed: feed, at: date) }
    }

    private func entry(_ configuration: PhotoWidgetIntent, feed: PhotoFeed, at date: Date) -> PhotoEntry {
        switch configuration.source {
        case .random:
            guard !feed.random.isEmpty else { return PhotoEntry(date: date, feed: feed, kind: .random, message: .noPhotos) }
            return PhotoEntry(date: date, feed: feed, photos: PhotoTimeline.rotated(PhotoTimeline.shown(feed.random, of: feed), by: 0, at: date), kind: .random)
        case .favorites:
            guard !feed.favorites.isEmpty else { return PhotoEntry(date: date, feed: feed, kind: .favorites, message: .noFavorites) }
            return PhotoEntry(date: date, feed: feed, photos: PhotoTimeline.rotated(PhotoTimeline.shown(feed.favorites, of: feed), by: 0, at: date), kind: .favorites)
        case .album:
            guard let chosen = configuration.album else { return PhotoEntry(date: date, feed: feed, kind: .album(name: ""), message: .chooseAlbum) }
            guard let album = feed.albums.first(where: { $0.id == chosen.id }), !album.photos.isEmpty else {
                return PhotoEntry(date: date, feed: feed, kind: .album(name: chosen.name), message: .albumGone(chosen.name))
            }

            return PhotoEntry(date: date, feed: feed, photos: PhotoTimeline.rotated(PhotoTimeline.shown(album.photos, of: feed), by: 0, at: date),
                              kind: .album(name: album.name))
        }
    }
}

// MARK: - widgets

struct MemoriesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MatPhotoMemories", provider: MemoriesProvider()) { entry in
            PhotoEntryView(entry: entry)
        }
        .configurationDisplayName("On this day")
        .description("Your photos of this day in earlier years. A new one every hour.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
        .contentMarginsDisabled()
    }
}

struct PhotoWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "MatPhotoPhoto", intent: PhotoWidgetIntent.self, provider: PhotoProvider()) { entry in
            PhotoEntryView(entry: entry)
        }
        .configurationDisplayName("Photo")
        .description("A photo by chance, your favorites or an album. A new one every hour.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}
