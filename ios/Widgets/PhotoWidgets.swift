import AppIntents
import SwiftUI
import WidgetKit

/// What a photo widget shows at one moment.
struct PhotoEntry: TimelineEntry {
    enum Kind: Equatable {
        /// The memories of `day` (`exact`: that day of the year, else the week around it).
        case memories(day: String, exact: Bool, count: Int)
        /// A day without memories: photos by chance.
        case library
        case random
        case favorites
        case album(name: String)
    }

    enum Message: Equatable {
        case notConnected
        case noPhotos
        case noFavorites
        case chooseAlbum
        case albumGone(String)
    }

    let date: Date
    var feed: PhotoFeed?
    /// The large one first.
    var photos: [WidgetPhoto] = []
    var kind: Kind
    var message: Message?

    /// Before anything is read: the tiles of the photo family.
    static func placeholder(_ kind: Kind) -> PhotoEntry {
        PhotoEntry(date: Date(), kind: kind)
    }
}

enum PhotoTimeline {
    /// An entry every hour for six hours, each with the next photo first; then the timeline is asked for again (four times a day, well within the
    /// budget of WidgetKit). A day of large photos is too much: WidgetKit refuses a timeline of some 13 MB and shows the placeholder.
    static let hours = 6

    static func hourly(from now: Date, calendar: Calendar = .current, _ entry: (Date, Int) -> PhotoEntry) -> Timeline<PhotoEntry> {
        let hour = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        var entries = [entry(now, 0)]
        for step in 1..<hours {
            if let date = calendar.date(byAdding: .hour, value: step, to: hour) {
                entries.append(entry(date, step))
            }
        }

        return Timeline(entries: entries, policy: .atEnd)
    }

    /// The photos turned so that the one of this hour comes first.
    static func rotated(_ photos: [WidgetPhoto], by step: Int, at date: Date, calendar: Calendar = .current) -> [WidgetPhoto] {
        guard photos.count > 1 else { return photos }
        let index = (calendar.component(.hour, from: date) + step) % photos.count
        return Array(photos[index...] + photos[..<index])
    }

    /// The photos whose pictures are there; all of them when none is (the tiles stand in).
    static func shown(_ photos: [WidgetPhoto], of feed: PhotoFeed) -> [WidgetPhoto] {
        let there = photos.filter { FileManager.default.fileExists(atPath: feed.picture($0).path) }
        return there.isEmpty ? photos : there
    }

    // MARK: - memories

    static func memories(at date: Date, step: Int, feed: PhotoFeed?) -> PhotoEntry {
        guard let feed else {
            return PhotoEntry(date: date, kind: .random, message: .notConnected)
        }

        let day = WidgetDays.day(date)
        if let memory = feed.memory(on: day), !memory.photos.isEmpty {
            let photos = shown(memory.photos, of: feed)
            return PhotoEntry(date: date, feed: feed, photos: rotated(photos, by: 0, at: date), kind: .memories(day: day, exact: memory.exact, count: memory.photos.count))
        }

        guard !feed.random.isEmpty else {
            return PhotoEntry(date: date, feed: feed, kind: .library, message: .noPhotos)
        }

        return PhotoEntry(date: date, feed: feed, photos: rotated(shown(feed.random, of: feed), by: 0, at: date), kind: .library)
    }
}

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

// MARK: - views

struct PhotoEntryView: View {
    let entry: PhotoEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .containerBackground(for: .widget) {
                if entry.message == nil && !family.isAccessory {
                    Color.black
                } else {
                    Color.clear
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if family.isAccessory {
            MemoriesAccessoryView(entry: entry)
        } else if let message = entry.message {
            MessageEntryView(message: message)
        } else {
            Collage(family: family, photos: entry.photos, feed: entry.feed, single: entry.kind == .random || entry.kind == .library) { hero in
                caption(hero)
            }
        }
    }

    @ViewBuilder
    private func caption(_ hero: WidgetPhoto?) -> some View {
        let compact = family == .systemSmall
        switch entry.kind {
        case let .memories(day, exact, _):
            if let hero {
                Caption(kicker: exact ? Text("On this day") : Text("This week"), kickerIcon: "clock.arrow.circlepath",
                        title: Text("\(WidgetDays.yearsAgo(hero, on: day)) years ago"), detail: hero.dayText, compact: compact)
            } else {
                Caption(kicker: Text("On this day"), kickerIcon: "clock.arrow.circlepath", compact: compact)
            }
        case .library:
            Caption(kicker: Text("From your library"), kickerIcon: "photo.on.rectangle", detail: hero?.dayText, compact: compact)
        case .random:
            Caption(detail: hero?.dayText, compact: compact)
        case .favorites:
            Caption(kicker: Text("Favorites"), kickerIcon: "heart.fill", detail: hero?.dayText, compact: compact)
        case let .album(name):
            Caption(kicker: Text("Album"), kickerIcon: "rectangle.stack", title: Text(verbatim: name), detail: hero?.dayText, compact: compact)
        }
    }
}

struct MessageEntryView: View {
    let message: PhotoEntry.Message

    var body: some View {
        switch message {
        case .notConnected:
            MessageView(icon: "photo.on.rectangle", title: Text("Not connected"), detail: Text("Connect a MatPhoto in the app."))
        case .noPhotos:
            MessageView(icon: "photo.on.rectangle", title: Text("No photos yet"))
        case .noFavorites:
            MessageView(icon: "heart", title: Text("No favorites yet"), detail: Text("Tap the heart on a photo in MatPhoto."))
        case .chooseAlbum:
            MessageView(icon: "rectangle.stack", title: Text("Choose an album"), detail: Text("Hold the widget and choose Edit Widget."))
        case let .albumGone(name):
            MessageView(icon: "rectangle.stack.badge.minus", title: Text(verbatim: name), detail: Text("This album has no photos or is gone."))
        }
    }
}

/// The memories on the lock screen: words only (photos are drawn in one colour there).
struct MemoriesAccessoryView: View {
    let entry: PhotoEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            if case let .memories(day, _, _) = entry.kind, let hero = entry.photos.first {
                Label { Text("\(WidgetDays.yearsAgo(hero, on: day)) years ago") } icon: { Image(systemName: "clock.arrow.circlepath") }
            } else {
                Label { Text("MatPhoto") } icon: { Image(systemName: "photo.on.rectangle") }
            }
        default:
            VStack(alignment: .leading, spacing: 1) {
                Label { Text("On this day") } icon: { Image(systemName: "clock.arrow.circlepath") }
                    .font(.headline)
                    .widgetAccentable()
                if case let .memories(day, exact, count) = entry.kind, let hero = entry.photos.first {
                    Text("\(WidgetDays.yearsAgo(hero, on: day)) years ago")
                        .font(.subheadline.weight(.semibold))
                    Text(exact ? String(localized: "\(count) photos") : String(localized: "\(count) photos this week"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if entry.message == .notConnected {
                    Text("Not connected")
                        .font(.caption)
                } else {
                    Text("No memories today")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension WidgetFamily {
    var isAccessory: Bool {
        switch self {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline: true
        default: false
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
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline])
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
