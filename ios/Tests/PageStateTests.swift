import MatKit
import SwiftUI
import XCTest
@testable import MatPhoto

/// What a page says while it has nothing to show, and what stopped a connection: "nothing here" and "you may not" are said only once the server said so.
@MainActor
final class PageStateTests: XCTestCase {
    private var server = FakeMatPhoto()
    private var root = URL(fileURLWithPath: "/dev/null")

    override func setUp() async throws {
        StubServer.reset()
        PhotoLibrary.cleanUp(keeping: [])
        root = scratchFolder()
        serve(FakeMatPhoto(libraries: ["1", "2"]))
        addTeardownBlock { PhotoLibrary.cleanUp(keeping: []) }
    }

    private func serve(_ server: FakeMatPhoto) {
        self.server = server
        StubServer.handler = { server.answer($0) }
    }

    private func library() -> PhotoLibrary {
        PhotoLibrary(api: StubServer.api, store: LibraryStore(connection: "c", in: root), delay: .milliseconds(20))
    }

    // MARK: - the library

    func testALibraryIsEmptyOnlyOnceMatPhotoSaidSo() async {
        StubServer.hold("GET libraries/1/media")
        let library = library()
        XCTAssertEqual(library.emptiness, .loading, "nobody has asked yet")
        let sync = Task { await library.sync() }
        await eventually("it is asked") { StubServer.asked("GET libraries/1/media").count == 1 }
        XCTAssertEqual(library.emptiness, .loading)
        StubServer.release()
        await sync.value
        XCTAssertEqual(library.emptiness, .empty)
    }

    /// Without a connection the albums, the lists and the photos looked as if there were none. What the iPhone knows still counts.
    func testAFailureIsNotAnEmptyLibrary() async {
        StubServer.refusals["GET libraries"] = (500, "")
        var library = library()
        await library.sync()
        XCTAssertEqual(library.emptiness, .failed(ErrorText.of(MatProblem.busy) ?? ""))

        StubServer.refusals = ["GET libraries/2/media": (500, "")]
        await library.sync()
        XCTAssertEqual(library.emptiness, .failed(ErrorText.of(MatProblem.busy) ?? ""), "one of the two shown is not known")

        StubServer.refusals = [:]
        await library.sync()
        XCTAssertEqual(library.emptiness, .empty)
        await library.flush()

        StubServer.refusals["GET libraries"] = (500, "")
        library = self.library()
        await library.sync()
        XCTAssertNotNil(library.error)
        XCTAssertEqual(library.emptiness, .empty, "read from the iPhone")
    }

    /// Over the photos kept on the iPhone nothing said that they may be old, and signed out a message came back at every start.
    func testWhatIsShownSaysSinceWhenItIsOld() async throws {
        var library = library()
        await library.sync()
        XCTAssertNil(library.trouble)
        let synced = try XCTUnwrap(library.syncedAt)
        await library.flush()

        server.failing = { $0.route == "GET libraries" ? .lost(.notConnectedToInternet) : nil }
        library = self.library()
        await library.sync()
        guard case .offline(let since?) = library.trouble else { return XCTFail("\(String(describing: library.trouble))") }
        XCTAssertEqual(since.timeIntervalSince(synced), 0, accuracy: 0.01, "kept between starts")

        server.failing = nil
        StubServer.refusals["GET libraries"] = (500, "")
        await library.sync()
        XCTAssertNil(library.trouble, "it was reached")
        StubServer.refusals["GET libraries"] = (401, "")
        await library.sync()
        XCTAssertEqual(library.trouble, .signedOut)

        PhotoLibrary.cleanUp(keeping: [])
        XCTAssertNil(self.library().syncedAt, "its connection is gone")
    }

    /// With nothing to show the page itself says that it is not reachable.
    func testOfflineIsNotSaidTwice() async {
        server.failing = { $0.route == "GET libraries" ? .lost(.notConnectedToInternet) : nil }
        let library = library()
        await library.sync()
        guard case .failed = library.emptiness else { return XCTFail("\(library.emptiness)") }
        XCTAssertNil(library.trouble)
    }

    func testAnAccountWithoutALibraryIsToldSo() async {
        serve(FakeMatPhoto(libraries: []))
        let library = library()
        await library.sync()
        XCTAssertEqual(library.emptiness, .empty)
    }

    // MARK: - the libraries to back up into

    private func matPhoto(_ id: String) -> Connection {
        Connection(id: id, kind: .matphoto, name: id, server: "https://\(id).test", accountName: "anna")
    }

    /// "No library you may add photos to" was said while it loaded, without a connection and signed out.
    func testTheLibrariesOfATargetLoadFailAndAreAskedForAgain() async {
        let targets = TargetLibraries { _ in StubServer.api }
        XCTAssertEqual(targets.state(of: "a"), .loading)
        StubServer.refusals["GET libraries"] = (503, "")
        await targets.load([matPhoto("a")])
        XCTAssertEqual(targets.state(of: "a"), .failed(ErrorText.of(MatProblem.busy) ?? "", signedOut: false))
        StubServer.refusals["GET libraries"] = (401, "")
        await targets.load([matPhoto("a")])
        guard case .failed(_, signedOut: true) = targets.state(of: "a") else { return XCTFail("\(targets.state(of: "a"))") }

        StubServer.refusals = [:]
        await targets.load([matPhoto("a")])
        XCTAssertEqual(targets.libraries(of: "a").map(\.id), ["1", "2"])
        let asked = StubServer.asked("GET libraries").count
        await targets.load([matPhoto("a")])
        XCTAssertEqual(StubServer.asked("GET libraries").count, asked, "known: not asked again")
    }

    func testAMatPhotoWithoutAKeyIsSignedOut() async {
        let targets = TargetLibraries { _ in nil }
        await targets.load([matPhoto("a")])
        XCTAssertEqual(targets.state(of: "a"), .failed(BackupStop.signedOut.reason, signedOut: true))
    }

    /// The page goes, or another MatPhoto was connected meanwhile: that is no failure and no answer.
    func testALoadGivenUpStillLoads() async {
        StubServer.hold("GET libraries")
        let targets = TargetLibraries { _ in StubServer.api }
        let load = Task { await targets.load([matPhoto("a")]) }
        await eventually("it is asked") { StubServer.asked("GET libraries").count == 1 }
        load.cancel()
        await load.value
        XCTAssertEqual(targets.state(of: "a"), .loading)
    }

    // MARK: - the connections

    /// The list of the connections says which one needs something, and what.
    func testAConnectionSaysWhatStoppedIt() {
        let connection = matPhoto("a")
        var target = BackupTarget(connectionID: "a")
        target.enabled = true
        func status(_ stop: BackupStop) -> [String: TargetStatus] {
            [target.id: TargetStatus(blocked: stop.reason, help: stop.help)]
        }
        XCTAssertNil(ConnectionStop.of(connection, isSignedOut: false, targets: [target], status: [:]))
        XCTAssertEqual(ConnectionStop.of(connection, isSignedOut: true, targets: [], status: [:])?.help, .connect)
        XCTAssertEqual(ConnectionStop.of(connection, isSignedOut: false, targets: [target], status: status(.signedOut))?.help, .connect)
        let password = NASError(kind: .signIn).stop
        XCTAssertEqual(ConnectionStop.of(connection, isSignedOut: false, targets: [target], status: status(password))?.reason, password.reason)
        XCTAssertNil(ConnectionStop.of(connection, isSignedOut: false, targets: [target], status: status(BackupStop(reason: "x", help: .chooseAlbums))),
                     "the choice of the target, not the connection")
        XCTAssertNil(ConnectionStop.of(matPhoto("b"), isSignedOut: false, targets: [target], status: status(password)))
        target.enabled = false
        XCTAssertNil(ConnectionStop.of(connection, isSignedOut: false, targets: [target], status: status(password)))
    }

    /// Each stop leads to where it can be ended: "Try again" after a wrong password, or signed out, said the same once more.
    func testAStopKnowsTheWayOut() {
        XCTAssertEqual(BackupStop.signedOut.help, .connect)
        for kind in [NASError.Kind.signIn, .readOnly, .notFound] {
            XCTAssertEqual(NASError(kind: kind).stop.help, .changeNAS)
        }
        XCTAssertEqual(NASError(kind: .full).stop.help, .tryAgain)
    }

    // MARK: - files

    func testARunCountsItsFilesAsFiles() {
        var result = BackupRun.Result()
        result.photos = 1
        result.duplicates = 2
        result.failed = 1
        XCTAssertEqual(RunRow.line(result), [String(localized: "1 backed up"), String(localized: "\(2) files there already"), String(localized: "\(1) files failed")]
            .joined(separator: " · "))
        XCTAssertTrue(RunRow.line(result).contains("2"))
    }
}
