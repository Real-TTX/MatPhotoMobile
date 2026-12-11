import AppIntents
import SwiftUI
import WidgetKit


struct MemoriesProvider: TimelineProvider {
    func placeholder(in context: Context) -> PhotoEntry {
        .placeholder(.memories(day: WidgetDays.day(Date()), exact: true, count: 0))
    }

    func getSnapshot(in context: Context, completion: @escaping (PhotoEntry) -> Void) {
        let feed = WidgetStore.feed()
        completion(feed == nil && context.isPreview ? placeholder(in: context) : PhotoTimeline.memories(at: Date(), feed: feed))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PhotoEntry>) -> Void) {
        let feed = WidgetStore.feed()
        completion(PhotoTimeline.timeline(from: Date()) { PhotoTimeline.memories(at: $0, feed: feed) })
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

        return PhotoTimeline.photo(configuration, feed: feed, at: Date())
    }

    func timeline(for configuration: PhotoWidgetIntent, in context: Context) async -> Timeline<PhotoEntry> {
        guard let feed = WidgetStore.feed() else {
            return Timeline(entries: [PhotoEntry(date: Date(), kind: .random, message: .notConnected)], policy: .never)
        }

        // photos the app has not prepared (chosen since): a few fetched now, the rest at the next timeline
        switch configuration.source {
        case .album:
            if let id = configuration.album?.id, let album = feed.albums.first(where: { $0.id == id }) {
                await WidgetPictures.fetch(album.photos, of: feed)
            }
        case .chosen:
            if let chosen = feed.photos(of: configuration.selection) {
                await WidgetPictures.fetch(chosen.photos, of: feed)
            }
        default:
            break
        }

        let first = PhotoTimeline.photo(configuration, feed: feed, at: Date())
        guard first.message == nil else {
            // the app writes the feed and asks for the timeline again; until then a look every hour
            return Timeline(entries: [first], policy: .after(Date().addingTimeInterval(3600)))
        }

        return PhotoTimeline.timeline(from: Date(), every: configuration.interval) { PhotoTimeline.photo(configuration, feed: feed, at: $0) }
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
        // extra large: only on the iPad (iOS offers it nowhere else)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
        .contentMarginsDisabled()
    }
}

struct PhotoWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "MatPhotoPhoto", intent: PhotoWidgetIntent.self, provider: PhotoProvider()) { entry in
            PhotoEntryView(entry: entry)
        }
        .configurationDisplayName("Photo")
        .description("By chance, your favorites, or the people, albums, keywords and lists you choose – as often as you like.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}
