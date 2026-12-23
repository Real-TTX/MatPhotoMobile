@testable import MatPhoto
import Network
import Photos
import SMBClient
import XCTest

/// What goes wrong while backing up: whose fault it is, what waits, and that a problem that passes never gives a photo up.
final class BackupTroubleTests: XCTestCase {
    private func photos(_ code: Int, under: NSError? = nil) -> NSError {
        NSError(domain: PHPhotosErrorDomain, code: code, userInfo: under.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }

    // MARK: - reading a photo

    func testAnOriginalThatDidNotComeFromICloudIsNoFaultOfThePhoto() {
        let cloud: [Error] = [photos(3164), photos(3169), URLError(.notConnectedToInternet), NSError(domain: "CloudPhotoLibraryErrorDomain", code: 1006),
                              NSError(domain: "CKErrorDomain", code: 4), photos(-1, under: NSError(domain: "CloudPhotoLibraryErrorDomain", code: 81)),
                              photos(-1, under: photos(-1, under: URLError(.timedOut) as NSError))]
        for error in cloud {
            XCTAssertEqual(BackupReadProblem.of(error, mayLoad: true), .cloud, "\(error)")
        }

        // without a network it may use only what lies on the iPhone can be read, whatever Photos says
        XCTAssertEqual(BackupReadProblem.of(photos(3303), mayLoad: false), .cloud)
    }

    func testAnIPhoneWithoutRoomIsNoFaultOfThePhoto() {
        let full: [Error] = [CocoaError(.fileWriteOutOfSpace), POSIXError(.ENOSPC), photos(3305), photos(-1, under: POSIXError(.ENOSPC) as NSError)]
        for error in full {
            XCTAssertEqual(BackupReadProblem.of(error, mayLoad: true), .space, "\(error)")
            XCTAssertEqual(BackupReadProblem.of(error, mayLoad: false), .space, "\(error)")
            XCTAssertEqual(BackupReadProblem.ofCopy(error), .space, "\(error)")
        }
    }

    func testReadingThatWasEndedIsNoFaultOfThePhoto() {
        for error in [CancellationError(), CocoaError(.userCancelled), photos(3072), photos(3301), photos(3311)] as [Error] {
            XCTAssertEqual(BackupReadProblem.of(error, mayLoad: true), .stopped, "\(error)")
        }

        XCTAssertEqual(BackupReadProblem.ofCopy(CocoaError(.fileWriteUnknown)), .stopped, "the photo was read, its copy could not be written")
        XCTAssertNil(BackupReadProblem.stopped.text)
    }

    func testOnlyWhatIsLeftMayLieWithThePhoto() {
        let unknown = NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "The operation couldn’t be completed."])
        for error in [photos(3302), photos(3303), unknown] {
            let problem = BackupReadProblem.of(error, mayLoad: true)
            XCTAssertEqual(problem, .file, "\(error)")
            XCTAssertFalse(problem.text?.contains("operation") ?? true, "never the sentence of the system")
        }
    }

    func testOnlyOverWiFiMeansTheWayFromICloudToo() {
        XCTAssertFalse(BackupReading.mayLoad(wifiOnly: true, metered: true))
        XCTAssertTrue(BackupReading.mayLoad(wifiOnly: true, metered: false))
        XCTAssertTrue(BackupReading.mayLoad(wifiOnly: false, metered: true))
        XCTAssertTrue(BackupReading.mayLoad(wifiOnly: false, metered: false))
    }

    // MARK: - what waits

    func testAPhotoThatWouldNotGoWaitsLongerEachTime() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var rests = BackupRests()
        XCTAssertNil(rests.rest(of: "a", now: now))
        for wait in [5, 15, 60, 60] as [TimeInterval] {
            rests.rest("a", reason: "x", now: now)
            XCTAssertEqual(rests.rest(of: "a", now: now)?.until, now + wait * 60)
            XCTAssertEqual(rests.rest(of: "a", now: now)?.reason, "x")
            XCTAssertNil(rests.rest(of: "a", now: now + wait * 60), "its turn")
        }

        XCTAssertNil(rests.rest(of: "b", now: now))
        rests.clear("a")
        XCTAssertNil(rests.rest(of: "a", now: now))
        rests.rest("a", reason: nil, now: now)
        XCTAssertEqual(rests.rest(of: "a", now: now)?.until, now + 5 * 60, "from the start again")
        rests.clear()
        XCTAssertNil(rests.rest(of: "a", now: now))
    }

    func testAFailureCountsAgainstAPhotoOnlyWhenAnotherOneWent() {
        var doubts = BackupDoubts()
        XCTAssertFalse(doubts.add("a", reason: "x"))
        XCTAssertFalse(doubts.add("a", reason: "y"), "the same photo again says nothing about the others")
        XCTAssertFalse(doubts.add("b", reason: nil))
        XCTAssertEqual(doubts.settle(after: "c"), ["a": "y"], "a reason of nil never counts")
        XCTAssertTrue(doubts.settle(after: "c").isEmpty, "once")

        XCTAssertFalse(doubts.add("a", reason: "x"))
        XCTAssertTrue(doubts.settle(after: "a").isEmpty, "it went itself")
        XCTAssertFalse(doubts.add("a", reason: "x"))
        doubts.clear()
        XCTAssertTrue(doubts.settle(after: "c").isEmpty)
    }

    /// Hundreds of photos that fail one after the other – a NAS that answers every file with an error, a library that does not open – give none of them up.
    func testAProblemOfEverythingGivesNoPhotoUp() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = BackupLedger(folder: folder, build: "1")
        var doubts = BackupDoubts()
        var pauses = 0
        for index in 0..<300 {
            if doubts.add("photo \(index)", reason: "x") {
                pauses += 1
            }
        }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        ledger.fail(doubts.settle(after: "photo 300"), now: now)
        XCTAssertEqual(pauses, 100, "every third one pauses the target")
        XCTAssertTrue(ledger.givenUp(now: now).isEmpty)
        XCTAssertTrue((0..<300).allSatisfy { ledger.standing(of: "photo \($0)", now: now + 10 * 60) == .due }, "one of their tries at most")
    }

    /// Some damaged photos all over a library: they are given up on after their tries, and never hold up the others.
    func testDamagedPhotosAmongTheOthersPauseNothing() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = BackupLedger(folder: folder, build: "1")
        let library = (0..<40).map { "photo \($0)" }
        let damaged = Set(stride(from: 0, to: 40, by: 4).map { library[$0] })
        var doubts = BackupDoubts()
        var pauses = 0
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        for round in 0..<4 {
            // the damaged ones come first when they have their turn again, then a photo taken since
            for asset in library + ["new \(round)"] where !ledger.isDone(asset: asset) && ledger.standing(of: asset, now: now) == .due {
                if damaged.contains(asset) {
                    pauses += doubts.add(asset, reason: "x", known: ledger.hasFailed(asset)) ? 1 : 0
                } else {
                    ledger.markAsset(asset)
                    ledger.fail(doubts.settle(after: asset), now: now)
                }
            }

            now += 2 * 60 * 60
        }

        XCTAssertEqual(pauses, 0)
        XCTAssertEqual(Set(ledger.givenUp(now: now).keys), damaged)
        XCTAssertEqual(ledger.doneAssets, 34)
    }

    /// Three long videos on a full iPhone, the newest photos of all: each round ends with the pause after the third one, and before the next round the app is
    /// opened, which forgets all rests.
    func testPhotosThatNeverGoDoNotHoldUpTheOthers() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = BackupLedger(folder: folder, build: "1")
        let library = (0..<40).map { "photo \($0)" }
        let videos = Set(library.prefix(3))
        var doubts = BackupDoubts()
        var rests = BackupRests()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<5 {
            rests.clear()
            loop: while true {
                let due = library.filter { !ledger.isDone(asset: $0) && rests.rest(of: $0, now: now) == nil }
                let batch = BackupOrder.next(due: due, stumbled: ledger.stumbled, limit: 8)
                guard !batch.isEmpty else { break }
                for photo in batch {
                    guard videos.contains(photo) else {
                        _ = doubts.settle(after: photo)
                        ledger.markAsset(photo)
                        continue
                    }

                    ledger.stumble(photo)
                    rests.rest(photo, reason: BackupReadProblem.space.text, now: now)
                    if doubts.add(photo, reason: nil) {
                        break loop
                    }
                }
            }

            now += 10 * 60
        }

        XCTAssertEqual(ledger.doneAssets, 37, "everything but the three")
        XCTAssertTrue(ledger.givenUp(now: now).isEmpty, "and those are not given up on: there may be room again")
    }

    // MARK: - the NAS

    func testTheCodesOfANASAreUnderstood() {
        let expected: [NASError.Kind: [UInt32]] = [
            .full: [0xC000_007F, 0xC000_0044],
            .readOnly: [0xC000_0022, 0xC000_00A2],
            .signIn: [0xC000_006D, 0xC000_006A, 0xC000_006E, 0xC000_0071, 0xC000_0072, 0xC000_0234],
            .notFound: [0xC000_00CC, 0xC000_0034, 0xC000_003A],
            .sessionLost: [0xC000_0203, 0xC000_035C, 0xC000_0128, 0xC000_00C9, 0xC000_00B5, 0x0005_0002],
            .unreachable: [0xC000_0236, 0xC000_00BE],
            .other: [0xC000_0001, 0xC000_0035, 0xC000_0043],
        ]
        for (kind, codes) in expected {
            for code in codes {
                XCTAssertEqual(NASError.kind(status: code), kind, String(code, radix: 16))
            }
        }
    }

    func testWhatTheNetworkSaysAboutANAS() {
        func kind(_ error: Error) -> NASError.Kind { NASError.from(error).kind }
        // an answer of the NAS: its code stands in the header (64 bytes, the status after the first eight)
        let full = ErrorResponse(data: Data(count: 8) + Data([0x7F, 0x00, 0x00, 0xC0]) + Data(count: 60))
        XCTAssertEqual(kind(full), .full, "\(full)")
        XCTAssertEqual(kind(ConnectionError.disconnected), .sessionLost)
        XCTAssertEqual(kind(ConnectionError.cancelled), .unreachable)
        XCTAssertEqual(kind(NWError.posix(.ECONNRESET)), .sessionLost)
        XCTAssertEqual(kind(NWError.posix(.ENOTCONN)), .sessionLost)
        XCTAssertEqual(kind(NWError.posix(.ECONNREFUSED)), .unreachable)
        XCTAssertEqual(kind(NWError.posix(.EHOSTUNREACH)), .unreachable)
        XCTAssertEqual(kind(NWError.dns(-65554)), .unreachable, "nas.local away from home")
        XCTAssertEqual(kind(TimeLimit.Passed()), .unreachable, "it stopped answering")
        XCTAssertEqual(kind(CocoaError(.fileReadUnknown)), .other)
        XCTAssertEqual(kind(NASError(kind: .full)), .full)

        // iOS refuses the local network: the person has to allow it, and is told where
        let refused = NASError.from(NWError.dns(-65570))
        XCTAssertEqual(refused.kind, .unreachable)
        XCTAssertNotEqual(refused.localizedDescription, NASError(kind: .unreachable).localizedDescription)
    }

    /// Behind an IP address, or a name the router knows, the error itself does not say that iOS refuses the local network: the person looked for the NAS.
    func testANASBehindAnAddressSaysThatTheLocalNetworkIsNotAllowed() async {
        let hint = NASError.from(NWError.dns(-65570)).localizedDescription
        for error in [NWError.posix(.ENETDOWN), .posix(.EHOSTUNREACH), .dns(-65554)] {
            XCTAssertEqual(NASError.from(error, localNetworkDenied: true).localizedDescription, hint, "\(error)")
            XCTAssertNil(NASError.from(error, localNetworkDenied: false).message, "\(error)")
            XCTAssertEqual(NASError.from(error, localNetworkDenied: true).reaction(repeated: false), .pause, "it goes on once it is allowed")
        }

        // a NAS that answered was reached, whatever it said
        XCTAssertNil(NASError.from(NASError(kind: .full), localNetworkDenied: true).message)
        XCTAssertNil(NASError.from(ConnectionError.disconnected, localNetworkDenied: true).message)

        // nobody answers at this port of the simulator itself: that is no refusal of iOS
        let problem = await LocalNetwork.problem(ConnectionError.cancelled, at: ("127.0.0.1", 9))
        XCTAssertEqual(problem.kind, .unreachable)
        XCTAssertNil(problem.message)
    }

    func testWhatAFailedFileMeansForTheRest() {
        func reactions(_ kind: NASError.Kind) -> [NASError.Reaction] { [false, true].map(NASError(kind: kind).reaction(repeated:)) }
        XCTAssertEqual(reactions(.full), [.stop, .stop], "a full NAS stops the target, it gives no photo up")
        XCTAssertEqual(reactions(.readOnly), [.stop, .stop])
        XCTAssertEqual(reactions(.signIn), [.stop, .stop])
        XCTAssertEqual(reactions(.sessionLost), [.again, .pause], "the NAS restarted: the same file over a new connection")
        XCTAssertEqual(reactions(.notFound), [.again, .stop], "the folder of the month was sorted away meanwhile: made anew")
        XCTAssertEqual(reactions(.unreachable), [.pause, .pause])
        XCTAssertEqual(reactions(.other), [.next, .next])
        XCTAssertTrue([NASError.Kind.full, .readOnly, .signIn, .notFound].allSatisfy { NASError(kind: $0).stops })
        XCTAssertFalse([NASError.Kind.sessionLost, .unreachable, .other].contains { NASError(kind: $0).stops })
    }

    /// Somebody made room on the NAS: nothing in the app tells it, so it has to try. A password is tried no second time – some of them lock the account.
    func testAFullNASIsTriedAgainAWrongPasswordIsNot() {
        XCTAssertTrue(NASError.Kind.full.isTriedAgainWhenOpened)
        XCTAssertFalse([NASError.Kind.signIn, .readOnly, .notFound].contains { $0.isTriedAgainWhenOpened })
        XCTAssertNil(BackupStop.whenTriedAgain(NASError(kind: .full).stop))
        for kind in [NASError.Kind.signIn, .readOnly, .notFound] {
            let stop = NASError(kind: kind).stop
            XCTAssertEqual(BackupStop.whenTriedAgain(stop), stop)
            XCTAssertEqual(stop.reason, NASError(kind: kind).localizedDescription)
        }
    }

    // MARK: - the time limit

    func testWorkThatSaysNothingIsGivenUpOn() async {
        let stopped = expectation(description: "what the work waits for is ended")
        do {
            _ = try await TimeLimit.run(quiet: .milliseconds(200), stop: { stopped.fulfill() }) { _ in
                try await Task.sleep(for: .seconds(5))
                return 1
            }
            XCTFail("it waited for ever")
        } catch {
            XCTAssertTrue(error is TimeLimit.Passed, "\(error)")
        }

        await fulfillment(of: [stopped], timeout: 2)
    }

    func testWorkThatMovesMayTakeLongerThanTheLimit() async throws {
        let result = try await TimeLimit.run(quiet: .seconds(2), stop: { XCTFail("it moved all the time") }) { pulse in
            for _ in 0..<6 {
                try await Task.sleep(for: .milliseconds(500))
                pulse()
            }
            return "whole"
        }
        XCTAssertEqual(result, "whole")
    }

    func testTheErrorOfTheWorkComesThrough() async {
        do {
            try await TimeLimit.run(quiet: .seconds(5), stop: { XCTFail("it ended by itself") }) { _ in throw NASError(kind: .full) }
            XCTFail("no error")
        } catch {
            XCTAssertEqual((error as? NASError)?.kind, .full)
        }
    }

    /// Broken off halfway a file would stay on the NAS under its hidden name.
    func testACancelledCallerStillWaitsForTheWork() async throws {
        let task = Task {
            try await TimeLimit.run(quiet: .seconds(5), stop: {}) { _ in
                try await Task.sleep(for: .milliseconds(300))
                return "whole"
            }
        }
        task.cancel()
        let result = try await task.value
        XCTAssertEqual(result, "whole")
    }
}
