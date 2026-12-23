import SwiftUI
import WidgetKit

// The entries and views of the photo widgets – compiled into the widgets and into the app (its DEBUG gallery of the widgets, MATPHOTO_WIDGET_GALLERY).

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
        /// People, albums, keywords and lists chosen: their names (the people first); none = only the favorites.
        case chosen(names: [String])
    }

    enum Message: Equatable {
        case notConnected
        case noPhotos
        case noFavorites
        case chooseAlbum
        case albumGone(String)
        /// "People, albums and more" without anything chosen.
        case chooseSources
        /// Chosen since the app last ran: the app has to find the photos (of people it asks MatPhoto).
        case openApp
        /// Nothing matches what was chosen.
        case nothingMatches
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
    /// Six entries – one each interval (an hour: six hours; a quarter of an hour: an hour and a half) –, each with the next photo first; then the
    /// timeline is asked for again (every quarter of an hour some 16 times a day, within the budget of WidgetKit). More is too much: a day of large
    /// photos made a timeline of some 13 MB, which WidgetKit refuses (it shows the placeholder).
    static let entries = 6

    /// The moments the photo changes from `now` on: now, then the start of each next interval (a day: midnight).
    static func moments(from now: Date, every interval: PhotoInterval, count: Int = entries, calendar: Calendar = .current) -> [Date] {
        let day = calendar.startOfDay(for: now)
        var moments = [now]
        if interval == .day {
            for step in 1..<count {
                if let date = calendar.date(byAdding: .day, value: step, to: day) {
                    moments.append(date)
                }
            }

            return moments
        }

        let minutes = interval.minutes
        let into = Int(now.timeIntervalSince(day) / 60) / minutes * minutes
        for step in 1..<count {
            if let date = calendar.date(byAdding: .minute, value: into + step * minutes, to: day) {
                moments.append(date)
            }
        }

        return moments
    }

    static func timeline(from now: Date, every interval: PhotoInterval = .hour, calendar: Calendar = .current, _ entry: (Date) -> PhotoEntry) -> Timeline<PhotoEntry> {
        Timeline(entries: moments(from: now, every: interval, calendar: calendar).map(entry), policy: .atEnd)
    }

    /// Which interval `date` is in, counted on from long ago: the next interval shows the next photo, also across midnight.
    static func slot(_ date: Date, every interval: PhotoInterval, calendar: Calendar = .current) -> Int {
        // days since a fixed day here (`ordinality(of: .day, in: .era)` gave midnight the day before)
        let reference = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1)) ?? Date(timeIntervalSinceReferenceDate: 0)
        let days = calendar.dateComponents([.day], from: reference, to: calendar.startOfDay(for: date)).day ?? 0
        guard interval != .day else { return days }
        let minutes = Int(date.timeIntervalSince(calendar.startOfDay(for: date)) / 60)
        return days * (1440 / interval.minutes) + minutes / interval.minutes
    }

    /// The photos turned so that the one of this interval comes first.
    static func rotated(_ photos: [WidgetPhoto], at date: Date, every interval: PhotoInterval = .hour, calendar: Calendar = .current) -> [WidgetPhoto] {
        guard photos.count > 1 else { return photos }
        // (an iPhone set to a day before 2001 counts below zero)
        let index = ((slot(date, every: interval, calendar: calendar) % photos.count) + photos.count) % photos.count
        return Array(photos[index...] + photos[..<index])
    }

    /// The photos whose pictures are there; all of them when none is (the tiles stand in).
    static func shown(_ photos: [WidgetPhoto], of feed: PhotoFeed) -> [WidgetPhoto] {
        let there = photos.filter { FileManager.default.fileExists(atPath: feed.picture($0).path) }
        return there.isEmpty ? photos : there
    }

    // MARK: - the photo widget

    /// What the photo widget of `configuration` shows at `date`.
    static func photo(_ configuration: PhotoWidgetIntent, feed: PhotoFeed, at date: Date) -> PhotoEntry {
        let interval = configuration.interval
        func entry(_ photos: [WidgetPhoto], _ kind: PhotoEntry.Kind) -> PhotoEntry {
            PhotoEntry(date: date, feed: feed, photos: rotated(shown(photos, of: feed), at: date, every: interval), kind: kind)
        }

        switch configuration.source {
        case .random:
            guard !feed.random.isEmpty else { return PhotoEntry(date: date, feed: feed, kind: .random, message: .noPhotos) }
            return entry(feed.random, .random)
        case .favorites:
            guard !feed.favorites.isEmpty else { return PhotoEntry(date: date, feed: feed, kind: .favorites, message: .noFavorites) }
            return entry(feed.favorites, .favorites)
        case .album:
            guard let chosen = configuration.album else { return PhotoEntry(date: date, feed: feed, kind: .album(name: ""), message: .chooseAlbum) }
            guard let album = feed.albums.first(where: { $0.id == chosen.id }), !album.photos.isEmpty else {
                return PhotoEntry(date: date, feed: feed, kind: .album(name: chosen.name), message: .albumGone(chosen.name))
            }

            return entry(album.photos, .album(name: album.name))
        case .chosen:
            let selection = configuration.selection
            let kind = PhotoEntry.Kind.chosen(names: configuration.chosenNames)
            guard !selection.isEmpty else { return PhotoEntry(date: date, feed: feed, kind: kind, message: .chooseSources) }
            guard let chosen = feed.photos(of: selection) else { return PhotoEntry(date: date, feed: feed, kind: kind, message: .openApp) }
            guard !chosen.photos.isEmpty else { return PhotoEntry(date: date, feed: feed, kind: kind, message: .nothingMatches) }
            return entry(chosen.photos, kind)
        }
    }

    // MARK: - memories

    static func memories(at date: Date, feed: PhotoFeed?) -> PhotoEntry {
        guard let feed else {
            return PhotoEntry(date: date, kind: .random, message: .notConnected)
        }

        let day = WidgetDays.day(date)
        if let memory = feed.memory(on: day), !memory.photos.isEmpty {
            let photos = shown(memory.photos, of: feed)
            return PhotoEntry(date: date, feed: feed, photos: rotated(photos, at: date), kind: .memories(day: day, exact: memory.exact, count: memory.count ?? memory.photos.count))
        }

        guard !feed.random.isEmpty else {
            return PhotoEntry(date: date, feed: feed, kind: .library, message: .noPhotos)
        }

        return PhotoEntry(date: date, feed: feed, photos: rotated(shown(feed.random, of: feed), at: date), kind: .library)
    }
}

// MARK: - views

struct PhotoEntryView: View {
    let entry: PhotoEntry
    /// The gallery of the app draws every family itself (`\.widgetFamily` is the system's).
    var forcedFamily: WidgetFamily?
    @Environment(\.widgetFamily) private var environmentFamily

    private var family: WidgetFamily { forcedFamily ?? environmentFamily }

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
            MemoriesAccessoryView(entry: entry, family: family)
        } else if let message = entry.message {
            MessageEntryView(message: message, family: family)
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
            // the name of an album says something about the person: hidden while the iPhone is locked (StandBy)
            Caption(kicker: Text("Album"), kickerIcon: "rectangle.stack", title: Text(verbatim: name), detail: hero?.dayText, compact: compact)
                .privacySensitive()
        case let .chosen(names):
            if names.isEmpty {
                Caption(kicker: Text("Favorites"), kickerIcon: "heart.fill", detail: hero?.dayText, compact: compact)
            } else {
                // the names of people and albums: hidden while the iPhone is locked, as the name of an album
                Caption(title: Text(verbatim: Self.names(names)), detail: hero?.dayText, compact: compact)
                    .privacySensitive()
            }
        }
    }

    /// "Anna, Ben" – "Anna, Ben +3" with more.
    static func names(_ names: [String]) -> String {
        names.count <= 2 ? names.joined(separator: ", ") : names.prefix(2).joined(separator: ", ") + " +\(names.count - 2)"
    }
}

struct MessageEntryView: View {
    let message: PhotoEntry.Message
    var family: WidgetFamily = .systemMedium

    var body: some View {
        switch message {
        case .notConnected:
            MessageView(icon: "photo.on.rectangle", title: Text("Not connected"), detail: Text("Connect a server in the app."), family: family)
        case .noPhotos:
            MessageView(icon: "photo.on.rectangle", title: Text("No photos yet"), family: family)
        case .noFavorites:
            MessageView(icon: "heart", title: Text("No favorites yet"), detail: Text("Tap the heart on a photo in MatPhoto."), family: family)
        case .chooseAlbum:
            MessageView(icon: "rectangle.stack", title: Text("Choose an album"), detail: Text("Hold the widget and choose Edit Widget."), family: family)
        case let .albumGone(name):
            MessageView(icon: "rectangle.stack.badge.minus", title: Text(verbatim: name), detail: Text("This album has no photos or is gone."), family: family)
                .privacySensitive()
        case .chooseSources:
            MessageView(icon: "person.2.crop.square.stack", title: Text("Choose what to show"), detail: Text("Hold the widget and choose Edit Widget."),
                        family: family)
        case .openApp:
            MessageView(icon: "arrow.up.forward.app", title: Text("Open MatPhoto"), detail: Text("It finds the photos of your choice."), family: family)
        case .nothingMatches:
            MessageView(icon: "photo.badge.exclamationmark", title: Text("No matching photos"), detail: Text("Hold the widget and choose Edit Widget."),
                        family: family)
        }
    }
}

/// The memories on the lock screen: words and numbers only – a photo is drawn in one colour there (and would show it to anyone who picks up the
/// iPhone). How many years ago and how many photos say nothing about the person.
struct MemoriesAccessoryView: View {
    let entry: PhotoEntry
    let family: WidgetFamily
    @Environment(\.isLuminanceReduced) private var dimmed

    private static let icon = "clock.arrow.circlepath"

    /// The years of the photo shown on the home screen this hour, and how many photos the day has.
    private var memory: (years: Int, count: Int, exact: Bool)? {
        guard case let .memories(day, exact, count) = entry.kind, let hero = entry.photos.first else { return nil }
        return (WidgetDays.yearsAgo(hero, on: day), count, exact)
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            if let memory {
                Label { Text("\(memory.years) years ago") } icon: { Image(systemName: Self.icon) }
            } else if entry.message == .notConnected {
                Label { Text("Not connected") } icon: { Image(systemName: "photo.on.rectangle") }
            } else {
                Label { Text("No memories today") } icon: { Image(systemName: Self.icon) }
            }
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: memory == nil ? "photo.on.rectangle" : Self.icon)
                        .font(.system(size: memory == nil ? 20 : 15, weight: .semibold))
                    if let memory {
                        Text(memory.count, format: .number)
                            .font(.system(.title3, design: .rounded).weight(.bold))
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                    }
                }
                .widgetAccentable()
                .padding(4)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(memory.map { Text("On this day: \($0.count) photos") } ?? Text("No memories today"))
        default:
            VStack(alignment: .leading, spacing: 0) {
                Label { Text("On this day") } icon: { Image(systemName: Self.icon) }
                    .font(.headline)
                    .lineLimit(1)
                    .widgetAccentable()
                if let memory {
                    Text("\(memory.years) years ago")
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    Text(memory.exact ? String(localized: "\(memory.count) photos") : String(localized: "\(memory.count) photos this week"))
                        .font(.subheadline)
                        .lineLimit(1)
                        .secondaryUnlessDimmed(dimmed)
                } else {
                    Text(entry.message == .notConnected ? String(localized: "Not connected") : String(localized: "No memories today"))
                        .font(.subheadline)
                        .lineLimit(2)
                        .secondaryUnlessDimmed(dimmed)
                }
            }
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension View {
    /// The second line in grey – but full white while the always-on display dims the lock screen (grey on dimmed is hardly readable).
    @ViewBuilder
    func secondaryUnlessDimmed(_ dimmed: Bool) -> some View {
        if dimmed {
            self
        } else {
            foregroundStyle(.secondary)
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
