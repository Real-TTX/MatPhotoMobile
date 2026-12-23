import MatKit
@testable import MatPhoto
import Photos
import XCTest

/// Whether what counts as backed up still is at its target: a NAS replaced or emptied, a MatPhoto set back to a backup of its own, and what older versions of
/// the app counted without a proof. People delete photos from the iPhone trusting it.
final class BackupPlaceTests: XCTestCase {
    private var folder: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let minute: TimeInterval = 60
    private let hour: TimeInterval = 60 * 60

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The ledger as a new start of the app reads it.
    private func ledger() -> BackupLedger {
        BackupLedger(folder: folder, build: "1")
    }

    // MARK: - a NAS

    /// The hidden file on a NAS, as `NASSession` reads and leaves it.
    private final class SomeNAS: NASMarking {
        var file: String?
        var error: NASError?
        /// It takes the file and shows it to nobody.
        var hides = false
        var written = 0

        func mark() async throws -> String? {
            if let error { throw error }
            return hides ? nil : file
        }

        func leaveMark(_ id: String) async throws {
            if let error { throw error }
            guard (file ?? "").isEmpty else { return }
            file = id
            written += 1
        }
    }

    /// A NAS photos went to, and the ledger of its target.
    private func backedUp() async throws -> (nas: SomeNAS, ledger: BackupLedger) {
        let nas = SomeNAS()
        let ledger = ledger()
        let isSame = try await NASPlace.isSame(nas, ledger)
        XCTAssertTrue(isSame, "before the first photo any place is the right one")
        ledger.markUnit("a|1", duplicate: false, bytes: 300)
        ledger.markAsset("a")
        return (nas, ledger)
    }

    func testTheHiddenFileTellsWhetherItIsTheSamePlace() {
        XCTAssertEqual(BackupLedger.place(remembered: "a", found: "a"), .same)
        XCTAssertEqual(BackupLedger.place(remembered: "a", found: nil), .another, "the folder was emptied, or the NAS replaced")
        XCTAssertEqual(BackupLedger.place(remembered: "a", found: "b"), .another)
        XCTAssertEqual(BackupLedger.place(remembered: nil, found: "a"), .remember)
        XCTAssertEqual(BackupLedger.place(remembered: nil, found: nil), .remember)
        XCTAssertEqual(BackupLedger.place(remembered: "a", found: ""), .remember, "the NAS went off while the file was written")
    }

    /// The disks of the NAS broke, and a new one answers under the old name: everything would count as backed up.
    func testANASReplacedUnderItsOldNameStopsTheTargetUntilThePhotosAreThereAgain() async throws {
        let (nas, first) = try await backedUp()
        let id = try XCTUnwrap(nas.file, "left there with the first photo")
        var isSame = try await NASPlace.isSame(nas, self.ledger())
        XCTAssertTrue(isSame)
        XCTAssertEqual(nas.written, 1)
        XCTAssertNil(first.placeStop)

        nas.file = nil
        let ledger = ledger()
        isSame = try await NASPlace.isSame(nas, ledger)
        XCTAssertFalse(isSame)
        XCTAssertEqual(ledger.placeStop, .placeLost)
        XCTAssertEqual(self.ledger().placeStop, .placeLost, "after a new start of the app too")
        XCTAssertEqual(BackupStop.placeLost.help, .choosePlace)
        XCTAssertNil(nas.file, "nothing is left there before the person said how to go on")
        let status = TargetStatus(counted: true, blocked: self.ledger().placeStop?.reason, done: 1, total: 1)
        XCTAssertEqual(TargetCondition(enabled: true, status: status), .stopped(BackupStop.placeLost.reason), "never “backed up”")

        isSame = try await NASPlace.isSame(nas, ledger)
        XCTAssertFalse(isSame, "looked at again, it stays so")
        nas.file = "the file of another NAS"
        isSame = try await NASPlace.isSame(nas, ledger)
        XCTAssertFalse(isSame)

        // the old disk is back
        nas.file = id
        isSame = try await NASPlace.isSame(nas, ledger)
        XCTAssertTrue(isSame)
        XCTAssertNil(self.ledger().placeStop)
        XCTAssertTrue(self.ledger().isDone(asset: "a"))
    }

    func testThePersonSaysHowToGoOnWithANASThatWasEmptied() async throws {
        let (nas, _) = try await backedUp()
        nas.file = nil
        _ = try await NASPlace.isSame(nas, self.ledger())

        // only new photos: what was backed up stays so, and from now on this is the place
        self.ledger().acceptPlace()
        let ledger = ledger()
        XCTAssertNil(ledger.placeStop)
        XCTAssertTrue(ledger.isDone(asset: "a"))
        let isSame = try await NASPlace.isSame(nas, ledger)
        XCTAssertTrue(isSame)
        XCTAssertNotNil(nas.file)
        nas.file = nil
        let isStillSame = try await NASPlace.isSame(nas, self.ledger())
        XCTAssertFalse(isStillSame, "emptied once more")

        // everything again
        self.ledger().reset()
        XCTAssertNil(self.ledger().placeStop)
        XCTAssertFalse(self.ledger().isDone(asset: "a"))
        let isFine = try await NASPlace.isSame(nas, self.ledger())
        XCTAssertTrue(isFine)
    }

    /// "Only new photos": five thousand photos missing on the NAS counted as done, and everything said "backed up" in green.
    func testWhoGoesOnWithoutTheOldPhotosIsNotToldThatEverythingIsThere() async throws {
        let (nas, _) = try await backedUp()
        nas.file = nil
        _ = try await NASPlace.isSame(nas, self.ledger())
        XCTAssertFalse(self.ledger().isPartial)
        self.ledger().acceptPlace()
        XCTAssertTrue(self.ledger().isPartial, "after a new start of the app too")
        let status = TargetStatus(counted: true, done: 1, total: 1, partial: self.ledger().isPartial)
        XCTAssertEqual(TargetCondition(enabled: true, status: status), .partial)

        _ = try await NASPlace.isSame(nas, self.ledger())
        self.ledger().markAsset("new")
        XCTAssertTrue(self.ledger().isPartial, "a new photo brings back none of the old ones")
        self.ledger().reset()
        XCTAssertFalse(self.ledger().isPartial, "all of it goes once more")

        self.ledger().acceptPlace()
        XCTAssertFalse(self.ledger().isPartial, "nothing went there yet, so nothing is missing")
    }

    /// The person copied the folder to a new NAS, hidden file and all, and only changes the address here.
    func testPhotosThatMovedAlongAreNotMissing() async throws {
        let (nas, _) = try await backedUp()
        self.ledger().acceptPlace()
        XCTAssertTrue(self.ledger().isPartial, "nobody looked yet")
        let isSame = try await NASPlace.isSame(nas, self.ledger())
        XCTAssertTrue(isSame)
        XCTAssertFalse(self.ledger().isPartial)
        XCTAssertEqual(self.ledger().place.id, nas.file)

        nas.file = "the file of another NAS"
        self.ledger().acceptPlace()
        _ = try await NASPlace.isSame(nas, self.ledger())
        XCTAssertTrue(self.ledger().isPartial)
    }

    func testANASThatDoesNotSayItProvesNothing() async throws {
        let (nas, ledger) = try await backedUp()
        let place = ledger.place
        nas.error = NASError(kind: .unreachable)
        do {
            _ = try await NASPlace.isSame(nas, ledger)
            XCTFail("nobody answered")
        } catch {
            XCTAssertEqual((error as? NASError)?.kind, .unreachable)
        }

        XCTAssertEqual(ledger.place, place)
        // an account that may write, but not read a file of another one
        nas.error = NASError(kind: .readOnly)
        var goesOn = try await NASPlace.isSame(nas, ledger)
        XCTAssertTrue(goesOn)
        XCTAssertEqual(self.ledger().place.id, place.id)

        nas.error = nil
        nas.file = nil
        _ = try await NASPlace.isSame(nas, ledger)
        nas.error = NASError(kind: .readOnly)
        goesOn = try await NASPlace.isSame(nas, ledger)
        XCTAssertFalse(goesOn, "what was missing before is not there because nobody can tell")
    }

    func testANASThatHidesTheFileIsNeverAnotherPlace() async throws {
        let nas = SomeNAS()
        nas.hides = true
        let ledger = ledger()
        for photo in ["a", "b"] {
            let isSame = try await NASPlace.isSame(nas, ledger)
            XCTAssertTrue(isSame)
            ledger.markAsset(photo)
        }

        XCTAssertNil(self.ledger().place.id, "only what it gives back is remembered")
    }

    func testANASWithNothingToDoIsAskedOnceADay() async throws {
        let (nas, ledger) = try await backedUp()
        ledger.setPlace(nas.file, isLost: false, now: now)
        XCTAssertFalse(NASPlace.isDue(ledger, foreground: true, now: now + hour))
        XCTAssertTrue(NASPlace.isDue(ledger, foreground: true, now: now + 25 * hour))
        XCTAssertFalse(NASPlace.isDue(ledger, foreground: false, now: now + 25 * hour), "not at night: its disks sleep")
        XCTAssertTrue(NASPlace.isDue(ledger, foreground: true, now: now - hour), "the clock was set back")

        ledger.setPlace(nas.file, isLost: true, now: now)
        XCTAssertTrue(NASPlace.isDue(ledger, foreground: false, now: now), "the disk may be back")
        ledger.reset()
        XCTAssertFalse(NASPlace.isDue(ledger, foreground: true, now: now), "nothing went there")
        ledger.markAsset("a")
        XCTAssertTrue(NASPlace.isDue(ledger, foreground: true, now: now), "photos of an older version: nobody looked yet")
    }

    // MARK: - a MatPhoto set back to a backup of its own

    func testAMatPhotoSetBackToABackupIsNoticed() throws {
        let last = try XCTUnwrap(ISODate.parse("2026-12-21T22:10:00Z"))
        func before(_ minutes: Double) -> Date { last - minutes * minute }
        XCTAssertTrue(BackupLedger.isRolledBack(lastUpload: last, lastBackup: before(19 * 60 + 10)), "it is as it was at three in the morning")
        XCTAssertTrue(BackupLedger.isRolledBack(lastUpload: last, lastBackup: nil))
        XCTAssertFalse(BackupLedger.isRolledBack(lastUpload: last, lastBackup: before(2)), "the date of the answer is that of the end of the upload")
        XCTAssertFalse(BackupLedger.isRolledBack(lastUpload: last, lastBackup: last + hour), "another file went since")
        XCTAssertFalse(BackupLedger.isRolledBack(lastUpload: nil, lastBackup: before(60)), "nobody knows when the last one went")
        XCTAssertFalse(BackupLedger.isRolledBack(lastUpload: nil, lastBackup: nil))
    }

    private func device(files: Int, lastBackup: Date) throws -> BackupDevice {
        let json = #"{"id":7,"name":"iPhone","library":"1","counts":{"backedUp":\#(files)},"lastBackup":"\#(ISO8601DateFormatter().string(from: lastBackup))"}"#
        return try JSONDecoder().decode(BackupDevice.self, from: Data(json.utf8))
    }

    /// The order of every day: MatPhoto was set back at night, and the first new photo went before anybody asked it for this iPhone. That moved both dates to the
    /// same moment, and the 300 photos of the evening were missed by nobody.
    func testAMatPhotoSetBackIsNoticedAfterNewPhotosWentToo() throws {
        let evening = now - 12 * hour
        let first = ledger()
        first.setReported(1000)
        for photo in 0..<300 {
            first.markUnit("evening \(photo)|1", duplicate: false, bytes: 1, taken: evening)
        }

        XCTAssertFalse(BackupLedger.isRolledBack(first.numbers, device: try device(files: 1300, lastBackup: evening)))

        // at three it is set back to a thousand files, then the app is woken and the new photo goes
        first.markUnit("morning|1", duplicate: false, bytes: 1, taken: now)
        let asked = ledger().numbers
        XCTAssertEqual(asked.expected, 1301)
        let answer = try device(files: 1001, lastBackup: now)
        XCTAssertFalse(BackupLedger.isRolledBack(lastUpload: asked.lastUpload, lastBackup: answer.lastBackupDate), "the dates do not tell any more")
        XCTAssertTrue(BackupLedger.isRolledBack(asked, device: answer))

        // it was asked for every file: from here on its number is the one of now, and nothing is asked twice
        first.setReported(1001, isChecked: true)
        XCTAssertFalse(BackupLedger.isRolledBack(ledger().numbers, device: answer))
    }

    func testMoreFilesThanExpectedAreNoGap() throws {
        let first = ledger()
        XCTAssertFalse(BackupLedger.isRolledBack(first.numbers, device: try device(files: 0, lastBackup: now)), "nobody knows how many it had")
        first.markUnit("a|1", duplicate: false, taken: now)
        XCTAssertNil(first.numbers.expected, "an older version did not keep it, and one file is no number of all")

        first.setReported(1300)
        first.markUnit("b|1", duplicate: true)
        XCTAssertEqual(first.numbers.expected, 1300, "it had that one")
        // two files went while it was asked: whether they stand in its answer nobody knows
        first.markUnit("c|1", duplicate: false, taken: now)
        first.markUnit("d|1", duplicate: false, taken: now)
        first.setReported(1301)
        XCTAssertEqual(first.numbers.expected, 1302)
        for files in [1302, 1400] {
            XCTAssertFalse(BackupLedger.isRolledBack(ledger().numbers, device: try device(files: files, lastBackup: now)), "\(files)")
        }

        first.reset()
        XCTAssertNil(ledger().numbers.expected, "another MatPhoto")
        let old = try JSONDecoder().decode(BackupLedger.Numbers.self, from: Data(#"{"uploaded":3,"duplicates":0,"bytes":9}"#.utf8))
        XCTAssertNil(old.expected)
        XCTAssertEqual(old.uploaded, 3)
    }

    func testTheTimeOfTheLastUploadIsKept() {
        let first = ledger()
        first.markUnit("a|1", duplicate: false, taken: now)
        first.markUnit("b|1", duplicate: false, taken: now - minute)
        first.markUnit("c|1", duplicate: true)
        XCTAssertEqual(ledger().numbers.lastUpload, now, "the newest; one MatPhoto had already moves nothing")
        first.setLastUpload(now - hour)
        XCTAssertEqual(ledger().numbers.lastUpload, now - hour)
        first.setLastUpload(nil)
        XCTAssertNil(ledger().numbers.lastUpload)
        XCTAssertEqual(ledger().numbers.uploaded, 2)
    }

    func testTheDatesOfMatPhotoAreRead() throws {
        for text in ["2026-12-21T22:10:00Z", "2026-12-21T22:10:00.4567891+00:00", "2026-12-21T23:10:00.45+01:00"] {
            let json = #"{"id":7,"name":"iPhone","library":"1","counts":{"backedUp":1,"waiting":0,"imported":1},"lastBackup":"\#(text)"}"#
            let device = try JSONDecoder().decode(BackupDevice.self, from: Data(json.utf8))
            XCTAssertEqual(try XCTUnwrap(device.lastBackupDate, text).timeIntervalSince1970, 1_797_891_000, accuracy: 1, text)
        }

        let url = try XCTUnwrap(URL(string: "https://photo.example.com"))
        func date(_ headers: [String: String]) throws -> Date? {
            BackupUploads.date(of: try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)))
        }

        XCTAssertEqual(try date(["Date": "Mon, 21 Dec 2026 22:10:00 GMT"])?.timeIntervalSince1970, 1_797_891_000)
        XCTAssertNil(try date([:]))
    }

    // MARK: - what MatPhoto has of the photos done

    private func files(_ photo: String, _ types: PHAssetResourceType...) -> [BackupFiles.Name] {
        types.map { BackupFiles.name(photo, $0) }
    }

    /// The page of a hotspot counted as the answer of MatPhoto once: such photos stayed "backed up" for good.
    func testAPhotoMatPhotoDoesNotHaveIsOpenAgain() {
        let first = ledger()
        for (photo, types) in ["a": [.photo], "b": [.photo], "live": [.photo, .pairedVideo]] as [String: [PHAssetResourceType]] {
            types.forEach { first.markUnit(BackupFiles.key(photo, $0), duplicate: false) }
            first.markAsset(photo)
        }

        let names = files("a", .photo) + files("b", .photo) + files("live", .photo, .pairedVideo)
        XCTAssertEqual(BackupUploads.toReopen(names, known: Set(names)), [], "it has everything")
        first.reopen(BackupUploads.toReopen(names, known: Set(files("a", .photo) + files("live", .photo))))
        for ledger in [first, ledger()] {
            XCTAssertTrue(ledger.isDone(asset: "a"))
            XCTAssertFalse(ledger.isDone(asset: "b"))
            XCTAssertFalse(ledger.isDone(unit: BackupFiles.key("b", .photo)), "else the next look would call the photo done at once")
            XCTAssertFalse(ledger.isDone(asset: "live"))
            XCTAssertTrue(ledger.isDone(unit: BackupFiles.key("live", .photo)), "only the video goes")
            XCTAssertFalse(ledger.isDone(unit: BackupFiles.key("live", .pairedVideo)))
        }

        // it went once more
        first.markUnit(BackupFiles.key("b", .photo), duplicate: false)
        first.markAsset("b")
        XCTAssertTrue(ledger().isDone(asset: "b") && ledger().isDone(unit: BackupFiles.key("b", .photo)))
    }

    func testWhatIsKnownOfAPhotoIsKeptWhenItIsOpenedAgain() {
        let first = ledger()
        // MatPhoto had it when the app was installed anew: its files stand in no list
        first.markAsset("known")
        first.reopen(BackupUploads.toReopen(files("known", .photo, .alternatePhoto), known: Set(files("known", .photo))))
        XCTAssertFalse(ledger().isDone(asset: "known"))
        XCTAssertTrue(ledger().isDone(files("known", .photo)[0]))
        XCTAssertFalse(ledger().isDone(files("known", .alternatePhoto)[0]), "the RAW goes")

        // the picture of full size, where Photos has only that, has the same name there
        first.markUnit(BackupFiles.key("edited", .fullSizePhoto), duplicate: false)
        XCTAssertTrue(first.isDone(files("edited", .photo)[0]))
        first.reopen(BackupUploads.toReopen(files("edited", .photo), known: []))
        XCTAssertFalse(ledger().isDone(files("edited", .photo)[0]), "one file of a photo that is not done as a whole")
        XCTAssertFalse(ledger().isDone(asset: "edited"))
    }

    func testAnAnswerThatLeavesAQuestionOpenProvesNothing() throws {
        let names = files("a", .photo) + files("b", .photo, .pairedVideo)
        func answer(_ states: [String?]) throws -> [BackupKnown] {
            let items = zip(names, states).compactMap { name, state in
                state.map { #"{"asset":"\#(name.asset)","resource":"\#(name.resource)","state":"\#($0)"}"# }
            }
            return try JSONDecoder().decode([BackupKnown].self, from: Data("[\(items.joined(separator: ","))]".utf8))
        }

        XCTAssertEqual(try BackupUploads.known(answer(["there", "unknown", "imported"]), of: names), [names[0], names[2]])
        XCTAssertEqual(try BackupUploads.known(answer(["unknown", "unknown", "unknown"]), of: names), [], "MatPhoto says so")
        for states in [[nil, nil, nil], ["there", nil, "there"]] as [[String?]] {
            XCTAssertThrowsError(try BackupUploads.known(answer(states), of: names), "nobody said that the photos are missing")
        }
    }

    func testTheFilesOfAPhotoAreAskedForTogether() {
        let names = files("a", .photo) + files("b", .photo, .pairedVideo) + files("c", .photo, .alternatePhoto) + files("d", .video)
        let pieces = BackupUploads.pieces(names, limit: 3)
        XCTAssertEqual(pieces.map(\.count), [3, 3])
        XCTAssertEqual(pieces.flatMap { $0 }, names)
        XCTAssertEqual(BackupUploads.pieces(names, limit: 2).map { $0.map(BackupFiles.asset(of:)) }, [["a"], ["b", "b"], ["c", "c"], ["d"]])
        XCTAssertEqual(BackupUploads.pieces(names).count, 1)
        XCTAssertEqual(BackupUploads.pieces([]), [])
    }

    func testMatPhotoIsAskedWhatItHasOnce() {
        XCTAssertFalse(ledger().isChecked)
        ledger().knownChecked = true
        XCTAssertFalse(ledger().isChecked, "an older version asked only for the photos still to do")
        ledger().proved = true
        XCTAssertTrue(ledger().isChecked)
        ledger().proved = false
        XCTAssertFalse(ledger().isChecked, "it was set back to a backup of its own")
        ledger().proved = true
        ledger().reset()
        XCTAssertFalse(ledger().proved)
    }
}
