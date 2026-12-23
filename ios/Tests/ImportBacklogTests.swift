import MatKit
import XCTest
@testable import MatPhoto

/// The review of a large backlog (MatPhoto docs/APP-API.md): headings, the time left, Live Photos as one file, any album as the place of a group, the result –
/// and that nobody's decision goes over somebody else's (`version`).
final class ImportBacklogTests: XCTestCase {
    private static func review(version: String = "v1", name: String = "Gardasee", state: String = "review", more: String = "", fate: String = "",
                               album: String = "") -> String {
        """
        {"token":"t","state":"\(state)","version":"\(version)","total":3,"done":3,"imported":0,"skipped":0,"failed":0,
         "target":{"library":"1","folder":"","yearFolders":false},"inbox":true,"canSkip":true,"waiting":0,
         "groups":[
           {"id":"5","position":1,"name":"\(name)","reason":"trip","include":true,"itemCount":2,"fate":"import"\(album),
            "items":[{"id":"1","fileName":"IMG_1.HEIC","live":true\(fate)},{"id":"2","fileName":"IMG_2.JPG","live":false}]},
           {"id":"7","position":2,"name":"August 2026","reason":"month","include":true,"itemCount":1,"fate":"import","items":[{"id":"3","fileName":"IMG_3.JPG","live":false}]}],
         "albumChoices":[{"id":"11","library":"1","path":"2026/Urlaub","name":"Urlaub"},{"id":"12","library":"1","path":"Oma","name":"Oma","recent":true}],
         "duplicates":[],"unreadable":[]\(more)}
        """
    }

    private static let conflict = #"{"message":"Der Import wurde inzwischen geändert.","field":"version"}"#

    override func setUp() {
        StubServer.reset()
        MainActor.assumeIsolated {
            ImportUnsaved.shared.forget("t")
            ImportUnsaved.shared.notice = nil
        }
    }

    override func tearDown() { StubServer.reset() }

    @MainActor
    private func opened() async -> ImportReview {
        StubServer.answers["GET import/t"] = Self.review()
        let review = ImportReview(token: "t", api: StubServer.api, targets: [.init(id: "1", name: "Familie")])
        await review.refresh()
        review.pageShown("review")
        return review
    }

    // MARK: - headings and time

    func testTheGroupsStandUnderTheirHeadings() {
        func group(_ id: String, _ reason: String?) -> ImportGroup {
            ImportGroup(id: id, position: 1, name: id, startDate: nil, endDate: nil, place: nil, reason: reason, reasonText: nil, include: true, existingAlbum: nil,
                        itemCount: 0, items: [], fate: nil)
        }

        let parts = ImportHeading.parts(of: [group("a", "screenshots"), group("b", "month"), group("c", "trip"), group("d", "day"), group("e", "trip"), group("f", "folder")])
        XCTAssertEqual(parts.map(\.heading), [.trips, .days, .everyday, .screenshots, .others])
        XCTAssertEqual(parts.first?.groups.map(\.id), ["c", "e"], "in the order of MatPhoto")
        // an older MatPhoto names other reasons: one list as before
        let old = ImportHeading.parts(of: [group("a", "time"), group("b", nil), group("c", "screenshots")])
        XCTAssertEqual(old.count, 1)
        XCTAssertNil(old[0].heading)
        XCTAssertEqual(old[0].groups.map(\.id), ["a", "b", "c"])
        XCTAssertTrue(ImportHeading.parts(of: []).isEmpty)
    }

    func testTheTimeLeftIsMeasured() throws {
        var pace = ImportPace()
        let start = Date(timeIntervalSince1970: 0)
        pace.heard(done: 0, at: start)
        pace.heard(done: 10, at: start.addingTimeInterval(4))
        XCTAssertNil(pace.left(total: 100), "too early to say")
        pace.heard(done: 100, at: start.addingTimeInterval(40))
        XCTAssertEqual(try XCTUnwrap(pace.left(total: 300)), 80, accuracy: 0.1)
        XCTAssertNil(pace.left(total: 100), "nothing is left")
        // it reckons with the last minutes
        pace.heard(done: 200, at: start.addingTimeInterval(400))
        pace.heard(done: 300, at: start.addingTimeInterval(600))
        XCTAssertEqual(try XCTUnwrap(pace.left(total: 400)), 200, accuracy: 0.1)
        // another run begins anew
        pace.heard(done: 1, at: start.addingTimeInterval(700))
        XCTAssertNil(pace.left(total: 400))
    }

    /// A long review: the menu "Move to" shows the groups beside the one of the files.
    @MainActor
    func testTheMenuShowsTheGroupsNearby() {
        let groups = (0 ..< 100).map { (number: Int) in
            ImportGroup(id: "\(number)", position: number, name: "\(number)", startDate: nil, endDate: nil, place: nil, reason: nil, reasonText: nil, include: true,
                        existingAlbum: nil, itemCount: 0, items: [], fate: nil)
        }
        XCTAssertEqual(ImportMoveMenu.near(groups, to: "50").map(\.id), (44 ... 56).filter { $0 != 50 }.map { "\($0)" })
        XCTAssertEqual(ImportMoveMenu.near(groups, to: "99").last?.id, "98")
        XCTAssertEqual(ImportMoveMenu.near(groups, to: "0").first?.id, "1")
        XCTAssertEqual(ImportMoveMenu.near(Array(groups.prefix(3)), to: "1").map(\.id), ["0", "2"])
    }

    // MARK: - Live Photos

    @MainActor
    func testALivePhotoIsOneFile() async throws {
        let review = await opened()
        let group = try XCTUnwrap(review.group("5"))
        XCTAssertEqual(group.items.map { $0.live == true }, [true, false])
        XCTAssertTrue(group.details.contains(String(localized: "\(2) photos")), group.details)
        let older = try JSONDecoder().decode(ImportItem.self, from: Data(#"{"id":"1","fileName":"IMG.HEIC"}"#.utf8))
        XCTAssertNil(older.live)
    }

    // MARK: - version

    @MainActor
    func testTheVersionGoesBackWithEveryChange() async throws {
        let review = await opened()
        StubServer.answers["POST import/t/decide"] = Self.review(version: "v2", name: "Riva")
        StubServer.answers["POST import/t/move"] = Self.review(version: "v3", name: "Riva")
        StubServer.answers["POST import/t/merge"] = Self.review(version: "v4", name: "Riva")
        review.setName("Riva", of: "5")
        let moved = await review.move(["1"], to: "7")
        XCTAssertTrue(moved)
        XCTAssertEqual(StubServer.asked("POST import/t/decide").last?.json?["version"] as? String, "v1")
        XCTAssertEqual(StubServer.asked("POST import/t/move").last?.json?["version"] as? String, "v2")
        await review.merge("7", into: "5")
        XCTAssertEqual(StubServer.asked("POST import/t/merge").last?.json?["version"] as? String, "v3")
    }

    /// Changed in the web meanwhile: the review as it is now, one sentence, and nothing of what was typed here is left half.
    @MainActor
    func testSomebodyElseChangedIt() async throws {
        let review = await opened()
        review.setName("Hier", of: "5")
        review.apply(.skip, to: ["2"])
        StubServer.answers["GET import/t"] = Self.review(version: "v9", name: "Im Web")
        StubServer.refusals = ["POST import/t/decide": (409, Self.conflict)]
        let saved = await review.flush()
        XCTAssertFalse(saved)
        XCTAssertEqual(review.failure, ImportReview.changedElsewhere)
        XCTAssertEqual(review.group("5")?.name, "Im Web")
        XCTAssertEqual(review.group("5")?.items.map(\.fate), [nil, nil])
        XCTAssertFalse(review.edited)
        XCTAssertNil(ImportUnsaved.shared.kept("t"))

        // and goes on from there
        StubServer.refusals = [:]
        StubServer.answers["POST import/t/decide"] = Self.review(version: "v10", name: "Neu")
        review.setName("Neu", of: "5")
        await review.flush()
        XCTAssertEqual(StubServer.asked("POST import/t/decide").last?.json?["version"] as? String, "v9")
    }

    /// Reading the review again while edits wait does not make them fit the newer one: MatPhoto has to refuse them.
    @MainActor
    func testEditsKeepTheVersionTheyWereMadeOn() async throws {
        let review = await opened()
        review.setName("Hier", of: "5")
        StubServer.answers["GET import/t"] = Self.review(version: "v9", name: "Im Web")
        await review.refresh()
        XCTAssertEqual(review.group("5")?.name, "Hier")
        StubServer.answers["POST import/t/decide"] = Self.review(version: "v10")
        await review.flush()
        XCTAssertEqual(StubServer.asked("POST import/t/decide").last?.json?["version"] as? String, "v1")
    }

    /// The save arrived and its answer got lost: the next one is refused because of our own change, and goes on instead of throwing the edits away.
    @MainActor
    func testAnOwnSaveWhoseAnswerGotLostIsNoConflict() async throws {
        let review = await opened()
        var saves = 0
        StubServer.handler = { request in
            switch request.route {
            case "POST import/t/decide":
                saves += 1
                switch saves {
                case 1: return .lost(.networkConnectionLost)
                case 2: return .text(Self.conflict, status: 409)
                default: return .text(Self.review(version: "v3", name: "Riva", fate: #","fate":"skip""#))
                }
            case "GET import/t": return saves == 0 ? nil : .text(Self.review(version: "v2", name: "Riva"))
            default: return nil
            }
        }
        review.setName("Riva", of: "5")
        let first = await review.flush()
        XCTAssertFalse(first)
        review.failure = nil
        review.apply(.skip, to: ["1"])
        let second = await review.flush()
        XCTAssertTrue(second)
        XCTAssertNil(review.failure)
        XCTAssertEqual(StubServer.asked("POST import/t/decide").map { $0.json?["version"] as? String }, ["v1", "v1", "v2"])
        XCTAssertEqual(review.group("5")?.items.first?.fate, "skip")
    }

    /// "Import" over a review somebody else changed imports nothing the person did not see.
    @MainActor
    func testTheStartOfAChangedReviewShowsItFirst() async throws {
        let review = await opened()
        StubServer.answers["GET import/t"] = Self.review(version: "v9", name: "Im Web")
        StubServer.refusals = ["POST import/t/decide": (409, Self.conflict)]
        review.start()
        await eventually("it is said") { review.failure == ImportReview.changedElsewhere && !review.busy }
        XCTAssertEqual(review.group("5")?.name, "Im Web")
        XCTAssertEqual(StubServer.asked("POST import/t/decide").count, 1)
    }

    /// Left already: the page that stays says it, and nothing is kept.
    @MainActor
    func testAChangedReviewThatWasLeft() async throws {
        let review = await opened()
        review.pageGone("review")
        review.setName("Hier", of: "5")
        StubServer.answers["GET import/t"] = Self.review(version: "v9", name: "Im Web")
        StubServer.refusals = ["POST import/t/decide": (409, Self.conflict)]
        await review.flush()
        XCTAssertEqual(ImportUnsaved.shared.notice, .init(message: ImportReview.changedElsewhere, kept: false))
        XCTAssertNil(ImportUnsaved.shared.kept("t"))
    }

    /// An older MatPhoto names no version: nothing of it is sent, and its 409 is what it was ("no longer in review").
    @MainActor
    func testAnOlderMatPhotoGetsNoVersion() async throws {
        let old = Self.review().replacingOccurrences(of: #""version":"v1","#, with: "").replacingOccurrences(of: #","yearFolders":false"#, with: "")
        StubServer.answers = ["GET import/t": old, "POST import/t/decide": old]
        let review = ImportReview(token: "t", api: StubServer.api, targets: [.init(id: "1", name: "Familie")])
        await review.refresh()
        XCTAssertFalse(review.takesAnyAlbum)
        XCTAssertNil(review.targetYears)
        review.setName("Riva", of: "5")
        await review.flush()
        let sent = try XCTUnwrap(StubServer.asked("POST import/t/decide").last?.json)
        XCTAssertNil(sent["version"])
        XCTAssertNil((sent["target"] as? [String: Any])?["yearFolders"])
        XCTAssertFalse(ImportReview.isChangedElsewhere(MatAPIError(status: 409, message: "x")))
    }

    // MARK: - any album

    private func sentGroup(_ index: Int = 0) -> [String: Any]? {
        (StubServer.asked("POST import/t/decide").last?.json?["groups"] as? [[String: Any]])?[index]
    }

    @MainActor
    func testAGroupGoesIntoAnyAlbum() async throws {
        let review = await opened()
        XCTAssertTrue(review.takesAnyAlbum)
        XCTAssertEqual(review.nearAlbums.map(\.id), ["11"])
        XCTAssertEqual(review.recentAlbums.map(\.id), ["12"])
        StubServer.answers["GET libraries/1/albums"] = #"[{"path":"2019/Italien","photoCount":20},{"path":"Oma","photoCount":3}]"#
        StubServer.answers["POST import/t/decide"] = Self.review(version: "v2", album: #","existingAlbum":{"id":"40","library":"1","path":"2019/Italien"}"#)
        let albums = [AlbumEntry(library: "1", path: "2019/Italien", photoCount: 20), AlbumEntry(library: "1", path: "Oma", photoCount: 3)]

        await review.setAlbum(path: "2019/Italien", among: albums, of: "5")
        XCTAssertEqual(review.albumText(of: try XCTUnwrap(review.group("5"))), "2019/Italien")
        await review.flush()
        XCTAssertEqual(sentGroup()?["existingAlbum"] as? [String: String], ["library": "1", "path": "2019/Italien"])
        XCTAssertEqual(review.group("5")?.existingAlbum?.id, "40", "as MatPhoto names it")

        // one it offers goes by its id
        await review.setAlbum(path: "Oma", among: albums, of: "5")
        await review.flush()
        XCTAssertEqual(sentGroup()?["existingAlbum"] as? String, "12")

        // a new name: the group is called so and makes it
        await review.setAlbum(path: "Riva 2026", among: albums, of: "5")
        XCTAssertNil(review.group("5")?.existingAlbum)
        XCTAssertEqual(review.group("5")?.name, "Riva 2026")
        XCTAssertTrue(StubServer.requests.allSatisfy { !$0.route.hasPrefix("POST libraries") })
    }

    /// "Move to" into an album that is there: a group of its own that goes there, and the next files join it.
    @MainActor
    func testFilesMoveIntoAnAlbumThatIsThere() async throws {
        let review = await opened()
        func answer(_ version: String, _ album: String, _ ids: [String]) -> String {
            let items = ids.map { #"{"id":"\#($0)","fileName":"IMG_\#($0).JPG","live":false}"# }.joined(separator: ",")
            let rest = ["1", "2"].filter { !ids.contains($0) }.map { #"{"id":"\#($0)","fileName":"IMG_\#($0).JPG","live":false}"# }.joined(separator: ",")
            return """
            {"token":"t","state":"review","version":"\(version)","total":3,"done":3,"imported":0,"skipped":0,"failed":0,"canSkip":true,"target":{"library":"1","folder":""},
             "groups":[{"id":"5","name":"Gardasee","include":true,"itemCount":1,"fate":"import","items":[\(rest)]},
                       {"id":"9","name":"Italien","include":true,"itemCount":1,"fate":"import"\(album),"items":[\(items)]}],"albumChoices":[]}
            """
        }
        let place = #","existingAlbum":{"id":"40","library":"1","path":"2019/Italien"}"#
        StubServer.answers["POST import/t/move"] = answer("v2", "", ["1"])
        StubServer.answers["POST import/t/decide"] = answer("v3", place, ["1"])
        let albums = [AlbumEntry(library: "1", path: "2019/Italien", photoCount: 20)]
        let first = await review.move(["1"], toAlbum: "2019/Italien", among: albums)
        XCTAssertTrue(first)
        XCTAssertEqual(StubServer.asked("POST import/t/move").last?.json?["name"] as? String, "Italien")
        XCTAssertEqual(sentGroup(1)?["existingAlbum"] as? [String: String], ["library": "1", "path": "2019/Italien"])

        StubServer.answers["POST import/t/move"] = answer("v4", place, ["1", "2"])
        let second = await review.move(["2"], toAlbum: "2019/Italien", among: albums)
        XCTAssertTrue(second)
        XCTAssertEqual(StubServer.asked("POST import/t/move").last?.json?["group"] as? String, "9")
        XCTAssertEqual(StubServer.asked("POST import/t/decide").count, 1)
    }

    /// Year folders: sent as they are, changed by the switch.
    @MainActor
    func testTheYearFoldersAreSent() async throws {
        let review = await opened()
        XCTAssertEqual(review.targetYears, false)
        review.setTargetYears(false)
        XCTAssertFalse(review.edited)
        review.setTargetYears(true)
        XCTAssertTrue(review.edited)
        StubServer.answers["POST import/t/decide"] = Self.review(version: "v2")
        await review.flush()
        XCTAssertEqual((StubServer.asked("POST import/t/decide").last?.json?["target"] as? [String: Any])?["yearFolders"] as? Bool, true)
    }

    // MARK: - the result

    func testTheResultNamesTheAlbumsAndTheFailures() throws {
        let run = try JSONDecoder().decode(ImportRun.self, from: Data(Self.review(state: "done", more: #"""
        ,"albums":[{"library":"1","path":"2026/Gardasee","name":"Gardasee","count":2,"cover":"1"},{"library":"1","path":"","name":"Familie","count":1,"cover":null}],
        "failures":[{"id":"3","fileName":"IMG_3.JPG","error":"Kein Platz mehr."}]
        """#).utf8))
        XCTAssertEqual(run.albums?.map(\.name), ["Gardasee", "Familie"])
        XCTAssertEqual(run.albums?.first?.cover, "1")
        XCTAssertEqual(run.failures?.first?.error, "Kein Platz mehr.")
        let older = try JSONDecoder().decode(ImportRun.self, from: Data(#"{"token":"t","state":"done","total":1,"done":1,"imported":1,"skipped":0,"failed":0,"groups":[]}"#.utf8))
        XCTAssertNil(older.albums)
        XCTAssertNil(older.failures)
    }
}
