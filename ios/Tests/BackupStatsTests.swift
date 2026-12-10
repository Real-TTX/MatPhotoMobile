@testable import MatPhoto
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
        stats.add(uploaded: 1, bytes: 3_000_000, duplicates: 0, failed: 0, background: false, target: "a", at: moment(9, 20))
        stats.add(uploaded: 1, bytes: 2_000_000, duplicates: 0, failed: 0, background: true, target: "a", at: moment(10, 3))
        stats.add(uploaded: 1, bytes: 4_000_000, duplicates: 0, failed: 0, background: true, target: "b", at: moment(10, 3))
        stats.add(uploaded: 0, bytes: 0, duplicates: 2, failed: 1, background: true, target: "a", at: moment(10, 4))
        stats.add(uploaded: 0, bytes: 0, duplicates: 0, failed: 0, background: true, target: "a", at: moment(10, 5))

        let again = BackupStats(file: file)
        let days = again.last(3, now: moment(10, 12))
        XCTAssertEqual(days.map(\.day), ["2026-12-08", "2026-12-09", "2026-12-10"])
        XCTAssertTrue(days[0].isEmpty)
        XCTAssertEqual(days[1].files, 1)
        XCTAssertEqual(days[1].backgroundFiles, 0)
        XCTAssertEqual(days[1].hours[20], 1)
        let today = days[2]
        XCTAssertEqual(today.files, 2)
        XCTAssertEqual(today.bytes, 6_000_000)
        XCTAssertEqual(today.backgroundFiles, 2)
        XCTAssertEqual(today.foregroundFiles, 0)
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
        XCTAssertEqual(day.hours.count, 24)
        XCTAssertEqual(day.backgroundFiles, 0)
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
        let estimate = BackupEstimate.make(targets: [(pending: 50, done: 100, files: 110, duplicates: 0, bytes: 330_000_000),
                                                     (pending: 10, done: 140, files: 150, duplicates: 4, bytes: 450_000_000)],
                                           live: 1_000_000, runs: [])
        XCTAssertEqual(estimate.pending, 50)
        XCTAssertEqual(estimate.fraction, 100.0 / 150.0, accuracy: 0.0001)
        // 50 × 1.1 files × 3 MB
        XCTAssertEqual(Double(estimate.bytesLeft), 165_000_000, accuracy: 1_000)
        XCTAssertEqual(try XCTUnwrap(estimate.seconds), 165, accuracy: 1)
        XCTAssertTrue(estimate.live)

        let done = BackupEstimate.make(targets: [(pending: 0, done: 10, files: 10, duplicates: 0, bytes: 10)], live: nil, runs: [])
        XCTAssertEqual(done.fraction, 1)
        XCTAssertNil(done.seconds)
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
        let estimate = BackupEstimate.make(targets: [(pending: 10, done: 10, files: 10, duplicates: 0, bytes: 20_000_000)], live: nil, runs: runs)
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

    func testWhatSlowsTheBackupDownNamesWhatThePersonCanChangeFirst() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let none = BackupBrakes.make(lowPower: false, refreshAllowed: true, offline: false, cellular: false, wifiOnly: false, charging: true, pending: 0,
                                     handed: 0, lastBackground: nil, now: now)
        XCTAssertEqual(none, [], "nothing left, nothing slows it")

        let all = BackupBrakes.make(lowPower: true, refreshAllowed: false, offline: false, cellular: true, wifiOnly: true, charging: false, pending: 40,
                                    handed: 12, lastBackground: now.addingTimeInterval(-2 * 24 * 60 * 60), now: now)
        XCTAssertEqual(all.map(\.kind), [.lowPower, .refreshOff, .cellular, .longAgo, .handed, .notCharging])
        XCTAssertEqual(all.filter(\.warning).map(\.kind), [.lowPower, .refreshOff, .cellular, .longAgo])

        // mobile data matters only for a target that waits for Wi-Fi; no network always; a recent run in the background is said, not warned
        let recent = BackupBrakes.make(lowPower: false, refreshAllowed: true, offline: false, cellular: true, wifiOnly: false, charging: true, pending: 5,
                                       handed: 0, lastBackground: now.addingTimeInterval(-3600), now: now)
        XCTAssertEqual(recent.map(\.kind), [.lastWake])
        XCTAssertFalse(recent[0].warning)
        let offline = BackupBrakes.make(lowPower: false, refreshAllowed: true, offline: true, cellular: true, wifiOnly: true, charging: true, pending: 5,
                                        handed: 0, lastBackground: nil, now: now)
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
