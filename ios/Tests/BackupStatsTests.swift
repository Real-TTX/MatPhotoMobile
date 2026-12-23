@testable import MatPhoto
import SwiftUI
import XCTest

/// The numbers of the backup per day (the bars of the history) and how long it still needs.
final class BackupStatsTests: XCTestCase {
    private var file: URL!

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("stats-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: file)
    }

    private func moment(_ day: Int, _ hour: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: 10))!
    }

    func testUploadsCountPerDayHourAndTargetAndSurviveARestart() {
        let stats = BackupStats(file: file)
        stats.add(uploaded: 1, bytes: 3_000_000, photos: 1, duplicates: 0, failed: 0, background: false, target: "a", at: moment(9, 20))
        stats.add(uploaded: 1, bytes: 2_000_000, photos: 1, duplicates: 0, failed: 0, background: true, target: "a", at: moment(10, 3))
        stats.add(uploaded: 1, bytes: 4_000_000, photos: 1, duplicates: 0, failed: 0, background: true, target: "b", at: moment(10, 3))
        stats.add(uploaded: 0, bytes: 0, duplicates: 2, failed: 1, background: true, target: "a", at: moment(10, 4))
        stats.add(uploaded: 0, bytes: 0, duplicates: 0, failed: 0, background: true, target: "a", at: moment(10, 5))
        // (as at the end of a run)
        stats.flush()

        let again = BackupStats(file: file)
        let days = again.last(3, now: moment(10, 12))
        XCTAssertEqual(days.map(\.day), ["2026-12-08", "2026-12-09", "2026-12-10"])
        XCTAssertTrue(days[0].isEmpty)
        XCTAssertEqual(days[1].files, 1)
        XCTAssertEqual(days[1].photos, 1)
        XCTAssertEqual(days[1].backgroundFiles, 0)
        XCTAssertEqual(days[1].hours[20], 1)
        let today = days[2]
        XCTAssertEqual(today.files, 2)
        XCTAssertEqual(today.bytes, 6_000_000)
        XCTAssertEqual(today.backgroundFiles, 2)
        XCTAssertEqual(today.backgroundPhotos, 2)
        XCTAssertEqual(today.foregroundPhotos, 0)
        XCTAssertEqual(today.backgroundHours[3], 2)
        XCTAssertEqual(today.duplicates, 2)
        XCTAssertEqual(today.failed, 1)
        XCTAssertEqual(today.targets, ["a": 1, "b": 1])
        XCTAssertEqual(again.all.count, 2)
    }

    func testAnOlderFileWithoutTheNewFieldsIsRead() throws {
        try Data(#"[{"day":"2026-12-01","files":4}]"#.utf8).write(to: file)
        let day = try XCTUnwrap(BackupStats(file: file).all.first)
        XCTAssertEqual(day.files, 4)
        XCTAssertEqual(day.photos, 4, "it counted only files")
        XCTAssertEqual(day.hours.count, 24)
        XCTAssertEqual(day.backgroundFiles, 0)
    }

    /// 100 Live Photos were "200 photos" in the message, the tiles and the bars, and 100 on the card above them.
    func testALivePhotoIsOnePhotoOfTwoFiles() {
        let stats = BackupStats(file: nil)
        stats.add(uploaded: 1, bytes: 3_000_000, duplicates: 0, failed: 0, background: true, target: "a", at: moment(10, 3))
        XCTAssertEqual(stats.all.first?.photos, 0, "its video is still missing")
        stats.add(uploaded: 1, bytes: 2_000_000, photos: 1, duplicates: 0, failed: 0, background: true, target: "a", at: moment(10, 4))
        let day = stats.last(1, now: moment(10, 12))[0]
        XCTAssertEqual([day.photos, day.files, day.backgroundPhotos, day.backgroundFiles], [1, 2, 1, 2])
        XCTAssertEqual(day.hours.reduce(0, +), 1)
        XCTAssertEqual(day.hours[4], 1)

        var run = BackupRun(id: "r", trigger: .session, started: moment(10, 3))
        run.results["a"] = BackupRun.Result(uploaded: 2, bytes: 5_000_000, photos: 1)
        run.results["b"] = BackupRun.Result(uploaded: 1, duplicates: 1, bytes: 2_000_000, photos: 1)
        XCTAssertEqual([run.photos, run.uploaded, run.duplicates], [2, 3, 1])
        XCTAssertEqual(run.bytes, 7_000_000)
    }

    /// Older versions named the days in the calendar of the iPhone: the 10th of December 2026 is in 2569 in the Buddhist one, in the year 8 in the Japanese one.
    func testDaysNamedInAnotherCalendarAreReadAndPutTogether() throws {
        let now = Date()
        let day = BackupStats.key(of: now)
        XCTAssertTrue(day.hasPrefix(String(format: "%04d-", Calendar(identifier: .gregorian).component(.year, from: now))))
        func name(_ identifier: Calendar.Identifier) -> String {
            let parts = Calendar(identifier: identifier).dateComponents([.year, .month, .day], from: now)
            return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        }

        let json = #"[{"day":"\#(name(.buddhist))","files":4,"targets":{"a":4}},{"day":"\#(name(.japanese))","files":2,"targets":{"a":1,"b":1}},"#
            + #"{"day":"\#(day)","files":1},{"day":"0001-01-01","files":9}]"#
        try Data(json.utf8).write(to: file)
        let stats = BackupStats(file: file)
        let today = try XCTUnwrap(stats.last(1, now: now).first)
        XCTAssertEqual(today.files, 7)
        XCTAssertEqual(today.targets, ["a": 5, "b": 1])
        XCTAssertEqual(stats.all.map(\.day).sorted(), ["0001-01-01", day].sorted(), "one that is a day of now in no calendar stays as it is")
    }

    func testDaysOlderThanAYearGo() {
        let stats = BackupStats(file: file)
        let start = moment(1, 12)
        for back in 0..<(BackupStats.keepDays + 5) {
            stats.add(uploaded: 1, bytes: 1, duplicates: 0, failed: 0, background: false, target: "a",
                      at: Calendar.current.date(byAdding: .day, value: back, to: start)!)
        }
        XCTAssertEqual(stats.all.count, BackupStats.keepDays)
        XCTAssertEqual(stats.all.first?.day, BackupStats.key(of: Calendar.current.date(byAdding: .day, value: 5, to: start)!))
    }

    func testTheSpeedIsThatOfTheLastMinutes() {
        let stats = BackupStats(file: nil)
        let now = moment(10, 12)
        XCTAssertNil(stats.speed(now: now))
        for second in [100, 60, 30] {
            stats.add(uploaded: 1, bytes: 10_000_000, duplicates: 0, failed: 0, background: false, target: "a", at: now.addingTimeInterval(-Double(second)))
        }
        // 30 MB since the first of them, 100 s ago
        XCTAssertEqual(stats.speed(now: now) ?? 0, 300_000, accuracy: 1)
        // ten minutes later nothing of it counts
        XCTAssertNil(stats.speed(now: now.addingTimeInterval(600)))
    }

    func testTheEstimateWeighsAPhotoByWhatWasUploaded() throws {
        // 100 photos done in 110 files of 3 MB, 50 left, 1 MB/s now
        let estimate = BackupEstimate.make(targets: [.init(pending: 50, done: 100, everDone: 100, files: 110, duplicates: 0, bytes: 330_000_000),
                                                     .init(pending: 10, done: 140, everDone: 140, files: 150, duplicates: 4, bytes: 450_000_000)],
                                           live: 1_000_000, runs: [])
        XCTAssertEqual(estimate.pending, 50)
        XCTAssertEqual(estimate.fraction, 100.0 / 150.0, accuracy: 0.0001)
        // 50 × 1.1 files × 3 MB
        XCTAssertEqual(Double(estimate.bytesLeft), 165_000_000, accuracy: 1_000)
        XCTAssertEqual(try XCTUnwrap(estimate.seconds), 165, accuracy: 1)
        XCTAssertTrue(estimate.live)

        let done = BackupEstimate.make(targets: [.init(pending: 0, done: 10, everDone: 10, files: 10, duplicates: 0, bytes: 10)], live: nil, runs: [])
        XCTAssertEqual(done.fraction, 1)
        XCTAssertNil(done.seconds)
    }

    /// Who deletes the photos from the iPhone once they are backed up – what the backup is for – was told 15 GB for 50 new photos.
    func testPhotosDeletedFromTheIPhoneDoNotMakeTheNextOnesHeavier() {
        // 5,000 photos in 10,000 files of 3 MB went there, 100 of them are still on the iPhone
        let tidied = BackupEstimate.make(targets: [.init(pending: 50, done: 100, everDone: 5_000, files: 10_000, duplicates: 0, bytes: 30_000_000_000)],
                                         live: nil, runs: [])
        XCTAssertEqual(tidied.bytesLeft, 300_000_000)
        XCTAssertEqual(tidied.fraction, 100.0 / 150.0, accuracy: 0.0001, "the share is of the photos on the iPhone")
        let chosen = BackupEstimate.make(targets: [.init(pending: 20, done: 100, everDone: 14_000, files: 15_000, duplicates: 0, bytes: 52_500_000_000)],
                                         live: nil, runs: [])
        XCTAssertEqual(Double(chosen.bytesLeft), 75_000_000, accuracy: 1_000)
    }

    /// The card went and came back with every look at the photos, and everything under it jumped.
    func testTheCardStaysWhileThePhotosAreCountedAnew() throws {
        let last = BackupCount(done: 10)
        let basis = try XCTUnwrap(BackupEstimate.basis(known: nil, last: last))
        XCTAssertEqual(basis.count, last)
        let card = BackupEstimate.make(targets: [.init(pending: basis.count.left, done: basis.count.done, everDone: 10, files: 10, duplicates: 0, bytes: 10)],
                                       live: nil, runs: [], unchecked: basis.unchecked)
        XCTAssertEqual(card.fraction, 1)
        XCTAssertFalse(card.isDone, "whether something new is there nobody knows yet")

        let known = try XCTUnwrap(BackupEstimate.basis(known: BackupCount(done: 9, open: 1), last: last))
        XCTAssertEqual(known.count.left, 1)
        XCTAssertFalse(known.unchecked)
        XCTAssertNil(BackupEstimate.basis(known: nil, last: nil), "never counted: there is nothing to say")
    }

    func testWithoutUploadsNowTheTypicalSpeedOfEarlierRunsCounts() throws {
        let now = Date()
        func run(_ minutesAgo: Double, seconds: Double, bytes: Int64) -> BackupRun {
            var run = BackupRun(id: UUID().uuidString, trigger: .session, started: now.addingTimeInterval(-minutesAgo * 60 - seconds))
            run.ended = now.addingTimeInterval(-minutesAgo * 60)
            run.results["a"] = BackupRun.Result(uploaded: 10, bytes: bytes)
            return run
        }

        let runs = [run(10, seconds: 100, bytes: 100_000_000), run(20, seconds: 100, bytes: 300_000_000), run(30, seconds: 100, bytes: 200_000_000),
                    run(40, seconds: 100, bytes: 1_000_000), run(60 * 24 * 20, seconds: 100, bytes: 900_000_000)]
        // the median of 1, 2 and 3 MB/s; the small run and the one three weeks ago do not count
        XCTAssertEqual(try XCTUnwrap(BackupEstimate.typicalSpeed(runs, now: now)), 2_000_000, accuracy: 1)
        let estimate = BackupEstimate.make(targets: [.init(pending: 10, done: 10, everDone: 10, files: 10, duplicates: 0, bytes: 20_000_000)], live: nil,
                                           runs: runs)
        XCTAssertFalse(estimate.live)
        XCTAssertEqual(try XCTUnwrap(estimate.seconds), 10, accuracy: 0.5)
    }

    // MARK: - the Live Activity

    @MainActor
    func testTheLiveActivityShowsThePhaseTheNumbersAndWhenItIsDone() {
        let now = Date()
        let estimate = BackupEstimate(pending: 50, done: 150, bytesLeft: 165_000_000, speed: 1_000_000, live: true)
        let uploading = BackupLiveActivity.state(estimate: estimate, working: true, blocked: nil, now: now)
        XCTAssertEqual(uploading.phase, .uploading)
        XCTAssertEqual([uploading.done, uploading.total, uploading.pending], [150, 200, 50])
        XCTAssertEqual(uploading.fraction, 0.75, accuracy: 0.0001)
        XCTAssertEqual(uploading.endsAt?.timeIntervalSince(now) ?? 0, 165, accuracy: 0.5)
        XCTAssertEqual(uploading.speed, 1_000_000)

        // nothing going now: paused, no time left, no speed
        let waiting = BackupLiveActivity.state(estimate: estimate, working: false, blocked: nil, now: now)
        XCTAssertEqual(waiting.phase, .waiting)
        XCTAssertNil(waiting.endsAt)
        XCTAssertNil(waiting.speed)

        // the usual speed of earlier runs gives no "done around" (only the speed of now does)
        var usual = estimate
        usual.live = false
        XCTAssertNil(BackupLiveActivity.state(estimate: usual, working: true, blocked: nil, now: now).endsAt)

        // everything done; a target stopped with its reason
        let done = BackupLiveActivity.state(estimate: BackupEstimate(pending: 0, done: 200, bytesLeft: 0, speed: nil, live: false), working: false, blocked: nil, now: now)
        XCTAssertEqual(done.phase, .done)
        XCTAssertEqual(done.fraction, 1)
        let stopped = BackupLiveActivity.state(estimate: estimate, working: true, blocked: "Abgemeldet", now: now)
        XCTAssertEqual(stopped.phase, .stopped)
        XCTAssertEqual(stopped.detail, "Abgemeldet")
    }

    /// The only target was signed out or switched off, and the island said "Backing up photos" for hours.
    @MainActor
    func testTheLiveActivityEndsWithTheLastTarget() {
        let now = Date()
        let estimate = BackupEstimate(pending: 50, done: 150, givenUp: 3, bytesLeft: 165_000_000, speed: 1_000_000, live: true)
        let last = BackupLiveActivity.state(estimate: estimate, working: true, blocked: nil, now: now)
        func action(_ estimate: BackupEstimate?, blocked: String? = nil, targets: Int = 1, last: BackupLiveActivity.State? = last) -> BackupLiveActivity.Action {
            BackupLiveActivity.action(estimate: estimate, working: true, blocked: blocked, targets: targets, isRunning: last != nil, last: last, now: now)
        }

        XCTAssertEqual(action(estimate), .update(last))
        XCTAssertEqual(action(estimate, targets: 0), .endAll, "switched off, or removed")
        XCTAssertEqual(action(nil, targets: 0), .endAll)

        // stopped: there are no numbers of now, those shown last stay, with the reason
        guard case .end(let stopped, _) = action(nil, blocked: "Abgemeldet") else { return XCTFail("it ends with the reason") }
        XCTAssertEqual(stopped.phase, .stopped)
        XCTAssertEqual(stopped.detail, "Abgemeldet")
        XCTAssertEqual([stopped.done, stopped.total, stopped.givenUp], [150, 203, 3])
        XCTAssertNil(stopped.endsAt)
        XCTAssertNil(stopped.speed)

        XCTAssertEqual(action(nil), .keep, "just started, nothing was counted yet")
        XCTAssertEqual(action(nil, blocked: "Abgemeldet", last: nil), .keep, "there is none to end")
        let unchecked = BackupEstimate(pending: 0, done: 150, bytesLeft: 0, live: false, unchecked: true)
        XCTAssertEqual(action(unchecked), .keep, "nothing left there, but another target was not looked at yet")
    }

    /// `resting`: of the photos left, those that would not go a moment ago. `moving`: files on their way now.
    @MainActor
    private func action(pending: Int, resting: Int = 0, moving: Int = 0, later: Int = 0, arrived: Int = 0, isRunning: Bool) -> BackupLiveActivity.Action {
        let estimate = BackupEstimate.make(targets: [.init(pending: pending, done: 10, resting: resting, everDone: 10, files: 10, duplicates: 0, bytes: 10)],
                                           live: nil, runs: [], sending: moving + later, moving: moving)
        // (a photo that has its turn is being read)
        return BackupLiveActivity.action(estimate: estimate, working: pending > resting || moving > 0, blocked: nil, targets: 1, arrived: arrived,
                                         isRunning: isRunning, last: nil)
    }

    /// Everything was backed up but one photo nobody can read. With each start of the app the lock screen said "Backing up photos", and that for hours.
    @MainActor
    func testTheLiveActivityStartsOnlyWithAFileOnItsWay() {
        XCTAssertEqual(action(pending: 1, isRunning: false), .keep, "it is only read, for the tenth time")
        XCTAssertEqual(action(pending: 0, moving: 1, isRunning: false), .keep, "no photo is left")
        for started in [action(pending: 5, moving: 3, isRunning: false), action(pending: 5, arrived: 2, isRunning: false)] {
            guard case .start(let state) = started else { return XCTFail("\(started)") }
            XCTAssertEqual(state.phase, .uploading)
            XCTAssertEqual(state.pending, 5)
        }
    }

    @MainActor
    func testTheLiveActivityEndsWhenOnlyPhotosAreLeftThatWouldNotGo() {
        guard case .end(let last, let stays) = action(pending: 1, resting: 1, isRunning: true) else { return XCTFail("it stays for hours") }
        XCTAssertEqual(last.phase, .incomplete, "nothing goes on in the background for it")
        XCTAssertEqual(last.givenUp, 1)
        XCTAssertEqual(stays, BackupLiveActivity.staysDone)

        // the last copy of a deleted photo goes in some hours: that needs no activity until then
        guard case .end(let later, _) = action(pending: 0, later: 1, isRunning: true) else { return XCTFail("it stays for hours") }
        XCTAssertEqual(later.phase, .waiting)

        guard case .update(let going) = action(pending: 2, resting: 1, isRunning: true) else { return XCTFail("another photo has its turn") }
        XCTAssertEqual(going.phase, .uploading)
        guard case .update = action(pending: 1, resting: 1, moving: 1, isRunning: true) else { return XCTFail("a file is still on its way") }
    }

    /// "Paused – goes on in the background" and the reason a target stopped for ended in "…": they take the lines they need.
    @MainActor
    func testTheLockScreenShowsItsWholeSentences() {
        func height(_ estimate: BackupEstimate, blocked: String? = nil) -> CGFloat {
            let state = BackupLiveActivity.state(estimate: estimate, working: false, blocked: blocked)
            let page = UIHostingController(rootView: BackupActivityLockView(name: "MatPhoto", state: state))
            // (as wide as it is on the smallest iPhone)
            return page.sizeThatFits(in: CGSize(width: 343, height: 1000)).height
        }

        let done = BackupEstimate(pending: 0, done: 24, bytesLeft: 0, live: false)
        let short = height(done)
        XCTAssertGreaterThan(height(BackupEstimate(pending: 0, done: 24, bytesLeft: 0, live: false, limited: true)), short + 10)
        XCTAssertGreaterThan(height(BackupEstimate(pending: 50, done: 150, bytesLeft: 165_000_000, live: false)), short + 10)
        let reason = String(localized: "MatPhoto may not see an album under “Never back up”. Allow access to all photos.")
        XCTAssertGreaterThan(height(done, blocked: reason), height(done, blocked: "x") + 10)
        XCTAssertLessThan(height(done, blocked: reason), 160, "iOS shows no more of it")
    }

    @MainActor
    func testALiveActivityNobodyUpdatesDoesNotClaimToUpload() {
        let estimate = BackupEstimate(pending: 50, done: 150, bytesLeft: 165_000_000, speed: 1_000_000, live: true)
        let uploading = BackupLiveActivity.state(estimate: estimate, working: true, blocked: nil)
        XCTAssertEqual(uploading.shown(isStale: false), uploading)
        let stale = uploading.shown(isStale: true)
        XCTAssertEqual(stale.phase, .waiting)
        XCTAssertNil(stale.endsAt)
        XCTAssertNil(stale.speedText)
        XCTAssertEqual([stale.done, stale.total], [150, 200])
        let done = BackupLiveActivity.state(estimate: BackupEstimate(pending: 0, done: 200, bytesLeft: 0, live: false), working: false, blocked: nil)
        XCTAssertEqual(done.shown(isStale: true), done)
    }

    func testWhatSlowsTheBackupDownNamesWhatThePersonCanChangeFirst() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let none = BackupBrakes.make(lowPower: false, refreshAllowed: true, offline: false, cellular: false, wifiOnly: false, charging: true, pending: 0,
                                     handed: 0, woken: true, waitingSince: now.addingTimeInterval(-8 * 86_400), now: now)
        XCTAssertEqual(none, [], "nothing left, nothing slows it")

        let all = BackupBrakes.make(lowPower: true, refreshAllowed: false, offline: false, cellular: true, wifiOnly: true, charging: false, pending: 40,
                                    handed: 12, woken: true, waitingSince: now.addingTimeInterval(-8.5 * 86_400), now: now)
        XCTAssertEqual(all.map(\.kind), [.lowPower, .refreshOff, .cellular, .longAgo, .handed, .notCharging])
        XCTAssertEqual(all.filter(\.warning).map(\.kind), [.lowPower, .refreshOff, .cellular, .longAgo])
        XCTAssertTrue(all[3].text.contains(String(localized: "Nothing backed up in the background for \(8) days.")), all[3].text)

        // mobile data matters only for a target that waits for Wi-Fi; no network always; less than a day is nothing to speak of
        let recent = BackupBrakes.make(lowPower: false, refreshAllowed: true, offline: false, cellular: true, wifiOnly: false, charging: true, pending: 5,
                                       handed: 0, woken: true, waitingSince: now.addingTimeInterval(-3600), now: now)
        XCTAssertEqual(recent, [])
        let offline = BackupBrakes.make(lowPower: false, refreshAllowed: true, offline: true, cellular: true, wifiOnly: true, charging: true, pending: 5,
                                        handed: 0, woken: false, waitingSince: nil, now: now)
        XCTAssertEqual(offline.map(\.kind), [.offline, .neverWoken])
    }

    func testTheScheduleAsksIOSForTheNextStartAndTheShortTaskFollowsIt() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }

        var plan = BackupSchedule()
        XCTAssertEqual(plan.nextStart(after: at(10, 14), pending: true, calendar: calendar), at(10, 14, 15))
        XCTAssertEqual(plan.nextStart(after: at(10, 14), pending: false, calendar: calendar), at(10, 14, 30))

        // at night from 01:00, six hours long
        plan.mode = .nightly
        plan.start = 60
        XCTAssertEqual(plan.nextStart(after: at(10, 14), pending: true, calendar: calendar), at(11, 1), "the day: the next night")
        XCTAssertEqual(plan.nextStart(after: at(10, 0, 30), pending: true, calendar: calendar), at(10, 1), "before the night of today")
        XCTAssertEqual(plan.nextStart(after: at(10, 3), pending: true, calendar: calendar), at(10, 3, 15), "in the night with photos left: soon")
        XCTAssertEqual(plan.nextStart(after: at(10, 3), pending: false, calendar: calendar), at(11, 1), "in the night, all done: the next night")
        plan.start = 23 * 60
        XCTAssertEqual(plan.nextStart(after: at(11, 2), pending: true, calendar: calendar), at(11, 2, 15), "a night begun yesterday")
        XCTAssertEqual(plan.nextStart(after: at(11, 6), pending: true, calendar: calendar), at(11, 23), "after the night: tonight")

        // the short task: only at the charger, only in the night
        XCTAssertFalse(plan.allowsShortRun(at: at(11, 2), charging: false, calendar: calendar))
        XCTAssertTrue(plan.allowsShortRun(at: at(11, 2), charging: true, calendar: calendar))
        XCTAssertFalse(plan.allowsShortRun(at: at(11, 12), charging: true, calendar: calendar))
        plan.onlyCharging = false
        XCTAssertTrue(plan.allowsShortRun(at: at(11, 23, 30), charging: false, calendar: calendar))

        plan.mode = .off
        XCTAssertNil(plan.nextStart(after: at(10, 14), pending: true, calendar: calendar))
        XCTAssertFalse(plan.allowsShortRun(at: at(11, 2), charging: true, calendar: calendar))

        // an older setting without fields
        let old = try? JSONDecoder().decode(BackupSchedule.self, from: Data(#"{"mode":"nightly"}"#.utf8))
        XCTAssertEqual(old?.mode, .nightly)
        XCTAssertEqual(old?.start, 60)
        XCTAssertEqual(old?.onlyCharging, true)
    }
}
