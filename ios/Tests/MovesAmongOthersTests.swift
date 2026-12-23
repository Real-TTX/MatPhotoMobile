import MatKit
import XCTest
@testable import MatPhoto

/// Moves while something else happens: another device changes the albums, an album gets another name while it fills, photos left behind are taken elsewhere by hand,
/// the connection breaks. No album falls into two, no photo is taken from where somebody put it since, and the bar says what is so.
@MainActor
final class MovesAmongOthersTests: XCTestCase {
    private var server = FakeMatPhoto()
    private var root = URL(fileURLWithPath: "/dev/null")
    private let move = "POST libraries/1/media/move"

    override func setUp() async throws {
        StubServer.reset()
        PhotoLibrary.cleanUp(keeping: [])
        root = scratchFolder()
        serve(FakeMatPhoto())
    }

    /// What `FakeMatPhoto` leaves out (as in `PhotoMovesTests`), for every library.
    private func serve(_ fake: FakeMatPhoto, merges: Bool = true) {
        server = fake
        let server = fake
        StubServer.handler = { request in
            let parts = request.route.split(separator: " ").flatMap { $0.split(separator: "/") }.map(String.init)
            guard parts.count > 3, let shelf = server.shelves.first(where: { $0.id == parts[2] }) else { return server.answer(request) }
            let library = parts[2]
            func text(_ key: String) -> String { request.json?[key] as? String ?? "" }
            func moveAll(_ album: String, to other: String) {
                for photo in shelf.photos.values where photo.album == album { server.change(photo.id, in: library) { $0.album = other } }
                server.dropAlbum(album, in: library)
            }
            if let answer = server.failing?(request) { return answer }
            switch parts[0] + " " + parts[3...].joined(separator: "/") {
            case "GET trash":
                return .json(shelf.trash.values.map { photo in
                    ["id": "t" + photo.id, "originalPath": photo.album.isEmpty ? photo.file : "\(photo.album)/\(photo.file)", "fileName": photo.file, "size": 1,
                     "deletedDate": photo.taken + "Z", "kind": "photo"] as [String: Any]
                })
            case "POST trash/restore":
                let ids = (request.json?["ids"] as? [String] ?? []).map { String($0.dropFirst()) }
                return server.answer(StubServer.Request(route: request.route, query: request.query, headers: request.headers, json: ["ids": ids]))
            case "POST albums/rename":
                // (an album MatPhoto does not have cannot be renamed)
                guard shelf.photos.values.contains(where: { $0.album == text("path") }) else { return .refused(404) }
                moveAll(text("path"), to: text("newPath"))
                return .json(["path": text("newPath"), "photoCount": 0] as [String: Any])
            case "POST albums/merge":
                guard merges else { return .refused(404) }
                guard text("from") != text("into") else { return .refused(400) }
                moveAll(text("from"), to: text("into"))
                return .json(["path": text("into"), "photoCount": 0, "moved": 0, "removed": true] as [String: Any])
            case "POST albums/trash":
                server.delete(shelf.photos.values.filter { $0.album == text("path") }.map(\.id), in: library)
                server.dropAlbum(text("path"), in: library)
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

    private func photos(_ ids: [String], in library: PhotoLibrary, of id: String = "1") throws -> [PhotoItem] {
        try ids.map { try XCTUnwrap(library.index.byID["\(id)/\($0)"], "no photo \($0)") }
    }

    private func done(_ library: PhotoLibrary) async {
        await library.moves.last?.value
    }

    private func undo(_ library: PhotoLibrary) async throws {
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
    }

    private func state(_ library: PhotoLibrary) -> MoveJob.State? { library.moves.shown?.state }
    private func albums(_ ids: String...) -> [String?] { ids.map { server.photo($0)?.album } }
    private func count(in album: String) -> Int { server.shelf().photos.values.filter { $0.album == album }.count }

    private func isLeft(_ library: PhotoLibrary) -> Bool {
        if case .left = state(library) { true } else { false }
    }

    // MARK: - another device

    /// Another device moved one of them on, and the app has not heard of it yet: it stays where it is.
    func testUndoAsksFirstWhatHappenedMeanwhile() async throws {
        server.add(["1", "2"], album: "A")
        let library = await library()
        library.startMove(try photos(["1", "2"], in: library), to: "B", in: "1")
        await done(library)
        server.change("1") { $0.album = "C" }
        try await undo(library)
        XCTAssertEqual(albums("1", "2"), ["C", "A"])
        XCTAssertEqual(state(library), .undone)
    }

    /// A finger is faster than the server: "Undo" of a move that still runs does nothing, and the move ends as it should.
    func testUndoWhileItStillRunsDoesNothing() async throws {
        server.add(["1", "2"], album: "A")
        let library = await library()
        StubServer.hold(move)
        library.startMove(try photos(["1", "2"], in: library), to: "B", in: "1")
        await eventually("the move is on its way") { StubServer.asked(move).count == 1 }
        XCTAssertNil(library.moveNote?.button)
        library.undo(try XCTUnwrap(library.moves.shown?.id))
        StubServer.release()
        await done(library)
        XCTAssertEqual(state(library), .done)
        XCTAssertEqual(albums("1", "2"), ["B", "B"])
    }

    /// Photos of two libraries chosen together: each comes back into its own.
    func testPhotosOfTwoLibrariesComeBackFromTheTrash() async throws {
        serve(FakeMatPhoto(libraries: ["1", "2"]))
        server.add(["1"], in: "1", album: "A")
        server.add(["2"], in: "2", album: "A")
        let library = await library()
        library.startTrash(try photos(["1"], in: library) + photos(["2"], in: library, of: "2"))
        await done(library)
        XCTAssertEqual(state(library), .done)
        XCTAssertEqual(server.shelves.map(\.trash.count), [1, 1])
        try await undo(library)
        XCTAssertEqual(state(library), .undone)
        XCTAssertEqual(server.shelves.map(\.trash.count), [0, 0])
        XCTAssertEqual(server.photo("1", in: "1")?.album, "A")
        XCTAssertEqual(server.photo("2", in: "2")?.album, "A")
    }

    // MARK: - the album gets another name

    /// Renamed while photos are still on their way into it: MatPhoto makes an album of a path it does not know, and there were two of them.
    func testAnAlbumRenamedWhileItFillsStaysOne() async throws {
        let ids = (1...45).map(String.init)
        server.add(ids, album: "A")
        server.add(["99"], album: "B")
        let library = await library()
        let album = try XCTUnwrap(library.album("B", of: "1"))
        StubServer.hold(move)
        library.startMove(try photos(ids, in: library), to: "B", in: "1")
        await eventually("the first piece is on its way") { StubServer.asked(move).count == 1 }
        let renaming = Task { @MainActor in try await library.renameAlbum(album, to: "Gardasee") }
        try await Task.sleep(for: .milliseconds(60))
        // (begun before the album has its new name)
        library.startMove(try photos(["1"], in: library), to: "B", in: "1")
        StubServer.release()
        try await renaming.value
        await done(library)
        XCTAssertEqual(count(in: "Gardasee"), 46)
        XCTAssertEqual(count(in: "B"), 0)
    }

    /// What is left of a move goes into the album under its new name, and "Undo" brings the photos into the one they came from, whatever it is called by then.
    func testWhatIsLeftFollowsTheAlbumsToTheirNewNames() async throws {
        let ids = (1...45).map(String.init)
        server.add(ids + ["98"], album: "A")
        server.add(["99"], album: "B")
        let library = await library()
        server.failing = { [move] request in
            request.route == move && (request.json?["ids"] as? [String] ?? []).contains("30") ? .refused(500) : nil
        }
        library.startMove(try photos(ids, in: library), to: "B", in: "1")
        await done(library)
        XCTAssertTrue(isLeft(library))
        server.failing = nil
        try await library.renameAlbum(try XCTUnwrap(library.album("B", of: "1")), to: "B2")
        try await library.renameAlbum(try XCTUnwrap(library.album("A", of: "1")), to: "A2")
        XCTAssertEqual(library.moveNote?.text, String(localized: "\(25) photos stayed behind"))
        library.tryAgain(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual([count(in: "A"), count(in: "A2"), count(in: "B"), count(in: "B2")], [0, 1, 0, 46])
        try await undo(library)
        XCTAssertEqual([count(in: "A"), count(in: "A2"), count(in: "B"), count(in: "B2")], [0, 46, 0, 1])
    }

    /// "reisen" typed is the folder "Reisen": the page of the album finds it there, and "Undo" too.
    func testAnAlbumGoesIntoTheFolderAsItIsSpelt() async throws {
        server.add(["1"], album: "Rom")
        server.add(["2"], album: "Reisen/Paris")
        let library = await library()
        let rome = try XCTUnwrap(library.album("Rom", of: "1"))
        library.startPlacing(rome, in: "reisen")
        await done(library)
        XCTAssertEqual(albums("1"), ["Reisen/Rom"])
        XCTAssertEqual(library.follow(rome)?.path, "Reisen/Rom")
        try await undo(library)
        XCTAssertEqual(albums("1"), ["Rom"])
    }

    // MARK: - what is left

    /// The photos left behind went elsewhere by hand: nobody says any more that they are left, and no "Try again" takes them away from there.
    func testPhotosMovedByHandAreNoLongerLeft() async throws {
        let ids = (1...45).map(String.init)
        server.add(ids, album: "A")
        server.add(["99"], album: "B")
        let library = await library()
        server.failing = { [move] request in
            request.route == move && (request.json?["ids"] as? [String] ?? []).contains("30") ? .refused(500) : nil
        }
        library.startMove(try photos(ids, in: library), to: "B", in: "1")
        await done(library)
        XCTAssertTrue(isLeft(library))
        server.failing = nil
        library.startMove(try photos((21...24).map(String.init), in: library), to: "C", in: "1")
        await done(library)
        library.moves.forgetDone()
        XCTAssertEqual(library.moveNote?.text, String(localized: "\(21) photos stayed behind"))
        library.startMove(try photos((25...45).map(String.init), in: library), to: "C", in: "1")
        await done(library)
        library.moves.forgetDone()
        XCTAssertNil(library.moves.shown)
        XCTAssertEqual([count(in: "B"), count(in: "C")], [21, 25])
    }

    /// The answer of an undo is lost, but MatPhoto did it: the next sync says so, and the bar too.
    func testAnUndoThatWentThroughAfterAllIsDone() async throws {
        server.add(["1", "2"], album: "A")
        let library = await library()
        library.startMove(try photos(["1", "2"], in: library), to: "B", in: "1")
        await done(library)
        server.failing = { _ in .lost(.networkConnectionLost) }
        try await undo(library)
        guard case .stuck = state(library) else { return XCTFail("\(String(describing: state(library)))") }
        server.failing = nil
        for id in ["1", "2"] { server.change(id) { $0.album = "A" } }
        await library.sync()
        XCTAssertEqual(state(library), .undone)
    }

    /// The new list was made, only its answer was lost: "Try again" makes no second one.
    func testAListIsNotMadeTwice() async throws {
        server.add(["1"])
        let library = await library()
        let server = server
        server.failing = { request in
            guard request.route.hasPrefix("PUT libraries/1/collections/"), let id = request.route.split(separator: "/").last else { return nil }
            server.setLists([.init(id: String(id), name: "Oma 80", mediaIds: ["1"])])
            return .lost(.networkConnectionLost)
        }
        library.startList("Oma 80", with: try photos(["1"], in: library), in: "1")
        await done(library)
        XCTAssertTrue(isLeft(library))
        server.failing = nil
        library.tryAgain(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(state(library), .done)
        XCTAssertEqual(server.shelf().lists.count, 1)
        XCTAssertEqual(library.lists(of: "1").count, 1)
        try await undo(library)
        XCTAssertTrue(server.shelf().lists.isEmpty)
    }

    // MARK: - merging

    /// An album into itself: an older MatPhoto was told to put it into the trash.
    func testAnAlbumIsNotMergedWithItself() async throws {
        serve(server, merges: false)
        server.add(["1"], album: "A")
        server.makeAlbum("Leer")
        let library = await library()
        library.startMerge(try XCTUnwrap(library.album("Leer", of: "1")), into: "Leer")
        library.startMerge(try XCTUnwrap(library.album("A", of: "1")), into: "A")
        await done(library)
        XCTAssertNotNil(library.album("Leer", of: "1"))
        XCTAssertEqual(albums("1"), ["A"])
        XCTAssertTrue(StubServer.asked("POST libraries/1/albums/trash").isEmpty)
        XCTAssertNil(library.moves.shown)
    }

    /// Chosen twice in a hurry: the album is gone into the first one, and nobody says it went into the second.
    func testAnAlbumIsMergedOnlyOnce() async throws {
        server.add(["1"], album: "X")
        server.add(["2"], album: "Y")
        server.add(["3"], album: "Z")
        let library = await library()
        let album = try XCTUnwrap(library.album("X", of: "1"))
        library.startMerge(album, into: "Y")
        library.startMerge(album, into: "Z")
        await done(library)
        XCTAssertEqual(albums("1"), ["Y"])
        XCTAssertEqual(StubServer.asked("POST libraries/1/albums/merge").count, 1)
        XCTAssertEqual(library.follow(album)?.path, "Y")
    }

    /// The photos arrived, only the answer was lost: the empty album is still there, so it is not one album yet.
    func testAMergeIsNotDoneWhileTheOldAlbumIsThere() async throws {
        server.add(["1", "2"], album: "X")
        server.add(["3"], album: "Y")
        let library = await library()
        let server = server
        var isDown = false
        server.failing = { [move] request in
            if request.route == move {
                for id in ["1", "2"] { server.change(id) { $0.album = "Y" } }
                server.makeAlbum("X")
                isDown = true
            }
            return isDown ? .lost() : nil
        }
        library.startMerge(try XCTUnwrap(library.album("X", of: "1")), into: "Y")
        await done(library)
        server.failing = nil
        await library.sync()
        XCTAssertEqual(albums("1", "2", "3"), ["Y", "Y", "Y"])
        XCTAssertNotNil(library.album("X", of: "1"))
        XCTAssertNotEqual(state(library), .done)
        XCTAssertEqual(library.moveNote?.button, .tryAgain)

        library.tryAgain(try XCTUnwrap(library.moves.shown?.id))
        await done(library)
        XCTAssertEqual(state(library), .done)
        XCTAssertNil(library.album("X", of: "1"))
    }

    /// Without a photo in it there is nothing to take back: no "Undo" that cannot work.
    func testAnEmptyAlbumMergedOffersNoUndo() async throws {
        server.add(["1"], album: "A")
        server.makeAlbum("Leer")
        let library = await library()
        library.startMerge(try XCTUnwrap(library.album("Leer", of: "1")), into: "A")
        await done(library)
        XCTAssertEqual(state(library), .done)
        XCTAssertNil(library.moveNote?.button)
    }

    // MARK: - marks

    /// Rejected by mistake and back: a photo that was picked is picked again.
    func testUndoOfARejectionGivesThePickBack() async throws {
        server.add(["1", "2"])
        server.change("1") { $0.marks = ["flag": "pick", "rating": 4] }
        let library = await library()
        library.startRejecting(try photos(["1", "2"], in: library), true)
        await done(library)
        XCTAssertEqual(library.index.rejected.count, 2)
        try await undo(library)
        XCTAssertEqual(library.index.byID["1/1"]?.media.marks?.flag, "pick")
        XCTAssertEqual(library.index.byID["1/1"]?.media.marks?.rating, 4)
        XCTAssertEqual(library.index.byID["1/2"]?.media.isRejected, false)
    }

    // MARK: - the search

    /// The whole library goes to the search as it is: the rejected photos are left out there, not on the main thread.
    func testTheSearchLeavesTheRejectedOut() async throws {
        server.add(["1", "2"], album: "Garten")
        server.change("2") { $0.marks = ["flag": "reject"] }
        let library = await library()
        let found = await PhotoSearch().find("garten", PhotoFilter(), in: library.index.items)
        XCTAssertEqual(found.flatMap { $0.items.map(\.media.id) }, ["1"])
    }
}
