import MatKit
import XCTest
@testable import MatPhoto

/// What the app changes in a library against a real MatPhoto – the throwaway test stack, never a MatPhoto with real photos: `MATPHOTO_SERVER` +
/// `MATPHOTO_TOKEN` (skipped without them), in the library `MATPHOTO_TEST_LIBRARY` (default 1). Two devices, one of them behind the other: marks, the heart,
/// a list, an album with photos moved into it, the trash. Everything is taken back at the end.
@MainActor
final class LiveLibraryTests: XCTestCase {
    /// A name of its own per run.
    private let marker = "iOS-Test \(UUID().uuidString.prefix(8))"

    private var library: String {
        ProcessInfo.processInfo.environment["MATPHOTO_TEST_LIBRARY"].flatMap { $0.isEmpty ? nil : $0 } ?? "1"
    }

    /// A device of its own: two of them see each other only through MatPhoto.
    private func device() async throws -> PhotoLibrary {
        let environment = ProcessInfo.processInfo.environment
        guard let server = environment["MATPHOTO_SERVER"].flatMap({ $0.isEmpty ? nil : MatServer.normalize($0) }),
              let token = environment["MATPHOTO_TOKEN"], !token.isEmpty else {
            throw XCTSkip("no test MatPhoto (MATPHOTO_SERVER, MATPHOTO_TOKEN)")
        }

        let api = PhotoAPI(client: MatClient(baseURL: Account.apiBase(server), token: token))
        let photos = PhotoLibrary(api: api, store: LibraryStore(connection: "live", in: scratchFolder()))
        await photos.sync()
        XCTAssertNil(photos.error)
        XCTAssertTrue(photos.canWrite(library), "the library can be written")
        return photos
    }

    /// Photos no other test works with, as the device has them.
    private func photos(_ count: Int, of device: PhotoLibrary) throws -> [PhotoItem] {
        let found = device.index.items.filter { $0.library == library && !$0.media.isVideo && !$0.media.isRejected && !$0.media.albumPath.isEmpty }.suffix(count)
        return try XCTUnwrap(found.count == count ? Array(found) : nil, "\(count) photos in the test library")
    }

    func testMarksAndTheHeartOfTwoDevices() async throws {
        let one = try await device(), two = try await device()
        let photo = try XCTUnwrap(try photos(1, of: one).first)
        let before = one.marks(of: photo)
        let heart = photo.media.favorite ?? false
        let theirs = try XCTUnwrap(two.index.byID[photo.id])

        // the second device has read the photo before the first one changed it: each change takes only its own part
        try await one.changeMarks(photo) { $0.rating = 3 }
        try await two.changeMarks(theirs) { $0.keywords = ($0.keywords ?? []) + [self.marker] }
        // two changes in one go, one after the other
        async let label: Void = one.changeMarks(photo) { $0.label = "green" }
        async let flag: Void = one.changeMarks(photo) { $0.flag = "pick" }
        _ = try await (label, flag)
        try await one.setFavorite(photo, !heart)
        await one.sync()
        await two.sync()
        for (name, device) in [("one", one), ("two", two)] {
            let marks = device.marks(of: photo)
            XCTAssertEqual(marks.rating, 3, name)
            XCTAssertEqual(marks.label, "green", name)
            XCTAssertEqual(marks.flag, "pick", name)
            XCTAssertTrue(marks.keywords?.contains(marker) == true, "\(name): \(marks.keywords ?? [])")
            XCTAssertEqual(device.index.byID[photo.id]?.media.favorite, !heart, name)
        }

        try await one.setFavorite(photo, heart)
        try await one.changeMarks(photo) { $0 = before }
        await two.sync()
        XCTAssertEqual(two.marks(of: photo).keywords ?? [], before.keywords ?? [], "as before")
        XCTAssertEqual(two.marks(of: photo).rating ?? 0, before.rating ?? 0, "as before")
    }

    func testAListOfTwoDevices() async throws {
        let one = try await device(), two = try await device()
        let some = try photos(3, of: one)
        try await one.createList(marker, with: [some[0]], in: library)
        await two.sync()
        let entry = try XCTUnwrap(two.index.lists.first { $0.list.name == marker }, "the second device has the list")
        let mine = try XCTUnwrap(one.index.lists.first { $0.id == entry.id })

        // the second device names it while the first one, behind, puts photos on it
        try await two.renameList(entry, to: marker + " B")
        try await one.add([some[1], some[2], some[0]], to: mine)
        await two.sync()
        let now = try XCTUnwrap(two.current(entry))
        XCTAssertEqual(now.list.name, marker + " B")
        XCTAssertEqual(now.list.mediaIds, [some[0], some[1], some[2]].map(\.media.id), "each once, in the order they came")
        XCTAssertEqual(two.items(inList: now).map(\.id), [some[0], some[1], some[2]].map(\.id))

        try await one.remove([some[0]], from: mine)
        try await one.deleteList(mine)
        do {
            try await two.add([some[0]], to: entry)
            XCTFail("a list that is gone is not made again")
        } catch is ListGone {}
        await one.sync()
        XCTAssertNil(one.index.lists.first { $0.list.name.hasPrefix(marker) })
        XCTAssertNil(two.index.lists.first { $0.list.name.hasPrefix(marker) })
    }

    /// Two albums become one and two again, as the bar over the pages does it: `albums/merge` takes the empty one away, "Undo" makes it anew.
    func testTwoAlbumsBecomeOne() async throws {
        let one = try await device(), two = try await device()
        let some = try photos(4, of: one)
        let first = marker + " A", second = marker + " B"
        try await one.move(Array(some.prefix(2)), toAlbum: first, in: library)
        try await one.move(Array(some.suffix(2)), toAlbum: second, in: library)
        await two.sync()

        two.moves.shows = .seconds(120)
        two.startMerge(try XCTUnwrap(two.album(first, of: library)), into: second)
        await two.moves.last?.value
        XCTAssertEqual(two.moves.shown?.state, .done)
        XCTAssertNil(two.album(first, of: library), "the empty album is gone")
        await one.sync()
        XCTAssertNil(one.album(first, of: library), "on the other device, too")
        XCTAssertEqual(one.index.byAlbum["\(library)/\(second)"]?.count, 4)

        two.undo(try XCTUnwrap(two.moves.shown?.id))
        await two.moves.last?.value
        XCTAssertEqual(two.moves.shown?.state, .undone)
        await one.sync()
        func files(_ album: String) -> Set<String> { Set(one.index.byAlbum["\(library)/\(album)"]?.map(\.media.fileName) ?? []) }
        XCTAssertEqual(files(first), Set(some.prefix(2).map(\.media.fileName)))
        XCTAssertEqual(files(second), Set(some.suffix(2).map(\.media.fileName)))

        // everything where it was, and the albums away
        for (album, those) in [(first, some.prefix(2)), (second, some.suffix(2))] {
            for photo in those {
                let now = try XCTUnwrap(one.index.byAlbum["\(library)/\(album)"]?.first { $0.media.fileName == photo.media.fileName })
                try await one.move([now], to: photo.media.albumPath)
            }
            try await one.trashAlbum(try XCTUnwrap(one.album(album, of: library)))
        }
        await two.sync()
        XCTAssertNil(two.index.albums.first { $0.path.hasPrefix(marker) })
    }

    func testMovingIntoANewAlbumAndTheTrash() async throws {
        let one = try await device(), two = try await device()
        let some = try photos(3, of: one)
        let album = marker + "/Ausflug"
        var steps: [WorkProgress] = []
        try await one.move(some, toAlbum: album, in: library) { steps.append($0) }
        XCTAssertEqual(steps.last, WorkProgress(done: 3, total: 3))
        await two.sync()
        XCTAssertEqual(Set(two.index.byAlbum["\(library)/\(album)"]?.map(\.media.fileName) ?? []), Set(some.map(\.media.fileName)))

        // into the trash and back: the photo is where it was
        let moved = try XCTUnwrap(one.index.byAlbum["\(library)/\(album)"]?.first)
        try await one.trash([moved])
        XCTAssertNil(one.current(moved), "gone at once")
        let trash = try await one.trashItems(of: library)
        let thrown = try XCTUnwrap(trash.first { $0.fileName == moved.media.fileName }, "in the trash: \(trash.map(\.fileName))")
        await two.sync()
        XCTAssertNil(two.current(moved), "the second device sees it")
        try await one.restore([thrown.id], in: library)
        XCTAssertEqual(one.index.byAlbum["\(library)/\(album)"]?.count, 3, "it is back")

        // everything where it was, and the album away
        for photo in some {
            let now = try XCTUnwrap(one.index.byAlbum["\(library)/\(album)"]?.first { $0.media.fileName == photo.media.fileName })
            try await one.move([now], to: photo.media.albumPath)
        }

        // (the folder above it is no album of MatPhoto: it goes with the last one in it)
        try await one.trashAlbum(try XCTUnwrap(one.index.albums.first { $0.library == library && $0.path == album }))
        await two.sync()
        XCTAssertNil(two.index.albums.first { $0.path.hasPrefix(marker) }, "the album is gone, and the folder it was in")
        for photo in some {
            XCTAssertNotNil(two.index.byAlbum["\(library)/\(photo.media.albumPath)"]?.first { $0.media.fileName == photo.media.fileName }, photo.media.fileName)
        }
    }
}
