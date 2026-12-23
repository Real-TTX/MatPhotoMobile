import MatKit
import XCTest
@testable import MatPhoto

/// The page of the backup: its one sentence on top, the first target with one tap, what is told while nobody looks, and what is said about the background.
final class BackupPageTests: XCTestCase {
    override func setUp() { StubServer.reset() }
    override func tearDown() { StubServer.reset() }

    // MARK: - the one sentence

    func testTheHeadlineSaysOneThing() {
        let long = Date(timeIntervalSince1970: 1000), short = Date(timeIntervalSince1970: 2000)
        func of(_ conditions: TargetCondition...) -> BackupHeadline? {
            BackupHeadline.of(conditions.enumerated().map { ("\($0.offset)", $0.element) })
        }

        XCTAssertNil(of())
        XCTAssertNil(of(.off, .off))
        XCTAssertEqual(of(.done(short), .done(long)), .done(long), "as old as the one further behind")
        XCTAssertEqual(of(.done(short), .off), .done(short))
        XCTAssertEqual(of(.done(short), .done(nil)), .done(nil))
        // a stop goes before everything: only the person can help
        XCTAssertEqual(of(.waiting(left: 40, reason: nil), .stopped("Voll.")), .stopped(target: "1", reason: "Voll."))
        XCTAssertEqual(of(.waiting(left: 40, reason: "Nur im WLAN."), .done(short)), .open(40, reason: "Nur im WLAN."))
        XCTAssertEqual(of(.waiting(left: 40, reason: "Nur im WLAN."), .working(left: 60, file: "a", progress: 0)), .open(60, reason: nil), "it goes on")
        XCTAssertEqual(of(.working(left: 60, file: "a", progress: 0), .waiting(left: 80, reason: "Nur im WLAN.")), .open(80, reason: nil))
        XCTAssertEqual(of(.unknown(nil), .done(short)), .checking(nil), "never everything backed up before every target was looked at")
        XCTAssertEqual(of(.unknown(nil), .waiting(left: 3, reason: nil)), .open(3, reason: nil))
        XCTAssertEqual(of(.sending(2), .done(short)), .sending(2))
        XCTAssertEqual(of(.incomplete(2), .incomplete(5), .done(short)), .missing(5, target: "1"))
        XCTAssertEqual(of(.partial, .done(short)), .partial(target: "0"))
        XCTAssertEqual(of(.limited, .done(short)), .limited)
        XCTAssertEqual(of(.empty), .empty)
        XCTAssertEqual(of(.empty, .done(short)), .done(short))
    }

    // MARK: - the first target

    func testTheOneButtonTakesTheLibraryOfThePerson() throws {
        let libraries = try JSONDecoder().decode([Library].self, from: Data("""
        [{"id":"1","name":"Nur lesen","photoCount":9000,"canWrite":false},{"id":"2","name":"Klein","photoCount":10,"canWrite":true},{"id":"3","name":"Familie","photoCount":500,"canWrite":true}]
        """.utf8))
        let photos = ["1": 9000, "2": 10, "3": 500]
        func name(_ libraries: [Library], shown: String?) -> String? { NewTarget.library(of: libraries, shown: shown) { photos[$0] ?? 0 }?.name }
        XCTAssertEqual(name(libraries, shown: nil), "Familie")
        XCTAssertEqual(name(libraries, shown: "2"), "Klein")
        XCTAssertEqual(name(libraries, shown: "1"), "Familie", "not into one that takes no photos")
        XCTAssertNil(name([libraries[0]], shown: nil))
    }

    @MainActor
    func testANewTargetSortsByItself() async {
        let device = #"{"id":"3","name":"iPhone","library":"7","folder":"Imports/Backup Anna iPhone","counts":{},"autoSort":false}"#
        StubServer.answers = ["PUT backup/device": device, "PATCH backup/device": device]
        var saved: [BackupTarget] = []
        let target = BackupTarget(connectionID: "c", library: "7")
        let made = await NewTarget.make(target, sorts: true, api: StubServer.api) { saved.append($0) }
        XCTAssertEqual(made, .made(note: nil))
        XCTAssertEqual(saved.map(\.id), [target.id])
        XCTAssertEqual(StubServer.asked("PATCH backup/device").last?.json?["autoSort"] as? Bool, true)

        // it may not sort: the backup is there all the same, and it is said
        StubServer.refusals = ["PATCH backup/device": (403, #"{"message":"Nur lesen."}"#)]
        guard case .made(let note?) = await NewTarget.make(target, sorts: true, api: StubServer.api, save: { saved.append($0) }) else { return XCTFail("no note") }
        XCTAssertTrue(note.contains("Nur lesen."))
        XCTAssertEqual(saved.count, 2)

        // refused: nothing is kept, and nothing is switched on
        StubServer.reset()
        StubServer.refusals = ["PUT backup/device": (400, #"{"message":"Kein Importordner.","field":"library"}"#)]
        let refused = await NewTarget.make(target, sorts: true, api: StubServer.api) { saved.append($0) }
        XCTAssertEqual(refused, .refused("Kein Importordner."))
        XCTAssertEqual(saved.count, 2)
        XCTAssertTrue(StubServer.asked("PATCH backup/device").isEmpty)
    }

    /// The shares come by themselves once, not with every letter, and never twice with the same password.
    func testTheSharesAreAskedForOnce() {
        var lookup = NASShareLookup()
        XCTAssertFalse(lookup.asks(.init(host: "nas", user: "", password: ""), hasAddress: true))
        XCTAssertFalse(lookup.asks(.init(host: "nas", user: "anna", password: ""), hasAddress: true))
        XCTAssertFalse(lookup.asks(.init(host: "", user: "anna", password: "x"), hasAddress: false))
        XCTAssertTrue(lookup.asks(.init(host: "nas", user: "anna", password: "x"), hasAddress: true))
        XCTAssertFalse(lookup.asks(.init(host: "nas", user: "anna", password: "x"), hasAddress: true))
        XCTAssertTrue(lookup.asks(.init(host: "nas", user: "anna", password: "y"), hasAddress: true))

        XCTAssertEqual(NASShareLookup.choice(of: "", among: ["Fotos", "Musik"]).share, "Fotos")
        XCTAssertEqual(NASShareLookup.choice(of: "Musik", among: ["Fotos", "Musik"]).share, "Musik")
        let hidden = NASShareLookup.choice(of: "geheim$", among: ["Fotos"])
        XCTAssertEqual(hidden.share, "geheim$", "the one the photos go to is never changed")
        XCTAssertEqual(hidden.shares, ["geheim$", "Fotos"])
    }

    // MARK: - what is told

    func testAStopIsToldOnce() {
        let now = Date(timeIntervalSince1970: 100_000)
        func state(_ blocked: String?, last: Date? = nil) -> BackupAlerts.State { .init(id: "a", name: "Familie", blocked: blocked, lastSuccess: last) }
        XCTAssertEqual(BackupAlerts.news([state(nil)], told: [:]), [])
        XCTAssertEqual(BackupAlerts.news([state("Voll.")], told: [:]), [.init(target: "a", name: "Familie", reason: "Voll.")])
        let told = ["a": BackupAlerts.Told(reason: "Voll.", at: now)]
        XCTAssertEqual(BackupAlerts.news([state("Voll.")], told: told), [])
        XCTAssertEqual(BackupAlerts.news([state("Abgemeldet.")], told: told).map(\.reason), ["Abgemeldet."])

        // tried again when the app was opened, and still full: not told again
        XCTAssertEqual(BackupAlerts.stillTold(told, of: [state(nil, last: now.addingTimeInterval(-60))]), told)
        // photos went there since: the next stop is news
        XCTAssertEqual(BackupAlerts.stillTold(told, of: [state(nil, last: now.addingTimeInterval(60))]), [:])
        XCTAssertEqual(BackupAlerts.stillTold(told, of: []), [:], "the target is gone")
    }

    // MARK: - the background

    private func run(_ id: String, _ trigger: BackupTrigger, at time: TimeInterval, pending: Int?, photos: Int = 0) -> BackupRun {
        var run = BackupRun(id: id, trigger: trigger, started: Date(timeIntervalSince1970: time))
        run.ended = run.started.addingTimeInterval(10)
        run.pending = pending
        if photos > 0 {
            var result = BackupRun.Result()
            result.photos = photos
            run.results["a"] = result
        }
        return run
    }

    /// "For 8 days": since photos went in the background – or since nothing was left, whoever backed it up. A wake of iOS that did nothing does not count.
    func testSinceWhenPhotosWait() {
        let day: TimeInterval = 86_400
        let runs = [run("woken", .refresh, at: 9 * day, pending: 5), run("open", .app, at: 4 * day, pending: 0), run("old", .app, at: day, pending: 7)]
        let backedUp = Date(timeIntervalSince1970: 2 * day)
        XCTAssertEqual(BackupBrakes.waitingSince(backedUp: backedUp, runs: runs), Date(timeIntervalSince1970: 4 * day + 10))
        XCTAssertEqual(BackupBrakes.waitingSince(backedUp: Date(timeIntervalSince1970: 6 * day), runs: runs), Date(timeIntervalSince1970: 6 * day))
        XCTAssertEqual(BackupBrakes.waitingSince(backedUp: nil, runs: [runs[2]]), Date(timeIntervalSince1970: day), "never: since the first run")
        XCTAssertNil(BackupBrakes.waitingSince(backedUp: nil, runs: []))
    }

    /// Woken and backed up are two moments.
    func testTheTwoMomentsAreKeptApart() {
        let keys = ["backup.lastWoken", "backup.lastBackgroundBackup"]
        let before = keys.map { AppGroup.defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, before) { AppGroup.defaults.set(value, forKey: key) } }
        keys.forEach { AppGroup.defaults.removeObject(forKey: $0) }
        // (far ahead: what the app under test kept itself is older)
        let far = Date().addingTimeInterval(86_400).timeIntervalSince1970
        BackupWakes.note(run("a", .refresh, at: far, pending: 5, photos: 3))
        BackupWakes.note(run("b", .processing, at: far + 5000, pending: 5))
        BackupWakes.note(run("c", .app, at: far + 9000, pending: 0, photos: 9))
        XCTAssertEqual(BackupWakes.backedUp?.timeIntervalSince1970 ?? 0, far + 10, accuracy: 1)
        XCTAssertEqual(BackupWakes.woken?.timeIntervalSince1970 ?? 0, far + 5000, accuracy: 1)
    }
}
