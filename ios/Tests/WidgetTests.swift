import XCTest
@testable import MatPhoto

final class WidgetTests: XCTestCase {
    private func item(_ id: String, _ taken: String, album: String = "A", rating: Int? = nil, favorite: Bool? = nil, rejected: Bool = false,
                      kind: String = "photo", keywords: [String] = []) -> PhotoItem {
        var marks = "null"
        if rating != nil || rejected || !keywords.isEmpty {
            let words = keywords.map { "\"\($0)\"" }.joined(separator: ",")
            marks = "{\"rating\":\(rating ?? 0)\(rejected ? ",\"flag\":\"reject\"" : ""),\"keywords\":[\(words)]}"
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

    /// Photos right in the folder of a library are in the album of its name: the widget had no album with them, and nowhere a name for it.
    func testThePhotosAtTheTopOfALibraryAreAnAlbumOfItsName() throws {
        let all = [item("1", "2025-01-01T10:00:00", album: ""), item("2", "2025-01-02T10:00:00", album: "2025")]
        func input(_ libraries: [String: String]) -> WidgetFeedBuilder.Input {
            WidgetFeedBuilder.Input(connection: "c", connectionName: "MatPhoto", items: all, all: all,
                                    albums: LibraryIndex.folders(of: "1", albums: [Album(path: "", photoCount: 1), Album(path: "2025", photoCount: 1)]),
                                    hasFavorites: true, libraryNames: libraries)
        }

        let two = input(["1": "Familie", "2": "Verein"])
        let feed = WidgetFeedBuilder.build(two, today: day("2026-12-10"), calendar: calendar)
        let top = try XCTUnwrap(feed.albums.first { $0.id == "1/" })
        XCTAssertEqual(top.name, "Familie")
        XCTAssertNil(top.libraryName, "it would stand there twice")
        XCTAssertEqual(top.photos.map(\.media), ["1"], "none of the albums beside it")
        let album = try XCTUnwrap(feed.albums.first { $0.id == "1/2025" })
        XCTAssertEqual(album.name, "2025")
        XCTAssertEqual(album.libraryName, "Familie")
        XCTAssertEqual(album.photos.map(\.media), ["2"])
        XCTAssertNil(WidgetFeedBuilder.build(input(["1": "Familie"]), today: day("2026-12-10"), calendar: calendar).albums.first { $0.id == "1/2025" }?.libraryName)
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        XCTAssertEqual(WidgetFeedBuilder.photos(of: PhotoSelection(albums: ["1/"]), two, byID: byID, seed: "x").photos.map(\.media), ["1"])

        // the feed another version of the app wrote is still read, and an album chosen that is gone has a name all the same
        let old = try JSONDecoder().decode(WidgetAlbum.self, from: Data(#"{"id":"1/2025","library":"1","path":"2025","count":1,"photos":[]}"#.utf8))
        XCTAssertEqual(old.name, "2025")
        XCTAssertEqual(AlbumQuery.name(of: "1/2025/Urlaub"), "Urlaub")
        XCTAssertEqual(AlbumQuery.name(of: "1/"), String(localized: "Album"))
    }

    // MARK: - people, albums, keywords and lists

    private func makeInput(_ all: [PhotoItem], lists: [ListEntry] = [], people: [String: [String]] = [:], selections: [PhotoSelection] = [],
                       previous: [SelectionPhotos] = []) -> WidgetFeedBuilder.Input {
        var input = WidgetFeedBuilder.Input(connection: "c", connectionName: "MatPhoto", items: LibraryIndex.memories(all), all: all,
                                            albums: LibraryIndex.folders(of: "1", albums: [Album(path: "2025/Urlaub", photoCount: 2)]),
                                            hasFavorites: true, libraryNames: [:])
        input.lists = lists
        input.people = people.keys.sorted().map { WidgetPerson(id: $0, name: $0.capitalized, count: people[$0]!.count) }
        input.personMedia = people.mapValues { $0.map { MediaRef(library: "1", id: $0) } }
        input.selections = selections
        input.previous = previous
        return input
    }

    func testASelectionIsTheSameWhateverTheOrderOfTheChoice() {
        let one = PhotoSelection(people: ["b", "a"], albums: ["1/X"], keywords: ["Familie", "urlaub"], peopleTogether: true)
        let two = PhotoSelection(people: ["a", "b", "a"], albums: ["1/X"], keywords: ["Urlaub", "familie"], peopleTogether: true)
        XCTAssertEqual(one, two)
        XCTAssertEqual(one.keywords, ["familie", "urlaub"])
        // together means something only with two people
        XCTAssertFalse(PhotoSelection(people: ["a"], peopleTogether: true).peopleTogether)
        XCTAssertTrue(PhotoSelection().isEmpty)
        XCTAssertFalse(PhotoSelection(favoritesOnly: true).isEmpty)
        XCTAssertFalse(PhotoSelection(favoritesOnly: true).hasSources)
    }

    func testASelectionTakesThePhotosOfAnyOfItsSources() {
        let all = [
            item("anna", "2025-01-01T10:00:00", album: "2024"),
            item("both", "2025-01-02T10:00:00", album: "2024", favorite: true),
            item("ben", "2025-01-03T10:00:00", album: "2024"),
            item("urlaub", "2025-01-04T10:00:00", album: "2025/Urlaub/Tag 1"),
            item("tagged", "2025-01-05T10:00:00", album: "2023", keywords: ["Familie"]),
            item("listed", "2025-01-06T10:00:00", album: "2023"),
            item("starred", "2025-01-07T10:00:00", album: "2023", rating: 5),
            item("rejected", "2025-01-08T10:00:00", album: "2025/Urlaub", rejected: true),
            item("other", "2025-01-09T10:00:00", album: "2023"),
        ]
        let plain = ListEntry(library: "1", list: PhotoList(id: "7", name: "Fotobuch", mediaIds: ["listed", "nothere"]))
        let people = ["anna": ["anna", "both"], "ben": ["both", "ben", "rejected"]]
        let input = makeInput(all, lists: [plain], people: people)
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        func ids(_ selection: PhotoSelection) -> Set<String> {
            Set(WidgetFeedBuilder.photos(of: selection, input, byID: byID, seed: "2026-12-11").photos.map(\.media))
        }

        XCTAssertEqual(ids(PhotoSelection(people: ["anna", "ben"])), ["anna", "both", "ben"])
        XCTAssertEqual(ids(PhotoSelection(people: ["anna", "ben"], peopleTogether: true)), ["both"])
        XCTAssertEqual(ids(PhotoSelection(people: ["anna", "ben"], favoritesOnly: true)), ["both"])
        // the album with the folders below it, a keyword whatever its case, a list – any of them; never a rejected photo
        XCTAssertEqual(ids(PhotoSelection(albums: ["1/2025/Urlaub"], keywords: ["familie"], lists: ["1/7"])), ["urlaub", "tagged", "listed"])
        XCTAssertEqual(ids(PhotoSelection(people: ["anna"], albums: ["1/2025/Urlaub"])), ["anna", "both", "urlaub"])
        // only the favorites: all of them
        XCTAssertEqual(ids(PhotoSelection(favoritesOnly: true)), ["both"])
        let all9 = WidgetFeedBuilder.photos(of: PhotoSelection(people: ["anna", "ben"]), input, byID: byID, seed: "x")
        XCTAssertEqual(all9.count, 3)
    }

    func testTheNewestAreTheNewestAndAnyOfThemChangeEveryDay() {
        let all = (1...60).map { item("p\($0)", String(format: "2025-02-%02dT10:00:00", $0 % 28 + 1), album: "2023", keywords: ["Familie"]) }
        let input = makeInput(all)
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        let newest = WidgetFeedBuilder.photos(of: PhotoSelection(keywords: ["Familie"], pick: .newest), input, byID: byID, seed: "2026-12-11")
        XCTAssertEqual(newest.count, 60)
        XCTAssertEqual(newest.photos.count, WidgetFeed.perSelection)
        XCTAssertEqual(newest.photos.first?.taken, "2025-02-28T10:00:00")
        let today = WidgetFeedBuilder.photos(of: PhotoSelection(keywords: ["Familie"]), input, byID: byID, seed: "2026-12-11")
        let tomorrow = WidgetFeedBuilder.photos(of: PhotoSelection(keywords: ["Familie"]), input, byID: byID, seed: "2026-12-12")
        XCTAssertEqual(today.photos.count, WidgetFeed.perSelection)
        XCTAssertNotEqual(today.photos, tomorrow.photos)
    }

    func testTheFeedHasTheChoicesAndKeepsASelectionWhosePeopleCouldNotBeRead() {
        let all = [item("1", "2025-01-01T10:00:00", keywords: ["Familie", "Berge"]), item("2", "2025-01-02T10:00:00", keywords: ["familie"]),
                   item("3", "2025-01-03T10:00:00", rejected: true, keywords: ["Müll"])]
        let smart = ListEntry(library: "1", list: PhotoList(id: "9", name: "Alles", mediaIds: [],
                                                           smartFilter: try! JSONDecoder().decode(SmartFilter.self, from: Data("{}".utf8))))
        let withAnna = PhotoSelection(people: ["anna"])
        let kept = SelectionPhotos(selection: withAnna, count: 1, photos: [WidgetFeedBuilder.photo(all[0])])
        // anna could not be read (offline): what the feed had stays
        var offline = makeInput(all, lists: [smart], selections: [withAnna, PhotoSelection(keywords: ["Berge"])], previous: [kept])
        offline.personMedia = [:]
        let feed = WidgetFeedBuilder.build(offline, today: day("2026-12-11"), calendar: calendar)
        XCTAssertEqual(feed.keywords, [WidgetKeyword(name: "Familie", count: 2), WidgetKeyword(name: "Berge", count: 1)])
        XCTAssertEqual(feed.lists?.first?.smart, true)
        XCTAssertEqual(feed.photos(of: withAnna), kept)
        XCTAssertEqual(feed.photos(of: PhotoSelection(keywords: ["berge"]))?.photos.map(\.media), ["1"])
        XCTAssertNil(feed.photos(of: PhotoSelection(keywords: ["Müll"])))
    }

    // MARK: - how often

    func testTheTimelineChangesThePhotoAsOftenAsChosen() {
        let now = WidgetDays.date("2026-12-11")!.addingTimeInterval(10 * 3600 + 7 * 60)
        let quarter = PhotoTimeline.moments(from: now, every: .quarterHour, calendar: calendar)
        XCTAssertEqual(quarter.count, PhotoTimeline.entries)
        XCTAssertEqual(quarter[0], now)
        XCTAssertEqual(quarter[1], WidgetDays.date("2026-12-11")!.addingTimeInterval(10 * 3600 + 15 * 60))
        XCTAssertEqual(quarter[5].timeIntervalSince(quarter[1]), 4 * 15 * 60)
        let threeHours = PhotoTimeline.moments(from: now, every: .threeHours, calendar: calendar)
        XCTAssertEqual(threeHours[1], WidgetDays.date("2026-12-11")!.addingTimeInterval(12 * 3600))
        let daily = PhotoTimeline.moments(from: now, every: .day, calendar: calendar)
        XCTAssertEqual(daily[1], WidgetDays.date("2026-12-12"))
        // each interval the next photo, also across midnight
        let photos = (0..<5).map { WidgetPhoto(library: "1", media: "\($0)", version: "", taken: "2025-01-01T10:00:00", video: false) }
        let first = PhotoTimeline.rotated(photos, at: quarter[1], every: .quarterHour, calendar: calendar)
        let second = PhotoTimeline.rotated(photos, at: quarter[2], every: .quarterHour, calendar: calendar)
        XCTAssertEqual(photos.firstIndex(of: second[0]), (photos.firstIndex(of: first[0])! + 1) % 5)
        let lastOfDay = PhotoTimeline.slot(WidgetDays.date("2026-12-12")!.addingTimeInterval(-60), every: .hour, calendar: calendar)
        XCTAssertEqual(PhotoTimeline.slot(WidgetDays.date("2026-12-12")!, every: .hour, calendar: calendar), lastOfDay + 1)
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

    // MARK: - what the backup widget is given

    private let counted = Date(timeIntervalSince1970: 1_800_000_000)

    private func backup(_ pending: Int?, id: String = "a", sending: Int = 0, waiting: Int? = nil, limited: Bool = false,
                        updated: Date? = nil) -> BackupSummary {
        let target = BackupSummary.Target(id: id, name: "MatPhoto", nas: false, pending: pending, done: 10, running: 0, lastSuccess: nil, blocked: nil,
                                          error: nil, waiting: waiting, skipped: pending.map { _ in 0 }, total: pending.map { 10 + $0 }, sending: sending)
        return BackupSummary(updated: updated ?? counted, allowed: true, limited: limited, targets: [target])
    }

    /// What the feed wrote for the widget, and how often it had it made again.
    private final class Shown {
        var saved: [BackupSummary] = []
        var reloads = 0
        var reloaded: XCTestExpectation?
    }

    private func feed(_ shown: Shown, last: BackupSummary? = nil) -> BackupWidgetFeed {
        BackupWidgetFeed(last: last, save: { shown.saved.append($0) }, reload: {
            shown.reloads += 1
            shown.reloaded?.fulfill()
        })
    }

    /// The app was left within ten seconds: iOS suspended it before the widget was made again, and it showed the state before for hours.
    func testTheWidgetGetsTheLastStateBeforeIOSSuspendsTheApp() {
        let shown = Shown()
        let feed = feed(shown)
        shown.reloaded = expectation(description: "the first state goes at once")
        feed.update(backup(3))
        waitForExpectations(timeout: 5)
        shown.reloaded = nil

        feed.update(backup(0))
        XCTAssertEqual(shown.saved.map(\.pending), [3, 0])
        XCTAssertEqual(shown.reloads, 1, "not after every file")
        feed.flush()
        XCTAssertEqual(shown.reloads, 2)
        feed.flush()
        XCTAssertEqual(shown.reloads, 2, "nothing waits any more")
    }

    /// Each time the app was opened the widget fell back to "Not counted yet", and often stayed there.
    func testATargetCountedAnewKeepsItsLastNumbersInTheWidget() {
        let shown = Shown()
        let feed = feed(shown, last: backup(0, sending: 1, waiting: 4))
        feed.update(backup(nil, updated: counted + 60))
        XCTAssertTrue(shown.saved.isEmpty, "there is nothing new to say: \(shown.saved)")
        feed.update(backup(2, waiting: 4, updated: counted + 90))
        XCTAssertEqual(shown.saved, [backup(2, waiting: 4, updated: counted + 90)], "now it was counted")

        // the time stays that of the numbers
        let kept = backup(nil, updated: counted + 7200).keeping(backup(0))
        XCTAssertEqual(kept, backup(0))
        XCTAssertEqual(BackupState(kept, at: counted + 7200), .done)
        XCTAssertEqual(BackupState(kept, at: counted + 48 * 3600), .stale(counted))
    }

    func testNumbersThatSayNothingAnyMoreAreNotKept() {
        let before = backup(0)
        let now = backup(nil, updated: counted + 60)
        XCTAssertEqual(now.keeping(before, except: ["a"]), now, "other albums, or another place")
        XCTAssertEqual(BackupState(now.keeping(before, except: ["a"]), at: counted + 60), .notCounted)
        XCTAssertEqual(backup(nil, id: "b").keeping(before).pending, nil, "a new target")
        XCTAssertNil(backup(nil, limited: true).keeping(before).pending, "the app sees other photos now")
        XCTAssertNil(now.keeping(nil).pending)
    }

    /// `updated` says how old "up to date" is, so the app has to write it again – not after every file.
    func testTheSameStateIsWrittenAgainAfterAWhile() {
        let shown = Shown()
        let feed = feed(shown, last: backup(0))
        feed.update(backup(0, updated: counted + 10))
        XCTAssertTrue(shown.saved.isEmpty)
        feed.update(backup(0, updated: counted + 7200))
        XCTAssertEqual(shown.saved.map(\.updated), [counted + 7200])
        XCTAssertEqual(BackupState(shown.saved.last, at: counted + 37 * 3600), .done, "looked at two hours later")
    }
}
