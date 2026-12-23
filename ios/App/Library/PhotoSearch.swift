import Foundation

/// What of the photos is shown: the filter menu of Photos.
struct PhotoFilter: Equatable, Sendable {
    var favorites = false
    var videos = false
    /// Three stars or more.
    var stars = false

    var isEmpty: Bool { self == PhotoFilter() }

    func takes(_ media: Media) -> Bool {
        (!favorites || media.favorite == true) && (!videos || media.isVideo) && (!stars || (media.marks?.rating ?? 0) >= 3)
    }
}

/// The search in Photos: every word must stand somewhere in what the app knows of a photo – the name of its file, its album, title, keywords, camera, year and
/// month –, without case and accents. It works on what is on the device, away from the main thread: a library has tens of thousands of photos.
actor PhotoSearch {
    private var known: [PhotoItem] = []
    private var texts: [String] = []

    /// The days with the photos that match, in the order they come. `items`: every photo; the rejected ones are left out here.
    func find(_ text: String, _ filter: PhotoFilter, in items: [PhotoItem]) -> [DaySection] {
        let words = AlbumChoices.words(text)
        if !words.isEmpty && known != items {
            // (the names of a month are the same for all its photos, and dear to make)
            var months: [Substring: String] = [:]
            texts = items.map { item in
                let month = item.media.takenDate.prefix(7)
                let names = months[month] ?? Self.names(ofMonth: item.media.day)
                months[month] = names
                return Self.text(of: item.media, month: names)
            }
            known = items
        }

        var hits: [PhotoItem] = []
        for (index, item) in items.enumerated() {
            // (another letter was typed)
            if index % 2000 == 0 && Task.isCancelled { return [] }
            guard !item.media.isRejected, filter.takes(item.media), words.isEmpty || words.allSatisfy(texts[index].contains) else { continue }
            hits.append(item)
        }

        return LibraryIndex.sections(of: hits)
    }

    /// All a word may stand in, ready to be compared.
    static func text(of media: Media, locale: Locale = .current) -> String {
        text(of: media, month: names(ofMonth: media.day, locale: locale))
    }

    private static func text(of media: Media, month: String) -> String {
        var parts = [media.fileName, media.albumPath, media.marks?.title ?? "", media.cameraMake ?? "", media.cameraModel ?? "", media.day, month]
        parts += media.marks?.keywords ?? []
        return AlbumChoices.plain(parts.joined(separator: " "))
    }

    /// The name of the month of a day, in the language of the app and in English.
    private static func names(ofMonth day: String, locale: Locale = .current) -> String {
        guard let date = CameraTime.day(day) else { return "" }
        return [locale, Locale(identifier: "en")].map { locale in
            var style = CameraTime.style().month(.wide)
            style.locale = locale
            return date.formatted(style)
        }.joined(separator: " ")
    }

    /// Whether a name (a place, a person) has every word.
    static func matches(_ words: [String], _ name: String) -> Bool {
        let name = AlbumChoices.plain(name)
        return !words.isEmpty && words.allSatisfy(name.contains)
    }
}
