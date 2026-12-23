import MatKit
import XCTest
@testable import MatPhoto

/// Moves, the trash, lists and marks of many photos in the background, and back again: no photo is lost or doubled, each goes back to the album it came from, and
/// what the bar says is so.
@MainActor
final class PhotoMovesTests: XCTestCase {
    private var server = FakeMatPhoto()
    private var root = URL(fileURLWithPath: "/dev/null")
    private let move = "POST libraries/1/media/move"

    override func setUp() async throws {
        StubServer.reset()
        PhotoLibrary.cleanUp(keeping: [])
        root = scratchFolder()
        server = FakeMatPhoto()
        serve()
    }

    /// What `FakeMatPhoto` leaves out: a photo in the trash has a number of its own there and names where it was; albums are renamed, merged and trashed.
    private func serve(merges: Bool = true) {
        let server = server
        StubServer.handler = { request in
            let shelf = server.shelf()
            func text(_ key: String) -> String { request.json?[key] as? String ?? "" }
            switch request.route {
            case "GET libraries/1/trash":
                return .json(shelf.trash.values.map { photo in
                    ["id": "t" + photo.id, "originalPath": photo.album.isEmpty ? photo.file : "\(photo.album)/\(photo.file)", "fileName": photo.file, "size": 1,
                     "deletedDate": photo.taken + "Z", "kind": "photo"] as [String: Any]
                })
            case "POST libraries/1/trash/restore":
                let ids = (request.json?["ids"] as? [String] ?? []).map { String($0.dropFirst()) }
                return server.answer(StubServer.Request(route: request.route, query: request.query, headers: request.headers, json: ["ids": ids]))
            case "POST libraries/1/albums/rename":
                for photo in shelf.photos.values where photo.album == text("path") { server.change(photo.id) { $0.album = text("newPath") } }
                server.dropAlbum(text("path"))
                server.makeAlbum(text("newPath"))
                return .json(["path": text("newPath"), "photoCount": 0] as [String: Any])
            case "POST libraries/1/albums/merge":
                guard merges else { return .refused(404) }
                for photo in shelf.photos.values where photo.album == text("from") { server.change(photo.id) { $0.album = text("into") } }
                server.dropAlbum(text("from"))
                return .json(["path": text("into"), "photoCount": 0, "moved": 0, "removed": true] as [String: Any])
            case "POST libraries/1/albums/trash":
                server.dropAlbum(text("path"))
                return .json([String: String]())
            default:
                return server.answer(request)
            }
        }
    }

    private func library() async -> PhotoLibrary {
        let library = PhotoLibrary(api: StubServer.api, store: LibraryStore(connection: "c", in: root), delay: .milliseconds(20))
        library.moves.shows = .seconds(60)
        await library.sync()
        return library
    }

    private func photos(_ ids: [String], in library: PhotoLibrary) throws -> [PhotoItem] {
        try ids.map { try XCTUnwrap(library.index.byID["1/" + $0], "no photo \($0)") }
    }

    /// Everything begun is over.
    private func done(_ library: PhotoLibrary) async {
        await library.moves.last?.value
    }

    private func state(_ library: PhotoLibrary) -> MoveJob.State? { library.moves.shown?.state }
    private func albums(_ ids: String...) -> [String?] { ids.map { server.photo($0)?.album } }

    // MARK: - into an album and back

    func testUndoBringsEachPhotoBackToTheAlbumItCameFrom() async throws {
        server.add(["1", "2"], album: "A")
        server.add(["3"], album: "B/C")
        server.add(["4"], album: "")
        server.add(["5"], album: "Gardasee")
        let library = await library()
        library.startMove(try photos(["1", "2", "3", "4", "5"], in: library), to: "Gardasee", in: "1")
        await done(library)
        XCTAssertEqual(state(library), .done)
        XCTAssertEqual(albums("1", "2", "3", "4", "5"), ["Gardasee", "Gardasee", "Gardasee", "Gardasee", "Gardasee"])
        XCTAssertEqual(library.moves.shown?.before?.count, 4, "the fifth was there already")
        XCTAssertEqual(library.moveNote?.button, .undo)
        XCTAssertEqual(library.moveNote?.album?.path, "Gardasee")
        XCTAssertEqual(library.recentAlbums(of: "1"), ["Gardasee"])

        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(state(library), .undone)
        XCTAssertEqual(albums("1", "2", "3", "4", "5"), ["A", "A", "B/C", "", "Gardasee"])
        XCTAssertEqual(server.shelf().photos.count, 5)
    }

    /// A name typed in the picker: the album is made, and goes again with "Undo".
    func testANewAlbumGoesAgainWithUndo() async throws {
        server.add(["1"], album: "A")
        let library = await library()
        library.startMove(try photos(["1"], in: library), to: "2026/Neu", in: "1")
        await done(library)
        XCTAssertEqual(albums("1"), ["2026/Neu"])
        XCTAssertNotNil(library.album("2026/Neu", of: "1"))
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(albums("1"), ["A"])
        XCTAssertNil(library.album("2026/Neu", of: "1"))
    }

    /// Someone moved one of them on meanwhile: it stays where it is now.
    func testUndoLeavesAPhotoAloneThatWentOn() async throws {
        server.add(["1", "2"], album: "A")
        server.add(["3"], album: "C")
        let library = await library()
        library.startMove(try photos(["1", "2"], in: library), to: "B", in: "1")
        await done(library)
        server.change("1") { $0.album = "C" }
        await library.sync()
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(albums("1", "2"), ["C", "A"])
        XCTAssertEqual(state(library), .undone)
    }

    /// The second piece fails: the first is there, the bar says how many are not, and "Try again" brings those.
    func testWhatIsLeftIsSaidAndTriedAgain() async throws {
        let ids = (1...45).map(String.init)
        server.add(ids, album: "A")
        server.add(["99"], album: "B")
        let library = await library()
        server.failing = { [move] request in
            request.route == move && (request.json?["ids"] as? [String] ?? []).contains("30") ? .refused(500) : nil
        }
        library.startMove(try photos(ids, in: library), to: "B", in: "1")
        await done(library)
        guard case .left = state(library) else { return XCTFail("\(String(describing: state(library)))") }
        let there = server.shelf().photos.values.filter { $0.album == "B" }.count - 1
        XCTAssertEqual(there, 20)
        XCTAssertEqual(library.open(try XCTUnwrap(library.moves.shown)).count, 25)
        XCTAssertEqual(library.moveNote?.text, String(localized: "\(25) photos stayed behind"))
        XCTAssertEqual(library.moveNote?.button, .tryAgain)

        server.failing = nil
        library.tryAgain(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(state(library), .done)
        XCTAssertEqual(library.moves.shown?.before?.count, 45)
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(server.shelf().photos.values.filter { $0.album == "A" }.count, 45, "also those of the first try go back")
    }

    /// The connection breaks while MatPhoto goes on: a sync says that all are there, and the bar no longer says that something is left.
    func testAMoveThatWentThroughAfterAllIsDone() async throws {
        server.add(["1", "2"], album: "A")
        server.add(["3"], album: "B")
        let library = await library()
        var isOffline = true
        server.failing = { _ in isOffline ? .lost(.networkConnectionLost) : nil }
        library.startMove(try photos(["1", "2"], in: library), to: "B", in: "1")
        await done(library)
        guard case .left = state(library) else { return XCTFail("\(String(describing: state(library)))") }

        isOffline = false
        server.change("1") { $0.album = "B" }
        server.change("2") { $0.album = "B" }
        await library.sync()
        XCTAssertEqual(state(library), .done)
        XCTAssertEqual(library.moveNote?.button, .undo)
    }

    /// An older MatPhoto refuses the top of a library: said in one sentence, the others are back.
    func testBackToTheTopOnlyWhereTheServerAllowsIt() async throws {
        server.add(["1", "4"], album: "")
        server.add(["2"], album: "A")
        server.add(["3"], album: "B")
        let library = await library()
        library.startMove(try photos(["1", "2", "4"], in: library), to: "B", in: "1")
        await done(library)
        server.failing = { [move] request in
            request.route == move && request.json?["albumPath"] as? String == "" ? .refused(400, "No.") : nil
        }
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(state(library), .stuck(String(localized: "This server puts nothing back to the top of the library.")))
        XCTAssertEqual(albums("1", "2", "4"), ["B", "A", "B"])
        XCTAssertEqual(library.moveNote?.text, String(localized: "\(2) photos are still in “\("B")”"))
    }

    /// Two moves one after the other: the second waits, and the photos of both are where the last one put them.
    func testTheSecondMoveWaitsForTheFirst() async throws {
        server.add(["1", "2"], album: "A")
        let library = await library()
        let items = try photos(["1", "2"], in: library)
        library.startMove(items, to: "B", in: "1")
        library.startMove([items[0]], to: "C", in: "1")
        await done(library)
        XCTAssertEqual(albums("1", "2"), ["C", "B"])
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(albums("1", "2"), ["B", "B"], "back to where the second found it")
    }

    /// Nothing to do: no request, no bar.
    func testPhotosThatAreThereAlreadyNeedNoMove() async throws {
        server.add(["1"], album: "A")
        let library = await library()
        library.startMove(try photos(["1"], in: library), to: "A", in: "1")
        await done(library)
        XCTAssertTrue(StubServer.asked(move).isEmpty)
        XCTAssertNil(library.moves.shown)
    }

    func testWhatIsDoneLeavesTheBarByItself() async throws {
        server.add(["1"], album: "A")
        let library = await library()
        library.moves.shows = .milliseconds(30)
        library.startMove(try photos(["1"], in: library), to: "B", in: "1")
        await done(library)
        await eventually("the bar goes") { library.moves.shown == nil }
        XCTAssertEqual(albums("1"), ["B"])
    }

    // MARK: - the trash

    /// The number beside "Trash": asked for once the libraries are known, and again after something went there.
    func testTheTrashIsCountedAnewAfterSomethingWentThere() async throws {
        server.add(["1", "2"], album: "A")
        let library = await library()
        XCTAssertEqual(library.uncountedTrash, ["1"])
        XCTAssertNil(library.trashCount)
        await library.countTrash()
        XCTAssertEqual(library.uncountedTrash, [])
        XCTAssertEqual(library.trashCount, 0)
        library.startTrash(try photos(["1"], in: library))
        await done(library)
        XCTAssertEqual(library.uncountedTrash, ["1"])
        await library.countTrash()
        XCTAssertEqual(library.trashCount, 1)
    }

    /// Two photos of the same name in two albums, and an older one of the same place in the trash: those that were just put there come back.
    func testUndoBringsPhotosBackFromTheTrash() async throws {
        server.add(["9"], album: "A")
        server.change("9") { $0.file = "IMG_1.JPG"; $0.taken = "2020-01-01T10:00:00" }
        server.delete(["9"])
        server.add(["1"], album: "A")
        server.add(["2"], album: "B")
        server.change("2") { $0.file = "IMG_1.JPG" }
        let library = await library()
        library.startTrash(try photos(["1", "2"], in: library))
        await done(library)
        XCTAssertEqual(state(library), .done)
        XCTAssertTrue(server.shelf().photos.isEmpty)
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(state(library), .undone)
        XCTAssertEqual(Set(server.shelf().photos.keys), ["1", "2"])
        XCTAssertEqual(albums("1", "2"), ["A", "B"])
        XCTAssertEqual(Array(server.shelf().trash.keys), ["9"])
    }

    /// The trash was emptied meanwhile: nothing comes back, and the bar does not say it did.
    func testUndoOfAnEmptiedTrashSaysSo() async throws {
        server.add(["1"], album: "A")
        let library = await library()
        library.startTrash(try photos(["1"], in: library))
        await done(library)
        server.shelf().trash = [:]
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(state(library), .stuck(String(localized: "These photos are somewhere else by now.")))
    }

    // MARK: - lists and marks

    func testUndoTakesOnlyThoseOffAListItPutThere() async throws {
        server.add(["1", "2"])
        server.setLists([.init(id: "l", name: "Fotobuch", mediaIds: ["1"])])
        let library = await library()
        library.startAdding(try photos(["1", "2"], in: library), to: try XCTUnwrap(library.index.lists.first))
        await done(library)
        XCTAssertEqual(server.shelf().lists.first?.mediaIds, ["1", "2"])
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(server.shelf().lists.first?.mediaIds, ["1"])
    }

    func testUndoOfANewListDeletesIt() async throws {
        server.add(["1", "2"])
        let library = await library()
        library.startList("Oma 80", with: try photos(["1", "2"], in: library), in: "1")
        await done(library)
        XCTAssertEqual(server.shelf().lists.map(\.name), ["Oma 80"])
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertTrue(server.shelf().lists.isEmpty)
    }

    func testManyAreRejectedAndBack() async throws {
        let ids = (1...6).map(String.init)
        server.add(ids)
        server.change("2") { $0.marks = ["flag": "reject"] }
        let library = await library()
        library.startRejecting(try photos(ids, in: library), true)
        await done(library)
        XCTAssertEqual(library.index.rejected.count, 6)
        XCTAssertEqual(StubServer.asked("PUT libraries/1/media/2/marks").count, 0)
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(library.index.rejected.map(\.id), ["1/2"], "the one rejected before stays so")
    }

    // MARK: - albums

    /// Every photo of the album goes, also one the app did not know yet; the empty album goes; "Undo" makes it again.
    func testTwoAlbumsBecomeOne() async throws {
        server.add(["1", "2"], album: "Gardasee 1")
        server.add(["3"], album: "Gardasee")
        let library = await library()
        let old = try XCTUnwrap(library.album("Gardasee 1", of: "1"))
        server.add(["4"], album: "Gardasee 1")
        library.startMerge(old, into: "Gardasee")
        await done(library)
        XCTAssertEqual(state(library), .done)
        XCTAssertEqual(albums("1", "2", "3", "4"), ["Gardasee", "Gardasee", "Gardasee", "Gardasee"])
        XCTAssertNil(library.album("Gardasee 1", of: "1"))
        XCTAssertEqual(library.follow(old)?.path, "Gardasee", "the page of it shows the other one")

        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(albums("1", "2", "3", "4"), ["Gardasee 1", "Gardasee 1", "Gardasee", "Gardasee 1"])
        XCTAssertNotNil(library.album("Gardasee 1", of: "1"))
    }

    /// An older MatPhoto merges nothing: its empty album goes into the trash – one with a photo in it the app does not know stays.
    func testAnOlderMatPhotoLosesNoPhotoWhenAlbumsAreMerged() async throws {
        serve(merges: false)
        server.add(["1"], album: "X")
        server.add(["2"], album: "Y")
        server.add(["3"], album: "Z")
        let library = await library()
        library.startMerge(try XCTUnwrap(library.album("X", of: "1")), into: "Z")
        await done(library)
        XCTAssertNil(library.album("X", of: "1"))
        XCTAssertEqual(StubServer.asked("POST libraries/1/albums/trash").count, 1)

        // while the photos of Y are on their way somebody puts another one into it
        let server = server
        server.failing = { request in
            if request.route == "POST libraries/1/media/move" && server.photo("5") == nil { server.add(["5"], album: "Y") }
            return nil
        }
        library.startMerge(try XCTUnwrap(library.album("Y", of: "1")), into: "Z")
        await done(library)
        XCTAssertEqual(StubServer.asked("POST libraries/1/albums/trash").count, 1, "the album is not empty")
        XCTAssertEqual(albums("5"), ["Y"])
        XCTAssertNotNil(library.album("Y", of: "1"))
    }

    func testAnAlbumGoesIntoAnotherOneAndBack() async throws {
        server.add(["1"], album: "Rom")
        server.add(["2"], album: "Reisen")
        let library = await library()
        let rome = try XCTUnwrap(library.album("Rom", of: "1"))
        RecentAlbums.remember("Rom", of: "1", in: "c")
        library.startPlacing(rome, in: "Reisen")
        await done(library)
        XCTAssertEqual(albums("1"), ["Reisen/Rom"])
        XCTAssertEqual(library.follow(rome)?.path, "Reisen/Rom")
        XCTAssertEqual(library.recentAlbums(of: "1"), ["Reisen/Rom"])
        XCTAssertEqual(library.moveNote?.button, .undo)
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(albums("1"), ["Rom"])
        XCTAssertEqual(library.follow(rome)?.path, "Rom")
    }

    /// Dropped on an album: only photos of its library that are not in it, each once.
    func testWhatIsDroppedOnAnAlbum() async throws {
        server.add(["1"], album: "A")
        server.add(["2"], album: "B")
        let library = await library()
        let album = try XCTUnwrap(library.album("B", of: "1"))
        XCTAssertEqual(AlbumDrop.photos(["1/1", "1/2", "1/1", "2/1"], into: album, of: library.index.byID).map(\.id), ["1/1"])
        let provider = NSItemProvider()
        AlbumDrop.register(["1/1", "1/2"], in: provider)
        let ids = await AlbumDrop.ids([provider])
        XCTAssertEqual(ids, ["1/1", "1/2"])
    }
}
