import XCTest
@testable import MatPhoto

/// What the choice of an album offers: the order, the search, the albums of the same days, the name and the folder of a new one.
final class AlbumChoicesTests: XCTestCase {
    private func albums(_ paths: String...) -> [AlbumOption] {
        paths.map { AlbumOption(path: $0, photoCount: 1) }
    }

    private func item(_ id: String, _ album: String, _ day: String, in library: String = "1") throws -> PhotoItem {
        let json = #"{"id":"\#(id)","albumPath":"\#(album)","fileName":"IMG_\#(id).JPG","kind":"photo","takenDate":"\#(day)T10:00:00"}"#
        return PhotoItem(library: library, media: try JSONDecoder().decode(Media.self, from: Data(json.utf8)))
    }

    private func days(_ items: PhotoItem...) -> [DaySection] {
        var items = items
        LibraryIndex.sort(&items)
        return LibraryIndex.sections(of: items)
    }

    // MARK: - dates and order

    func testTheDateOfAName() {
        func parts(_ name: String) -> [Int]? { AlbumDate(of: name).map { [$0.year, $0.month, $0.day] } }
        XCTAssertEqual(parts("2026.12.24 Christmas"), [2026, 12, 24])
        XCTAssertEqual(parts("2026-12-24"), [2026, 12, 24])
        XCTAssertEqual(parts("20261224 Christmas"), [2026, 12, 24])
        XCTAssertEqual(parts("2026.12.24-26 Christmas"), [2026, 12, 24])
        XCTAssertEqual(parts("2026.12"), [2026, 12, 0])
        XCTAssertEqual(parts("2010 Ausflug"), [2010, 0, 0])
        XCTAssertEqual(parts("2026"), [2026, 0, 0])
        XCTAssertNil(parts("20260 Euro"), "a number is no year")
        XCTAssertNil(parts("Christmas 2026"))
        XCTAssertNil(parts("1080p"))
        XCTAssertNil(parts(""))
    }

    /// The newest first, the names without a date after them, an album before those in it.
    func testTheNewestAlbumStandsFirst() {
        let sorted = AlbumOrder.sorted(["Reisen", "2025", "2026/2026.05.12 Gardasee", "2026", "Ägypten", "2026/Garten", "2026/2026.12.24 Christmas", "2025/2025.08.03 Rome",
                                        "Reisen/Paris", "2026/2026.05.12 Bardolino"]) { $0 }
        XCTAssertEqual(sorted, ["2026", "2026/2026.12.24 Christmas", "2026/2026.05.12 Bardolino", "2026/2026.05.12 Gardasee", "2026/Garten", "2025",
                                "2025/2025.08.03 Rome", "Ägypten", "Reisen", "Reisen/Paris"])
    }

    func testTheAlbumsFolderByFolder() {
        let groups = AlbumChoices.groups(albums("Garten", "2025/2025.08.03 Rome", "2026/2026.05.12 Gardasee", "2026/2026.12.24 Christmas"))
        XCTAssertEqual(groups.map(\.folder), ["2026", "2025", ""])
        XCTAssertEqual(groups.first?.albums.map(\.name), ["2026.12.24 Christmas", "2026.05.12 Gardasee"])
    }

    // MARK: - the search

    func testEveryWordOfTheSearchCounts() {
        let all = albums("2026/2026.12.24 Weihnachten", "2025/2025.12.24 Weihnachten", "2026/Straße am See", "Café")
        func found(_ text: String) -> [String] { AlbumChoices.search(text, among: all).map(\.path) }
        XCTAssertEqual(found("weihn 2026"), ["2026/2026.12.24 Weihnachten"])
        XCTAssertEqual(found("  WEIHNACHTEN "), ["2026/2026.12.24 Weihnachten", "2025/2025.12.24 Weihnachten"])
        XCTAssertEqual(found("strasse"), ["2026/Straße am See"])
        XCTAssertEqual(found("cafe"), ["Café"])
        XCTAssertEqual(found("rom"), [])
        XCTAssertEqual(found(" ").count, 4)
    }

    /// Nothing has that name: the first row makes it, with the date of the photos and in the folder of their year.
    func testASearchForANewNameOffersToMakeIt() {
        let all = albums("2026/2026.05.12 Gardasee", "2026/Garten")
        XCTAssertEqual(AlbumChoices.made(of: "Weihnachten", days: ["2026-12-24", "2026-12-25"], format: nil, among: all), "2026/2026.12.24 Weihnachten")
        XCTAssertEqual(AlbumChoices.made(of: "Weihnachten", days: [], format: nil, among: []), "Weihnachten")
        XCTAssertNil(AlbumChoices.made(of: "garten", days: ["2026-12-24"], format: nil, among: all), "there is one")
        XCTAssertNil(AlbumChoices.made(of: "Gardasee", days: ["2026-05-12"], format: nil, among: all), "there is one with this date")
        XCTAssertEqual(AlbumChoices.made(of: "2026.01.02 Neujahr", days: ["2026-12-24"], format: nil, among: all), "2026/2026.01.02 Neujahr", "a date typed is taken")
        XCTAssertNil(AlbumChoices.made(of: " / ", days: ["2026-12-24"], format: nil, among: all))
        XCTAssertEqual(AlbumChoices.made(of: "Oma/Opa", days: [], format: nil, among: []), "Oma Opa", "a name, never a path")
    }

    // MARK: - a new album

    func testTheNameBeginsWithTheDateOfTheFirstPhoto() {
        XCTAssertEqual(AlbumChoices.date(of: ["2026-12-26", "2026-12-24"], format: "yyyy.MM.dd"), "2026.12.24")
        XCTAssertEqual(AlbumChoices.date(of: ["2026-02-04"], format: "yyyy-MM-dd"), "2026-02-04")
        XCTAssertEqual(AlbumChoices.date(of: ["2026-02-04"], format: "yyMMdd"), "260204")
        XCTAssertEqual(AlbumChoices.date(of: ["2026-02-04"], format: "d.M.yyyy"), "4.2.2026")
        XCTAssertEqual(AlbumChoices.date(of: ["2026-02-04"], format: "dddd, MMMM"), "2026.02.04", "no words of a language nobody knows here")
        XCTAssertEqual(AlbumChoices.date(of: ["2026-02-04"], format: ""), "2026.02.04")
        XCTAssertEqual(AlbumChoices.date(of: ["2025-01-01", "2026-12-24"], format: nil), "", "photos of two years have no date")
        XCTAssertEqual(AlbumChoices.date(of: [], format: nil), "")
    }

    func testANewAlbumGoesWhereThoseOfItsYearAre() {
        let all = albums("2026/2026.05.12 Gardasee", "2026/2026.06.01 Garten", "Reisen/2026.07.01 Rom", "Familie/2025/2025.08.03 Oma")
        XCTAssertEqual(AlbumChoices.folder(for: ["2026-12-24"], among: all), "2026")
        XCTAssertEqual(AlbumChoices.folder(for: ["2025-12-24"], among: all), "Familie/2025")
        XCTAssertEqual(AlbumChoices.folder(for: ["2027-01-01"], among: all), "2027", "a year without albums gets the folder the year before has")
        XCTAssertEqual(AlbumChoices.folder(for: ["2026-12-24"], among: albums("A", "B")), "")
        XCTAssertEqual(AlbumChoices.folder(for: ["2026-12-24"], among: albums("2026.05.12 Gardasee")), "")
        XCTAssertEqual(AlbumChoices.folder(for: ["2026-12-24"], among: albums("Fotos/2025.05.12 Gardasee")), "Fotos")
        XCTAssertEqual(AlbumChoices.folders(all, and: "2027"), ["", "2027", "2026", "Familie", "Familie/2025", "Reisen"])
    }

    // MARK: - the days

    /// The album that holds photos of the same day comes first, then those of the days beside it, the one with more photos before the other.
    func testAlbumsOfTheSameDaysFit() throws {
        let sections = days(try item("1", "2026/See", "2026-05-12"), try item("2", "2026/Berge", "2026-05-12"), try item("3", "2026/Berge", "2026-05-12"),
                            try item("4", "2026/Morgen", "2026-05-13"), try item("5", "2026/Weit", "2026-05-20"), try item("6", "", "2026-05-12"),
                            try item("7", "Anderswo", "2026-05-12", in: "2"), try item("8", "Kamerarolle", "2026-05-12"))
        XCTAssertEqual(AlbumFit.albums(for: ["2026-05-12"], of: "1", in: sections, except: ["Kamerarolle"]), ["2026/Berge", "2026/See", "2026/Morgen"])
        XCTAssertEqual(AlbumFit.albums(for: ["2026-05-14"], of: "1", in: sections), ["2026/Morgen", "2026/Berge", "2026/See", "Kamerarolle"].sorted { a, b in
            a == "2026/Morgen" || (b != "2026/Morgen" && a == "2026/Berge") || (b != "2026/Morgen" && b != "2026/Berge" && a < b)
        })
        XCTAssertEqual(AlbumFit.albums(for: [], of: "1", in: sections), [])
    }

    /// Photos of many days: each album counts from the nearest of them, over a change of the year too.
    func testTheAlbumsOfManyDays() throws {
        let sections = days(try item("1", "Neujahr", "2026-01-01"), try item("2", "Silvester", "2025-12-31"), try item("3", "Ostern", "2026-04-05"), try item("4", "Fern", "2026-02-15"))
        XCTAssertEqual(AlbumFit.albums(for: ["2025-12-31", "2026-04-02", "2026-07-01"], of: "1", in: sections), ["Silvester", "Neujahr", "Ostern"])
    }

    func testAddPhotosOpensNearTheDayOfTheAlbum() throws {
        let photos = [try item("1", "A", "2026-05-12"), try item("2", "A", "2026-05-12"), try item("3", "A", "2026-08-01")]
        XCTAssertEqual(AlbumFit.day(of: "A", photos: photos), "2026-05-12")
        XCTAssertEqual(AlbumFit.day(of: "2026/2026.12.24 Christmas", photos: []), "2026-12-24")
        XCTAssertNil(AlbumFit.day(of: "Garten", photos: []))
        let sections = days(try item("4", "B", "2026-05-20"), try item("5", "B", "2026-05-10"), try item("6", "B", "2025-01-01"))
        XCTAssertEqual(AlbumFit.nearest(to: "2026-05-12", in: sections), "2026-05-10")
        XCTAssertNil(AlbumFit.nearest(to: "2026-05-12", in: []))
    }

    // MARK: - used last

    func testTheLastFiveAlbumsAreKeptForEachLibrary() throws {
        let name = "RecentAlbumsTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        for album in ["A", "B", "C", "D", "E", "F", "B"] { RecentAlbums.remember(album, of: "1", in: "c", defaults: defaults) }
        RecentAlbums.remember("X", of: "2", in: "c", defaults: defaults)
        RecentAlbums.remember("Y", of: "1", in: "other", defaults: defaults)
        RecentAlbums.remember("", of: "1", in: "c", defaults: defaults)
        XCTAssertEqual(RecentAlbums.of("1", in: "c", defaults: defaults), ["B", "F", "E", "D", "C"])

        RecentAlbums.moved("B", to: "2026/B", of: "1", in: "c", defaults: defaults)
        XCTAssertEqual(RecentAlbums.of("1", in: "c", defaults: defaults).first, "2026/B")
        RecentAlbums.moved("2026", to: "Alt", of: "1", in: "c", defaults: defaults)
        XCTAssertEqual(RecentAlbums.of("1", in: "c", defaults: defaults).first, "Alt/B")

        RecentAlbums.cleanUp(keeping: ["c"], defaults: defaults)
        XCTAssertEqual(RecentAlbums.of("1", in: "other", defaults: defaults), [])
        XCTAssertEqual(RecentAlbums.of("2", in: "c", defaults: defaults), ["X"])
    }
}
