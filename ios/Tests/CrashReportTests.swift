@testable import MatPhoto
import XCTest

/// The crash reports: the tracker of the app's ends (`ExitTracker`), and the reports kept (`CrashReports`).
final class ExitTrackerTests: XCTestCase {
    private var folder: URL!
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ExitTrackerTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A run of the app: the tracker of a start, with a clock and a memory of its own.
    private func nextRun(footprint: UInt64 = 900_000_000) -> ExitTracker {
        let tracker = ExitTracker(folder: folder, now: { [unowned self] in clock }, measure: { (footprint, 300_000_000) })
        return tracker
    }

    func testARunThatEndedInTheForegroundWithoutACleanMarkIsAReportWithItsLastState() throws {
        let first = nextRun()
        XCTAssertNil(first.launch(phase: .inactive, version: "0.1.0 (57)"), "the first start has nothing before it")
        first.phase(.active)
        first.shows("albums")
        clock += 30
        first.memoryWarning()
        clock += 5
        first.flush()

        // iOS ends the app (jetsam): no mark – the next start makes the report
        clock += 600
        let report = try XCTUnwrap(nextRun().launch(phase: .inactive, version: "0.1.0 (57)"))
        XCTAssertEqual(report.kind, .ended)
        let state = try XCTUnwrap(report.state)
        XCTAssertEqual(state.phase, .active)
        XCTAssertTrue(state.inForeground)
        XCTAssertEqual(state.area, "albums")
        XCTAssertEqual(state.footprint, 900_000_000)
        XCTAssertEqual(state.available, 300_000_000)
        XCTAssertEqual(state.memoryWarnings, 1)
        XCTAssertEqual(state.memoryWarning, Date(timeIntervalSince1970: 1_800_000_030))
        XCTAssertEqual(state.version, "0.1.0 (57)")
        XCTAssertEqual(report.date, Date(timeIntervalSince1970: 1_800_000_035), "the last moment the run was seen")

        // that start wrote its own state: a third start without anything between reports the second run, not the first again
        let again = try XCTUnwrap(nextRun().launch(phase: .inactive, version: nil))
        XCTAssertNotEqual(again.id, report.id)
    }

    func testGoingToTheBackgroundIsACleanEnd() {
        let first = nextRun()
        first.launch(phase: .inactive, version: nil)
        first.phase(.active)
        first.phase(.background)
        XCTAssertTrue(first.current.clean)
        XCTAssertNil(nextRun().launch(phase: .inactive, version: nil), "iOS ended the app suspended in the background: no report")
    }

    func testWillTerminateIsACleanEnd() {
        let first = nextRun()
        first.launch(phase: .inactive, version: nil)
        first.phase(.active)
        first.terminate()
        XCTAssertNil(nextRun().launch(phase: .inactive, version: nil))
    }

    func testAnEndInTheBackgroundWhileTheBackupHadTimeIsAReportOfTheBackground() throws {
        let first = nextRun()
        first.launch(phase: .background, version: nil)
        first.backup(ExitTracker.BackupNote(trigger: "processing", working: 3, handed: 120, pending: 4000, hasTime: true))
        first.flush()
        XCTAssertFalse(first.current.clean)

        let report = try XCTUnwrap(nextRun().launch(phase: .inactive, version: nil))
        let state = try XCTUnwrap(report.state)
        XCTAssertFalse(state.inForeground)
        XCTAssertEqual(state.backup?.working, 3)
        XCTAssertEqual(state.backup?.handed, 120)
        XCTAssertEqual(state.backup?.trigger, "processing")
    }

    func testTheBackgroundIsCleanAgainOnceItsTimeIsOver() {
        let first = nextRun()
        first.launch(phase: .inactive, version: nil)
        first.phase(.background)
        first.backup(ExitTracker.BackupNote(trigger: "app", working: 2, handed: 10, pending: 50, hasTime: true))
        _ = first.current
        XCTAssertFalse(first.current.clean, "the half minute after leaving: it works")
        first.backup(ExitTracker.BackupNote(trigger: nil, working: 0, handed: 12, pending: 48, hasTime: false))
        XCTAssertTrue(first.current.clean)
        XCTAssertNil(nextRun().launch(phase: .inactive, version: nil), "what lies with iOS goes on without the app; suspended it may be ended")
    }

    /// iOS was answered by the clock while the queue of the backup was busy: suspended then and reclaimed days later the app did not end at work.
    func testATimeAnsweredByTheClockIsACleanEnd() {
        let first = nextRun()
        first.launch(phase: .inactive, version: nil)
        first.phase(.background)
        first.backup(ExitTracker.BackupNote(trigger: "session", working: 3, handed: 10, pending: 50, hasTime: true))
        first.timeEnded()
        XCTAssertNil(nextRun().launch(phase: .inactive, version: nil))
    }

    func testAStartInTheBackgroundWithoutWorkIsClean() {
        XCTAssertNil(nextRun().launch(phase: .background, version: nil))
        XCTAssertNil(nextRun().launch(phase: .inactive, version: nil))
    }

    func testThePeakOfTheMemoryIsKept() {
        var footprint: UInt64 = 100
        let tracker = ExitTracker(folder: folder, now: { Date() }, measure: { (footprint, nil) })
        tracker.launch(phase: .inactive, version: nil)
        footprint = 800
        tracker.flush()
        footprint = 200
        tracker.flush()
        XCTAssertEqual(tracker.current.footprint, 200)
        XCTAssertEqual(tracker.current.peakFootprint, 800)
    }
}

final class CrashReportsTests: XCTestCase {
    private var folder: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("CrashReportsTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func report(_ id: String, minutesAgo: Double, receivedDaysAgo: Double = 0) -> CrashReport {
        CrashReport(id: id, kind: .crash, date: now.addingTimeInterval(-minutesAgo * 60), received: now.addingTimeInterval(-receivedDaysAgo * 86_400),
                    json: #"{"diagnosticMetaData":{"signal":5,"terminationReason":"Trace/BPT trap"}}"#)
    }

    func testTheReportsAreKeptThirtyDaysAndFiftyAtMostTheNewestFirst() {
        let reports = CrashReports(folder: folder)
        XCTAssertEqual(reports.add((0..<60).map { report("r\($0)", minutesAgo: Double($0)) }, now: now), 60)
        XCTAssertEqual(reports.add([report("old", minutesAgo: 1, receivedDaysAgo: 31)], now: now), 1)
        let kept = reports.all(now: now)
        XCTAssertEqual(kept.count, CrashReports.limit)
        XCTAssertEqual(kept.first?.id, "r0", "the newest first")
        XCTAssertEqual(kept.last?.id, "r49")
        XCTAssertFalse(kept.contains { $0.id == "old" }, "received 31 days ago: gone")

        // 31 days later every one of them is gone
        XCTAssertTrue(reports.all(now: now.addingTimeInterval(31 * 86_400)).isEmpty)
    }

    func testAReportIsTakenOnce() {
        let reports = CrashReports(folder: folder)
        XCTAssertEqual(reports.add([report("a", minutesAgo: 1)], now: now), 1)
        XCTAssertEqual(reports.add([report("a", minutesAgo: 1)], now: now), 0, "MetricKit hands its past payloads again at every start")
        XCTAssertEqual(CrashReports.id(.crash, Data("x".utf8)), CrashReports.id(.crash, Data("x".utf8)))
        XCTAssertNotEqual(CrashReports.id(.crash, Data("x".utf8)), CrashReports.id(.hang, Data("x".utf8)))
    }

    func testSharingWritesAllReportsIntoOneJSONFile() throws {
        let reports = CrashReports(folder: folder)
        let state = ExitTracker.State(at: now, launched: now.addingTimeInterval(-60), phase: .active, area: "photos", footprint: 1_500_000_000)
        reports.add([report("crash", minutesAgo: 5),
                     CrashReport(id: "ended-1", kind: .ended, date: now, received: now, state: state)], now: now)
        let url = try XCTUnwrap(reports.export(now: now))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(object["app"] as? String, "MatPhoto")
        let items = try XCTUnwrap(object["reports"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["kind"] as? String }, ["ended", "crash"])
        XCTAssertNotNil(items[1]["metricKit"], "what iOS reported goes along as it was")
        XCTAssertEqual((items[0]["lastState"] as? [String: Any])?["area"] as? String, "photos")
    }

    func testTheEndsByTheSystemAreNamedByTheirMostFrequentReason() {
        var counts = ExitCounts()
        counts.foreground = ["Normal": 12, "MemoryResourceLimit": 3, "AppWatchdog": 1]
        counts.background = ["MemoryPressure": 30, "BackgroundTaskAssertionTimeout": 2]
        XCTAssertEqual(counts.main, .memory)
        XCTAssertEqual(counts.rows.filter(\.noteworthy).map(\.reason), ["MemoryResourceLimit", "AppWatchdog", "BackgroundTaskAssertionTimeout"])

        // iOS reclaiming the suspended app is how iOS works: nothing worth a report
        var quiet = ExitCounts()
        quiet.foreground = ["Normal": 4]
        quiet.background = ["MemoryPressure": 25, "Normal": 3]
        XCTAssertNil(quiet.main)
    }
}
