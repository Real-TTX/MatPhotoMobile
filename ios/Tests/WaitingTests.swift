import MatKit
import XCTest
@testable import MatPhoto

/// What waits to be sorted: how a large backlog of this device is offered, what the line above the photos and the badge say, and an older MatPhoto that knows
/// neither years nor whether it sorts by itself.
final class WaitingTests: XCTestCase {
    override func setUp() { StubServer.reset() }
    override func tearDown() { StubServer.reset() }

    private func folder(_ more: String = "", count: Int = 15500, kind: String = "device") throws -> ImportWaiting {
        try JSONDecoder().decode(ImportWaiting.self, from: Data("""
        {"library":"1","libraryName":"Familie","path":"Imports/Backup Anna iPhone","name":"Backup Anna iPhone","kind":"\(kind)","device":7,"count":\(count)\(more.isEmpty ? "" : "," + more)}
        """.utf8))
    }

    private let years = #""periods":[{"year":2023,"count":900},{"year":2026,"count":6600,"review":"r26","held":12},{"year":2024,"count":0},{"year":2025,"count":8000}]"#

    // MARK: - the plan

    func testALargeBacklogOffersItsYearsTheNewestFirst() throws {
        let plan = WaitingPlan.of(try folder(#""autoSort":false,"# + years), own: true)
        guard case let .backlog(count, periods, whole) = plan else { return XCTFail("\(plan)") }
        XCTAssertEqual(count, 15500)
        XCTAssertEqual(periods.map(\.year), [2026, 2025, 2023], "a year with nothing in it is no row")
        XCTAssertEqual(periods.first?.review, "r26")
        XCTAssertNil(whole)
    }

    func testSortingByItselfSaysHowManyAreLeft() throws {
        let plan = WaitingPlan.of(try folder(#""autoSort":true,"# + years, count: 14200), own: true)
        XCTAssertEqual(plan, .sortsItself(left: 14200, reviews: [ImportPeriod(year: 2026, count: 6600, review: "r26", held: 12)], whole: nil))
    }

    /// A review of everything, opened before the years were known: it is no year's, and stays to go on with.
    func testAReviewOfMoreThanOneYearIsARowOfItsOwn() throws {
        let plan = WaitingPlan.of(try folder(#""autoSort":false,"review":"all","# + years), own: true)
        guard case let .backlog(_, _, whole) = plan else { return XCTFail("\(plan)") }
        XCTAssertEqual(whole, "all")
        // the review of one year alone is that year's row
        let one = WaitingPlan.of(try folder(#""autoSort":false,"review":"r26","# + years), own: true)
        guard case let .backlog(_, _, none) = one else { return XCTFail("\(one)") }
        XCTAssertNil(none)
    }

    func testAnOlderMatPhotoAndOtherFoldersStayAsTheyWere() throws {
        XCTAssertEqual(WaitingPlan.of(try folder(), own: true), .whole, "no years: an older MatPhoto")
        XCTAssertEqual(WaitingPlan.of(try folder(#""autoSort":false,"# + years), own: false), .whole, "the iPhone of somebody else")
        XCTAssertNil(try folder().autoSort)
        XCTAssertNil(try folder().periods)
    }

    // MARK: - the line and the badge

    func testTheLineCountsWhatNobodySorts() throws {
        var call = WaitingCall.of([try folder(#""autoSort":false,"# + years, count: 300), try folder(count: 5, kind: "web")])
        XCTAssertEqual(call, WaitingCall(photos: 305, isReview: false, countsFiles: false))

        // MatPhoto does it by itself: nobody is called, except for a review left open
        call = WaitingCall.of([try folder(#""autoSort":true,"# + years, count: 300)])
        XCTAssertEqual(call.photos, 0)
        XCTAssertFalse(call.isShown(putOffAt: 0))
        call = WaitingCall.of([try folder(#""autoSort":true,"review":"r26","held":12,"# + years, count: 300)])
        XCTAssertEqual(call, WaitingCall(photos: 12, isReview: true, countsFiles: false))

        // folders nobody owns wait on the page only
        XCTAssertEqual(WaitingCall.of([try folder(count: 40, kind: "other")]).photos, 0)
        XCTAssertEqual(WaitingCall.of([]).photos, 0)
    }

    /// An older MatPhoto counts both files of a Live Photo: the line does not call them photos.
    func testAnOlderMatPhotoCountsFiles() throws {
        XCTAssertTrue(WaitingCall.of([try folder(count: 300)]).countsFiles)
        XCTAssertFalse(WaitingCall.of([try folder(#""autoSort":false,"# + years, count: 300)]).countsFiles)
    }

    func testNotNowHoldsUntilMoreIsWaiting() {
        var call = WaitingCall(photos: 300, isReview: false)
        XCTAssertTrue(call.isShown(putOffAt: 0))
        XCTAssertFalse(call.isShown(putOffAt: 300))
        call.photos = 301
        XCTAssertTrue(call.isShown(putOffAt: 300))
        // most of them were sorted: the next new ones are said again
        call.photos = 20
        XCTAssertEqual(call.stillPutOff(300), 20)
        XCTAssertEqual(call.stillPutOff(5), 5)
    }

    func testTheBadgeStaysShort() {
        XCTAssertNil(WaitingCall.badge(0))
        XCTAssertEqual(WaitingCall.badge(7), "7")
        XCTAssertEqual(WaitingCall.badge(999), "999")
        XCTAssertEqual(WaitingCall.badge(20_000), "999+")
    }

    @MainActor
    func testTheListRemembersWhatWasPutOff() throws {
        let list = WaitingList()
        defer { list.show([], sources: 0) }
        list.show([], sources: 0)
        let connection = Connection(id: "c", kind: .matphoto, name: "MatPhoto")
        list.show([.init(connection: connection, folder: try folder(count: 300), own: true)], sources: 1)
        XCTAssertTrue(list.isCalling)
        XCTAssertEqual(list.badge, "300")
        list.putOff()
        XCTAssertFalse(list.isCalling)
        XCTAssertNil(list.badge)
        XCTAssertEqual(WaitingList().putOffAt, 300, "over a new start")
        list.show([.init(connection: connection, folder: try folder(count: 310), own: true)], sources: 1)
        XCTAssertTrue(list.isCalling)
    }

    // MARK: - what is asked of MatPhoto

    @MainActor
    func testAYearIsSortedForItself() async throws {
        StubServer.answers = ["POST backup/sort": #"{"token":"new","reopened":false}"#, "POST import": #"{"token":"other"}"#]
        let connection = Connection(id: "c", kind: .matphoto, name: "MatPhoto")
        let row = WaitingList.Row(connection: connection, folder: try folder(#""autoSort":false,"# + years), own: true)
        let year = row.of(ImportPeriod(year: 2025, count: 8000))
        XCTAssertNil(year.review)
        XCTAssertEqual(year.title, "2025")
        XCTAssertNotEqual(year.id, row.id)
        let token = try await ImportOpenView.start(year, api: StubServer.api)
        XCTAssertEqual(token, "new")
        XCTAssertEqual(StubServer.requests.last?.json?["year"] as? Int, 2025)
        // the review left open of a year is that year's, not that of the folder
        XCTAssertEqual(row.of(ImportPeriod(year: 2026, count: 6600, review: "r26")).review, "r26")

        // an older MatPhoto is asked for all of it, without a year
        let older = WaitingList.Row(connection: connection, folder: try folder(), own: true)
        _ = try await ImportOpenView.start(older, api: StubServer.api)
        XCTAssertEqual(StubServer.requests.last?.route, "POST backup/sort")
        XCTAssertNil(StubServer.requests.last?.json?["year"])

        // another folder: a new import that moves its files
        let web = WaitingList.Row(connection: connection, folder: try folder(count: 5, kind: "web"), own: false)
        let other = try await ImportOpenView.start(web, api: StubServer.api)
        XCTAssertEqual(other, "other")
        XCTAssertEqual(StubServer.requests.last?.json?["move"] as? Bool, true)
    }

    @MainActor
    func testTheOneButtonHasMatPhotoSortByItself() async throws {
        StubServer.answers = ["PATCH backup/device": #"{"id":7,"name":"iPhone","library":"1","folder":"Imports/Backup Anna iPhone","autoSort":true}"#]
        let list = WaitingList()
        defer { list.show([], sources: 0) }
        let row = WaitingList.Row(connection: Connection(id: "c", kind: .matphoto, name: "MatPhoto"), folder: try folder(#""autoSort":false,"# + years), own: true)
        list.show([row], sources: 1)
        XCTAssertFalse(list.isSorting)
        let failure = await list.setAutoSort(true, of: row, api: StubServer.api)
        XCTAssertNil(failure)
        XCTAssertEqual(StubServer.requests.first?.json?["autoSort"] as? Bool, true)
        XCTAssertTrue(list.isSorting)
        XCTAssertNil(list.badge, "nobody has to do anything any more")

        // refused: it stays as it was, and says why
        StubServer.refusals = ["PATCH backup/device": (403, #"{"message":"Nur lesen."}"#)]
        let refusal = await list.setAutoSort(false, of: row, api: StubServer.api)
        XCTAssertEqual(refusal, "Nur lesen.")
        XCTAssertTrue(list.isSorting)
    }

    /// An older MatPhoto that sorts this device by itself says so with the device only: nobody is called for photos it will sort in half an hour.
    @MainActor
    func testAnOlderMatPhotoThatSortsByItselfCallsNobody() async throws {
        StubServer.answers = [
            "GET import/waiting": #"[{"library":"1","path":"Imports/Backup Anna iPhone","name":"Backup Anna iPhone","kind":"device","device":7,"count":4}]"#,
            "GET backup/device": #"{"id":7,"name":"iPhone","library":"1","folder":"Imports/Backup Anna iPhone","autoSort":true}"#,
        ]
        let connection = Connection(id: "c", kind: .matphoto, name: "MatPhoto")
        let rows = try await WaitingList.rows(of: connection, api: StubServer.api, backup: BackupTarget(connectionID: "c", library: "1"))
        XCTAssertEqual(rows.map(\.folder.autoSort), [true])
        XCTAssertEqual(WaitingCall.of(rows.map(\.folder)).photos, 0)
        XCTAssertEqual(WaitingPlan.of(rows[0].folder, own: true), .whole, "its row stays as it was")
    }

    // MARK: - the sheet of the line

    @MainActor
    func testTheLineOpensTheOneReviewThereIs() throws {
        let connection = Connection(id: "c", kind: .matphoto, name: "MatPhoto")
        let older = WaitingList.Row(connection: connection, folder: try folder(), own: true)
        XCTAssertEqual(WaitingSheet.only([older]), older)
        XCTAssertNil(WaitingSheet.only([older, .init(connection: connection, folder: try folder(count: 3, kind: "web"), own: false)]))
        XCTAssertNil(WaitingSheet.only([.init(connection: connection, folder: try folder(#""autoSort":false,"# + years), own: true)]), "the years are a choice")
        XCTAssertNil(WaitingSheet.only([]))
    }
}
