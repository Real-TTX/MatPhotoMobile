import XCTest
@testable import MatPhoto

/// The search and the filter of Photos.
final class PhotoSearchTests: XCTestCase {
    private func item(_ id: String, album: String = "A", day: String = "2026-07-14", more: String = "") throws -> PhotoItem {
        let json = #"{"id":"\#(id)","albumPath":"\#(album)","fileName":"IMG_\#(id).JPG","takenDate":"\#(day)T10:00:00"\#(more.isEmpty ? #","kind":"photo""# : "," + more)}"#
        return PhotoItem(library: "1", media: try JSONDecoder().decode(Media.self, from: Data(json.utf8)))
    }

    private func found(_ text: String, _ filter: PhotoFilter = PhotoFilter(), in items: [PhotoItem]) async -> [String] {
        await PhotoSearch().find(text, filter, in: items).flatMap { $0.items.map(\.media.id) }
    }

    func testEveryWordIsLookedForInAllTheAppKnows() async throws {
        let items = [
            try item("1", album: "2026/2026.12.24 Weihnachten", day: "2026-12-24"),
            try item("2", day: "2026-07-14", more: #""kind":"photo","cameraMake":"FUJIFILM","cameraModel":"X-T5","marks":{"title":"Müllers Hütte","keywords":["Oma","See"]}"#),
            try item("3", day: "2025-07-14")
        ]
        var hits = await found("weihn 2026", in: items)
        XCTAssertEqual(hits, ["1"])
        hits = await found("fujifilm oma", in: items)
        XCTAssertEqual(hits, ["2"])
        hits = await found("mullers HUTTE", in: items)
        XCTAssertEqual(hits, ["2"])
        hits = await found("july 2025", in: items)
        XCTAssertEqual(hits, ["3"])
        hits = await found("img_2", in: items)
        XCTAssertEqual(hits, ["2"])
        hits = await found("weihnachten 2025", in: items)
        XCTAssertEqual(hits, [])
        hits = await found("", in: items)
        XCTAssertEqual(hits, ["1", "2", "3"])
    }

    func testTheMonthIsFoundInTheLanguageOfTheApp() throws {
        let text = PhotoSearch.text(of: try item("1", day: "2026-03-14").media, locale: Locale(identifier: "de"))
        XCTAssertTrue(text.contains("marz"), text)
        XCTAssertTrue(text.contains("march"), text)
    }

    func testTheFilterTakesWhatIsAskedForTogether() async throws {
        let items = [try item("1", more: #""kind":"video","favorite":true,"marks":{"rating":2}"#), try item("2", more: #""kind":"photo","favorite":true,"marks":{"rating":3}"#),
                     try item("3", more: #""kind":"video","marks":{"rating":5}"#)]
        var hits = await found("", PhotoFilter(favorites: true), in: items)
        XCTAssertEqual(hits, ["1", "2"])
        hits = await found("", PhotoFilter(videos: true, stars: true), in: items)
        XCTAssertEqual(hits, ["3"])
        hits = await found("", PhotoFilter(favorites: true, stars: true), in: items)
        XCTAssertEqual(hits, ["2"])
    }

    /// Another day of photos: what was read before is not what is searched.
    func testASearchSeesWhatCameSince() async throws {
        let search = PhotoSearch()
        var items = [try item("1", album: "Garten")]
        let first = await search.find("garten", PhotoFilter(), in: items)
        XCTAssertEqual(first.count, 1)
        items = [try item("2", album: "Garten"), try item("1", album: "See")]
        let second = await search.find("garten", PhotoFilter(), in: items)
        XCTAssertEqual(second.flatMap { $0.items.map(\.media.id) }, ["2"])
    }

    func testAPlaceOrAPersonByItsName() {
        XCTAssertTrue(PhotoSearch.matches(AlbumChoices.words("munchen"), "München"))
        XCTAssertFalse(PhotoSearch.matches(AlbumChoices.words("munchen 2026"), "München"))
        XCTAssertFalse(PhotoSearch.matches([], "München"))
    }
}
