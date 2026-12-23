@testable import MatPhoto
import XCTest

/// What the backup does after every single file: the photos still to do come from a list in the memory, the history and the numbers are written now and then,
/// and what an earlier start of the app left in the outbox goes.
final class BackupQueueTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - the photos still to do

    func testPhotosIsAskedOnlyWhenSomethingChanged() {
        var asked = 0
        var library = ["d", "c", "b", "a"]
        var done: Set<String> = ["b"]
        var queue = BackupQueue()
        func read() {
            queue.read { add in
                asked += 1
                library.forEach { add($0, done.contains($0)) }
            }
        }

        read()
        XCTAssertEqual(queue.photos, ["d", "c", "a"])
        XCTAssertEqual(queue.done, 1)
        read()
        XCTAssertEqual(asked, 1, "after a finished file the list in the memory does")

        done.insert("d")
        queue.remove(["d"])
        XCTAssertEqual(queue.photos, ["c", "a"])
        XCTAssertEqual(queue.done, 2)
        queue.remove([])
        XCTAssertTrue(queue.isCurrent)

        library.insert("e", at: 0)
        queue.invalidate()
        XCTAssertFalse(queue.isCurrent)
        XCTAssertEqual(queue.photos, ["c", "a"], "what is known stays until it was read")
        read()
        XCTAssertEqual(asked, 2)
        XCTAssertEqual(queue.photos, ["e", "c", "a"])
        XCTAssertEqual(queue.done, 2)
    }

    func testAPhotoWhoseFilesAreAllOnTheirWayIsPassedOver() {
        var queue = BackupQueue()
        queue.read { add in ["a", "b"].forEach { add($0, false) } }
        queue.setFiles(["a|1", "a|9"], of: "a")
        func isOnItsWay(_ photo: String, done: Set<String> = [], busy: Set<String>) -> Bool {
            queue.isOnItsWay(photo, isDone: done.contains, busy: busy)
        }

        XCTAssertTrue(isOnItsWay("a", busy: ["a|1", "a|9"]))
        XCTAssertTrue(isOnItsWay("a", done: ["a|1"], busy: ["a|9"]), "the photo is there, its video goes")
        XCTAssertFalse(isOnItsWay("a", busy: ["a|1"]), "its video still has to be read")
        XCTAssertFalse(isOnItsWay("a", done: ["a|1", "a|9"], busy: ["b|1"]), "nothing is missing: the look marks it as done")
        XCTAssertFalse(isOnItsWay("b", busy: ["b|1"]), "nobody read its files yet")

        // read anew, the files of a photo still to do are known, those of the others are not kept
        queue.invalidate()
        queue.read { add in ["a", "b"].forEach { add($0, $0 == "b") } }
        XCTAssertTrue(isOnItsWay("a", busy: ["a|1", "a|9"]))
        queue.remove(["a"])
        XCTAssertFalse(isOnItsWay("a", busy: ["a|1", "a|9"]))
    }

    func testAPhotoThatWouldNotGoComesAfterAllTheOthers() {
        let due = ["v1", "v2", "v3", "p4", "p5"]
        XCTAssertEqual(BackupOrder.next(due: due, stumbled: ["v1", "v2", "v3"], limit: 3), ["p4", "p5", "v1"])
        XCTAssertEqual(BackupOrder.next(due: due, stumbled: [], limit: 3), ["v1", "v2", "v3"], "the newest first")
        XCTAssertEqual(BackupOrder.next(due: due, stumbled: ["v2", "gone"], limit: 9), ["v1", "v3", "p4", "p5", "v2"], "none is left out")
        XCTAssertEqual(BackupOrder.next(due: due, stumbled: ["v1"], limit: 0), [])

        var seen: [String] = []
        BackupOrder.walk(due, stumbled: ["v1"]) { photo in
            seen.append(photo)
            return photo != "p4"
        }
        XCTAssertEqual(seen, ["v2", "v3", "p4"], "enough were found: the rest is not looked at")
    }

    // MARK: - files written now and then

    func testAFileThatChangesOftenIsWrittenNowAndThenAndAtTheEnd() throws {
        let url = folder.appendingPathComponent("a/b.json")
        let file = BundledFile(url)
        XCTAssertNil(file.read())
        var made = 0
        for number in 1...50 {
            file.changed {
                made += 1
                return Data("\(number)".utf8)
            }
        }

        XCTAssertEqual(try Data(contentsOf: url), Data("1".utf8), "at once after a quiet time")
        XCTAssertEqual(made, 1)
        file.flush()
        XCTAssertEqual(try Data(contentsOf: url), Data("50".utf8))
        file.flush()
        XCTAssertEqual(made, 2, "nothing new: nothing written")
    }

    func testAFileThatDoesNotOpenIsNotReplaced() throws {
        let url = folder.appendingPathComponent("history.json")
        try Data("old".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        let file = BundledFile(url)
        XCTAssertNil(file.read())
        file.changed { Data("new".utf8) }
        file.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        XCTAssertEqual(try Data(contentsOf: url), Data("old".utf8))

        XCTAssertEqual(file.read(), Data("old".utf8))
        file.changed { Data("new".utf8) }
        file.flush()
        XCTAssertEqual(try Data(contentsOf: url), Data("new".utf8), "it opens again")
    }

    func testTheHistoryIsWholeInTheFileAtTheEndOfARun() throws {
        let file = folder.appendingPathComponent("history.json")
        func kept() -> BackupRun? { BackupHistory(file: file, keepDays: { 7 }).all.first }

        let history = BackupHistory(file: file, keepDays: { 7 })
        var run = BackupRun(id: "r", trigger: .refresh, started: Date())
        history.keep(run)
        XCTAssertEqual(kept()?.id, "r", "at once: iOS may end the app without a word")
        for number in 1...20 {
            run.results["t"] = BackupRun.Result(uploaded: number, photos: number)
            history.keep(run)
        }

        XCTAssertEqual(history.all.first?.photos, 20)
        history.flush()
        XCTAssertEqual(kept()?.photos, 20, "iOS is about to suspend the app")
        run.results["t"]?.uploaded = 21
        run.ended = Date()
        history.keep(run)
        XCTAssertEqual(kept()?.uploaded, 21)
        XCTAssertEqual(history.all.count, 1)
    }

    // MARK: - runs

    /// iOS had ended the app: the run said "Running …" for ever, and stayed longer than the days kept.
    func testARunThatWasOpenWhenTheAppEndedIsClosed() throws {
        let file = folder.appendingPathComponent("history.json")
        func run(_ id: String, _ trigger: BackupTrigger, daysAgo: Double, note: String? = nil) -> BackupRun {
            var run = BackupRun(id: id, trigger: trigger, started: Date().addingTimeInterval(-daysAgo * 86_400))
            run.results["t"] = BackupRun.Result(uploaded: 3, photos: 2)
            run.note = note
            return run
        }

        let runs = [run("night", .processing, daysAgo: 1), run("app", .app, daysAgo: 2), run("noted", .refresh, daysAgo: 3, note: "x"),
                    run("old", .refresh, daysAgo: 8)]
        try JSONEncoder().encode(runs).write(to: file)
        for _ in 0..<2 {
            // (and so it stays in the file)
            let all = BackupHistory(file: file, keepDays: { 7 }).all
            XCTAssertEqual(all.map(\.id), ["night", "app", "noted"])
            XCTAssertTrue(all.allSatisfy { $0.ended == $0.started })
            XCTAssertEqual(all.map(\.note), [String(localized: "Ended by iOS"), String(localized: "MatPhoto was closed"), "x"])
            XCTAssertEqual(all.first?.photos, 2, "what it did stays")
        }
    }

    func testARunKeepsAtMostFiftyErrorsPerTarget() throws {
        var result = BackupRun.Result()
        for number in 1...60 {
            result.add(error: "\(number)")
        }

        XCTAssertEqual(result.errors.count, 50)
        XCTAssertEqual(result.errors.last, "50")
        XCTAssertFalse(result.isEmpty)

        // the file of an older version: every error, and no photos
        let errors = (1...400).map { "\"\($0)\"" }.joined(separator: ",")
        let old = try JSONDecoder().decode(BackupRun.Result.self, from: Data(#"{"uploaded":7,"duplicates":1,"failed":400,"bytes":12,"errors":[\#(errors)]}"#.utf8))
        XCTAssertEqual(old.errors.count, 50)
        XCTAssertEqual([old.uploaded, old.photos, old.duplicates, old.failed], [7, 7, 1, 400])
        XCTAssertEqual(old.bytes, 12)
    }

    // MARK: - the outbox

    func testOnlyWhatNobodyReadsAnyMoreGoesFromTheOutbox() throws {
        let start = Date()
        func file(_ name: String, changed: Date) throws {
            let url = folder.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: url.path)
        }

        for (name, secondsAgo) in [("uploading.upload", 3600.0), ("left.upload", 3600), ("left.original", 60), ("now.upload", -5),
                                   ("writing.original", 86_400), ("other.json", 3600)] {
            try file(name, changed: start.addingTimeInterval(-secondsAgo))
        }

        BackupOutbox.clean(folder, keeping: ["uploading.upload", "writing.original"], olderThan: start)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                       ["now.upload", "other.json", "uploading.upload", "writing.original"])
        BackupOutbox.clean(folder.appendingPathComponent("missing"), keeping: [], olderThan: start)
    }
}
