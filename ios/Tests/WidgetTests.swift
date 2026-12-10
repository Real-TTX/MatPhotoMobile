import XCTest
@testable import MatPhoto

final class WidgetTests: XCTestCase {
    private func item(_ id: String, _ taken: String, album: String = "A", rating: Int? = nil, favorite: Bool? = nil, rejected: Bool = false,
                      kind: String = "photo") -> PhotoItem {
        var marks = "null"
        if rating != nil || rejected {
            marks = "{\"rating\":\(rating ?? 0)\(rejected ? ",\"flag\":\"reject\"" : "")}"
        }
        let heart = favorite.map { ",\"favorite\":\($0)" } ?? ""
        let text = """
        {"id":"\(id)","albumPath":"\(album)","fileName":"IMG_\(id).JPG","kind":"\(kind)","takenDate":"\(taken)","pictureVersion":"v\(id)","marks":\(marks)\(heart)}
        """
        return PhotoItem(library: "1", media: try! JSONDecoder().decode(Media.self, from: Data(text.utf8)))
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private func day(_ text: String) -> Date {
        WidgetDays.date(text)!.addingTimeInterval(10 * 3600)
    }

    func testTheLinksOfTheWidgetsAreReadBack() {
        let link = WidgetLink.photo(connection: "c 1", library: "2", media: "47/a")
        XCTAssertEqual(WidgetLink(link.url), link)
        XCTAssertEqual(WidgetLink(WidgetLink.backup.url), .backup)
        XCTAssertEqual(WidgetLink.backup.url.absoluteString, "matphoto://backup")
        XCTAssertNil(WidgetLink(URL(string: "matphoto://photo?connection=c")!))
        XCTAssertNil(WidgetLink(URL(string: "https://photo.example.com/backup")!))
    }

    func testTheDailyPickStaysAllDayAndChangesTheNext() {
        let ids = (1...100).map(String.init)
        let today = DailyPick.pick(ids, count: 12, seed: "random2026-12-10") { $0 }
        XCTAssertEqual(today.count, 12)
        XCTAssertEqual(today, DailyPick.pick(ids.reversed(), count: 12, seed: "random2026-12-10") { $0 })
        XCTAssertNotEqual(today, DailyPick.pick(ids, count: 12, seed: "random2026-12-11") { $0 })
        XCTAssertEqual(DailyPick.pick(["a", "b"], count: 12, seed: "x") { $0 }.count, 2)
    }

    func testMemoriesAreThatDayInEarlierYearsSpreadOverTheYears() {
        let items = [
            item("now", "2026-12-10T09:00:00"),
            item("a1", "2025-12-10T09:00:00"),
            item("a2", "2025-12-10T10:00:00", rating: 4),
            item("a3", "2025-12-10T11:00:00"),
            item("b1", "2023-12-10T09:00:00", favorite: true),
            item("v1", "2023-12-10T10:00:00", kind: "video"),
            item("other", "2024-12-11T09:00:00"),
        ]
        let days = WidgetFeedBuilder.memories(of: items, from: day("2026-12-10"), days: 2, calendar: calendar)
        XCTAssertEqual(days.map(\.day), ["2026-12-10", "2026-12-11"])
        let first = days[0]
        XCTAssertTrue(first.exact)
        // not today's photo; the year of the favorite first, then the best of 2025 (stars); the next round: the video of 2023, one of 2025 …
        let ids = first.photos.map(\.media)
        XCTAssertEqual(Array(ids.prefix(3)), ["b1", "a2", "v1"])
        XCTAssertEqual(Set(ids.dropFirst(3)), ["a1", "a3"])
        XCTAssertEqual(WidgetDays.yearsAgo(first.photos[0], on: first.day), 3)
        XCTAssertEqual(days[1].photos.map(\.media), ["other"])
    }

    func testADayWithoutMemoriesTakesTheWeekAround() {
        let items = [item("near", "2024-03-03T09:00:00"), item("far", "2024-03-20T09:00:00")]
        let days = WidgetFeedBuilder.memories(of: items, from: day("2026-03-05"), days: 1, calendar: calendar)
        XCTAssertFalse(days[0].exact)
        XCTAssertEqual(days[0].photos.map(\.media), ["near"])
        let none = WidgetFeedBuilder.memories(of: items, from: day("2026-06-01"), days: 1, calendar: calendar)
        XCTAssertEqual(none[0].photos, [])
    }

    func testTheFeedLeavesRejectedPhotosOutOfTheAlbumsAndCountsFoldersIn() {
        let all = [
            item("1", "2025-01-01T10:00:00", album: "2025/Urlaub", favorite: true),
            item("2", "2025-01-02T10:00:00", album: "2025/Urlaub", rejected: true),
            item("3", "2025-01-03T10:00:00", album: "2025"),
        ]
        let albums = LibraryIndex.folders(of: "1", albums: [Album(path: "2025/Urlaub", photoCount: 2), Album(path: "2025", photoCount: 1)])
        let input = WidgetFeedBuilder.Input(connection: "c", connectionName: "MatPhoto", items: LibraryIndex.memories(all), all: all, albums: albums,
                                            hasFavorites: true, libraryNames: [:])
        let feed = WidgetFeedBuilder.build(input, today: day("2026-12-10"), calendar: calendar)
        XCTAssertEqual(feed.favorites.map(\.media), ["1"])
        XCTAssertEqual(Set(feed.random.map(\.media)), ["1", "3"])
        let urlaub = feed.albums.first { $0.id == "1/2025/Urlaub" }
        XCTAssertEqual(urlaub?.photos.map(\.media), ["1"])
        XCTAssertEqual(urlaub?.name, "Urlaub")
        XCTAssertEqual(Set(feed.albums.first { $0.id == "1/2025" }?.photos.map(\.media) ?? []), ["1", "3"])
        XCTAssertEqual(feed.memories.count, WidgetFeed.days)
        // the picture of a photo is the same file for the app and the widget, a new development another one
        let photo = feed.favorites[0]
        XCTAssertEqual(feed.picture(photo), WidgetStore.picture(connection: "c", photo))
        let developed = WidgetPhoto(library: photo.library, media: photo.media, version: "v2", taken: photo.taken, video: false)
        XCTAssertNotEqual(feed.picture(photo), feed.picture(developed))
    }

    func testTheBackupWidgetSumsTheTargets() {
        let last = Date(timeIntervalSince1970: 1_800_000_000)
        let summary = BackupSummary(updated: last, allowed: true, targets: [
            .init(id: "a", name: "MatPhoto", nas: false, pending: 3, done: 10, running: 0, lastSuccess: last, blocked: nil, error: nil, waiting: 5),
            .init(id: "b", name: "NAS", nas: true, pending: nil, done: 0, running: 0, lastSuccess: nil, blocked: nil, error: nil, waiting: nil),
        ])
        XCTAssertEqual(summary.pending, 3)
        XCTAssertEqual(summary.lastSuccess, last)
        XCTAssertEqual(summary.waiting, 5)
        XCTAssertFalse(summary.running)
        XCTAssertNil(BackupSummary(updated: last, allowed: true, targets: []).pending)
    }
}
