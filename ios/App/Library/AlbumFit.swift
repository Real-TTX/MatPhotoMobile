import Foundation

/// The albums that fit photos by their days: those that hold photos of the same days already, or of the days right beside them.
enum AlbumFit {
    /// How many days away a photo may be to say something.
    static let reach = 3

    /// The paths of these albums, the nearest first, of those as near the one with the most photos of these days. `sections`: the days of the timeline.
    static func albums(for days: Set<String>, of library: String, in sections: [DaySection], except: Set<String> = []) -> [String] {
        let near = days.compactMap(CameraTime.day).sorted()
        guard !near.isEmpty else { return [] }
        var found: [String: (distance: Int, photos: Int)] = [:]
        for section in sections {
            guard let date = section.date, let distance = daysAway(date, near), distance <= reach else { continue }
            for item in section.items where item.library == library && !item.media.albumPath.isEmpty && !except.contains(item.media.albumPath) {
                let known = found[item.media.albumPath]
                if known == nil || distance < known!.distance {
                    found[item.media.albumPath] = (distance, 1)
                } else if distance == known!.distance {
                    found[item.media.albumPath] = (distance, known!.photos + 1)
                }
            }
        }

        return found.sorted { a, b in
            if a.value.distance != b.value.distance { return a.value.distance < b.value.distance }
            if a.value.photos != b.value.photos { return a.value.photos > b.value.photos }
            return a.key < b.key
        }.map(\.key)
    }

    /// How many days a day is from the nearest of these (sorted: thousands of photos chosen together are of a thousand days).
    private static func daysAway(_ day: Date, _ days: [Date]) -> Int? {
        var low = 0
        var high = days.count
        while low < high {
            let middle = (low + high) / 2
            if days[middle] < day { low = middle + 1 } else { high = middle }
        }

        let beside = [low - 1, low].filter(days.indices.contains).map { abs(days[$0].timeIntervalSince(day)) }.min()
        return beside.map { Int(($0 / (24 * 3600)).rounded()) }
    }

    /// The day an album is about: that of most of its photos (of as many the newest), else the one in its name.
    static func day(of album: String, photos: [PhotoItem]) -> String? {
        let counts = Dictionary(photos.map { ($0.media.day, 1) }, uniquingKeysWith: +)
        if let day = counts.max(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key { return day }
        guard let date = AlbumDate(of: AlbumOption(path: album).name) else { return nil }
        return String(format: "%04d-%02d-%02d", date.year, max(date.month, 1), max(date.day, 1))
    }

    /// The day of the timeline nearest to another one. (The days stand newest first.)
    static func nearest(to day: String, in sections: [DaySection]) -> String? {
        guard let wanted = CameraTime.day(day) else { return nil }
        return sections.min { a, b in distance(a, wanted) < distance(b, wanted) }?.id
    }

    private static func distance(_ section: DaySection, _ day: Date) -> TimeInterval {
        section.date.map { abs($0.timeIntervalSince(day)) } ?? .infinity
    }
}
