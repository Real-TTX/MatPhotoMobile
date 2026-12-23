@testable import MatPhoto
import XCTest

/// ONE backup whatever starts it (`BackupWindows`): the triggers in every order – the app open and left, "Back up in the background" (the continued task),
/// the refresh, the processing task, the wakes of the upload session.
final class BackupWindowsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// The report of 10.12.2026: in the background, open, left, again in the background … – every round added a continued task.
    func testOpenBackgroundOpenBackgroundTwiceKeepsOneContinuedTask() {
        var windows = BackupWindows()
        _ = windows.becameActive()
        XCTAssertEqual(windows.backUpNow(now: now), .submit)
        XCTAssertTrue(windows.continuedStarted("a"))
        XCTAssertFalse(windows.enteredBackground(now: now), "the continued task gives the time: no window of its own")
        XCTAssertTrue(windows.sendsDirectly(now: now))

        // open again: the continued task goes on, a tap starts nothing new
        XCTAssertEqual(windows.becameActive(), [])
        XCTAssertEqual(windows.continued, "a")
        XCTAssertEqual(windows.backUpNow(now: now), .running)
        XCTAssertFalse(windows.enteredBackground(now: now))
        _ = windows.becameActive()
        XCTAssertEqual(windows.backUpNow(now: now.addingTimeInterval(120)), .running)
        XCTAssertFalse(windows.enteredBackground(now: now))
        XCTAssertEqual(windows.continued, "a")
        XCTAssertTrue(windows.tasks.isEmpty)
        XCTAssertFalse(windows.showsLiveActivity, "iOS shows the progress of the continued task: the app's Live Activity not")

        // a second continued task iOS starts anyway is finished at once
        XCTAssertFalse(windows.continuedStarted("b"))
        XCTAssertEqual(windows.continued, "a")

        // done in the background: no time left, the uploads of the app go to iOS; a new tap asks again
        XCTAssertTrue(windows.continuedEnded("a", now: now))
        XCTAssertNil(windows.continued)
        XCTAssertTrue(windows.showsLiveActivity)
        XCTAssertEqual(windows.backUpNow(now: now), .submit)
    }

    /// iOS ended the night in the middle of a video for the NAS; in the next time it gave, the backup only finished that one file.
    func testABackupOntoANASThatIOSEndedGoesOnInTheNextTime() {
        XCTAssertTrue(BackupWindows.restarts(cancelled: true, recount: false, mayWork: true), "there is time again")
        XCTAssertFalse(BackupWindows.restarts(cancelled: true, recount: false, mayWork: false))
        XCTAssertFalse(BackupWindows.restarts(cancelled: false, recount: false, mayWork: true), "it was done")
        XCTAssertTrue(BackupWindows.restarts(cancelled: false, recount: true, mayWork: true), "new photos came while the last file went")
    }

    func testTwoTapsBeforeTheTaskStartsAskOnceAndARefusedRequestMayBeAskedAgain() {
        var windows = BackupWindows()
        _ = windows.becameActive()
        XCTAssertEqual(windows.backUpNow(now: now), .submit)
        XCTAssertEqual(windows.backUpNow(now: now.addingTimeInterval(2)), .waiting)
        windows.continuedRefused()
        XCTAssertEqual(windows.backUpNow(now: now.addingTimeInterval(3)), .submit)
        // asked, never started (iOS dropped it): after a minute a tap asks again
        XCTAssertEqual(windows.backUpNow(now: now.addingTimeInterval(30)), .waiting)
        XCTAssertEqual(windows.backUpNow(now: now.addingTimeInterval(64)), .submit)
    }

    func testBackgroundTasksWhileTheAppIsOpenOrAContinuedTaskRunsAreFinishedAtOnce() {
        var windows = BackupWindows()
        _ = windows.becameActive()
        XCTAssertFalse(windows.taskStarted("refresh", until: now.addingTimeInterval(25)), "open: the backup runs already")
        XCTAssertTrue(windows.tasks.isEmpty)

        XCTAssertEqual(windows.backUpNow(now: now), .submit)
        XCTAssertTrue(windows.continuedStarted("a"))
        XCTAssertFalse(windows.enteredBackground(now: now))
        XCTAssertFalse(windows.taskStarted("processing", until: now.addingTimeInterval(3600)), "the continued task gives the time")
        XCTAssertFalse(windows.taskStarted("refresh", until: now.addingTimeInterval(25)))
        XCTAssertEqual(windows.continued, "a")
    }

    func testLeavingThenRefreshThenProcessingShareOneWindowThatClosesWithTheLast() {
        var windows = BackupWindows()
        _ = windows.becameActive()
        XCTAssertTrue(windows.enteredBackground(now: now))
        XCTAssertEqual(windows.deadline(now: now), now.addingTimeInterval(25))
        XCTAssertTrue(windows.taskStarted("refresh", until: now.addingTimeInterval(30)))
        XCTAssertTrue(windows.taskStarted("processing", until: now.addingTimeInterval(3600)))
        XCTAssertEqual(windows.deadline(now: now), now.addingTimeInterval(3600))
        XCTAssertTrue(windows.sendsDirectly(now: now))

        XCTAssertFalse(windows.taskEnded(BackupWindows.leaving, now: now), "the others still give time: nothing handed over")
        XCTAssertFalse(windows.taskEnded("refresh", now: now))
        XCTAssertFalse(windows.taskEnded("refresh", now: now), "ended twice (settled, then expired): once")
        XCTAssertTrue(windows.taskEnded("processing", now: now), "the last: the uploads of the app go to iOS")
        XCTAssertFalse(windows.mayWork(now: now))
    }

    func testOpeningTheAppClosesTheWindowsOfBackgroundTasks() {
        var windows = BackupWindows()
        XCTAssertTrue(windows.taskStarted("processing", until: now.addingTimeInterval(3600)))
        XCTAssertEqual(windows.becameActive(), ["processing"], "its task is finished; the run of the app goes on with the work")
        XCTAssertFalse(windows.taskEnded("processing", now: now), "already closed: no hand-over while open")
        XCTAssertFalse(windows.sendsDirectly(now: now))
        XCTAssertTrue(windows.mayWork(now: now))
    }

    // MARK: - iOS ends the time

    func testAfterIOSEndedTheTimeNothingNewBeginsUntilItGivesTimeAgain() {
        var windows = BackupWindows()
        XCTAssertTrue(windows.taskStarted("processing", until: now.addingTimeInterval(3600)))
        XCTAssertFalse(windows.stopping)
        XCTAssertTrue(windows.taskEnded("processing", expired: true, now: now))
        XCTAssertTrue(windows.stopping)
        XCTAssertFalse(windows.mayWork(now: now))

        // the night of the report: the uploads handed over finish later, iOS wakes the app for them – the next photos may be prepared
        windows.sessionWoke()
        XCTAssertFalse(windows.stopping)

        XCTAssertTrue(windows.taskStarted("refresh", until: now.addingTimeInterval(30)))
        XCTAssertTrue(windows.taskEnded("refresh", expired: true, now: now))
        XCTAssertTrue(windows.taskStarted("processing", until: now.addingTimeInterval(3600)), "the next background task")
        XCTAssertTrue(windows.mayWork(now: now))
        XCTAssertTrue(windows.taskEnded("processing", expired: true, now: now))
        _ = windows.becameActive()
        XCTAssertFalse(windows.stopping)
        XCTAssertTrue(windows.mayWork(now: now))
    }

    func testAWindowThatEndsWhileAnotherIsOpenStopsNothing() {
        var windows = BackupWindows()
        XCTAssertTrue(windows.taskStarted("refresh", until: now.addingTimeInterval(30)))
        XCTAssertTrue(windows.taskStarted("processing", until: now.addingTimeInterval(3600)))
        XCTAssertFalse(windows.taskEnded("refresh", expired: true, now: now))
        XCTAssertFalse(windows.stopping)
        XCTAssertTrue(windows.mayWork(now: now))

        // a wake of the session meanwhile changes nothing either
        windows.sessionWoke()
        XCTAssertTrue(windows.mayWork(now: now))
        XCTAssertEqual(windows.deadline(now: now), now.addingTimeInterval(3600))
        XCTAssertTrue(windows.taskEnded("processing", now: now), "done in time")
        XCTAssertFalse(windows.stopping)
    }

    func testAContinuedTaskIOSEndsStopsTheBackupOnlyWhenTheAppWasLeft() {
        var windows = BackupWindows()
        _ = windows.becameActive()
        XCTAssertTrue(windows.continuedStarted("a"))
        XCTAssertFalse(windows.continuedEnded("a", expired: true, now: now))
        XCTAssertFalse(windows.stopping, "the app is open: the backup goes on in it")
        XCTAssertTrue(windows.mayWork(now: now))

        XCTAssertTrue(windows.continuedStarted("b"))
        XCTAssertFalse(windows.enteredBackground(now: now))
        XCTAssertTrue(windows.continuedEnded("b", expired: true, now: now))
        XCTAssertTrue(windows.stopping)
    }

    func testTheRunShownIsOneAndTheContinuedRunIsNeverReplaced() {
        // nothing open: everything begins
        for trigger in [BackupTrigger.app, .manual, .refresh, .processing, .continued, .session] {
            XCTAssertTrue(BackupWindows.begins(trigger, open: nil))
        }

        // a continued run: the app in front, a wake of the session, a background task, a second tap join it
        for trigger in [BackupTrigger.app, .manual, .refresh, .processing, .session, .continued] {
            XCTAssertFalse(BackupWindows.begins(trigger, open: .continued), "\(trigger)")
        }

        // a wake of the session joins whatever runs; the same trigger joins
        XCTAssertFalse(BackupWindows.begins(.session, open: .app))
        XCTAssertFalse(BackupWindows.begins(.session, open: .refresh))
        XCTAssertFalse(BackupWindows.begins(.app, open: .app))
        // the continued task takes over the run of the app
        XCTAssertTrue(BackupWindows.begins(.continued, open: .app))
        XCTAssertTrue(BackupWindows.begins(.continued, open: .manual))
    }
}
