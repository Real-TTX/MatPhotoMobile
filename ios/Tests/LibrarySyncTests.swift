import MatKit
import XCTest
@testable import MatPhoto

/// A sync over several libraries, of which one may fail, and first loads that are cut short – against a MatPhoto in the memory (`FakeMatPhoto`).
@MainActor
final class LibrarySyncTests: XCTestCase {
    private var server = FakeMatPhoto()
    private var root = URL(fileURLWithPath: "/dev/null")
    private let pages = "GET libraries/1/media"

    override func setUp() async throws {
        StubServer.reset()
        PhotoLibrary.cleanUp(keeping: [])
        root = scratchFolder()
        serve(FakeMatPhoto())
        addTeardownBlock { PhotoLibrary.cleanUp(keeping: []) }
    }

    private func serve(_ server: FakeMatPhoto) {
        self.server = server
        StubServer.handler = { server.answer($0) }
    }

    private func library(connection: String = "c") -> PhotoLibrary {
        PhotoLibrary(api: StubServer.api, store: LibraryStore(connection: connection, in: root), delay: .milliseconds(20))
    }

    /// Two libraries with a photo each: "1/1" and "2/2".
    private func serveTwo() {
        serve(FakeMatPhoto(libraries: ["1", "2"]))
        server.add(["1"])
        server.add(["2"], in: "2")
    }

    /// The pages of library 1 asked for, by their cursor ("" the first one).
    private var cursors: [String] {
        StubServer.asked(pages).map { $0.query["cursor"] ?? "" }
    }

    private func ids(_ library: PhotoLibrary) -> [String] {
        library.index.items.map(\.id).sorted()
    }

    /// The answer number `count` for the pages of library 1 is this one.
    private func failPage(_ count: Int, with answer: StubServer.Answer) {
        var asked = 0
        let pages = pages
        server.failing = { request in
            guard request.route == pages else { return nil }
            asked += 1
            return asked == count ? answer : nil
        }
    }

    // MARK: - several libraries

    /// The first library fails: the second is there all the same and stays on the iPhone, and the page says what is wrong. The next sync brings the first one.
    func testALibraryThatFailsKeepsNothingOfTheOthersBack() async throws {
        serveTwo()
        StubServer.refusals[pages] = (500, #"{"message":"Der Speicher ist nicht erreichbar."}"#)
        let library = library()
        await library.sync()
        XCTAssertEqual(ids(library), ["2/2"])
        XCTAssertEqual(library.error, "Der Speicher ist nicht erreichbar.")
        XCTAssertFalse(library.isSyncing)
        await library.flush()
        let kept = await LibraryStore(connection: "c", in: root).read()
        XCTAssertEqual(kept.snapshots["2"]?.media.count, 1)

        StubServer.refusals = [:]
        await library.sync()
        XCTAssertEqual(ids(library), ["1/1", "2/2"])
        XCTAssertNil(library.error)
    }

    /// The first time a library may take minutes: what was read of the one before shows meanwhile.
    func testWhatWasReadShowsWhileTheNextLibraryIsRead() async throws {
        serveTwo()
        StubServer.hold("GET libraries/2/media")
        let library = library()
        let sync = Task { await library.sync() }
        await eventually("library 1 shows") { self.ids(library) == ["1/1"] }
        XCTAssertTrue(library.isSyncing)
        StubServer.release()
        await sync.value
        XCTAssertEqual(ids(library), ["1/1", "2/2"])
    }

    /// Without a connection, or signed out, the next library is not asked for.
    func testNoConnectionEndsTheSync() async throws {
        serveTwo()
        failPage(1, with: .lost())
        let library = library()
        await library.sync()
        XCTAssertNotNil(library.error)
        XCTAssertTrue(StubServer.asked("GET libraries/2/media").isEmpty)
        XCTAssertFalse(library.needsSignIn)

        StubServer.refusals[pages] = (401, "")
        await library.sync()
        XCTAssertTrue(library.needsSignIn)
        XCTAssertTrue(StubServer.asked("GET libraries/2/media").isEmpty)
    }

    /// One library cannot be read for days: photos of the other still go into the trash, also when a piece has to be tried once more without a photo gone.
    func testALibraryThatFailsDoesNotStopTheWorkInTheOthers() async throws {
        serve(FakeMatPhoto(libraries: ["1", "2"]))
        server.add(["1"])
        server.add(["2", "3", "4"], in: "2")
        let library = library()
        await library.sync()
        StubServer.refusals["GET libraries/1/changes"] = (500, "")
        server.delete(["3"], in: "2")
        try await library.trash(library.index.items.filter { $0.library == "2" })
        let asked = StubServer.asked("POST libraries/2/media/trash").map { Set($0.json?["ids"] as? [String] ?? []) }
        XCTAssertEqual(asked, [["2", "3", "4"], ["2", "4"]])
        XCTAssertEqual(ids(library), ["1/1"])
    }

    // MARK: - a first load cut short

    /// The connection breaks while the pages are read: the next sync goes on at the page that did not come. What changed in the pages read before comes
    /// with the feed, in the same sync.
    func testAFirstLoadGoesOnWhereItWasCutShort() async throws {
        server.pageSize = 2
        server.add((1...7).map(String.init))
        failPage(3, with: .lost())
        let library = library()
        await library.sync()
        XCTAssertNotNil(library.error)
        XCTAssertEqual(cursors, ["", "2", "4"])

        server.change("1") { $0.marks = ["title": "neu"] }
        server.delete(["2"])
        await library.sync()
        XCTAssertEqual(cursors, ["", "2", "4", "4", "6"])
        XCTAssertEqual(ids(library), ["1/1", "1/3", "1/4", "1/5", "1/6", "1/7"])
        XCTAssertEqual(library.index.byID["1/1"]?.media.marks?.title, "neu")
        XCTAssertNil(library.error)
        await library.sync()
        XCTAssertEqual(cursors.count, 5, "from then on the feed")
    }

    /// Every page was read, only the albums did not come: no page is read twice.
    func testAlbumsThatDidNotComeTakeNoPageAgain() async throws {
        server.add(["1", "2"])
        StubServer.refusals["GET libraries/1/albums"] = (503, "")
        let library = library()
        await library.sync()
        XCTAssertNotNil(library.error)
        StubServer.refusals = [:]
        await library.sync()
        XCTAssertEqual(cursors.count, 1)
        XCTAssertEqual(ids(library), ["1/1", "1/2"])
        XCTAssertEqual(library.index.albums.map(\.id), ["1/A"])
    }

    /// MatPhoto was set up anew between the two attempts: its numbers stand for other photos, so everything is read from the start.
    func testAFirstLoadBeginsAnewWhenMatPhotoWentBack() async throws {
        server.pageSize = 2
        server.add((1...5).map(String.init))
        failPage(2, with: .lost())
        let library = library()
        await library.sync()

        serve(FakeMatPhoto(revision: 1))
        server.pageSize = 2
        server.add(["1", "9"], album: "B")
        await library.sync()
        XCTAssertEqual(cursors, ["", "2", "2", "", "9"])
        XCTAssertEqual(ids(library), ["1/1", "1/9"])
        XCTAssertEqual(library.index.albums.map(\.path), ["B"])
        XCTAssertNil(library.error)
    }

    /// MatPhoto refuses the page to go on with: it would refuse it every time.
    func testAPageThatIsRefusedBeginsTheLoadAnew() async throws {
        server.pageSize = 2
        server.add(["1", "2", "3"])
        failPage(2, with: .refused(400, "No such page."))
        let library = library()
        await library.sync()
        XCTAssertEqual(library.error, "No such page.")
        await library.sync()
        XCTAssertEqual(cursors, ["", "2", "", "2"])
        XCTAssertEqual(ids(library), ["1/1", "1/2", "1/3"])
    }

    /// The photos an older version kept show while they are read anew: what is changed in them between two attempts is newer than the pages read before.
    func testWhatIsChangedBetweenTwoAttemptsStays() async throws {
        func media(_ id: String) throws -> Media {
            let json = #"{"id":"\#(id)","albumPath":"A","fileName":"IMG_\#(id).JPG","kind":"photo","takenDate":"2026-07-14T10:00:00"}"#
            return try JSONDecoder().decode(Media.self, from: Data(json.utf8))
        }

        server.pageSize = 2
        server.add((1...5).map(String.init))
        let older = LibrarySnapshot(revision: 2, media: ["1": try media("1"), "2": try media("2")], albums: [], schema: 1)
        LibraryStore(connection: "c", in: root).write([Library(id: "1", name: "Library 1", photoCount: 2, canWrite: true)], changed: ["1": older], all: ["1"])
        failPage(2, with: .refused(503))
        let library = library()
        await library.sync()
        XCTAssertEqual(ids(library), ["1/1", "1/2"])

        var shown: [Bool] = []
        library.onChange = { [weak library] in shown.append(library?.index.byID["1/1"] == nil) }
        try await library.trash([XCTUnwrap(library.index.byID["1/1"])])
        await eventually("everything is read") { self.ids(library) == ["1/2", "1/3", "1/4", "1/5"] && !library.isSyncing }
        XCTAssertEqual(cursors, ["", "2", "2", "4"])
        XCTAssertFalse(shown.contains(false), "the photo in the trash is not back for a moment")
    }

    // MARK: - a photo asked for by its id

    /// A widget opens the app with a photo: one kept on the iPhone is there before MatPhoto has answered, one that is new once it came, and one that is gone is
    /// not waited for any longer than that.
    func testAPhotoIsThereAsSoonAsTheLibraryHasIt() async throws {
        server.add(["1"])
        let before = library()
        await before.sync()
        await before.flush()
        before.stop()

        server.add(["2"])
        StubServer.hold("GET libraries/1/changes")
        let library = library()
        let sync = Task { await library.sync() }
        let kept = await library.photo("1/1")
        XCTAssertEqual(kept?.id, "1/1")
        XCTAssertTrue(library.isSyncing)

        async let new = library.photo("1/2")
        await eventually("MatPhoto is asked") { !StubServer.asked("GET libraries/1/changes").isEmpty }
        StubServer.release()
        let came = await new
        XCTAssertEqual(came?.id, "1/2")
        await sync.value

        let gone = await library.photo("1/3")
        XCTAssertNil(gone)
    }

    // MARK: - the library chosen

    /// The ids of libraries are mere numbers: the one chosen in a MatPhoto says nothing about another one, and goes with it.
    func testTheLibraryChosenIsThatOfItsMatPhoto() async throws {
        serveTwo()
        let a = library(connection: "a")
        await a.sync()
        a.choose("2")
        await eventually("library 2 shows") { self.ids(a) == ["2/2"] }

        let b = library(connection: "b")
        await b.sync()
        XCTAssertNil(b.filter)
        XCTAssertEqual(ids(b), ["1/1", "2/2"])
        XCTAssertEqual(library(connection: "a").filter, "2", "kept for the next start")
        b.choose("1")
        XCTAssertEqual(library(connection: "a").filter, "2")

        PhotoLibrary.cleanUp(keeping: ["b"])
        XCTAssertNil(library(connection: "a").filter, "its connection is gone")
        XCTAssertEqual(library(connection: "b").filter, "1")
    }

    /// Until December 2026 one choice counted for every MatPhoto: it stays that of the one shown, and of no other.
    func testTheChoiceOfAnEarlierVersionStaysWithTheMatPhotoShown() {
        UserDefaults.standard.set("2", forKey: "library.filter")
        XCTAssertEqual(library(connection: "a").filter, "2")
        XCTAssertNil(library(connection: "b").filter)
        XCTAssertNil(UserDefaults.standard.string(forKey: "library.filter"))
        XCTAssertEqual(library(connection: "a").filter, "2")
    }

    /// One refusal need not be about the key (a proxy with a sign-in of its own): "Signed out." went on standing there until the app was started anew.
    func testSignedOutIsOverOnceMatPhotoTakesTheKeyAgain() async throws {
        serveTwo()
        let library = library()
        await library.sync()
        StubServer.refusals["GET libraries"] = (401, "")
        await library.sync()
        XCTAssertTrue(library.needsSignIn)
        XCTAssertEqual(library.trouble, .signedOut)

        // out of reach says nothing about the key
        StubServer.refusals = [:]
        server.failing = { _ in .lost() }
        await library.sync()
        XCTAssertEqual(library.trouble, .signedOut)

        // one library fails, but MatPhoto named them all
        server.failing = { $0.route == "GET libraries/2/changes" ? .refused(500) : nil }
        await library.sync()
        XCTAssertNotNil(library.error)
        XCTAssertFalse(library.needsSignIn)
        XCTAssertNil(library.trouble)
    }

    /// A MatPhoto restored from a backup: its numbers stand for other faces, too.
    func testNoFaceOfBeforeStaysWhenMatPhotoWentBack() async throws {
        let connection = UUID().uuidString.lowercased()
        let face = ImagePipeline.shared.file(of: connection + "/face/5")
        let photo = ImagePipeline.shared.file(of: connection + "/1/5/thumb/v")
        addTeardownBlock { await ImagePipeline.shared.forget(connection) }
        try FileManager.default.createDirectory(at: face.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: face)
        try Data("x".utf8).write(to: photo)

        server.add((1...5).map(String.init))
        let library = library(connection: connection)
        await library.sync()
        server.add(["6"])
        await library.sync()
        XCTAssertTrue(FileManager.default.fileExists(atPath: face.path))
        serve(FakeMatPhoto(revision: 1))
        server.add(["9"])
        await library.sync()
        XCTAssertEqual(ids(library), ["1/9"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: face.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: photo.path))
    }
}
