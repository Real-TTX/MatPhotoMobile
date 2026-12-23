import MatKit
import Observation
import XCTest
@testable import MatPhoto

/// What the app changes in a library and what a sync brings, against a MatPhoto in the memory (`FakeMatPhoto`): nothing changed by others is overwritten, nothing
/// changed here comes back, and what was changed is on the disk.
@MainActor
final class PhotoLibraryTests: XCTestCase {
    private var server = FakeMatPhoto()
    private var root = URL(fileURLWithPath: "/dev/null")
    private let feed = "GET libraries/1/changes"
    private let trash = "POST libraries/1/media/trash"

    override func setUp() async throws {
        StubServer.reset()
        PhotoLibrary.cleanUp(keeping: [])
        root = scratchFolder()
        serve(FakeMatPhoto())
    }

    private func serve(_ server: FakeMatPhoto) {
        self.server = server
        StubServer.handler = { server.answer($0) }
    }

    /// The library of the app after its first sync.
    private func library(connection: String = "c", delay: Duration = .milliseconds(20)) async -> PhotoLibrary {
        let library = PhotoLibrary(api: StubServer.api, store: LibraryStore(connection: connection, in: root), delay: delay)
        await library.sync()
        return library
    }

    private func photo(_ id: String, in library: PhotoLibrary) throws -> PhotoItem {
        try XCTUnwrap(library.index.byID["1/" + id], "no photo \(id)")
    }

    private func list(_ id: String, in library: PhotoLibrary) throws -> ListEntry {
        try XCTUnwrap(library.index.lists.first { $0.list.id == id }, "no list \(id)")
    }

    private func ids(_ route: String) -> [[String]] {
        StubServer.asked(route).map { $0.json?["ids"] as? [String] ?? [] }
    }

    // MARK: - one photo

    /// Four stars and at once the colour red: the second change starts from the photo with the first one, and the info shows both the moment they are tapped.
    func testAStarAndAColourTappedQuicklyBothReachMatPhoto() async throws {
        server.add(["47"])
        server.change("47") { $0.marks = ["keywords": ["Familie"]] }
        let library = await library()
        let photo = try photo("47", in: library)
        let marks = "PUT libraries/1/media/47/marks"
        StubServer.hold(marks)
        let star = Task { try await library.changeMarks(photo) { $0.rating = 4 } }
        await eventually("the star is on its way") { !StubServer.asked(marks).isEmpty }
        let colour = Task { try await library.changeMarks(photo) { $0.label = "red" } }
        await eventually("both show at once") { library.marks(of: photo).label == "red" }
        XCTAssertEqual(library.marks(of: photo).rating, 4)
        XCTAssertNil(library.index.byID["1/47"]?.media.marks?.rating, "MatPhoto has not answered yet")

        StubServer.release()
        try await star.value
        try await colour.value
        let last = try XCTUnwrap(StubServer.asked(marks).last?.json)
        XCTAssertEqual(last["rating"] as? Int, 4)
        XCTAssertEqual(last["label"] as? String, "red")
        XCTAssertEqual(last["keywords"] as? [String], ["Familie"])
        XCTAssertEqual(StubServer.asked(marks).count, 2)
        XCTAssertEqual(library.index.byID["1/47"]?.media.marks?.label, "red")
        XCTAssertEqual(library.marks(of: photo).rating, 4)
    }

    /// Someone gave the photo a keyword and a title since the app read it: `PUT …/marks` replaces every part, so both have to be in it.
    func testAChangeKeepsWhatOthersDidMeanwhile() async throws {
        server.add(["47"])
        let library = await library()
        server.change("47") { $0.marks = ["keywords": ["Oma"], "title": "Am See"] }
        try await library.changeMarks(photo("47", in: library)) { $0.rating = 5 }
        XCTAssertEqual(server.photo("47")?.marks["keywords"] as? [String], ["Oma"])
        XCTAssertEqual(server.photo("47")?.marks["title"] as? String, "Am See")
        XCTAssertEqual(server.photo("47")?.marks["rating"] as? Int, 5)

        server.change("47") { $0.marks["caption"] = "Ihr Boot" }
        try await library.setRejected(photo("47", in: library), true)
        XCTAssertEqual(server.photo("47")?.marks["caption"] as? String, "Ihr Boot")
        XCTAssertEqual(server.photo("47")?.marks["flag"] as? String, "reject")
        XCTAssertEqual(library.index.rejected.map(\.id), ["1/47"])
        XCTAssertTrue(library.index.sections.isEmpty, "a rejected photo leaves the timeline")
    }

    /// A change that changes nothing (rejected already, by someone else) is not sent.
    func testWhatIsSoAlreadyIsNotSentAgain() async throws {
        server.add(["47"])
        let library = await library()
        server.change("47") { $0.marks = ["flag": "reject", "rejectedAt": "2026-12-20T10:00:00Z"] }
        try await library.setRejected(photo("47", in: library), true)
        XCTAssertTrue(StubServer.asked("PUT libraries/1/media/47/marks").isEmpty)
        XCTAssertEqual(library.index.byID["1/47"]?.media.marks?.rejectedAt, "2026-12-20T10:00:00Z", "the moment of the rejection stays the first one")
    }

    /// A MatPhoto that gives no single photo: the change starts from what the app has.
    func testAnOlderMatPhotoGetsTheMarksTheAppHas() async throws {
        server.add(["47"])
        server.change("47") { $0.marks = ["title": "Am See"] }
        let library = await library()
        StubServer.refusals["GET libraries/1/media/47"] = (405, "")
        try await library.changeMarks(photo("47", in: library)) { $0.rating = 3 }
        XCTAssertEqual(server.photo("47")?.marks["title"] as? String, "Am See")
        XCTAssertEqual(server.photo("47")?.marks["rating"] as? Int, 3)
    }

    /// A photo deleted elsewhere: the change is refused, and the photo leaves the views.
    func testAPhotoThatIsGoneLeavesTheViews() async throws {
        server.add(["47", "48"])
        let library = await library()
        let gone = try photo("47", in: library)
        server.delete(["47"])
        do {
            try await library.changeMarks(gone) { $0.rating = 3 }
            XCTFail("changed a photo that is gone")
        } catch {
            XCTAssertEqual((error as? MatAPIError)?.status, 404)
        }

        await eventually("it is gone here too") { library.index.byID["1/47"] == nil }
        XCTAssertNotNil(library.index.byID["1/48"])
    }

    // MARK: - lists

    /// Photo 1 onto a list, on to photo 2 and onto the same list, before MatPhoto answered: `PUT …/collections/{id}` replaces the list, both have to be on it.
    func testTwoPhotosPutOnAListQuicklyAreBothOnIt() async throws {
        server.add(["1", "2"])
        server.setLists([.init(id: "l", name: "Fotobuch", mediaIds: [])])
        let library = await library()
        let entry = try list("l", in: library)
        let put = "PUT libraries/1/collections/l"
        StubServer.hold(put)
        let first = try photo("1", in: library)
        let second = try photo("2", in: library)
        let one = Task { try await library.add([first], to: entry) }
        await eventually("the first is on its way") { !StubServer.asked(put).isEmpty }
        let two = Task { try await library.add([second], to: entry) }
        StubServer.release()
        try await one.value
        try await two.value
        XCTAssertEqual(StubServer.asked(put).last?.json?["mediaIds"] as? [String], ["1", "2"])
        XCTAssertEqual(library.items(inList: try list("l", in: library)).map(\.id), ["1/1", "1/2"])
    }

    /// Another device put a photo on the list meanwhile: a new name and a photo taken off leave it there.
    func testAChangeOfAListKeepsWhatOthersPutOnIt() async throws {
        server.add(["1", "2", "3"])
        server.setLists([.init(id: "l", name: "Fotobuch", mediaIds: ["1"])])
        let library = await library()
        let entry = try list("l", in: library)
        server.setLists([.init(id: "l", name: "Fotobuch", mediaIds: ["1", "3"])])
        try await library.renameList(entry, to: "Gardasee")
        XCTAssertEqual(server.shelf().lists.map(\.name), ["Gardasee"])
        XCTAssertEqual(server.shelf().lists.map(\.mediaIds), [["1", "3"]])

        try await library.remove([photo("1", in: library)], from: entry)
        XCTAssertEqual(server.shelf().lists.map(\.mediaIds), [["3"]])
        XCTAssertEqual(server.shelf().lists.map(\.name), ["Gardasee"], "the entry the view still holds has the old name")
        XCTAssertEqual(try list("l", in: library).list.mediaIds, ["3"])
    }

    /// `PUT …/collections/{id}` also makes a list: one deleted elsewhere is not made again by a change of it.
    func testAListDeletedElsewhereIsNotMadeAgain() async throws {
        server.add(["1"])
        server.setLists([.init(id: "l", name: "Fotobuch", mediaIds: [])])
        let library = await library()
        let entry = try list("l", in: library)
        server.setLists([])
        do {
            try await library.add([photo("1", in: library)], to: entry)
            XCTFail("put a photo on a list that is gone")
        } catch {
            XCTAssertTrue(error is ListGone)
            XCTAssertEqual(ErrorText.of(error), String(localized: "This list no longer exists."), "its own words, not those of an unknown error")
        }

        XCTAssertTrue(StubServer.asked("PUT libraries/1/collections/l").isEmpty)
        XCTAssertTrue(library.index.lists.isEmpty)
        // deleting it once more is no error
        try await library.deleteList(entry)
    }

    /// Lists that could not be read are asked for again at the next sync (they stayed empty until the app was installed anew).
    func testListsThatCouldNotBeReadAreAskedForAgain() async throws {
        server.add(["1"])
        server.setLists([.init(id: "l", name: "Fotobuch", mediaIds: ["1"])])
        StubServer.refusals["GET libraries/1/collections"] = (500, "")
        let library = await library()
        XCTAssertNil(library.error, "the photos are there")
        XCTAssertEqual(library.index.items.count, 1)
        XCTAssertTrue(library.index.lists.isEmpty)
        StubServer.refusals = [:]
        await library.sync()
        XCTAssertEqual(library.index.lists.map(\.list.name), ["Fotobuch"])
    }

    /// Somebody else shares a list: MatPhoto takes the new name without a word and keeps the old one. It said so nowhere, and the old name was back later.
    func testTheListOfSomebodyElseKeepsItsName() async throws {
        server.add(["1", "2"])
        server.setLists([.init(id: "l", name: "Annas Fotobuch", mediaIds: ["1"], isOfOthers: true), .init(id: "m", name: "Meine", mediaIds: [])])
        let library = await library()
        do {
            try await library.renameList(list("l", in: library), to: "Fotobuch")
            XCTFail("it has another name")
        } catch {
            XCTAssertEqual(ErrorText.of(error), String(localized: "Only the person who made the list can rename it."))
        }

        XCTAssertEqual(try list("l", in: library).list.name, "Annas Fotobuch")
        // photos may be put on it, and one's own list gets its name
        try await library.add([photo("2", in: library)], to: list("l", in: library))
        XCTAssertEqual(try list("l", in: library).list.mediaIds, ["1", "2"])
        try await library.renameList(list("m", in: library), to: "Gardasee")
        XCTAssertEqual(try list("m", in: library).list.name, "Gardasee")
    }

    /// The list got its name, and only the look at it afterwards fails: that is no error.
    func testANewNameThatCannotBeLookedAtIsNoError() async throws {
        server.setLists([.init(id: "l", name: "Fotobuch", mediaIds: [])])
        let library = await library()
        let entry = try list("l", in: library)
        server.failing = { request in
            request.route == "GET libraries/1/collections" && !StubServer.asked("PUT libraries/1/collections/l").isEmpty ? .refused(500) : nil
        }
        try await library.renameList(entry, to: "Gardasee")
        XCTAssertEqual(try list("l", in: library).list.name, "Gardasee")
    }

    /// The feed does not say that a list is no longer shared, nor that photos were put on one on the pages of MatPhoto: the lists are read at every sync.
    func testAListThatChangedWithoutAWordOfTheFeedIsRight() async throws {
        server.add(["1", "2"])
        server.setLists([.init(id: "l", name: "Fotobuch", mediaIds: ["1"]), .init(id: "m", name: "Annas Liste", mediaIds: ["2"])])
        let library = await library()
        XCTAssertEqual(library.index.lists.count, 2)
        let revision = server.revision
        server.setLists([.init(id: "l", name: "Fotobuch", mediaIds: ["1", "2"])], isInFeed: false)
        XCTAssertEqual(server.revision, revision)
        await library.sync()
        XCTAssertEqual(library.index.lists.map(\.list.name), ["Fotobuch"], "Anna shares hers no more")
        XCTAssertEqual(library.items(inList: try list("l", in: library)).map(\.id), ["1/1", "1/2"])
        await library.flush()
        let kept = await LibraryStore(connection: "c", in: root).read()
        XCTAssertEqual(kept.snapshots["1"]?.lists.map(\.mediaIds), [["1", "2"]])
    }

    /// Lists that are what they were: nothing is shown anew, nothing is written.
    func testListsThatAreTheSameShowNothingAnew() async throws {
        server.add(["1"])
        server.setLists([.init(id: "l", name: "Fotobuch", mediaIds: ["1"])])
        let library = await library()
        await library.flush()
        let writes = library.store.writes
        var shown = 0
        library.onChange = { shown += 1 }
        await library.sync()
        await library.sync()
        await library.flush()
        XCTAssertEqual(StubServer.asked("GET libraries/1/collections").count, 3)
        XCTAssertEqual(shown, 0)
        XCTAssertEqual(library.store.writes, writes)
    }

    // MARK: - albums

    private let makeAlbum = "POST libraries/1/albums"

    /// "sommer" typed is the album "Sommer", "reisen/Rom" goes into the folder "Reisen": MatPhoto moves photos to the letter where it is told, and had a second
    /// album beside the first.
    func testAnAlbumTypedInAnotherSpellingIsTheOneThatIsThere() async throws {
        server.add(["1"])
        server.add(["2"], album: "Sommer")
        server.add(["3"], album: "Reisen/Paris")
        let library = await library()
        try await library.move([photo("1", in: library)], toAlbum: "sommer", in: "1")
        XCTAssertEqual(server.photo("1")?.album, "Sommer")
        XCTAssertEqual(library.index.byAlbum["1/Sommer"]?.map(\.media.id).sorted(), ["1", "2"])
        XCTAssertTrue(StubServer.asked(makeAlbum).isEmpty, "it is there")

        try await library.move([photo("1", in: library)], toAlbum: "reisen/Rom", in: "1")
        XCTAssertEqual(StubServer.asked(makeAlbum).map { $0.json?["path"] as? String }, ["Reisen/Rom"])
        XCTAssertEqual(server.photo("1")?.album, "Reisen/Rom")
        XCTAssertEqual(library.index.albums.map(\.path), ["A", "Reisen", "Reisen/Paris", "Reisen/Rom", "Sommer"])
    }

    /// Another device made the album, or the folder above it, since the app read the albums: MatPhoto refuses the new one, and the albums are read again.
    func testAnAlbumMadeElsewhereMeanwhileIsTaken() async throws {
        server.add(["1", "2"])
        let library = await library()
        server.makeAlbum("Sommer")
        server.makeAlbum("Reisen/Paris")
        try await library.move([photo("1", in: library)], toAlbum: "sommer", in: "1")
        XCTAssertEqual(server.photo("1")?.album, "Sommer")
        server.makeAlbum("Garten/Beet")
        try await library.move([photo("2", in: library)], toAlbum: "garten/Teich", in: "1")
        XCTAssertEqual(server.photo("2")?.album, "Garten/Teich")
        XCTAssertEqual(StubServer.asked(makeAlbum).map { $0.json?["path"] as? String }, ["sommer", "garten/Teich", "Garten/Teich"])
        XCTAssertEqual(library.index.albums.map(\.path), ["A", "Garten", "Garten/Beet", "Garten/Teich", "Reisen", "Reisen/Paris", "Sommer"])
    }

    /// A folder only the storage knows, in another spelling: MatPhoto says that there is one, and the photo stays where it is.
    func testAFolderMatPhotoHasNoAlbumOfSaysSo() async throws {
        server.add(["1"])
        server.shelf().folders = ["Dokumente"]
        let library = await library()
        do {
            try await library.move([photo("1", in: library)], toAlbum: "dokumente", in: "1")
            XCTFail("there is a second folder now")
        } catch {
            XCTAssertEqual(ErrorText.of(error), FakeMatPhoto.isThere)
        }

        XCTAssertEqual(server.photo("1")?.album, "A")
        XCTAssertEqual(StubServer.asked(makeAlbum).count, 1)
    }

    /// MatPhoto takes no name with a dot at its end or a colon in it, and only said that the folder is not valid. The folder it goes into stays as it is.
    func testANewAlbumGetsANameMatPhotoTakes() async throws {
        server.add(["1"])
        server.add(["2"], album: "2026/24.12.")
        let library = await library()
        func made() -> [String?] { StubServer.asked(makeAlbum).map { $0.json?["path"] as? String } }
        try await library.createAlbum(" Weihnachten 24.12. ", in: "1")
        XCTAssertEqual(made().last, "Weihnachten 24.12")
        let folder = try XCTUnwrap(library.index.albums.first { $0.path == "2026/24.12." })
        try await library.createAlbum("Oma: 80", in: "1", below: folder)
        XCTAssertEqual(made().last, "2026/24.12./Oma 80")
        XCTAssertEqual(library.index.albums.map(\.path), ["2026", "2026/24.12.", "2026/24.12./Oma 80", "A", "Weihnachten 24.12"])

        // one there is, whatever its spelling: MatPhoto says so
        do {
            try await library.createAlbum("weihnachten 24.12", in: "1")
            XCTFail("made it twice")
        } catch {
            XCTAssertEqual(ErrorText.of(error), FakeMatPhoto.isThere)
        }

        try await library.createAlbum(" ?: ", in: "1")
        XCTAssertEqual(made().count, 3, "a name of which nothing is left makes none")
    }

    /// Photos right in the folder of the library are in the album of its name – which has no others in it, is no place to move photos to, and stays as it is.
    func testThePhotosAtTheTopOfALibraryAreInAnAlbumOfItsName() async throws {
        server.add(["1", "2"], album: "")
        server.add(["3"], album: "2026/See")
        let library = await library()
        XCTAssertEqual(library.topAlbums(of: "1").map(\.path), ["", "2026"])
        let top = try XCTUnwrap(library.index.albums.first(where: \.isTop))
        XCTAssertEqual(library.name(of: top), "Library 1")
        XCTAssertEqual(top.photoCount, 2)
        XCTAssertEqual(library.items(inAlbum: top).map(\.media.id).sorted(), ["1", "2"])
        XCTAssertEqual(library.albums(below: top), [])
        XCTAssertFalse(library.canChange(top))
        XCTAssertEqual(library.albumText(of: try photo("1", in: library)), "Library 1")
        XCTAssertEqual(library.albumText(of: try photo("3", in: library)), "2026/See")
        let folder = try XCTUnwrap(library.index.albums.first { $0.path == "2026" })
        XCTAssertEqual(library.name(of: folder), "2026")
        XCTAssertEqual(library.albums(below: folder).map(\.path), ["2026/See"])

        // the last photo has gone into an album: there is nothing left to show there
        try await library.move([photo("1", in: library), photo("2", in: library)], toAlbum: "2026/See", in: "1")
        XCTAssertEqual(library.index.albums.map(\.path), ["2026", "2026/See"])
    }

    /// The feed names new and renamed albums, but none that was deleted: only its number moves on. A star in the same answer does not hide it either.
    func testAnAlbumDeletedElsewhereIsGone() async throws {
        server.add(["1"])
        server.makeAlbum("B")
        server.makeAlbum("C")
        let library = await library()
        XCTAssertEqual(library.index.albums.map(\.path), ["A", "B", "C"])

        server.dropAlbum("B")
        await library.sync()
        XCTAssertEqual(library.index.albums.map(\.path), ["A", "C"])

        server.dropAlbum("C")
        server.change("1") { $0.marks = ["rating": 5] }
        await library.sync()
        XCTAssertEqual(library.index.albums.map(\.path), ["A"])
        XCTAssertEqual(library.index.byID["1/1"]?.media.marks?.rating, 5)
    }

    /// Another device moves a photo: the feed names the photo, but neither of the two albums.
    func testAPhotoMovedElsewhereCountsInItsNewAlbum() async throws {
        server.add(["1", "2"])
        server.add(["3"], album: "B")
        let library = await library()
        XCTAssertEqual(library.index.albums.map(\.photoCount), [2, 1])
        server.change("1") { $0.album = "B" }
        await library.sync()
        XCTAssertEqual(library.index.albums.map(\.photoCount), [1, 2])
    }

    /// The albums are asked for only when something changed, and nothing is shown anew when they are what they were.
    func testAlbumsThatAreTheSameShowNothingAnew() async throws {
        let albums = "GET libraries/1/albums"
        server.add(["1"])
        let library = await library()
        var shown = 0
        library.onChange = { shown += 1 }
        await library.sync()
        XCTAssertEqual(StubServer.asked(albums).count, 1, "nothing changed")

        server.makeAlbum("B")
        server.dropAlbum("B")
        await library.sync()
        XCTAssertEqual(StubServer.asked(albums).count, 2)
        XCTAssertEqual(shown, 0)
        await library.sync()
        XCTAssertEqual(StubServer.asked(albums).count, 2, "the number of that change is known now")
    }

    /// A folder that only holds albums ("2024") is no album to MatPhoto, which answers "not found" to a new name or the trash for it. With photos of its own it
    /// is one.
    func testOnlyAnAlbumCanBeRenamedOrGoIntoTheTrash() async throws {
        server.add(["1"], album: "2024/A")
        server.add(["2"], album: "2024/B")
        server.add(["3"], album: "C")
        let library = await library()
        func changeable() -> [String] { library.index.albums.filter(library.canChange).map(\.path) }
        XCTAssertEqual(library.index.albums.map(\.path), ["2024", "2024/A", "2024/B", "C"])
        XCTAssertEqual(changeable(), ["2024/A", "2024/B", "C"])

        server.add(["4"], album: "2024")
        await library.sync()
        XCTAssertEqual(changeable(), ["2024", "2024/A", "2024/B", "C"])

        server.shelf().canWrite = false
        await library.sync()
        XCTAssertEqual(changeable(), [], "nothing can be changed by someone who may only look")
    }

    // MARK: - a sync on its way

    /// The answer of the feed was made before a photo was deleted here and another got a heart: neither comes back, and MatPhoto is asked once more.
    func testAnAnswerOnItsWayNeverTakesBackWhatWasChangedHere() async throws {
        server.add(["1", "2", "3"])
        let library = await library()
        server.change("1") { $0.marks = ["title": "alt"] }
        server.change("2") { $0.marks = ["title": "alt"] }
        server.change("3") { $0.marks = ["title": "neu"] }
        StubServer.hold(feed)
        let sync = Task { await library.sync() }
        await eventually("the feed is asked") { !StubServer.asked(self.feed).isEmpty }
        let one = try photo("1", in: library)
        let two = try photo("2", in: library)
        try await library.trash([one])
        try await library.setFavorite(two, true)
        XCTAssertNil(library.index.byID["1/1"], "it is gone without waiting for the sync")

        var shown: [Bool] = []
        library.onChange = { [weak library] in
            shown.append(library?.index.byID["1/1"] == nil && library?.index.byID["1/2"]?.media.favorite == true)
        }
        StubServer.release()
        await sync.value
        XCTAssertNil(library.index.byID["1/1"])
        XCTAssertEqual(library.index.byID["1/2"]?.media.favorite, true)
        XCTAssertEqual(library.index.byID["1/3"]?.media.marks?.title, "neu")
        XCTAssertFalse(shown.contains(false), "not for a moment")
        XCTAssertGreaterThanOrEqual(StubServer.asked(feed).count, 2, "what the first answer could not say comes with the second")
        XCTAssertFalse(library.isSyncing)
    }

    /// The first load (page by page) takes just as long: a photo deleted or changed meanwhile is not brought back by a page read before.
    func testTheFirstLoadKeepsWhatWasChangedMeanwhile() async throws {
        server.add((1...5).map(String.init))
        let older = LibrarySnapshot(revision: 2, media: ["1": try media("1"), "2": try media("2")], albums: [], schema: 1)
        LibraryStore(connection: "c", in: root).write([Library(id: "1", name: "Library 1", photoCount: 2, canWrite: true)], changed: ["1": older], all: ["1"])
        StubServer.hold("GET libraries/1/media")
        let library = PhotoLibrary(api: StubServer.api, store: LibraryStore(connection: "c", in: root), delay: .milliseconds(20))
        let sync = Task { await library.sync() }
        await eventually("the pages are asked for") { !StubServer.asked("GET libraries/1/media").isEmpty }
        try await library.trash([photo("1", in: library)])
        try await library.setFavorite(photo("2", in: library), true)
        StubServer.release()
        await sync.value
        XCTAssertEqual(library.index.items.map(\.id).sorted(), ["1/2", "1/3", "1/4", "1/5"])
        XCTAssertEqual(library.index.byID["1/2"]?.media.favorite, true)
    }

    private func media(_ id: String) throws -> Media {
        let json = #"{"id":"\#(id)","albumPath":"A","fileName":"IMG_\#(id).JPG","kind":"photo","takenDate":"2026-07-14T10:00:00"}"#
        return try JSONDecoder().decode(Media.self, from: Data(json.utf8))
    }

    /// MatPhoto counts from a lower number than the app has: its database was restored, or it was set up anew. Its numbers may stand for other photos now.
    func testAMatPhotoThatWentBackIsReadAnew() async throws {
        let old = LibrarySnapshot(revision: 10, media: ["1": try media("1"), "8": try media("8")], albums: [Album(path: "A", photoCount: 2)])
        LibraryStore(connection: "c", in: root).write([Library(id: "1", name: "Library 1", photoCount: 2, canWrite: true)], changed: ["1": old], all: ["1"])
        serve(FakeMatPhoto(revision: 1))
        server.add(["1", "2", "3"], album: "B")
        XCTAssertEqual(server.revision, 4)
        let library = await library()
        XCTAssertEqual(StubServer.asked(feed).first?.query["since"], "10")
        XCTAssertEqual(StubServer.asked("GET libraries/1/media").count, 1)
        XCTAssertEqual(library.index.items.map(\.id).sorted(), ["1/1", "1/2", "1/3"])
        XCTAssertEqual(library.index.byID["1/1"]?.media.albumPath, "B")
        XCTAssertEqual(library.index.albums.map(\.path), ["B"])

        // from then on the feed again, from the new number
        server.add(["4"])
        await library.sync()
        XCTAssertEqual(StubServer.asked(feed).last?.query["since"], "4")
        XCTAssertEqual(library.index.items.count, 4)
        XCTAssertEqual(StubServer.asked("GET libraries/1/media").count, 1)
    }

    /// The photos of a MatPhoto that went back are not shown until it was read anew: a mark or the trash would hit another photo.
    func testNothingOfBeforeIsShownWhileItIsReadAnew() async throws {
        let old = LibrarySnapshot(revision: 10, media: ["8": try media("8")], albums: [])
        LibraryStore(connection: "c", in: root).write([Library(id: "1", name: "Library 1", photoCount: 1, canWrite: true)], changed: ["1": old], all: ["1"])
        serve(FakeMatPhoto(revision: 4))
        StubServer.refusals["GET libraries/1/media"] = (500, "")
        let library = await library()
        XCTAssertTrue(library.index.items.isEmpty)
        XCTAssertNotNil(library.error)
        StubServer.refusals = [:]
        server.add(["2"])
        await library.sync()
        XCTAssertEqual(library.index.items.map(\.id), ["1/2"])
        XCTAssertNil(library.error)
    }

    // MARK: - many photos

    func testManyPhotosGoInPiecesWithProgress() async throws {
        server.add((1...250).map(String.init))
        let library = await library()
        var progress: [WorkProgress] = []
        try await library.trash(library.index.items) { progress.append($0) }
        XCTAssertEqual(ids(trash).map(\.count), [100, 100, 50])
        XCTAssertEqual(Set(ids(trash).flatMap { $0 }).count, 250)
        XCTAssertEqual(progress.map(\.done), [0, 100, 200, 250])
        XCTAssertEqual(progress.map(\.total), [250, 250, 250, 250])
        XCTAssertTrue(library.index.items.isEmpty)
        XCTAssertTrue(server.shelf().photos.isEmpty)
    }

    /// One photo of the second piece is gone in MatPhoto (404 for all of them): the app asks what there is, and tries the piece once more without it.
    func testAPieceWithAPhotoThatIsGoneIsTriedAgainWithoutIt() async throws {
        server.add((1...250).map(String.init))
        let library = await library()
        let gone = library.index.items[150].media.id
        server.delete([gone])
        try await library.trash(library.index.items)
        XCTAssertEqual(ids(trash).map(\.count), [100, 100, 99, 50])
        XCTAssertFalse(ids(trash)[2].contains(gone))
        XCTAssertTrue(library.index.items.isEmpty)
    }

    /// MatPhoto failed after it had moved half of a piece – or the app had stopped waiting: what is done leaves at once, the rest is tried once more.
    func testAPieceDoneInPartGoesOnWithTheRest() async throws {
        server.add((1...100).map(String.init))
        let library = await library()
        var calls = 0
        let server = server
        server.failing = { request in
            guard request.route == self.trash else { return nil }
            calls += 1
            guard calls == 1, let ids = request.json?["ids"] as? [String] else { return nil }
            server.delete(Array(ids.prefix(60)))
            return .refused(500, "Eine Datei ließ sich nicht verschieben.")
        }
        try await library.trash(library.index.items)
        XCTAssertEqual(ids(trash).map(\.count), [100, 40])
        XCTAssertTrue(library.index.items.isEmpty)
    }

    /// The second library fails for good: the photos of the first are gone all the same, and the error says what is left and why.
    func testAnErrorInOneLibraryLeavesTheOtherDone() async throws {
        serve(FakeMatPhoto(libraries: ["1", "2"]))
        server.add(["1", "2"])
        server.add(["3", "4", "5"], in: "2")
        let library = await library()
        StubServer.refusals["POST libraries/2/media/trash"] = (500, #"{"message":"Der Speicher ist nicht erreichbar."}"#)
        do {
            try await library.trash(library.index.items)
            XCTFail("nothing was left")
        } catch let left as WorkLeft {
            XCTAssertEqual(left, WorkLeft(photos: ["2/3", "2/4", "2/5"], total: 5, reason: "Der Speicher ist nicht erreichbar."))
            let text = try XCTUnwrap(ErrorText.of(left))
            XCTAssertTrue(text.contains("3") && text.contains("5") && text.hasSuffix(" Der Speicher ist nicht erreichbar."), text)
        }

        XCTAssertEqual(Set(library.index.items.map(\.id)), ["2/3", "2/4", "2/5"])
        XCTAssertEqual(ids("POST libraries/2/media/trash").count, 2, "once more, no oftener")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: library.index.albums.map { ($0.id, $0.photoCount) }), ["1/A": 0, "2/A": 3], "the albums are counted anew")
    }

    /// Only looking is allowed in the first library: its photos stay, those of the second go; nobody is asked anew for it.
    func testALibraryOnlyToLookAtDoesNotStopTheOthers() async throws {
        serve(FakeMatPhoto(libraries: ["1", "2"]))
        server.add(["1"])
        server.add(["3"], in: "2")
        let library = await library()
        StubServer.refusals[trash] = (403, #"{"message":"Du darfst hier nur ansehen."}"#)
        do {
            try await library.trash(library.index.items)
            XCTFail("nothing was left")
        } catch let left as WorkLeft {
            XCTAssertEqual(left.photos, ["1/1"])
        }

        XCTAssertEqual(ids(trash).count, 1)
        XCTAssertEqual(library.index.items.map(\.id), ["1/1"])
    }

    /// Not signed in any more: what is left stays as it is, no request more than needed.
    func testASignOutStopsTheRest() async throws {
        server.add((1...150).map(String.init))
        let library = await library()
        StubServer.refusals[trash] = (401, "")
        do {
            try await library.trash(library.index.items)
            XCTFail("nothing was left")
        } catch let left as WorkLeft {
            XCTAssertEqual(left.photos.count, 150)
        }

        XCTAssertEqual(ids(trash).count, 1)
        XCTAssertEqual(library.index.items.count, 150)
    }

    /// A single photo: the reason alone, without counting.
    func testASinglePhotoFailsWithItsReason() async throws {
        server.add(["1"])
        let library = await library()
        StubServer.refusals[trash] = (500, #"{"message":"Der Speicher ist nicht erreichbar."}"#)
        do {
            try await library.trash(library.index.items)
            XCTFail("it went")
        } catch {
            XCTAssertEqual(ErrorText.of(error), "Der Speicher ist nicht erreichbar.")
        }
    }

    func testMovedPhotosAreInTheirNewAlbumAndOnlyTheRestIsTriedAgain() async throws {
        server.add((1...120).map(String.init))
        let library = await library()
        let gone = library.index.items[10].media.id
        server.delete([gone])
        try await library.move(library.index.items, to: "2026/Gardasee")
        XCTAssertEqual(ids("POST libraries/1/media/move").map(\.count), [100, 99, 20])
        XCTAssertEqual(library.index.byAlbum["1/2026/Gardasee"]?.count, 119)
        XCTAssertEqual(library.index.albums.first { $0.path == "2026/Gardasee" }?.photoCount, 119)
        XCTAssertNil(library.index.byAlbum["1/A"])
    }

    /// MatPhoto leaves out what does not come back: the trash says what is still in it.
    func testRestoringSaysWhatIsStillInTheTrash() async throws {
        server.add(["1", "2", "3"])
        server.delete(["1", "2", "3"])
        let library = await library()
        let server = server
        server.failing = { request in
            guard request.route == "POST libraries/1/trash/restore", let ids = request.json?["ids"] as? [String], ids.contains("2") else { return nil }
            // the file of photo 2 cannot be moved: it stays where it is
            let others = StubServer.Request(route: request.route, query: [:], headers: [:], json: ["ids": ids.filter { $0 != "2" }])
            return ids.count > 1 ? server.answer(others) : .refused(500, "Eine Datei ließ sich nicht verschieben.")
        }
        do {
            try await library.restore(["1", "2", "3"], in: "1")
            XCTFail("everything came back")
        } catch let left as WorkLeft {
            XCTAssertEqual(left, WorkLeft(photos: ["1/2"], total: 3, reason: "Eine Datei ließ sich nicht verschieben."))
        }

        XCTAssertEqual(library.index.items.map(\.id).sorted(), ["1/1", "1/3"])
    }

    /// MatPhoto answers the same whether the storage deleted everything or not: what is still there of what was there says so.
    func testTheTrashSaysWhatCouldNotBeDeleted() async throws {
        server.add(["1", "2", "3"])
        server.delete(["1", "2", "3"])
        let library = await library()
        var items = try await library.trashItems(of: "1")
        XCTAssertEqual(items.count, 3)
        server.shelf().undeletable = ["2"]
        do {
            try await library.emptyTrash(of: "1", items)
            XCTFail("photo 2 is still there")
        } catch let left as TrashLeft {
            XCTAssertEqual(left.count, 1)
            XCTAssertEqual(ErrorText.of(left), String(localized: "MatPhoto could not delete \(1) files."))
        }

        items = try await library.trashItems(of: "1")
        XCTAssertEqual(items.map(\.id), ["2"])
        server.shelf().undeletable = []
        try await library.emptyTrash(of: "1", items)
        items = try await library.trashItems(of: "1")
        XCTAssertEqual(items, [])
    }

    /// One that came into the trash meanwhile was not there to be deleted.
    func testWhatCameIntoTheTrashMeanwhileIsNotLeft() async throws {
        server.add(["1", "2"])
        server.delete(["1"])
        let library = await library()
        let before = try await library.trashItems(of: "1")
        let server = server
        server.failing = { request in
            if request.route == "POST libraries/1/trash/empty" {
                server.failing = nil
                defer { server.delete(["2"]) }
                return server.answer(request)
            }

            return nil
        }
        try await library.emptyTrash(of: "1", before)
        let after = try await library.trashItems(of: "1")
        XCTAssertEqual(after.map(\.id), ["2"])
        XCTAssertEqual(TrashLeft(of: before, in: after).count, 0)
    }

    // MARK: - on the disk

    /// Ten hearts one after the other: at most two writes, and what is on the disk is the last state.
    func testManyChangesAreWrittenTogether() async throws {
        server.add((1...10).map(String.init))
        let library = await library(delay: .milliseconds(200))
        await library.flush()
        let before = library.store.writes
        for item in library.index.items {
            try await library.setFavorite(item, true)
        }

        try await Task.sleep(for: .milliseconds(600))
        await LibraryStore.settled()
        XCTAssertLessThanOrEqual(library.store.writes - before, 2)
        XCTAssertGreaterThan(library.store.writes, before)
        let kept = await LibraryStore(connection: "c", in: root).read()
        XCTAssertEqual(kept.snapshots["1"]?.media.values.filter { $0.favorite == true }.count, 10)
    }

    /// Only the library that changed is written; leaving the app writes at once.
    func testLeavingTheAppWritesWhatChangedAtOnce() async throws {
        serve(FakeMatPhoto(libraries: ["1", "2"]))
        server.add(["1"])
        server.add(["2"], in: "2")
        let library = await library(delay: .seconds(60))
        await library.flush()
        XCTAssertEqual(library.store.writes, 2, "both were read")
        try await library.setFavorite(photo("1", in: library), true)
        await library.flush()
        XCTAssertEqual(library.store.writes, 3, "library 2 is as it was")
        await library.flush()
        XCTAssertEqual(library.store.writes, 3)
        let kept = await LibraryStore(connection: "c", in: root).read()
        XCTAssertEqual(kept.snapshots["1"]?.media["1"]?.favorite, true)
        XCTAssertEqual(kept.libraries.map(\.id), ["1", "2"])
    }

    // MARK: - a connection that is gone

    /// Removing a MatPhoto that is not the one shown takes its photos, places and texts from the iPhone, and those of nobody else.
    func testNothingStaysOfAConnectionThatIsRemoved() async throws {
        server.add(["1"])
        for connection in ["a-1", "b-2", "c-3"] {
            await library(connection: connection).flush()
        }

        func folders() async -> [String] {
            await LibraryStore.settled()
            return try! FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        }

        var left = await folders()
        XCTAssertEqual(left, ["a-1", "b-2", "c-3"])
        LibraryStore.forget("a-1", in: root)
        left = await folders()
        XCTAssertEqual(left, ["b-2", "c-3"])
        // the next start: what an earlier version left behind goes too
        LibraryStore.cleanUp(keeping: ["c-3"], in: root)
        left = await folders()
        XCTAssertEqual(left, ["c-3"])
        let kept = await LibraryStore(connection: "c-3", in: root).read()
        XCTAssertEqual(kept.snapshots["1"]?.media.count, 1)
    }

    /// Removed while an answer is on its way: it is not kept, not shown, and nobody hears of it.
    func testAnAnswerOnItsWayIsNothingToAConnectionThatIsGone() async throws {
        server.add(["1"])
        let library = await library()
        await library.flush()
        server.add(["2"])
        StubServer.hold(feed)
        let sync = Task { await library.sync() }
        await eventually("the feed is asked") { !StubServer.asked(self.feed).isEmpty }
        var heard = 0
        library.onChange = { heard += 1 }
        library.stop(saving: false)
        LibraryStore.forget("c", in: root)
        StubServer.release()
        await sync.value
        await library.flush()
        try await Task.sleep(for: .milliseconds(100))
        await LibraryStore.settled()
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.store.folder.path))
        XCTAssertEqual(library.index.items.map(\.id), ["1/1"])
        XCTAssertEqual(heard, 0)
        XCTAssertFalse(library.isSyncing)

        // a heart given a moment before still reaches MatPhoto, and is written nowhere here
        try await library.setFavorite(photo("1", in: library), true)
        await LibraryStore.settled()
        XCTAssertEqual(server.photo("1")?.favorite, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.store.folder.path))
    }

    // MARK: - the libraries shown

    /// Explore counts the photos of all libraries, whichever is chosen: "Hamburg, 40 photos" opened three of them, or none. They show their hearts there, and may
    /// be moved and put on a list like the others.
    func testAPhotoOfALibraryNotShownIsThereForExplore() async throws {
        serve(FakeMatPhoto(libraries: ["1", "2"]))
        server.add(["1"])
        server.add(["900", "901"], in: "2", album: "Familie")
        server.change("901", in: "2") { $0.favorite = true }
        server.setLists([.init(id: "l", name: "Fotobuch", mediaIds: [])], in: "2")
        let library = await library()
        defer { PhotoLibrary.cleanUp(keeping: []) }
        library.choose("1")
        await eventually("one library is shown") { library.index.items.map(\.id) == ["1/1"] }

        let refs = [MediaRef(library: "2", id: "900"), MediaRef(library: "1", id: "1"), MediaRef(library: "2", id: "77")]
        XCTAssertEqual(library.items(refs).map(\.id), ["2/900", "1/1"])
        XCTAssertEqual(library.favorites.map(\.id), ["2/901"])
        XCTAssertTrue(library.hasFavorites)
        XCTAssertEqual(library.albums(of: "2").map(\.path), ["Familie"])
        XCTAssertEqual(library.albums(of: "1").map(\.path), ["A"])
        XCTAssertEqual(library.lists(of: "2").map(\.list.name), ["Fotobuch"])
        XCTAssertEqual(library.lists(of: "1"), [])
        XCTAssertEqual(library.topAlbums(of: "2"), [], "the albums show the library chosen")

        // a heart there shows at once: whoever shows the photo hears of the change
        let photo = try XCTUnwrap(library.items(refs).first)
        let heard = expectation(description: "the photo changed")
        withObservationTracking { _ = library.current(photo) } onChange: { heard.fulfill() }
        let counted = expectation(description: "the favourites changed")
        withObservationTracking { _ = library.favorites } onChange: { counted.fulfill() }
        try await library.setFavorite(photo, true)
        await fulfillment(of: [heard, counted], timeout: 5)
        XCTAssertEqual(library.current(photo)?.media.favorite, true)
        XCTAssertEqual(library.favorites.map(\.id), ["2/900", "2/901"])

        try await library.move([photo], toAlbum: "familie", in: "2")
        XCTAssertEqual(server.photo("900", in: "2")?.album, "Familie")
        try await library.add([photo], to: try XCTUnwrap(library.lists(of: "2").first))
        XCTAssertEqual(library.lists(of: "2").map(\.list.mediaIds), [["900"]])
        try await library.trash([photo])
        XCTAssertNil(library.current(photo))
        XCTAssertEqual(library.index.items.map(\.id), ["1/1"])
    }

    /// A library chosen while the index is still being built: what shows in the end is the one chosen.
    func testTheLibraryChosenLastIsTheOneShown() async throws {
        serve(FakeMatPhoto(libraries: ["1", "2"]))
        server.add((1...300).map(String.init))
        server.add(["900"], in: "2")
        let library = await library()
        defer { PhotoLibrary.cleanUp(keeping: []) }
        library.choose("1")
        library.choose(nil)
        library.choose("2")
        await eventually("library 2 shows") { library.index.items.map(\.id) == ["2/900"] }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(library.index.items.map(\.id), ["2/900"])
        XCTAssertEqual(library.filterName, "Library 2")
    }
}
