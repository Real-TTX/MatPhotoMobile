import XCTest
@testable import MatPhoto

/// The photos of the smart lists and the favourites kept with the index are what a look at every photo gives, whatever changed.
final class LibraryChoicesTests: XCTestCase {
    private func media(_ id: String, _ taken: String = "2024-07-14T10:00:00", rating: Int = 0, favorite: Bool = false, flag: String = "none", name: String = "IMG.JPG") -> Media {
        let text = """
        {"id":"\(id)","albumPath":"A","fileName":"\(name)","kind":"photo","takenDate":"\(taken)","marks":{"rating":\(rating),"flag":"\(flag)"},"favorite":\(favorite)}
        """
        return try! JSONDecoder().decode(Media.self, from: Data(text.utf8))
    }

    private func list(_ id: String, _ filter: String?) -> PhotoList {
        PhotoList(id: id, name: id, description: nil, mediaIds: [], smartFilter: filter.map { try! JSONDecoder().decode(SmartFilter.self, from: Data($0.utf8)) },
                  updateDate: nil)
    }

    private func ids(_ index: LibraryIndex, _ list: String) -> [String]? {
        index.choices.smart.first { $0.key.list.id == list }?.value.map(\.id)
    }

    func testAHeartOrAStarChangesThemAsIfTheyWereLookedForAnew() {
        var snapshot = LibrarySnapshot(revision: 1, media: ["1": media("1", rating: 5), "2": media("2"), "3": media("3", "2023-01-01T10:00:00", rating: 4, favorite: true)],
                                       lists: [list("best", #"{"minRating":4}"#), list("plain", nil)])
        let other = LibrarySnapshot(revision: 1, media: ["9": media("9", "2023-06-01T10:00:00", rating: 5, favorite: true), "8": media("8", favorite: true, flag: "reject")])
        var index = LibraryIndex.build([(library: "7", snapshot: snapshot)], elsewhere: [(library: "8", snapshot: other)])
        XCTAssertEqual(ids(index, "best"), ["7/1", "7/3"])
        XCTAssertNil(ids(index, "plain"), "its photos stand in the list itself")
        XCTAssertEqual(index.choices.favorites.map(\.id), ["8/9", "7/3"], "of every library, without the rejected ones")

        for photo in [media("2", rating: 4, favorite: true), media("1", rating: 3), media("3", "2023-01-01T10:00:00", rating: 5), media("2", rating: 5, favorite: true)] {
            snapshot.media[photo.id] = photo
            XCTAssertTrue(index.replace(PhotoItem(library: "7", media: photo)))
            let anew = LibraryIndex.build([(library: "7", snapshot: snapshot)], elsewhere: [(library: "8", snapshot: other)])
            XCTAssertEqual(ids(index, "best"), ids(anew, "best"))
            XCTAssertEqual(index.choices.favorites.map(\.id), anew.choices.favorites.map(\.id))
            XCTAssertEqual(index.choices.smart.values.first?.map { $0.media.marks?.rating }, anew.choices.smart.values.first?.map { $0.media.marks?.rating })
        }

        XCTAssertEqual(index.choices.favorites.map(\.id), ["7/2", "8/9"])
        // moved elsewhere: it got another name and stands once
        index.choices.replaceElsewhere(PhotoItem(library: "8", media: media("9", "2023-06-01T10:00:00", favorite: true, name: "Z (2).JPG")))
        XCTAssertEqual(index.choices.favorites.map(\.id), ["7/2", "8/9"])
        index.choices.replaceElsewhere(PhotoItem(library: "8", media: media("9", "2023-06-01T10:00:00")))
        XCTAssertEqual(index.choices.favorites.map(\.id), ["7/2"])
    }

    /// Stars for 500 photos at once: each of them changes its one place, on the main thread – no list is copied for it, however long it is.
    func testAStarCopiesNoList() throws {
        let entry = ListEntry(library: "7", list: list("best", #"{"minRating":1}"#))
        let items = (100..<400).reversed().map { PhotoItem(library: "7", media: media("\($0)", "2024-01-01T10:\($0 % 60 < 10 ? "0" : "")\($0 % 60):00", rating: 2, favorite: true)) }
        var sorted = items
        LibraryIndex.sort(&sorted)
        var choices = LibraryChoices(items: sorted, lists: [entry], elsewhere: [])
        func place() -> UnsafeRawPointer? { choices.smart[entry]?.withUnsafeBytes { $0.baseAddress } }
        let before = try XCTUnwrap(place())
        let photo = sorted[10]
        choices.replace(PhotoItem(library: "7", media: media(photo.media.id, photo.media.takenDate, rating: 5, favorite: true)))
        XCTAssertEqual(choices.smart[entry]?[10].media.marks?.rating, 5)
        XCTAssertEqual(place(), before)
    }

    func testAListWithAnotherFilterIsLookedForAnew() {
        let snapshot = LibrarySnapshot(revision: 1, media: ["1": media("1", rating: 5), "2": media("2", rating: 3)], lists: [list("a", #"{"minRating":4}"#), list("b", #"{"minRating":1}"#)])
        var index = LibraryIndex.build([(library: "7", snapshot: snapshot)])
        let lists = [ListEntry(library: "7", list: list("a", #"{"minRating":3}"#)), ListEntry(library: "7", list: list("b", #"{"minRating":1}"#))]
        XCTAssertEqual(index.choices.keep(lists), [lists[0]])
        XCTAssertNil(ids(index, "a"), "never the photos of the filter of before")
        XCTAssertEqual(ids(index, "b"), ["7/1", "7/2"])
        index.choices.add(LibraryChoices.photos(of: [lists[0]], in: index.items))
        XCTAssertEqual(ids(index, "a"), ["7/1", "7/2"])
        XCTAssertEqual(index.choices.keep([]), [])
        XCTAssertTrue(index.choices.smart.isEmpty)
    }
}
