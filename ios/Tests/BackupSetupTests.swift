import MatKit
@testable import MatPhoto
import XCTest

/// What the person sets for this iPhone in a MatPhoto: kept only when MatPhoto agrees, and nothing sent that it always refuses.
final class BackupSetupTests: XCTestCase {
    private let target = BackupTarget(connectionID: "c", library: "7")
    private let device = #"{"id":"3","name":"iPhone","library":"7","folder":"Imports/Backup Anna iPhone","counts":{},"autoSort":false}"#

    override func setUp() { StubServer.reset() }
    override func tearDown() { StubServer.reset() }

    private func api(_ server: AnyClass = StubServer.self) -> PhotoAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [server]
        let session = URLSession(configuration: configuration)
        return PhotoAPI(client: MatClient(baseURL: URL(string: "https://photo.test/api/apps/v1")!, token: "x", session: session))
    }

    // MARK: - a library as a target

    @MainActor
    private func keep(knew: Bool = false, api: PhotoAPI) async -> (outcome: BackupSetup.Outcome, saved: [BackupTarget]) {
        var saved: [BackupTarget] = []
        let outcome = await BackupSetup.keep(target, knew: knew, api: api) { saved.append($0) }
        return (outcome, saved)
    }

    /// A library without an import folder was offered as a target, kept, and stopped before its first photo.
    @MainActor
    func testALibraryMatPhotoDoesNotTakeIsNoTarget() async {
        StubServer.refusals["PUT backup/device"] = (409, #"{"error":"conflict","message":"Diese Bibliothek hat keinen Importordner."}"#)
        let refused = await keep(api: api())
        XCTAssertEqual(refused.outcome, .refused("Diese Bibliothek hat keinen Importordner."))
        XCTAssertTrue(refused.saved.isEmpty)
        XCTAssertEqual(StubServer.requests.first?.json?["library"] as? String, "7")

        // another library for a target there is: the one before stays
        let moved = await keep(knew: true, api: api())
        XCTAssertEqual(moved.outcome, refused.outcome)
        XCTAssertTrue(moved.saved.isEmpty)

        StubServer.refusals["PUT backup/device"] = (403, "")
        guard case (.refused, let saved) = await keep(api: api()) else { return XCTFail("this account may not write there") }
        XCTAssertTrue(saved.isEmpty)
    }

    @MainActor
    func testALibraryMatPhotoTakesIsKept() async {
        StubServer.answers["PUT backup/device"] = device
        let kept = await keep(api: api())
        XCTAssertEqual(kept.outcome, .kept)
        XCTAssertEqual(kept.saved, [target])
    }

    /// Out of reach nobody says no: the backup asks again by itself.
    @MainActor
    func testWithoutAnAnswerOfMatPhotoTheTargetIsKept() async {
        let offline = await keep(api: api(NoServer.self))
        XCTAssertEqual(offline.outcome, .kept)
        XCTAssertEqual(offline.saved, [target])

        StubServer.refusals["PUT backup/device"] = (502, "<html></html>")
        let updating = await keep(api: api())
        XCTAssertEqual(updating.outcome, .kept)
    }

    /// The sheet was closed before the answer came.
    @MainActor
    func testWhoDoesNotWaitGetsNoTarget() async {
        StubServer.answers["PUT backup/device"] = device
        let api = api()
        let question = Task { await keep(api: api) }
        question.cancel()
        let cancelled = await question.value
        XCTAssertEqual(cancelled.outcome, .cancelled)
        XCTAssertTrue(cancelled.saved.isEmpty)
    }

    // MARK: - what went wrong, in words

    /// The switch "Auto-sort" and the share sheet showed the name of the HTTP status, or the sentence of the decoder.
    @MainActor
    func testWhatWentWrongIsSaidInOurOwnWords() async {
        func said(_ status: Int, _ body: String) async -> String? {
            StubServer.refusals["PATCH backup/device"] = (status, body)
            return await BackupSetup.setAutoSort(true, api: api())
        }

        let busy = String(localized: "The server has a problem right now. Please try again later.")
        let other = String(localized: "The server did not answer as MatPhoto does. Please try again later.")
        let gateway = await said(502, "<html></html>")
        XCTAssertEqual(gateway, busy)
        let hotspot = await said(200, "<html></html>")
        XCTAssertEqual(hotspot, other)
        let words = await said(400, #"{"message":"Das geht nicht."}"#)
        XCTAssertEqual(words, "Das geht nicht.")
        let offline = await BackupSetup.setAutoSort(true, api: api(NoServer.self))
        XCTAssertEqual(offline, String(localized: "The server cannot be reached."))

        StubServer.refusals = [:]
        StubServer.answers["PATCH backup/device"] = device
        let done = await BackupSetup.setAutoSort(true, api: api())
        XCTAssertNil(done)

        XCTAssertNil(ErrorText.of(CancellationError()), "the person did it")
        XCTAssertNil(ErrorText.of(URLError(.cancelled)))
        XCTAssertEqual(ErrorText.of(MatAPIError.from(status: 502, data: Data())), busy)
        XCTAssertEqual(ErrorText.of(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "x"))), other)
    }

    // MARK: - what MatPhoto takes

    /// A scanned picture dated 1895 in Photos was sent in full and refused, week after week. Without a date MatPhoto takes it.
    func testADateMatPhotoRefusesIsNotSent() throws {
        let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        func moment(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, in zone: TimeZone) -> String? {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return BackupFiles.moment(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)), zone: zone)
        }

        XCTAssertNil(moment(1895, 6, 1, 12, in: berlin))
        XCTAssertNil(moment(2300, 6, 1, 12, in: berlin))
        XCTAssertNil(BackupFiles.moment(nil))
        XCTAssertEqual(moment(1901, 1, 1, 12, in: berlin), "1901-01-01T12:00:00+01:00")
        XCTAssertEqual(moment(2026, 7, 14, 9, in: berlin), "2026-07-14T09:00:00+02:00")
        XCTAssertEqual(moment(2199, 12, 31, 23, in: berlin), "2199-12-31T23:00:00+01:00")

        // MatPhoto reads the year where the photo was taken: in Greenwich the next one has begun
        XCTAssertNil(moment(1900, 12, 31, 22, in: newYork))
        XCTAssertEqual(moment(2199, 12, 31, 22, in: newYork), "2199-12-31T22:00:00-05:00")
    }

    /// At the first start the backup registers the iPhone while the app asks what waits for the person: each made an id of its own, and MatPhoto had a second iPhone
    /// without a photo.
    func testThisIPhoneHasOneIDHoweverManyAskAtOnce() {
        let lock = NSLock()
        var kept: String?
        var written = 0
        let device = DeviceID(read: {
            let there = lock.withLock { kept }
            // (time for the others to look, too, before the id is there)
            Thread.sleep(forTimeInterval: 0.002)
            return there.map { .value($0) } ?? .nothing
        }, write: { id in
            lock.withLock {
                kept = id
                written += 1
            }
        })

        var ids: Set<String> = []
        DispatchQueue.concurrentPerform(iterations: 24) { _ in
            let id = device.value
            lock.withLock { _ = ids.insert(id) }
        }

        XCTAssertEqual(ids.count, 1)
        XCTAssertEqual(ids.first, kept)
        XCTAssertEqual(written, 1)
        XCTAssertEqual(DeviceID(read: { .value(kept ?? "") }, write: { _ in XCTFail("the id is there") }).value, kept, "the next start of the app")
    }

    /// The keychain that cannot be read at the moment is not an empty one: with a new id this iPhone was another one for MatPhoto, and everything went there again.
    func testAnUnreadableKeychainMakesNoNewID() {
        var answer = KeychainStore.Kept.unreadable
        let device = DeviceID(read: { answer }, write: { _ in XCTFail("the id that is there would be lost") })
        XCTAssertEqual(device.value, "")
        answer = .value("3cc6")
        XCTAssertEqual(device.value, "3cc6")
        answer = .unreadable
        XCTAssertEqual(device.value, "3cc6", "it is known by then")
    }

    /// A name of more than 120 characters stopped the backup to that MatPhoto.
    func testTheNameOfTheDeviceIsOneMatPhotoTakes() {
        XCTAssertEqual(DeviceIdentity.clean("iPhone von Anna"), "iPhone von Anna")
        XCTAssertEqual(DeviceIdentity.clean(String(repeating: "a", count: 200)).utf16.count, 120)
        XCTAssertEqual(DeviceIdentity.clean("  Annas\niPhone\u{0}  "), "Annas iPhone")
        XCTAssertEqual(DeviceIdentity.clean(" \n "), DeviceIdentity.defaultName)

        // a family is one character of 11 units: it is not cut in two
        let family = "👨‍👩‍👧‍👦"
        XCTAssertEqual(DeviceIdentity.clean(family), family)
        XCTAssertEqual(DeviceIdentity.clean(String(repeating: family, count: 20)), String(repeating: family, count: 120 / family.utf16.count))
    }
}

/// No network.
private final class NoServer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
