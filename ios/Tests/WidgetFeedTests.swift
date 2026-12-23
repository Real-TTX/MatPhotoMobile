import XCTest
@testable import MatPhoto

/// When the feed of the widgets is made, and of which MatPhoto: one at a time, never of one that is no longer shown or connected.
@MainActor
final class WidgetFeedTests: XCTestCase {
    /// What was done, in its order; a feed waits at the gate until it is opened, or it is broken off.
    private actor Log {
        private(set) var lines: [String] = []
        private var isOpen = false

        func add(_ line: String) {
            lines.append(line)
        }

        func open() {
            isOpen = true
        }

        func gate() async -> Bool {
            while !isOpen && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
            }
            return !Task.isCancelled
        }
    }

    private let log = Log()
    private var server = FakeMatPhoto()

    override func setUp() async throws {
        StubServer.reset()
        PhotoLibrary.cleanUp(keeping: [])
        let server = FakeMatPhoto()
        self.server = server
        server.add(["1"])
        StubServer.handler = { server.answer($0) }
    }

    private func feed() -> WidgetFeed {
        let log = log
        return WidgetFeed(make: { input, _ in
            await log.add("make \(input.connection) \(input.all.count)")
            let done = await log.gate()
            await log.add(done ? "made \(input.connection)" : "broken off \(input.connection)")
        }, remove: { isGone in
            for connection in ["a", "b"] where isGone(connection) {
                await log.add("remove \(connection)")
            }
        })
    }

    private func library(_ connection: String) async -> PhotoLibrary {
        let library = PhotoLibrary(api: StubServer.api, store: LibraryStore(connection: connection, in: scratchFolder()))
        await library.sync()
        return library
    }

    private func connection(_ id: String) -> Connection {
        Connection(id: id, kind: .matphoto, name: id)
    }

    /// The app started for the backup reads the photos only for widgets that are there, and once a day.
    func testTheWidgetsGetPhotosWithoutTheAppBeingOpened() {
        let now = Date()
        let hour: TimeInterval = 60 * 60
        let kinds = ["MatPhotoBackup", "MatPhotoMemories"]
        XCTAssertFalse(WidgetFeed.needsPhotos(updated: now.addingTimeInterval(-23 * hour), kinds: kinds, now: now))
        XCTAssertTrue(WidgetFeed.needsPhotos(updated: now.addingTimeInterval(-25 * hour), kinds: kinds, now: now))
        XCTAssertTrue(WidgetFeed.needsPhotos(updated: now.addingTimeInterval(hour), kinds: kinds, now: now), "the clock was set back")
        XCTAssertFalse(WidgetFeed.needsPhotos(updated: now.addingTimeInterval(-25 * hour), kinds: ["MatPhotoBackup"], now: now))
    }

    /// However often the photos change while a feed is made (its pictures take a while): one more follows, with the photos of then.
    func testWhatChangesDuringAFeedMakesOneMore() async throws {
        let feed = feed()
        let library = await library("a")
        feed.show(library, of: connection("a"))
        feed.changed(library, delay: .zero)
        await eventually("a feed is made") { await self.log.lines == ["make a 1"] }
        for id in 2...6 {
            server.add([String(id)])
            await library.sync()
            feed.changed(library, delay: .milliseconds(1))
            try await Task.sleep(for: .milliseconds(10))
        }

        var lines = await log.lines
        XCTAssertEqual(lines, ["make a 1"], "one at a time")
        await log.open()
        await eventually("one more is made") { await self.log.lines.count == 4 }
        try await Task.sleep(for: .milliseconds(50))
        lines = await log.lines
        XCTAssertEqual(lines, ["make a 1", "made a", "make a 6", "made a"])
    }

    /// Another MatPhoto is chosen while the one before still syncs: what that one says is no longer shown.
    func testTheMatPhotoShownBeforeMakesNoFeed() async throws {
        let feed = feed()
        await log.open()
        let a = await library("a")
        let b = await library("b")
        feed.show(a, of: connection("a"))
        feed.show(b, of: connection("b"))
        feed.changed(a, delay: .zero)
        feed.changed(b, delay: .zero)
        XCTAssertEqual(feed.source?.connection.id, "b")
        await eventually("a feed is made") { await self.log.lines.count == 2 }
        try await Task.sleep(for: .milliseconds(50))
        let lines = await log.lines
        XCTAssertEqual(lines, ["make b 1", "made b"])
    }

    /// The MatPhoto shown is removed while its feed is made: the feed is broken off, then what the widgets have of it goes, and nothing comes after it.
    func testNothingIsWrittenOfAMatPhotoThatWasRemoved() async throws {
        let feed = feed()
        let a = await library("a")
        feed.show(a, of: connection("a"))
        feed.changed(a, delay: .zero)
        await eventually("a feed is made") { await self.log.lines == ["make a 1"] }
        feed.changed(a, delay: .zero)
        feed.cleanUp(keeping: ["b"])
        XCTAssertNil(feed.source)
        await eventually("it is removed") { await self.log.lines.contains("remove a") }
        await log.open()
        try await Task.sleep(for: .milliseconds(50))
        let lines = await log.lines
        XCTAssertEqual(lines, ["make a 1", "broken off a", "remove a"])
    }

    /// After a start of the iPhone nothing can be read of the connections until it is unlocked: no photos to show, but the widgets keep what they have.
    func testNoMatPhotoToShowTakesNothingFromTheWidgets() async throws {
        let feed = feed()
        await log.open()
        feed.show(nil, of: nil)
        feed.activated()
        feed.flush()
        try await Task.sleep(for: .milliseconds(50))
        let lines = await log.lines
        XCTAssertEqual(lines, [])
    }

    /// The app is left right after a change: the feed does not wait for more.
    func testLeavingTheAppMakesTheFeedAtOnce() async throws {
        let feed = feed()
        await log.open()
        let a = await library("a")
        feed.show(a, of: connection("a"))
        feed.changed(a, delay: .seconds(60))
        feed.flush()
        await eventually("it is made") { await self.log.lines == ["make a 1", "made a"] }
    }

    /// The photos are read anew (connected again, a server set back) and do not come at once: a feed without any took the pictures from the widgets, until the
    /// next day. A server without photos has an empty one.
    func testNoFeedIsMadeWhileThePhotosAreNotKnown() async throws {
        let feed = feed()
        await log.open()
        StubServer.refusals["GET libraries/1/media"] = (503, "")
        let a = await library("a")
        XCTAssertFalse(a.libraries.isEmpty)
        feed.show(a, of: connection("a"))
        feed.changed(a, delay: .zero)
        feed.activated()
        feed.flush()
        try await Task.sleep(for: .milliseconds(100))
        var lines = await log.lines
        XCTAssertEqual(lines, [])

        StubServer.refusals = [:]
        await a.sync()
        feed.changed(a, delay: .zero)
        await eventually("the feed is made") { await self.log.lines == ["make a 1", "made a"] }

        let empty = FakeMatPhoto()
        StubServer.handler = { empty.answer($0) }
        let b = await library("b")
        feed.show(b, of: connection("b"))
        feed.changed(b, delay: .zero)
        await eventually("there are none") { await self.log.lines.count == 4 }
        lines = await log.lines
        XCTAssertEqual(lines.suffix(2), ["make b 0", "made b"])
    }

    /// The app is left: the request for time ends only when the widgets have their pictures.
    func testLeavingWaitsForThePicturesOfTheWidgets() async throws {
        let feed = feed()
        let a = await library("a")
        feed.show(a, of: connection("a"))
        feed.changed(a, delay: .seconds(60))
        let done = Box(false)
        let leaving = Task {
            await feed.finish()
            done.value = true
        }
        await eventually("the feed is made at once") { await self.log.lines == ["make a 1"] }
        XCTAssertFalse(done.value)
        await log.open()
        await leaving.value
        let lines = await log.lines
        XCTAssertEqual(lines, ["make a 1", "made a"])
    }

    /// A background task opens the photos itself, waits for no more changes, and is done when the widgets have their feed. One iOS ended is made up for.
    func testABackgroundTaskMakesTheFeed() async throws {
        let feed = feed()
        let a = await library("a")
        var opened = 0
        feed.wantsPhotos = {
            opened += 1
            if feed.source == nil { feed.show(a, of: self.connection("a")) }
        }
        await feed.renew(needed: false)
        XCTAssertEqual(opened, 0)

        let task = Task { await feed.renew(needed: true) }
        await eventually("a feed is made") { await self.log.lines == ["make a 1"] }
        feed.breakOff()
        await task.value
        XCTAssertTrue(feed.isCut)
        var lines = await log.lines
        XCTAssertEqual(lines, ["make a 1", "broken off a"])

        await log.open()
        await feed.renew()
        XCTAssertFalse(feed.isCut)
        lines = await log.lines
        XCTAssertEqual(lines.suffix(2), ["make a 1", "made a"])
        XCTAssertEqual(opened, 2)
    }
}
