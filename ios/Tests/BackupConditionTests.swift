@testable import MatPhoto
import XCTest

/// "Everything is backed up" stands nowhere – target, card, Live Activity, widget – unless every photo was looked at and is there.
final class BackupConditionTests: XCTestCase {
    private func status(counted: Bool = true, pending: Int = 0, total: Int = 10, limited: Bool = false, partial: Bool = false, handed: Int = 0,
                        skipped: [String] = [], blocked: String? = nil, error: String? = nil) -> TargetStatus {
        var status = TargetStatus()
        status.counted = counted
        status.pending = pending
        status.total = total
        status.limited = limited
        status.partial = partial
        status.handed = handed
        status.skipped = skipped
        status.blocked = blocked
        status.lastError = error
        return status
    }

    private func condition(_ status: TargetStatus, enabled: Bool = true) -> TargetCondition {
        TargetCondition(enabled: enabled, status: status)
    }

    // MARK: - one target

    func testATargetNobodyCountedIsNotDone() {
        XCTAssertEqual(condition(TargetStatus()), .unknown(nil), "a new target: zeros say nothing")
        XCTAssertEqual(condition(status(counted: false, error: "Nicht erreichbar")), .unknown("Nicht erreichbar"))
    }

    func testATargetWithPhotosGivenUpOnIsNotDone() {
        XCTAssertEqual(condition(status(skipped: ["IMG_1.HEIC: x", "IMG_2.HEIC: x"])), .incomplete(2))
        XCTAssertEqual(condition(status(pending: 3, skipped: ["IMG_1.HEIC: x"])), .waiting(left: 3, reason: nil), "first what is still to come")
    }

    func testOnlyACountedTargetWithNothingMissingIsDone() {
        var done = status()
        XCTAssertEqual(condition(done), .done(nil))
        done.lastSuccess = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(condition(done), .done(done.lastSuccess))
    }

    /// The photos were deleted from the iPhone after they were read: nothing is left to read, and the last copies are on their way.
    func testATargetWithFilesOnTheirWayIsNotDone() {
        var sending = status(handed: 2)
        sending.running = 2
        XCTAssertEqual(condition(sending), .sending(2))
        XCTAssertEqual(condition(status(total: 0, handed: 1)), .sending(1), "every photo of the choice was deleted")
        XCTAssertEqual(condition(status(pending: 1, handed: 2)), .waiting(left: 1, reason: nil), "photos still to read say more")
        XCTAssertEqual(condition(status(handed: 2, skipped: ["IMG_1.HEIC: x"])), .sending(2), "first what still changes")
    }

    /// An album chosen without a photo in it: nothing is missing, and nothing is backed up.
    func testATargetWithoutAPhotoIsNotDone() {
        XCTAssertEqual(condition(status(total: 0)), .empty)
        XCTAssertEqual(BackupCount().total, 0)
        XCTAssertEqual(BackupCount(done: 2, open: 1, resting: 3, givenUp: ["a": "x"]).total, 7)
        XCTAssertEqual(condition(status(total: 0, blocked: "Album weg")), .stopped("Album weg"))
    }

    func testOffAndStoppedComeBeforeTheNumbers() {
        XCTAssertEqual(condition(status(pending: 5), enabled: false), .off)
        XCTAssertEqual(condition(status(pending: 5, blocked: "Das NAS ist voll.")), .stopped("Das NAS ist voll."))
        XCTAssertEqual(condition(status(counted: false, blocked: "Abgemeldet")), .stopped("Abgemeldet"))
        XCTAssertEqual(condition(status(blocked: "Abgemeldet")), .stopped("Abgemeldet"), "nothing left, but nothing new would go there")
    }

    func testPhotosLeftSayWhatHappensWithThem() {
        XCTAssertEqual(condition(status(pending: 4)), .waiting(left: 4, reason: nil))
        XCTAssertEqual(condition(status(pending: 4, error: "Wartet auf WLAN.")), .waiting(left: 4, reason: "Wartet auf WLAN."))
        var working = status(pending: 4)
        working.current = "IMG_1.HEIC"
        working.progress = 0.25
        XCTAssertEqual(condition(working), .working(left: 4, file: "IMG_1.HEIC", progress: 0.25))
    }

    // MARK: - why it is not further

    /// One video that would not go stood in orange over thousands of photos on their way.
    func testOnePhotoThatRestsIsNoNewsAboutTheTarget() {
        var count = BackupCount(done: 0, open: 12_000, resting: 1, restReason: "IMG_1.MOV: x")
        XCTAssertNil(count.waitReason)
        XCTAssertNil(BackupReason.of(count, failure: nil, waitsForWiFi: false))
        count = BackupCount(done: 9, open: 0, resting: 1, restReason: "IMG_1.MOV: x")
        XCTAssertEqual(count.waitReason, "IMG_1.MOV: x")
        XCTAssertEqual(BackupReason.of(count, failure: nil, waitsForWiFi: false), BackupReason(text: "IMG_1.MOV: x", canRetry: true), "nothing else is left")
    }

    /// Under "Everything is backed up" stood "Try again", and with every start of the app "Waiting for Wi-Fi." for a moment.
    func testATargetWithNothingLeftWaitsForNothing() {
        let done = BackupCount(done: 9)
        XCTAssertNil(BackupReason.of(done, failure: nil, waitsForWiFi: true))
        XCTAssertNil(BackupReason.of(done, failure: "Nicht erreichbar", waitsForWiFi: false))
        XCTAssertNil(BackupReason.of(BackupCount(done: 9, givenUp: ["a": "x"]), failure: nil, waitsForWiFi: true))
        XCTAssertNil(BackupReason.of(nil, failure: nil, waitsForWiFi: true), "nobody knows yet whether something waits")
    }

    /// The last copy of a photo waited up to a day for its next try, and neither the reason nor a button stood there.
    func testWhyALastCopyDidNotArriveIsSaid() {
        let done = BackupCount(done: 9)
        XCTAssertEqual(BackupReason.of(done, failure: nil, waitsForWiFi: false, heldReason: "x"), BackupReason(text: "x", canRetry: true))
        XCTAssertNil(BackupReason.of(done, failure: nil, waitsForWiFi: false))
        XCTAssertNil(BackupReason.of(BackupCount(done: 9, open: 1), failure: nil, waitsForWiFi: false, heldReason: "x"), "the others go")
        XCTAssertEqual(condition(status(handed: 1, error: "x")), .sending(1, reason: "x"))
    }

    func testWhatConcernsEveryPhotoIsSaidBeforeTheWaitForWiFi() {
        let left = BackupCount(done: 9, open: 3)
        XCTAssertEqual(BackupReason.of(left, failure: "Nicht erreichbar", waitsForWiFi: true), BackupReason(text: "Nicht erreichbar", canRetry: true))
        XCTAssertEqual(BackupReason.of(nil, failure: "Nicht erreichbar", waitsForWiFi: true)?.text, "Nicht erreichbar", "it failed before anything was counted")
        XCTAssertEqual(BackupReason.of(left, failure: nil, waitsForWiFi: true),
                       BackupReason(text: String(localized: "Waiting for Wi-Fi."), canRetry: false), "another try brings no Wi-Fi")
        XCTAssertNil(BackupReason.of(left, failure: nil, waitsForWiFi: false))
    }

    /// In another network the app only asks for the NAS, every minute, and the lock screen said "Backing up photos" each time.
    @MainActor
    func testToAskForANASIsNotToBackUp() {
        XCTAssertEqual(TargetStatus.running(preparing: 0, going: 0, nasOpen: false), 0)
        XCTAssertEqual(TargetStatus.running(preparing: 0, going: 0, nasOpen: true), 1)
        XCTAssertEqual(TargetStatus.running(preparing: 2, going: 3, nasOpen: false), 5)
        XCTAssertEqual(TargetStatus.running(preparing: 2, going: 3, nasOpen: true, isHeldUp: true), 0, "without a network nothing goes")

        let left = BackupEstimate.make(targets: [target(pending: 12)], live: nil, runs: [])
        XCTAssertEqual(BackupLiveActivity.state(estimate: left, working: false, blocked: nil).phase, .waiting)
        XCTAssertEqual(BackupLiveActivity.action(estimate: left, working: false, blocked: nil, targets: 1, isRunning: false, last: nil), .keep)
    }

    // MARK: - the count

    func testTheCountIsCompleteOnlyWithNothingLeftAndNothingGivenUp() {
        var count = BackupCount(done: 2, open: 1)
        XCTAssertEqual(count.left, 1)
        XCTAssertFalse(count.isComplete)
        count.finishOne()
        XCTAssertEqual(count, BackupCount(done: 3))
        XCTAssertTrue(count.isComplete)
        count.finishOne()
        XCTAssertEqual(count.done, 3, "there was none left to finish")

        XCTAssertFalse(BackupCount(done: 2, resting: 1).isComplete, "it waits for its next try")
        XCTAssertEqual(BackupCount(done: 2, resting: 1).left, 1)
        XCTAssertFalse(BackupCount(done: 2, givenUp: ["a": "x"]).isComplete)
        XCTAssertEqual(BackupCount(done: 2, givenUp: ["a": "x"]).left, 0)
    }

    // MARK: - the card, over all targets

    private func target(pending: Int = 0, done: Int = 10, givenUp: Int = 0) -> BackupEstimate.Target {
        BackupEstimate.Target(pending: pending, done: done, givenUp: givenUp, everDone: done, files: 10, duplicates: 0, bytes: 30_000_000)
    }

    func testTheCardIsDoneOnlyWhenEveryTargetIs() {
        XCTAssertTrue(BackupEstimate.make(targets: [target(), target()], live: nil, runs: []).isDone)
        XCTAssertFalse(BackupEstimate.make(targets: [target(), target(pending: 1)], live: nil, runs: []).isDone)
        XCTAssertFalse(BackupEstimate.make(targets: [target()], live: nil, runs: [], unchecked: true).isDone, "another target was not counted yet")
        XCTAssertFalse(BackupEstimate.make(targets: [target()], live: nil, runs: [], stopped: true).isDone, "another target has stopped")

        let skipped = BackupEstimate.make(targets: [target(), target(done: 9, givenUp: 1)], live: nil, runs: [])
        XCTAssertFalse(skipped.isDone)
        XCTAssertEqual([skipped.pending, skipped.done, skipped.givenUp, skipped.total], [0, 9, 1, 10])
        XCTAssertEqual(skipped.fraction, 0.9, accuracy: 0.0001)
        XCTAssertNil(skipped.seconds, "nothing is on its way, so no time is left")
    }

    func testTheCardIsNotDoneWithoutAPhotoOrWithFilesOnTheirWay() {
        let empty = BackupEstimate.make(targets: [target(done: 0)], live: nil, runs: [])
        XCTAssertFalse(empty.isDone)
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.fraction, 0, "no share of nothing")

        let sending = BackupEstimate.make(targets: [target()], live: nil, runs: [], sending: 2)
        XCTAssertFalse(sending.isDone)
        XCTAssertFalse(sending.isEmpty)
        XCTAssertLessThan(sending.fraction, 1)
        XCTAssertFalse(BackupEstimate.make(targets: [target(done: 0)], live: nil, runs: [], sending: 1).isEmpty, "all photos deleted, the last on its way")

        // an empty album beside the camera roll: the target with photos speaks
        let both = BackupEstimate.make(targets: [target(done: 0), target(), target(done: 0)], live: nil, runs: [])
        XCTAssertEqual(both.done, 10)
        XCTAssertTrue(both.isDone)
    }

    func testTheShareIsNeverRoundedUpToAHundred() {
        func percent(_ share: Double) -> String { share.formatted(.percent.precision(.fractionLength(0))) }
        XCTAssertEqual((29_999.0 / 30_000).backupPercent, percent(0.99))
        XCTAssertEqual(0.996.backupPercent, percent(0.99))
        XCTAssertEqual(0.29.backupPercent, percent(0.29))
        XCTAssertEqual(1.0.backupPercent, percent(1))
    }

    // MARK: - the Live Activity

    @MainActor
    func testTheLiveActivitySaysWhatWasGivenUpOn() throws {
        let estimate = BackupEstimate.make(targets: [target(done: 197, givenUp: 3)], live: nil, runs: [])
        let state = BackupLiveActivity.state(estimate: estimate, working: false, blocked: nil)
        XCTAssertEqual(state.phase, .incomplete)
        XCTAssertEqual([state.done, state.total, state.givenUp, state.pending], [197, 200, 3, 0])
        XCTAssertNotEqual(state.title, BackupLiveActivity.state(estimate: .make(targets: [target()], live: nil, runs: []), working: false, blocked: nil).title)

        // while others still go they are no reason to end, and they do not count as left
        let left = BackupEstimate.make(targets: [target(pending: 5, done: 192, givenUp: 3)], live: nil, runs: [])
        let going = BackupLiveActivity.state(estimate: left, working: true, blocked: nil)
        XCTAssertEqual(going.phase, .uploading)
        XCTAssertEqual(going.pending, 5)

        // one started by an older version
        let old = #"{"phase":"uploading","done":150,"total":200,"bytesLeft":5}"#
        let read = try JSONDecoder().decode(BackupActivityAttributes.ContentState.self, from: Data(old.utf8))
        XCTAssertEqual(read.pending, 50)
        XCTAssertNil(read.sending)
    }

    @MainActor
    func testTheLiveActivityIsNotDoneWithFilesOnTheirWayOrWithoutAPhoto() {
        let sending = BackupEstimate.make(targets: [target()], live: nil, runs: [], sending: 2)
        let going = BackupLiveActivity.state(estimate: sending, working: true, blocked: nil)
        XCTAssertEqual(going.phase, .uploading)
        XCTAssertEqual(going.sending, 2)
        XCTAssertLessThan(going.fraction, 1)
        XCTAssertNotEqual(going.left, BackupLiveActivity.state(estimate: .make(targets: [target()], live: nil, runs: []), working: true, blocked: nil).left,
                          "it does not say \"0 photos left\"")
        XCTAssertEqual(BackupLiveActivity.state(estimate: sending, working: false, blocked: nil).phase, .waiting)

        // photos still to read say more
        let both = BackupEstimate.make(targets: [target(pending: 5, done: 5)], live: nil, runs: [], sending: 2)
        XCTAssertNil(BackupLiveActivity.state(estimate: both, working: true, blocked: nil).sending)

        let last = BackupLiveActivity.state(estimate: sending, working: true, blocked: nil)
        let empty = BackupEstimate.make(targets: [target(done: 0)], live: nil, runs: [])
        XCTAssertEqual(BackupLiveActivity.action(estimate: empty, working: false, blocked: nil, targets: 1, isRunning: true, last: last), .endAll,
                       "without a photo there is nothing to say, least of all that all of them are backed up")
    }

    // MARK: - the widget

    private func shown(pending: Int?, running: Int = 0, blocked: String? = nil, skipped: Int? = 0, total: Int? = 10,
                       sending: Int? = 0, partial: Bool? = nil) -> BackupSummary.Target {
        .init(id: UUID().uuidString, name: "MatPhoto", nas: false, pending: pending, done: 10, running: running, lastSuccess: nil, blocked: blocked,
              error: nil, waiting: nil, skipped: skipped, total: total, sending: sending, partial: partial)
    }

    private let counted = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3600

    private func state(_ targets: [BackupSummary.Target], allowed: Bool = true, limited: Bool? = nil, hours: Double = 0) -> BackupState {
        BackupState(BackupSummary(updated: counted, allowed: allowed, limited: limited, targets: targets), at: counted + hours * hour)
    }

    func testTheWidgetIsUpToDateOnlyWhenEveryTargetIs() {
        XCTAssertEqual(state([shown(pending: 0), shown(pending: 0)]), .done)
        XCTAssertEqual(state([shown(pending: 0), shown(pending: nil)]), .notCounted)
        XCTAssertEqual(state([shown(pending: 2), shown(pending: nil)]), .waiting(2))
        XCTAssertEqual(state([shown(pending: 0), shown(pending: 0, skipped: 4)]), .incomplete(4))
        XCTAssertEqual(state([shown(pending: 2, skipped: 4)]), .waiting(2))
        XCTAssertEqual(state([shown(pending: 0), shown(pending: 0, blocked: "Voll")]), .blocked("Voll"))
        XCTAssertEqual(state([shown(pending: 0)], allowed: false), .noAccess)
        XCTAssertEqual(state([]), .off)
        XCTAssertEqual(BackupState(nil, at: counted), .off)
    }

    /// The app was swiped away, or the iPhone was not charged for days: the widget stood green over hundreds of photos taken since.
    func testTheWidgetIsUpToDateOnlyAsLongAsSomebodyLooks() {
        XCTAssertEqual(state([shown(pending: 0)], hours: 1), .done)
        XCTAssertEqual(state([shown(pending: 0)], hours: 35), .done, "a night in which the app did not look")
        let old = state([shown(pending: 0)], hours: 37)
        XCTAssertEqual(old, .stale(counted))
        XCTAssertNotEqual(old.icon, BackupState.done.icon)
        XCTAssertNotEqual(old.color, BackupState.done.color)
        XCTAssertNotEqual(old.title(at: counted + 37 * hour), old.title(at: counted + 90 * hour), "it says how long ago that was")
        XCTAssertNotEqual(old.title(at: counted + 37 * hour, short: true), BackupState.done.title(at: counted + 37 * hour, short: true))

        XCTAssertEqual(state([shown(pending: 0)], limited: true, hours: 37), .stale(counted))
        XCTAssertEqual(state([shown(pending: 3, running: 1)], hours: 37), .stale(counted), "nothing runs for so long without a word")
        XCTAssertEqual(state([shown(pending: 3)], hours: 37), .waiting(3), "what was left then is left")
        XCTAssertEqual(state([shown(pending: 0, skipped: 2)], hours: 37), .incomplete(2))
        XCTAssertEqual(state([shown(pending: 0, blocked: "Voll")], hours: 37), .blocked("Voll"))
    }

    /// "Up to date" says when: a photo taken since is not in it. The last backup may be weeks ago, when nothing new was taken.
    func testTheWidgetSaysWhenItLooked() {
        let target = BackupSummary.Target(id: "a", name: "MatPhoto", nas: false, pending: 0, done: 10, running: 0, lastSuccess: counted - 90 * 24 * hour,
                                          blocked: nil, error: nil, waiting: nil, skipped: 0, total: 10, sending: 0)
        let summary = BackupSummary(updated: counted, allowed: true, targets: [target])
        let now = counted + 2 * hour
        let checked = String(localized: "Checked \(BackupState.relative(counted, to: now))")
        XCTAssertEqual(BackupState(summary, at: now).line(summary, at: now), checked)
    }

    func testTheWidgetIsNotUpToDateWithoutAPhoto() {
        XCTAssertEqual(state([shown(pending: 0, total: 0)]), .empty)
        XCTAssertEqual(state([shown(pending: 0, total: 0), shown(pending: 0)]), .done, "an empty album beside the camera roll")
        XCTAssertEqual(state([shown(pending: 0, running: 1, total: 0)]), .working(nil))
        XCTAssertEqual(state([shown(pending: 0, total: nil)]), .done, "written by an older version")
    }

    /// The last copy of a photo deleted from the iPhone did not arrive; iOS sends it again in an hour, and nothing goes now.
    func testTheWidgetIsNotUpToDateWithFilesOnTheirWay() {
        XCTAssertEqual(state([shown(pending: 0), shown(pending: 0, sending: 1)]), .sending(1))
        XCTAssertEqual(state([shown(pending: 0, total: 0, sending: 1)]), .sending(1), "every photo of the choice was deleted")
        XCTAssertEqual(state([shown(pending: 3, sending: 1)]), .waiting(3), "photos left say more")
        XCTAssertEqual(state([shown(pending: 0, running: 1, sending: 1)]), .working(nil))
        XCTAssertNotEqual(state([shown(pending: 0, sending: 1)]).color, BackupState.done.color)
    }

    func testTheWidgetNeverSaysThatItBacksUpNoPhotos() {
        XCTAssertEqual(state([shown(pending: 0, running: 1)]), .working(nil))
        XCTAssertEqual(state([shown(pending: nil, running: 1)]), .working(nil))
        XCTAssertEqual(state([shown(pending: 7, running: 1)]), .working(7))
    }

    /// `backup.json` of an older version knows nothing of the photos given up on.
    func testASummaryOfAnOlderVersionIsRead() throws {
        let json = #"{"updated":800000000,"allowed":true,"targets":[{"id":"a","name":"MatPhoto","nas":false,"pending":0,"done":10,"running":0}]}"#
        let summary = try JSONDecoder().decode(BackupSummary.self, from: Data(json.utf8))
        XCTAssertNil(summary.targets[0].skipped)
        XCTAssertNil(summary.targets[0].total)
        XCTAssertNil(summary.targets[0].sending)
        XCTAssertFalse(summary.isPartial)
        XCTAssertEqual(summary.skipped, 0)
        XCTAssertNil(summary.limited)
        XCTAssertEqual(BackupState(summary, at: summary.updated), .done)
    }

    // MARK: - access to selected photos only

    /// The person once let the app see a few photos and forgot it. Those were there, and everything said so about thousands nobody had looked at.
    @MainActor
    func testTheSelectedPhotosAreNotEveryPhoto() {
        XCTAssertEqual(condition(status(limited: true)), .limited)
        XCTAssertEqual(condition(status(pending: 2, limited: true)), .waiting(left: 2, reason: nil), "what is still to come says more")

        let card = BackupEstimate.make(targets: [target()], live: nil, runs: [], limited: true)
        XCTAssertFalse(card.isDone)
        XCTAssertTrue(card.isAllThere)

        let last = BackupLiveActivity.state(estimate: card, working: false, blocked: nil)
        let done = BackupLiveActivity.state(estimate: .make(targets: [target()], live: nil, runs: []), working: false, blocked: nil)
        XCTAssertEqual(last.phase, .limited)
        XCTAssertEqual(BackupLiveActivity.action(estimate: card, working: false, blocked: nil, targets: 1, isRunning: true, last: nil),
                       .end(last, after: BackupLiveActivity.staysDone))
        XCTAssertNotEqual(last.title, done.title)
        XCTAssertNotEqual(last.symbol, done.symbol)
        XCTAssertNotEqual(last.tint, done.tint)

        let widget = state([shown(pending: 0)], limited: true)
        XCTAssertEqual(widget, .limited)
        XCTAssertNotEqual(widget.title(at: counted), BackupState.done.title(at: counted))
        XCTAssertNotEqual(widget.icon, BackupState.done.icon)
        XCTAssertNotEqual(widget.color, BackupState.done.color)
        XCTAssertEqual(state([shown(pending: 2)], limited: true), .waiting(2))
    }

    /// Also while photos are left, and in the message after a backup in the background.
    func testItIsSaidEverywhereThatOnlySelectedPhotosAreSeen() {
        let sentence = String(localized: "MatPhoto sees only the selected photos.")
        let summary = BackupSummary(updated: counted, allowed: true, limited: true, targets: [shown(pending: 2)])
        let widget = BackupState(summary, at: counted)
        XCTAssertEqual(widget.line(summary, at: counted), sentence)
        XCTAssertEqual(widget.line(summary, at: counted, short: true), String(localized: "Only selected photos"), "the line of the lock screen is narrow")
        XCTAssertTrue(BackupService.notificationText(photos: 3, limited: true).hasSuffix(sentence))
        XCTAssertFalse(BackupService.notificationText(photos: 3, limited: false).contains(sentence))
    }

    // MARK: - older photos missing on a NAS

    @MainActor
    func testWhatIsNewIsNotEverything() {
        XCTAssertEqual(condition(status(partial: true)), .partial)
        XCTAssertEqual(condition(status(limited: true, partial: true)), .partial, "what is known to be missing says more")
        XCTAssertEqual(condition(status(pending: 2, partial: true)), .waiting(left: 2, reason: nil))
        XCTAssertEqual(condition(status(total: 0, partial: true)), .empty)

        let card = BackupEstimate.make(targets: [target()], live: nil, runs: [], partial: true)
        XCTAssertFalse(card.isDone)
        XCTAssertTrue(card.isAllThere)
        let last = BackupLiveActivity.state(estimate: card, working: false, blocked: nil)
        let done = BackupLiveActivity.state(estimate: .make(targets: [target()], live: nil, runs: []), working: false, blocked: nil)
        XCTAssertEqual(last.phase, .partial)
        XCTAssertEqual(BackupLiveActivity.action(estimate: card, working: false, blocked: nil, targets: 1, isRunning: true, last: nil),
                       .end(last, after: BackupLiveActivity.staysDone))
        XCTAssertNotEqual([last.title, last.symbol], [done.title, done.symbol])
        XCTAssertNotEqual(last.tint, done.tint)

        let summary = BackupSummary(updated: counted, allowed: true, targets: [shown(pending: 0), shown(pending: 0, partial: true)])
        let widget = BackupState(summary, at: counted)
        XCTAssertEqual(widget, .partial)
        XCTAssertNotEqual(widget.color, BackupState.done.color)
        XCTAssertNotEqual(widget.icon, BackupState.done.icon)
        XCTAssertEqual(widget.line(summary, at: counted), String(localized: "Older photos are missing on the NAS."))
        XCTAssertEqual(state([shown(pending: 0, partial: true)], hours: 37), .stale(counted))
        XCTAssertEqual(state([shown(pending: 2, partial: true)]), .waiting(2))
    }

    // MARK: - all of them

    /// The row, the card, the lock screen and the widget are made from the same numbers. Whatever is missing, not one of them says that everything is there.
    @MainActor
    func testNobodySaysThatEverythingIsBackedUpWhileSomethingIsMissing() {
        for bits in 0..<256 {
            func has(_ bit: Int) -> Bool { bits & (1 << bit) != 0 }
            let isCounted = !has(0)
            let pending = has(1) ? 2 : 0
            let sending = has(2) ? 1 : 0
            let skipped = has(3) ? ["IMG_1.HEIC: x"] : []
            let limited = has(4)
            let blocked = has(5) ? "Voll" : nil
            let total = has(6) ? 0 : 10
            let partial = has(7)

            let row = condition(status(counted: isCounted, pending: pending, total: total, limited: limited, partial: partial,
                                       handed: sending, skipped: skipped, blocked: blocked))
            let card = BackupEstimate.make(targets: [target(pending: pending, done: total, givenUp: skipped.count)], live: nil, runs: [], sending: sending,
                                           unchecked: !isCounted, stopped: blocked != nil, limited: limited, partial: partial)
            let lock = BackupLiveActivity.action(estimate: card, working: false, blocked: blocked, targets: 1, isRunning: true, last: nil)
            let widget = state([shown(pending: isCounted ? pending : nil, blocked: blocked, skipped: skipped.count, total: total, sending: sending,
                                      partial: partial)],
                               limited: limited)

            var says = [card.isDone, widget == .done, false, false]
            if case .done = row { says[2] = true }
            if case .end(let last, _) = lock { says[3] = last.phase == .done }
            XCTAssertEqual(says, Array(repeating: bits == 0, count: 4), "card, widget, row, lock screen: \(bits)")
        }
    }
}
