@testable import MatPhoto
import XCTest

/// Nothing goes for a while (`BackupPause`, `CloudGate`, the photos that rest): what ends it, that it holds whoever wants to start something, and that the time
/// iOS gives in the background is not given back for it.
final class BackupPauseTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let minute: TimeInterval = 60

    // MARK: - a pause

    /// The proxy answers 502 at once while the server is updated: the same photos were read and sent without an end.
    func testNothingIsReadOrSentInAPause() {
        var pause = BackupPause()
        XCTAssertTrue(BackupPause.mayFill(blocked: false, pause: pause, now: now))
        pause.begin(.sending, for: 60, now: now)
        XCTAssertFalse(BackupPause.mayFill(blocked: false, pause: pause, now: now))
        XCTAssertFalse(BackupPause.mayFill(blocked: false, pause: pause, now: now + 59))
        XCTAssertTrue(BackupPause.mayFill(blocked: false, pause: pause, now: now + 60))
        XCTAssertFalse(BackupPause.mayFill(blocked: true, pause: pause, now: now + 60), "stopped until the person does something")
    }

    func testAFileThatArrivedEndsAPauseOfSendingButNoneOfReading() {
        var pause = BackupPause()
        pause.begin(.sending, for: 60, now: now)
        XCTAssertEqual(pause.end(now: now), now + 60)
        pause.worked()
        XCTAssertFalse(pause.holds(now: now))

        // three photos in a row could not be read: one that was read before and arrives now says nothing about that
        pause.begin(.reading, for: 5 * minute, now: now)
        pause.begin(.sending, for: 60, now: now)
        XCTAssertEqual(pause.end(now: now), now + 5 * minute, "the longer one holds")
        pause.worked()
        XCTAssertTrue(pause.holds(now: now + 4 * minute))
        XCTAssertFalse(pause.holds(now: now + 5 * minute))
    }

    func testAPauseIsOverAfterItsTimeOrWhenTheAppIsOpened() {
        var pause = BackupPause()
        pause.begin(.reading, for: 5 * minute, now: now)
        pause.begin(.reading, for: 60, now: now + minute)
        XCTAssertEqual(pause.end(now: now + minute), now + 5 * minute, "a shorter one ends none that holds")
        pause.lift()
        XCTAssertEqual(pause, BackupPause())
        XCTAssertFalse(pause.holds(now: now))

        // whoever waited for the end says so: the clock may have been set back meanwhile
        pause.begin(.sending, for: 60, now: now)
        pause.finish()
        XCTAssertFalse(pause.holds(now: now - 60 * minute))
    }

    // MARK: - what is said meanwhile

    /// The message went with every new try, a minute after the other, and came back when that failed as well.
    func testAMessageStaysUntilItIsOver() {
        var notice = BackupNotice()
        XCTAssertNil(notice.text)
        notice.failed("Nicht erreichbar", .sending)
        notice.after(.triesAgain)
        XCTAssertEqual(notice.text, "Nicht erreichbar", "whether it works now nobody knows yet")
        notice.after(.read)
        XCTAssertEqual(notice.text, "Nicht erreichbar", "that a photo could be read says nothing about the server")
        notice.failed("Antwortet nicht", .sending)
        XCTAssertEqual(notice.text, "Antwortet nicht")
        notice.after(.reached)
        XCTAssertNil(notice.text)
    }

    func testWhatWentWrongWithReadingIsNotOverWithAnAnswerOfTheServer() {
        var notice = BackupNotice()
        notice.failed("Kein Platz auf dem iPhone", .reading)
        notice.failed("Nicht erreichbar", .sending)
        notice.after(.reached)
        XCTAssertEqual(notice.text, "Kein Platz auf dem iPhone")
        notice.after(.read)
        XCTAssertNil(notice.text)

        for event in [BackupNotice.Event.askedFor, .nothingLeft] {
            notice.failed("a", .reading)
            notice.failed("b", .sending)
            notice.after(event)
            XCTAssertNil(notice.text, "\(event)")
        }
    }

    /// Three videos did not fit onto the iPhone; a small photo whose reading had begun before took the message away, and for five minutes nothing went without a
    /// word.
    func testTheReasonOfAPauseStaysAsLongAsThePause() {
        var pause = BackupPause()
        var notice = BackupNotice()
        notice.failed("Kein Platz auf dem iPhone", .reading)
        pause.begin(.reading, for: 5 * minute, now: now)
        notice.after(.read, in: pause, now: now + minute)
        XCTAssertEqual(notice.text, "Kein Platz auf dem iPhone")
        pause.worked(now: now + minute)
        XCTAssertTrue(pause.holds(.reading, now: now + 4 * minute), "a file that arrived says nothing about reading")
        XCTAssertFalse(pause.holds(.sending, now: now))
        notice.after(.read, in: pause, now: now + 5 * minute)
        XCTAssertNil(notice.text, "the pause is over, and a photo could be read")

        // the same with sending: MatPhoto still answers a question while three files in a row did not go
        notice.failed("Antwortet nicht", .sending)
        pause.begin(.sending, for: 5 * minute, now: now)
        XCTAssertFalse(pause.holds(.reading, now: now + 5 * minute))
        notice.after(.reached, in: pause, now: now + minute)
        XCTAssertEqual(notice.text, "Antwortet nicht")
        pause.worked(now: now + 2 * minute)
        notice.after(.reached, in: pause, now: now + 2 * minute)
        XCTAssertNil(notice.text, "a file arrived")
    }

    /// The NAS was full and the app is opened: whether there is room now nobody knows until a file went. "N photos are waiting" stood there instead.
    func testAFullNASIsSaidUntilItTookAFile() {
        let full = NASError(kind: .full).stop
        var notice = BackupNotice()
        notice.triesAgain(after: full)
        XCTAssertEqual(notice.text, full.reason)
        for event in [BackupNotice.Event.triesAgain, .read, .reached] {
            notice.after(event)
            XCTAssertEqual(notice.text, full.reason, "\(event)")
        }
        notice.after(.arrived)
        XCTAssertNil(notice.text)

        // another reason takes its place, and does not bring it back
        notice.triesAgain(after: full)
        notice.failed("Nicht erreichbar", .sending)
        XCTAssertEqual(notice.text, "Nicht erreichbar")
        notice.after(.reached)
        XCTAssertNil(notice.text)

        for event in [BackupNotice.Event.askedFor, .nothingLeft] {
            notice.triesAgain(after: full)
            notice.after(event)
            XCTAssertNil(notice.text, "\(event)")
        }
    }

    // MARK: - the time iOS gives

    /// The night was over seconds after the first pause, with thousands of photos left.
    func testTheEndOfAPauseIsWaitedForInTheTimeIOSGives() {
        var pause = BackupPause()
        XCTAssertFalse(pause.isWork(waiting: true, windowEnd: nil, now: now), "none holds")
        pause.begin(.reading, for: 5 * minute, now: now)
        XCTAssertTrue(pause.isWork(waiting: true, windowEnd: now + 20 * minute, now: now))
        XCTAssertTrue(pause.isWork(waiting: true, windowEnd: nil, now: now), "nobody knows when a continued task ends")
        XCTAssertFalse(pause.isWork(waiting: true, windowEnd: now + 4 * minute, now: now), "it ends after the time does")
        XCTAssertFalse(pause.isWork(waiting: true, windowEnd: now + 5 * minute + 5, now: now), "nothing could go in the seconds left")
        XCTAssertFalse(pause.isWork(waiting: false, windowEnd: now + 20 * minute, now: now), "no photo is left")
    }

    /// The NAS is switched off for the night.
    func testNothingIsWaitedForForever() {
        var pause = BackupPause()
        for passed in 0..<30 {
            let time = now + Double(passed) * minute
            pause.finish()
            pause.begin(.sending, for: 60, now: time)
            XCTAssertEqual(pause.isWork(waiting: true, windowEnd: nil, now: time), passed < 20, "after \(passed) minutes")
        }

        pause.worked()
        pause.begin(.sending, for: 60, now: now + 30 * minute)
        XCTAssertTrue(pause.isWork(waiting: true, windowEnd: nil, now: now + 30 * minute), "a file arrived: from the start again")
    }

    /// A video rests for an hour after its fourth 504, then another file arrives: the time iOS gave was held open for that hour with nothing to do.
    func testAPhotoThatRestsLongIsNotWaitedForLongerThanTheRest() {
        var pause = BackupPause()
        pause.begin(.sending, for: 60, now: now - 60 * minute)
        pause.worked(now: now)
        let next = now + 60 * minute
        XCTAssertTrue(pause.isWork(waiting: true, next: next, windowEnd: nil, now: now + 10 * minute))
        XCTAssertFalse(pause.isWork(waiting: true, next: next, windowEnd: nil, now: now + 21 * minute))
        pause.begin(.sending, for: 60, now: now + 30 * minute)
        XCTAssertTrue(pause.isWork(waiting: true, windowEnd: nil, now: now + 30 * minute), "the first pause after a large video has its time")
    }

    /// "Back up in the background" with the NAS switched off for the night: the photos have their turn all the time, and the run went on until iOS ended it.
    func testARunIsNotKeptOpenForPhotosThatMayNotGo() {
        func isKeptOpen(_ pause: BackupPause, at time: Date) -> Bool {
            pause.isBusy(open: 12, going: 0, waitsForWiFi: false, now: time) || pause.isWork(waiting: true, windowEnd: nil, now: time)
        }

        var pause = BackupPause()
        XCTAssertTrue(isKeptOpen(pause, at: now))
        for passed in 0..<30 {
            let time = now + Double(passed) * minute
            pause.finish()
            pause.begin(.sending, for: 60, now: time)
            XCTAssertEqual(isKeptOpen(pause, at: time + 1), passed < 20, "after \(passed) minutes")
        }

        XCTAssertTrue(pause.isBusy(open: 0, going: 1, waitsForWiFi: false, now: now + 29 * minute), "a file is on its way")
        XCTAssertFalse(BackupPause().isBusy(open: 12, going: 0, waitsForWiFi: true, now: now))
        XCTAssertFalse(BackupPause().isBusy(open: 0, going: 0, waitsForWiFi: false, now: now))
    }

    /// The server was away for some minutes while the last photos went.
    func testPhotosNobodyTookAreWaitedForToo() {
        var pause = BackupPause()
        var rests = BackupRests()
        for photo in ["a", "b"] {
            rests.rest(photo, reason: nil, passing: true, now: now)
            pause.begin(.sending, for: 60, now: now)
        }

        XCTAssertEqual(rests.nextPassing(now: now), now + 60)
        rests.rest("a", reason: nil, passing: true, now: now + 60)
        rests.rest("damaged", reason: "x", now: now + 60)
        pause.begin(.sending, for: 60, now: now + 60)
        let after = now + 2 * minute
        XCTAssertFalse(pause.holds(now: after))
        XCTAssertEqual(rests.nextPassing(now: after), now + 6 * minute, "“b” has its turn")
        XCTAssertTrue(pause.isWork(waiting: true, next: rests.nextPassing(now: after), windowEnd: now + 60 * minute, now: after))
        XCTAssertFalse(pause.isWork(waiting: true, next: rests.nextPassing(now: after), windowEnd: now + 5 * minute, now: after))
        rests.clear("a")
        XCTAssertNil(rests.nextPassing(now: after), "nobody waits for a photo that failed on its own account")
        XCTAssertFalse(pause.isWork(waiting: true, next: nil, windowEnd: now + 60 * minute, now: after))
    }

    // MARK: - photos nobody took

    func testAPhotoNobodyTookRestsAsLongAsThePauseAndThenLonger() {
        var rests = BackupRests()
        for wait in [1, 5, 15, 60, 60] as [TimeInterval] {
            rests.rest("a", reason: nil, passing: true, now: now)
            XCTAssertEqual(rests.rest(of: "a", now: now)?.until, now + wait * minute, "one a proxy never takes would go without an end")
        }

        rests.rest("damaged", reason: "x", now: now)
        rests.clearPassing()
        XCTAssertNil(rests.rest(of: "a", now: now), "the network is back")
        XCTAssertEqual(rests.rest(of: "damaged", now: now)?.reason, "x")
    }

    // MARK: - iCloud

    /// Among tens of thousands of originals some always fail: three of them over a whole night closed the way to iCloud, and the backup ended.
    func testOnlyOriginalsThatFailInARowCloseTheWayToICloud() {
        var cloud = CloudGate()
        cloud.failed("a", now: now)
        cloud.failed("b", now: now)
        cloud.loaded()
        cloud.failed("c", now: now)
        XCTAssertFalse(cloud.isClosed(now: now))
        cloud.failed("c", now: now)
        cloud.failed("c", now: now)
        XCTAssertFalse(cloud.isClosed(now: now), "the same one again and again")

        cloud.failed("d", now: now)
        cloud.failed("e", now: now)
        XCTAssertTrue(cloud.isClosed(now: now))
        XCTAssertEqual(cloud.opens(now: now), now + 5 * minute)
        XCTAssertFalse(cloud.isClosed(now: now + 5 * minute))
        cloud.open()
        XCTAssertFalse(cloud.isClosed(now: now), "the app was opened, or the network is another one")
    }

    func testTheWayToICloudIsWaitedForInTheTimeIOSGives() {
        var cloud = CloudGate()
        ["a", "b", "c"].forEach { cloud.failed($0, now: now) }
        XCTAssertTrue(cloud.isWork(resting: true, windowEnd: now + 20 * minute, now: now))
        XCTAssertTrue(cloud.isWork(resting: true, windowEnd: nil, now: now))
        XCTAssertFalse(cloud.isWork(resting: true, windowEnd: now + minute, now: now))
        XCTAssertFalse(cloud.isWork(resting: false, windowEnd: now + 20 * minute, now: now), "nothing waits for it")
        XCTAssertFalse(cloud.isWork(resting: true, windowEnd: now + 20 * minute, now: now + 5 * minute), "open again")

        // iCloud stays away: after twenty minutes without one original nothing is held open for it
        ["d", "e", "f"].forEach { cloud.failed($0, now: now + 21 * minute) }
        XCTAssertTrue(cloud.isClosed(now: now + 21 * minute))
        XCTAssertFalse(cloud.isWork(resting: true, windowEnd: nil, now: now + 21 * minute))
        cloud.loaded()
        ["g", "h", "i"].forEach { cloud.failed($0, now: now + 22 * minute) }
        XCTAssertTrue(cloud.isWork(resting: true, windowEnd: nil, now: now + 22 * minute))
    }
}
