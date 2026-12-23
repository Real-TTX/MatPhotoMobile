import UniformTypeIdentifiers
import UIKit
import XCTest
@testable import MatPhoto

/// iOS must have no reason to end the app in the background: every time it gives is answered, once, and what it ends is broken off without a wrong word.
final class BackgroundTimeTests: XCTestCase {
    // MARK: - the answer

    func testAnAnswerIsGivenOnceWhoeverIsFirst() {
        var given: [Bool] = []
        let answer = BackgroundAnswer<Bool> { given.append($0) }
        XCTAssertFalse(answer.isGiven)
        XCTAssertTrue(answer.give(true))
        XCTAssertFalse(answer.give(false, first: { XCTFail("nothing is left to do") }))
        XCTAssertEqual(given, [true])
        XCTAssertTrue(answer.isGiven)
    }

    /// The queue of the backup is busy, a file is still read: iOS is answered all the same, after the records were written.
    func testTheAnswerComesInTimeWhateverTheBackupIsAt() {
        let done = expectation(description: "answered")
        let log = Box<[String]>([])
        let answer = BackgroundAnswer<Bool> { log.value.append("done \($0)"); done.fulfill() }
        answer.give(false, after: 0.05, first: { log.value.append("saved") })
        wait(for: [done], timeout: 5)
        XCTAssertEqual(log.value, ["saved", "done false"])
        XCTAssertFalse(answer.give(true))
    }

    func testABackgroundTaskIsDoneWithItsLastPart() {
        var done = 0
        let parts = BackgroundParts(2) { done += 1 }
        parts.finished()
        XCTAssertEqual(done, 0, "the widgets still write")
        parts.finished()
        parts.finished()
        XCTAssertEqual(done, 1)
    }

    /// Two wakes on top of each other, and one in which nothing says that the events are over: each handler is called.
    func testEveryWakeOfTheUploadSessionIsAnswered() {
        let service = BackupService.shared
        service.wakeLasts = 1
        defer { service.wakeLasts = BackupWindows.wake }
        let first = expectation(description: "the older wake")
        let second = expectation(description: "the wake after it")
        service.handleBackgroundEvents { first.fulfill() }
        service.handleBackgroundEvents { second.fulfill() }
        // (in any order: with the queue of the backup busy both are answered by the clock)
        wait(for: [first, second], timeout: 10)
    }

    // MARK: - the wake

    func testAWakeEndsAfterItsSecondsAndLoadsNothingFromICloud() {
        let now = Date()
        var windows = BackupWindows()
        windows.sessionWoke(now: now)
        XCTAssertTrue(windows.isWoken(now: now.addingTimeInterval(10)))
        XCTAssertFalse(windows.isWoken(now: now.addingTimeInterval(16)), "a photo begun now would not be ready")
        XCTAssertTrue(windows.isOnlyWoken(now: now))
        XCTAssertFalse(windows.mayWork(now: now))

        // a background task comes on top of it: that time is worth a file from iCloud
        XCTAssertTrue(windows.taskStarted("processing", until: now.addingTimeInterval(600)))
        XCTAssertFalse(windows.isOnlyWoken(now: now))
        _ = windows.taskEnded("processing", now: now)
        XCTAssertTrue(windows.isOnlyWoken(now: now))
        windows.wakeEnded()
        XCTAssertFalse(windows.isOnlyWoken(now: now))
        XCTAssertFalse(windows.isWoken(now: now))

        windows.sessionWoke(now: now)
        _ = windows.becameActive()
        XCTAssertFalse(windows.isOnlyWoken(now: now), "the app is open")
        windows.sessionWoke(now: now)
        XCTAssertFalse(windows.isWoken(now: now))
    }

    // MARK: - the time is over

    /// The list broken off in the middle is no list: neither the photos nor the number of those done are taken from it.
    func testAListReadHalfwayCountsForNothing() {
        var queue = BackupQueue()
        queue.read { add in ["a", "b", "c"].forEach { add($0, $0 == "c") } }
        queue.invalidate()
        var read = 0
        queue.read(until: { read >= 1 }, from: { add in
            add("x", true)
            read += 1
        })
        XCTAssertFalse(queue.isCurrent, "it is read again")
        XCTAssertEqual(queue.photos, ["a", "b"])
        XCTAssertEqual(queue.done, 1)
        queue.read(until: { false }, from: { add in add("x", false) })
        XCTAssertTrue(queue.isCurrent)
        XCTAssertEqual(queue.photos, ["x"])
    }

    func testTheHalfMinuteAfterLeavingIsKnownFromOtherTime() {
        var windows = BackupWindows()
        XCTAssertFalse(windows.isLeaving)
        _ = windows.becameActive()
        _ = windows.enteredBackground()
        XCTAssertTrue(windows.isLeaving)
        XCTAssertTrue(windows.taskStarted("processing", until: Date().addingTimeInterval(600)))
        XCTAssertFalse(windows.isLeaving, "there is time for a video")
    }

    /// iOS ended one of two times: the backup onto the NAS stopped for it, and nothing else would start it again.
    func testWhatStoppedForTheBrakeIsKnownAfterItWasReleased() {
        let brake = BackgroundBrake()
        let before = brake.pulls
        brake.isPulled = false
        XCTAssertEqual(brake.pulls, before, "it was not pulled")
        brake.isPulled = true
        brake.isPulled = true
        brake.isPulled = false
        XCTAssertFalse(brake.isPulled)
        XCTAssertEqual(brake.pulls, before + 1)
        XCTAssertTrue(BackupWindows.restarts(cancelled: brake.pulls != before, recount: false, mayWork: true))
    }

    // MARK: - what goes to iOS

    func testALargeFileGoesToIOSInTheHalfMinuteAfterLeaving() {
        let budget = BackupAhead.budget(left: 10, free: 50_000_000_000)
        func toSystem(_ size: Int64, leaving: Bool = true, lying: Int64 = 0) -> Bool {
            BackupAhead.goesToSystem(size: size, isLeaving: leaving, lying: lying, budget: budget)
        }

        XCTAssertTrue(toSystem(800_000_000))
        XCTAssertFalse(toSystem(4_000_000), "a photo is there in a few seconds")
        XCTAssertFalse(toSystem(800_000_000, leaving: false), "a task at night has the time")
        XCTAssertFalse(toSystem(800_000_000, lying: 5_000_000_000), "videos must not fill the iPhone")
    }

    func testHowMuchIsPreparedGoesByWhatIsLeftAndTheRoomOnTheIPhone() {
        let gb: Int64 = 1_000_000_000
        XCTAssertEqual(BackupAhead.budget(left: 40, free: 100 * gb), .init(files: 300, bytes: 4 * gb), "a day's photos")
        XCTAssertEqual(BackupAhead.budget(left: 20_000, free: 45 * gb), .init(files: 1000, bytes: 10 * gb), "a quarter of what is above 5 GB")
        XCTAssertEqual(BackupAhead.budget(left: 20_000, free: 400 * gb), .init(files: 1000, bytes: 16 * gb))
        XCTAssertEqual(BackupAhead.budget(left: 20_000, free: 8 * gb).bytes, 3 * gb, "never less than for a few photos")
        XCTAssertEqual(BackupAhead.budget(left: 20_000, free: 3 * gb).bytes, 0)
        XCTAssertEqual(BackupAhead.budget(left: 0, free: 0).bytes, 0)
    }

    // MARK: - a server that is full

    /// Of an empty file SMBClient says "0 of 0"; a day before 2001 is before the one the widgets count from.
    func testNumbersThatAreNoneEndNothing() {
        let photos = (0..<3).map { WidgetPhoto(library: "1", media: "\($0)", version: "", taken: "2020-01-01T10:00:00", video: false) }
        for day in [-400_000_000.0, -86_400, 0, 86_400] {
            XCTAssertEqual(PhotoTimeline.rotated(photos, at: Date(timeIntervalSinceReferenceDate: day)).count, 3)
        }

        guard case .preparing(let percent, _) = VideoAnswer.read(status: 202, retryAfter: nil, body: Data(#"{"progress":1e30}"#.utf8)) else { return XCTFail("being made") }
        XCTAssertEqual(percent, 100)
    }

    func testAFullServerStopsTheTargetAndIsTriedAgain() {
        XCTAssertEqual(BackupUploads.outcome(status: 507, data: Data(#"{"error":{"code":"full","message":"Kein Platz.","field":"space"}}"#.utf8)), .full)
        XCTAssertEqual(BackupUploads.outcome(status: 507, data: Data()), .full, "also from an older server")
        XCTAssertTrue(BackupUploads.keepsBody(.full, onIPhone: false), "the last copy of a photo waits until there is room")
        XCTAssertFalse(BackupUploads.keepsBody(.full, onIPhone: true))
        XCTAssertEqual(BackupStop.serverFull.reason, String(localized: "The server is full."))
        XCTAssertNil(BackupStop.whenTriedAgain(.serverFull), "it goes on by itself")
        XCTAssertNil(BackupStop.whenTriedAgain(BackupStop(reason: "x", passes: true)))
        var notice = BackupNotice()
        notice.triesAgain(after: .serverFull)
        notice.after(.reached)
        XCTAssertEqual(notice.text, BackupStop.serverFull.reason, "an answer is no room")
        notice.after(.arrived)
        XCTAssertNil(notice.text)
    }

    /// A photo the server had already takes no room. Taken for one that found some, a thousand uploads would go to a full server once more.
    func testAFileThatWasThereProvesNoRoom() {
        XCTAssertEqual(BackupNotice.arrival(isDuplicate: true, wasFull: true), .reached)
        XCTAssertEqual(BackupNotice.arrival(isDuplicate: false, wasFull: true), .arrived)
        XCTAssertEqual(BackupNotice.arrival(isDuplicate: true, wasFull: false), .arrived)
        var notice = BackupNotice()
        notice.triesAgain(after: .serverFull)
        notice.after(BackupNotice.arrival(isDuplicate: true, wasFull: true))
        XCTAssertEqual(notice.text, BackupStop.serverFull.reason)
    }

    func testTheLastCopyOfAPhotoDoesNotKnockAtAFullServerEveryMinute() {
        XCTAssertEqual(BackupUploads.wait(tries: 1, after: .busy), 60)
        XCTAssertEqual(BackupUploads.wait(tries: 1, after: .full), BackupStop.fullWait)
        XCTAssertEqual(BackupUploads.wait(tries: 4, after: .full), 60 * 60)
        XCTAssertEqual(BackupUploads.wait(tries: 0, after: .brokenOff), 0)
    }

    // MARK: - what is shared into the app

    func testOnlyAPictureIsEverReadAsBytes() {
        let full = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                           userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        XCTAssertTrue(ShareLoading.asksForBytes(.png, after: CocoaError(.fileReadUnknown)), "a screenshot just taken has no file")
        XCTAssertTrue(ShareLoading.asksForBytes(.heic, after: nil))
        XCTAssertFalse(ShareLoading.asksForBytes(.quickTimeMovie, after: CocoaError(.fileReadUnknown)))
        XCTAssertFalse(ShareLoading.asksForBytes(.mpeg4Movie, after: nil))
        XCTAssertFalse(ShareLoading.asksForBytes(.png, after: full))
        XCTAssertTrue(ShareLoading.isTooFull(full, for: .png, free: nil))
        XCTAssertTrue(ShareLoading.isTooFull(CocoaError(.fileReadUnknown), for: .quickTimeMovie, free: 100_000_000))
        XCTAssertFalse(ShareLoading.isTooFull(CocoaError(.fileReadUnknown), for: .quickTimeMovie, free: 9_000_000_000))
        XCTAssertFalse(ShareLoading.isTooFull(CocoaError(.fileReadUnknown), for: .png, free: 100_000_000))
    }

    // MARK: - the memory

    private func fill(_ pipeline: ImagePipeline) async -> (thumb: String, preview: String) {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        StubServer.handler = { _ in StubServer.Answer(headers: [:], body: picture) }
        let request = URLRequest(url: URL(string: "https://photo.test/api/apps/v1/picture")!)
        _ = await pipeline.image(request, key: "a/1/1/thumb/", maxPixel: 300)
        _ = await pipeline.image(request, key: "a/1/1/preview/", maxPixel: 2000)
        return ("a/1/1/thumb/", "a/1/1/preview/")
    }

    func testTheLargePicturesGoWhenTheAppIsLeftAndAllWhenTheMemoryIsShort() async {
        StubServer.reset()
        let pipeline = ImagePipeline(folder: scratchFolder(), session: StubServer.session)
        let keys = await fill(pipeline)
        XCTAssertNotNil(pipeline.cached(keys.preview))
        pipeline.forgetPreviews()
        XCTAssertNil(pipeline.cached(keys.preview))
        XCTAssertNotNil(pipeline.cached(keys.thumb), "one comes back to the grid")

        _ = await fill(pipeline)
        XCTAssertNotNil(pipeline.cached(keys.preview))
        await MainActor.run { NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil) }
        XCTAssertNil(pipeline.cached(keys.preview))
        XCTAssertNil(pipeline.cached(keys.thumb))
        let again = await pipeline.image(URLRequest(url: URL(string: "https://photo.test/x")!), key: keys.thumb, maxPixel: 300)
        XCTAssertNotNil(again, "the disk has it still")
    }

    /// A picture of a widget is not written inside the app group: a file open there while iOS suspends the app ends it.
    func testThePictureOfAWidgetIsMovedIntoTheAppGroupWhole() throws {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).jpegData(withCompressionQuality: 0.8) { _ in }
        let folder = scratchFolder()
        let file = folder.appendingPathComponent("Pictures/a.jpg")
        XCTAssertTrue(WidgetPictures.store(picture, at: file))
        XCTAssertTrue(WidgetPictures.store(picture, at: file), "one that is there is replaced")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path), ["a.jpg"])
        XCTAssertFalse(WidgetPictures.store(Data("x".utf8), at: file))
    }
}
