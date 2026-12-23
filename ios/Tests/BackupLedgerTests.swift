@testable import MatPhoto
import XCTest

/// What the app keeps of a target: the files done, the photos that would not go and when they are tried again, and whether it is still the same place.
final class BackupLedgerTests: XCTestCase {
    private var folder: URL!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let minute: TimeInterval = 60
    private let day: TimeInterval = 24 * 60 * 60

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The ledger as a new start of the app reads it.
    private func ledger(build: String? = "1") -> BackupLedger {
        BackupLedger(folder: folder, build: build)
    }

    // MARK: - giving up

    func testAPhotoIsGivenUpOnOnlyAfterTriesSpreadOverTime() {
        let ledger = ledger()
        ledger.fail("a", reason: "x", now: start)
        XCTAssertEqual(ledger.standing(of: "a", now: start), .resting(until: start + 10 * minute, reason: "x"))

        // at once again, or the second file of the same photo: the same try
        ledger.fail("a", reason: "y", now: start + 1)
        ledger.fail("a", reason: "y", now: start + 2)
        XCTAssertEqual(ledger.standing(of: "a", now: start + 2), .resting(until: start + 10 * minute, reason: "x"))
        XCTAssertTrue(ledger.givenUp(now: start + 2).isEmpty, "three failures in a row give nothing up")

        let second = start + 10 * minute
        XCTAssertEqual(ledger.standing(of: "a", now: second), .due)
        ledger.fail("a", reason: "x", now: second)
        XCTAssertEqual(ledger.standing(of: "a", now: second), .resting(until: second + 60 * minute, reason: "x"))

        let third = second + 60 * minute
        XCTAssertEqual(ledger.standing(of: "a", now: third), .due)
        ledger.fail("a", reason: "IMG_1.HEIC: x", now: third)
        XCTAssertEqual(ledger.standing(of: "a", now: third), .givenUp("IMG_1.HEIC: x"))
        XCTAssertEqual(ledger.givenUp(now: third), ["a": "IMG_1.HEIC: x"])
        XCTAssertEqual(ledger.standing(of: "b", now: third), .due, "the other photos go on")
    }

    /// Fails as often as it takes, each time when the photo has its turn; the moment of the last try.
    private func giveUp(_ asset: String, _ ledger: BackupLedger) -> Date {
        var now = start
        for wait in [0, 10 * minute, 60 * minute] {
            now += wait
            ledger.fail(asset, reason: "x", now: now)
        }

        XCTAssertEqual(ledger.standing(of: asset, now: now), .givenUp("x"))
        return now
    }

    func testAPhotoGivenUpOnComesBackAfterAWeekAndWithANewVersion() {
        let last = giveUp("a", ledger())
        XCTAssertEqual(ledger().standing(of: "a", now: last + 6 * day), .givenUp("x"), "it survives a new start of the app")
        XCTAssertEqual(ledger(build: "2").standing(of: "a", now: last + 1), .due, "another version of the app may do better")

        let again = ledger()
        XCTAssertEqual(again.standing(of: "a", now: last + 7 * day), .due)
        XCTAssertTrue(again.givenUp(now: last + 7 * day).isEmpty)
        again.fail("a", reason: "x", now: last + 7 * day)
        XCTAssertEqual(again.standing(of: "a", now: last + 7 * day), .givenUp("x"), "one more try, then another week")
    }

    func testAFileMatPhotoDoesNotTakeIsLeftOutAtOnceButNotForGood() {
        ledger().refuse("a", reason: "IMG_1.XYZ: nein", now: start)
        XCTAssertEqual(ledger().standing(of: "a", now: start), .givenUp("IMG_1.XYZ: nein"))
        XCTAssertEqual(ledger(build: "2").standing(of: "a", now: start + 29 * day), .givenUp("IMG_1.XYZ: nein"), "it is MatPhoto that refused it, not the app")
        XCTAssertEqual(ledger().standing(of: "a", now: start + 30 * day), .due)
    }

    /// Under every photo given up on stood "MatPhoto tries them again by itself in a few days.", also where the server refuses it each time.
    func testWhatBecomesOfThePhotosGivenUpOnIsSaid() {
        let ledger = ledger()
        let now = giveUp("damaged", ledger)
        XCTAssertTrue(ledger.refused(now: now).isEmpty, "it failed here, and is tried again")
        ledger.refuse("too large", reason: "y", now: now)
        XCTAssertEqual(ledger.refused(now: now), ["too large"])
        XCTAssertEqual(Set(ledger.givenUp(now: now).keys), ["damaged", "too large"])
        XCTAssertTrue(ledger.refused(now: now + 31 * day).isEmpty, "then the server is asked once more")

        func note(_ skipped: Int, refused: Int) -> String {
            TargetStatus(skipped: Array(repeating: "IMG_1.MOV: x", count: skipped), refused: refused).skippedNote
        }

        XCTAssertEqual(Set([note(2, refused: 0), note(2, refused: 1), note(2, refused: 2)]).count, 3)
        XCTAssertEqual(note(2, refused: 0), String(localized: "MatPhoto tries them again by itself in a few days."))
    }

    func testAClockSetBackKeepsNoPhotoWaiting() {
        let ledger = ledger()
        ledger.fail("a", reason: "x", now: start)
        XCTAssertEqual(ledger.standing(of: "a", now: start - 2 * day), .due)
    }

    /// Older versions wrote only the reason and gave up for good after three tries within seconds – whole libraries when iCloud was not there.
    func testPhotosGivenUpOnByAnOlderVersionAreTriedAgain() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"a":"IMG_1.HEIC: Netzwerkfehler","b":"Ein Foto ohne Datei"}"#.utf8).write(to: folder.appendingPathComponent("skipped.json"))
        let ledger = ledger()
        XCTAssertEqual(ledger.standing(of: "a", now: start), .due)
        XCTAssertTrue(ledger.givenUp(now: start).isEmpty)
        ledger.fail("a", reason: "x", now: start)
        XCTAssertEqual(ledger.standing(of: "a", now: start), .resting(until: start + 10 * minute, reason: "x"), "its first try of this version")
        XCTAssertEqual(self.ledger().standing(of: "b", now: start), .due, "the file is written in the new way, with the other photo")
    }

    func testThePersonMayHaveThemTriedAgainNow() {
        let ledger = ledger()
        let last = giveUp("a", ledger)
        ledger.fail("b", reason: "y", now: last)

        ledger.retryResting(now: last)
        XCTAssertEqual(ledger.standing(of: "b", now: last), .due)
        XCTAssertEqual(ledger.standing(of: "a", now: last), .givenUp("x"), "only the button of the list tries those again")

        ledger.retrySkipped()
        XCTAssertEqual(ledger.standing(of: "a", now: last), .due)
        XCTAssertEqual(self.ledger().standing(of: "a", now: last), .due)
        ledger.fail("a", reason: "x", now: last)
        XCTAssertEqual(ledger.standing(of: "a", now: last), .resting(until: last + 10 * minute, reason: "x"), "as if it had never failed")
    }

    /// Three long videos on a full iPhone, the newest photos of all: after every pause, and every new start, they would be tried first again.
    func testAPhotoThatWouldNotGoStaysBehindTheOthersUntilItWent() {
        let first = ledger()
        first.stumble("a")
        first.stumble("b")
        first.fail("c", reason: "x", now: start)
        XCTAssertEqual(ledger().stumbled, ["a", "b", "c"], "after a new start too")

        first.markAsset("a")
        first.stumble("a")
        XCTAssertEqual(ledger().stumbled, ["b", "c"], "it went")
        first.retryResting(now: start)
        XCTAssertEqual(ledger().stumbled, ["b", "c"], "tried again now, but still after the others")
        first.retrySkipped()
        XCTAssertTrue(ledger().stumbled.isEmpty)
    }

    func testAPhotoThatWentAfterAllIsForgottenAsATrouble() {
        let ledger = ledger()
        let last = giveUp("a", ledger)
        XCTAssertTrue(ledger.hasFailed("a"))
        ledger.markAsset("a")
        ledger.fail(["a": "too late"], now: last)
        XCTAssertFalse(ledger.hasFailed("a"))
        XCTAssertTrue(ledger.givenUp(now: last).isEmpty)
        XCTAssertTrue(self.ledger().givenUp(now: last).isEmpty)
    }

    // MARK: - what is done

    func testWhatIsDoneAndTheNumbersSurviveANewStart() {
        let first = ledger()
        first.markUnit("a|1", duplicate: false, bytes: 300)
        first.markUnit("a|1", duplicate: false, bytes: 300)
        first.markUnit("a|9", duplicate: true, bytes: 50)
        first.markAsset("a")

        let again = ledger()
        XCTAssertTrue(again.isDone(asset: "a"))
        XCTAssertTrue(again.isDone(unit: "a|1"))
        XCTAssertFalse(again.isDone(unit: "b|1"))
        XCTAssertEqual(again.doneAssets, 1)
        XCTAssertEqual(again.numbers.uploaded, 1, "a file counts once")
        XCTAssertEqual(again.numbers.duplicates, 1)
        XCTAssertEqual(again.numbers.bytes, 300)
        XCTAssertNotNil(again.numbers.lastSuccess)
    }

    /// The backup was broken off between a photo and its video, which got a number on the NAS.
    func testTheNumberOfAPhotoIsKeptUntilAllItsFilesAreThere() {
        let first = ledger()
        XCTAssertNil(first.number(of: "a\tb"))
        first.setNumber(3, of: "a\tb")
        first.setNumber(2, of: "c")
        first.markUnit("a\tb|1", duplicate: false)

        let again = ledger()
        XCTAssertEqual(again.number(of: "a\tb"), 3)
        XCTAssertEqual(again.number(of: "c"), 2)
        again.markAsset("a\tb")
        XCTAssertNil(again.number(of: "a\tb"), "done: nobody asks any more")
        XCTAssertNil(ledger().number(of: "a\tb"))
        XCTAssertEqual(ledger().number(of: "c"), 2)
        XCTAssertEqual(ledger().doneAssets, 1)
    }

    /// The RAW beside a JPEG, which older versions left out.
    func testAPhotoIsOpenAgainForAFileLeftOut() {
        let first = ledger()
        first.markAsset("a")
        first.markAsset("b")
        first.reopen("a", done: ["a|1"])
        first.reopen("never done", done: ["x|1"])

        let again = ledger()
        XCTAssertFalse(again.isDone(asset: "a"))
        XCTAssertTrue(again.isDone(unit: "a|1"), "only the RAW goes, not the whole photo again")
        XCTAssertFalse(again.isDone(unit: "x|1"))
        XCTAssertTrue(again.isDone(asset: "b"))
        again.markAsset("a")
        XCTAssertTrue(ledger().isDone(asset: "a"))
    }

    /// Started before the first unlock after a restart, iOS does not open the list: it must never be started anew over what is there.
    func testAListThatDoesNotOpenIsNotReplaced() throws {
        let log = folder.appendingPathComponent("done.log")
        let ledger = ledger()
        ledger.markAsset("a")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: log.path)
        ledger.markAsset("b")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: log.path)
        XCTAssertTrue(self.ledger().isDone(asset: "a"))

        ledger.markAsset("c")
        let again = self.ledger()
        XCTAssertTrue(["a", "b", "c"].allSatisfy(again.isDone(asset:)), "what could not be written goes with the next line")
    }

    /// The iPhone went off while a line was written: the next one must not be glued to its half.
    func testHalfALineAtTheEndSpoilsNoOther() throws {
        ledger().markAsset("a")
        let handle = try FileHandle(forWritingTo: folder.appendingPathComponent("done.log"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("a\thal".utf8))
        try handle.close()

        ledger().reopen("a", done: [])
        ledger().markAsset("b")
        XCTAssertFalse(ledger().isDone(asset: "a"))
        XCTAssertTrue(ledger().isDone(asset: "b"))
        XCTAssertEqual(ledger().doneAssets, 2, "the half one names no photo")
    }

    func testWhatDidNotOpenAtTheStartIsNotWrittenOver() throws {
        let first = ledger()
        first.markUnit("a|1", duplicate: false, bytes: 300)
        first.refuse("b", reason: "x", now: start)
        first.stumble("c")
        first.setPlace("this NAS", isLost: false, now: start)
        let files = ["place.json", "stumbled.json", "skipped.json", "numbers.json"].map { folder.appendingPathComponent($0).path }
        for file in files {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file)
        }

        let locked = ledger()
        locked.setPlace("another", isLost: false, now: start)
        locked.stumble("d")
        locked.refuse("e", reason: "x", now: start)
        locked.markUnit("f|1", duplicate: false, bytes: 1)
        for file in files {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        }

        let again = ledger()
        XCTAssertEqual(again.place.id, "this NAS")
        XCTAssertEqual(again.stumbled, ["b", "c"])
        XCTAssertEqual(again.givenUp(now: start), ["b": "x"])
        XCTAssertEqual(again.numbers.bytes, 300)
        again.stumble("d")
        XCTAssertEqual(ledger().stumbled, ["b", "c", "d"], "opened, they are written again")

        // the person goes on with the place as it is, while the app that could not open the file still runs
        locked.acceptPlace()
        locked.setPlace("the new one", isLost: false, now: start)
        XCTAssertEqual(ledger().place.id, "the new one")
    }

    /// A target switched off while a photo is read, or while MatPhoto says what it has: that comes back later, and another ledger may have the files then.
    func testTheLedgerOfATargetThatIsGoneWritesNothingMore() {
        let old = ledger()
        old.markAsset("a")
        old.close()
        old.markUnit("b|1", duplicate: false, bytes: 300)
        old.markAsset("b")
        old.fail("c", reason: "x", now: start)
        old.refuse("d", reason: "x", now: start)
        old.stumble("e")
        old.reopen([.init(asset: "a", missing: ["a|1"])])
        old.setPlace("this NAS", isLost: true, now: start)
        old.setLastUpload(start)
        old.knownChecked = true
        old.proved = true
        old.device = "7"

        let new = ledger()
        XCTAssertTrue(new.isDone(asset: "a"))
        XCTAssertFalse(new.isDone(asset: "b") || new.isDone(unit: "b|1"))
        XCTAssertEqual(new.numbers.uploaded, 0)
        XCTAssertEqual(new.standing(of: "c", now: start), .due)
        XCTAssertEqual(new.standing(of: "d", now: start), .due)
        XCTAssertTrue(new.stumbled.isEmpty)
        XCTAssertNil(new.placeStop)
        XCTAssertNil(new.numbers.lastUpload)
        XCTAssertFalse(new.knownChecked || new.proved)
        XCTAssertNil(new.device)
    }

    // MARK: - another place

    func testStartingOverForgetsEverything() {
        let ledger = ledger()
        ledger.markUnit("a|1", duplicate: false, bytes: 300)
        ledger.markAsset("a")
        ledger.refuse("b", reason: "x", now: start)
        ledger.stumble("c")
        ledger.setPlace("this NAS", isLost: true, now: start)
        ledger.setLastUpload(start)
        ledger.knownChecked = true
        ledger.proved = true
        ledger.rawChecked = true
        ledger.hadFiles = true
        ledger.leftoversRemoved = true
        ledger.setNumber(2, of: "b")
        ledger.device = "7"
        XCTAssertEqual(self.ledger().device, "7")
        XCTAssertTrue(self.ledger().knownChecked && self.ledger().rawChecked && self.ledger().hadFiles && self.ledger().leftoversRemoved)
        XCTAssertTrue(self.ledger().proved && self.ledger().hasBackups)
        XCTAssertEqual(self.ledger().stumbled, ["b", "c"])
        XCTAssertEqual(self.ledger().placeStop, .placeLost)

        ledger.reset()
        for ledger in [ledger, self.ledger()] {
            XCTAssertFalse(ledger.isDone(asset: "a"))
            XCTAssertFalse(ledger.isDone(unit: "a|1"))
            XCTAssertEqual(ledger.standing(of: "b", now: start), .due)
            XCTAssertEqual(ledger.numbers.uploaded, 0)
            XCTAssertNil(ledger.numbers.lastSuccess)
            XCTAssertNil(ledger.numbers.lastUpload)
            XCTAssertFalse(ledger.hasBackups)
            XCTAssertTrue(ledger.stumbled.isEmpty)
            XCTAssertEqual(ledger.place, .init())
            XCTAssertFalse(ledger.knownChecked)
            XCTAssertFalse(ledger.proved)
            XCTAssertFalse(ledger.rawChecked)
            XCTAssertFalse(ledger.hadFiles)
            XCTAssertFalse(ledger.leftoversRemoved)
            XCTAssertNil(ledger.number(of: "b"))
            XCTAssertNil(ledger.device)
        }

        ledger.markAsset("c")
        XCTAssertEqual(self.ledger().doneAssets, 1)
    }

    func testAnotherNASShareOrFolderIsAnotherPlaceAnotherNameIsNot() {
        let nas = Connection(id: "n", kind: .nas, name: "Keller", host: "nas.local", share: "Fotos", folder: "iPhone/Anna", user: "anna")
        func changed(_ change: (inout Connection) -> Void) -> Bool {
            var other = nas
            change(&other)
            return BackupLedger.isAnotherPlace(nas, other)
        }

        XCTAssertFalse(changed { _ in })
        XCTAssertFalse(changed { $0.name = "Dachboden" })
        XCTAssertFalse(changed { $0.user = "berta" })
        XCTAssertFalse(changed { $0.host = "smb://NAS.local/" }, "the same address, typed another way")
        XCTAssertFalse(changed { $0.host = "nas.local:445" })
        XCTAssertFalse(changed { $0.folder = "/iPhone/Anna/" })
        XCTAssertTrue(changed { $0.host = "192.168.1.5" })
        XCTAssertTrue(changed { $0.host = "nas.local:4450" })
        XCTAssertTrue(changed { $0.share = "Backup" })
        XCTAssertTrue(changed { $0.folder = "iPhone" })
        XCTAssertTrue(changed { $0.folder = nil })

        // "home" of a Synology or a QNAP, and a share called like the account: another folder for each of them
        func moves(_ share: String, from old: String, to new: String) -> Bool {
            func connection(_ user: String) -> Connection {
                Connection(id: "n", kind: .nas, name: "Keller", host: "nas.local", share: share, folder: "iPhone", user: user)
            }
            return BackupLedger.isAnotherPlace(connection(old), connection(new))
        }

        XCTAssertTrue(moves("home", from: "admin", to: "anna"))
        XCTAssertTrue(moves("Home", from: "admin", to: "anna"))
        XCTAssertTrue(moves("anna", from: "anna", to: "berta"))
        XCTAssertTrue(moves("berta", from: "anna", to: "Berta"))
        XCTAssertFalse(moves("home", from: "anna", to: "Anna"), "the same account, typed another way")
        XCTAssertFalse(moves("home", from: "anna", to: #"HOME\anna"#), "with the domain in front")
        XCTAssertFalse(moves("Fotos", from: "anna", to: "berta"))

        let photo = Connection(id: "m", kind: .matphoto, name: "Zuhause", server: "https://photo.example.com", accountName: "anna@example.com")
        var moved = photo
        moved.server = "https://bilder.example.com"
        XCTAssertFalse(BackupLedger.isAnotherPlace(photo, moved), "MatPhoto says itself whether it knows this iPhone")
    }

    func testAMatPhotoSetUpAnewIsAnotherPlace() throws {
        func device(_ id: Int, backedUp: Int = 0, last: String? = nil) throws -> BackupDevice {
            let last = last.map { "\"\($0)\"" } ?? "null"
            let json = #"{"id":\#(id),"name":"iPhone","library":"1","counts":{"backedUp":\#(backedUp),"waiting":0,"imported":0},"lastBackup":\#(last)}"#
            return try JSONDecoder().decode(BackupDevice.self, from: Data(json.utf8))
        }

        let known = try device(7, backedUp: 12, last: "2026-12-07T22:01:00Z")
        let new = try device(1)

        XCTAssertFalse(BackupLedger.isAnotherPlace(remembered: nil, hadFiles: false, device: new), "the first time")
        XCTAssertFalse(BackupLedger.isAnotherPlace(remembered: "1", hadFiles: false, device: new), "nothing went there yet")
        XCTAssertFalse(BackupLedger.isAnotherPlace(remembered: "7", hadFiles: true, device: known))
        XCTAssertFalse(BackupLedger.isAnotherPlace(remembered: nil, hadFiles: true, device: known), "an older version kept no id")
        XCTAssertFalse(BackupLedger.isAnotherPlace(remembered: "7", hadFiles: true, device: try device(7, last: "2026-12-07T22:01:00Z")), "all of it discarded")

        XCTAssertTrue(BackupLedger.isAnotherPlace(remembered: "7", hadFiles: true, device: new), "it does not know this iPhone any more")
        XCTAssertTrue(BackupLedger.isAnotherPlace(remembered: "1", hadFiles: true, device: new), "the first device of an empty MatPhoto has the same id again")
        XCTAssertTrue(BackupLedger.isAnotherPlace(remembered: nil, hadFiles: true, device: new))
        XCTAssertTrue(BackupLedger.isAnotherPlace(remembered: "1", hadFiles: false, device: known), "another device than the one remembered")
        XCTAssertThrowsError(try JSONDecoder().decode(BackupDevice.self, from: Data("{}".utf8)), "something else answered: no other place, no device at all")
    }

    /// The app is ended while the NAS is full: the next start still says so, until a file went.
    func testAFullNASIsRememberedUntilItHasRoom() {
        XCTAssertFalse(ledger().wasFull)
        ledger().wasFull = true
        XCTAssertTrue(ledger().wasFull)
        ledger().wasFull = false
        XCTAssertFalse(ledger().wasFull)
        ledger().wasFull = true
        ledger().reset()
        XCTAssertFalse(ledger().wasFull, "another place")
    }
}
