import MatKit
import SwiftUI
import XCTest
@testable import MatPhoto

/// What must not happen while a backlog is sorted: photos thrown away with an album they never belonged to, an import nobody saw, a number that goes to 0 because
/// a server did not answer.
final class ReviewSafetyTests: XCTestCase {
    /// Three groups: 5 (two files), 7 with `other` as its action, 9 (one file). 7 goes into the album "Oma", which MatPhoto offers.
    private static func review(version: String = "v1", other: String = #""include":true,"fate":"import""#, name: String = "Gardasee") -> String {
        """
        {"token":"t","state":"review","version":"\(version)","total":4,"done":4,"imported":0,"skipped":0,"failed":0,
         "target":{"library":"1","folder":"","yearFolders":false},"inbox":true,"canSkip":true,"waiting":0,
         "groups":[
           {"id":"5","position":1,"name":"\(name)","include":true,"itemCount":2,"fate":"import","items":[{"id":"1","fileName":"1.JPG"},{"id":"2","fileName":"2.JPG"}]},
           {"id":"7","position":2,"name":"Kram",\(other),"itemCount":1,"existingAlbum":{"id":"12","library":"1","path":"Oma"},"items":[{"id":"3","fileName":"3.JPG"}]},
           {"id":"9","position":3,"name":"Riva","include":true,"itemCount":1,"fate":"import","items":[{"id":"4","fileName":"4.JPG"}]}],
         "albumChoices":[{"id":"12","library":"1","path":"Oma","name":"Oma","recent":true}],"duplicates":[],"unreadable":[]}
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
    private func opened(_ text: String = review()) async -> ImportReview {
        StubServer.answers["GET import/t"] = text
        let review = ImportReview(token: "t", api: StubServer.api, targets: [.init(id: "1", name: "Familie")])
        await review.refresh()
        review.pageShown("review")
        return review
    }

    // MARK: - files into an album that is there

    /// A group that goes into "Oma" but is discarded, rejected or skipped takes nothing in: photos moved to "Oma" would go into the trash with it.
    @MainActor
    func testPhotosMovedIntoAnAlbumNeverShareTheFateOfADiscardedGroup() async throws {
        for other in [#""include":true,"fate":"discard""#, #""include":true,"fate":"reject""#, #""include":false,"fate":"import""#] {
            StubServer.reset()
            let review = await opened(Self.review(other: other))
            StubServer.answers["POST import/t/move"] = Self.review(version: "v2", other: other)
            StubServer.answers["POST import/t/decide"] = Self.review(version: "v3", other: other)
            await review.move(["1"], toAlbum: ImportAlbumRef(id: "12", library: "1", path: "Oma"))
            let sent = try XCTUnwrap(StubServer.asked("POST import/t/move").last?.json, other)
            XCTAssertTrue(sent["group"] is NSNull, "\(other): \(sent)")
            XCTAssertEqual(sent["name"] as? String, "Oma")
        }
    }

    /// Files of several groups, the first of them there already: the others go, too.
    @MainActor
    func testFilesOfSeveralGroupsAllReachTheAlbum() async throws {
        let review = await opened()
        StubServer.answers["POST import/t/move"] = Self.review(version: "v2")
        let moved = await review.move(["3", "4"], toAlbum: ImportAlbumRef(id: "12", library: "1", path: "Oma"))
        XCTAssertTrue(moved)
        XCTAssertEqual(StubServer.asked("POST import/t/move").last?.json?["items"] as? [String], ["4"])
        XCTAssertEqual(StubServer.asked("POST import/t/move").last?.json?["group"] as? String, "7")
        // nothing to do for those that are there
        let again = await review.move(["3"], toAlbum: ImportAlbumRef(id: "12", library: "1", path: "Oma"))
        XCTAssertTrue(again)
        XCTAssertEqual(StubServer.asked("POST import/t/move").count, 1)
    }

    /// The picker offers no folder that only holds albums (MatPhoto refuses it), and a name typed in small letters is the album that is there.
    @MainActor
    func testTheAlbumsToChooseFrom() async throws {
        let review = await opened()
        StubServer.answers["GET libraries/1/albums"] = #"[{"path":"2019/Italien","photoCount":20},{"path":"Oma","photoCount":3}]"#
        let albums = try await review.albums()
        XCTAssertEqual(Set(albums.map(\.path)), ["2019/Italien", "Oma"])
        await review.setAlbum(path: "2019/italien", among: albums, of: "5")
        XCTAssertEqual(review.group("5")?.existingAlbum?.path, "2019/Italien")
        await review.setAlbum(path: "oma", among: albums, of: "5")
        XCTAssertEqual(review.group("5")?.existingAlbum?.id, "12")
        XCTAssertFalse(StubServer.requests.contains { $0.route.hasPrefix("POST libraries") }, "no second album beside the first")
    }

    // MARK: - an import nobody saw

    /// "Import" tapped while a save is under way that MatPhoto refuses (the review was changed on another device): the review as it is now is shown, and it is
    /// not started – the person has not seen it.
    @MainActor
    func testNothingIsImportedThatSomebodyElseDecidedMeanwhile() async throws {
        let review = await opened()
        review.setName("Hier", of: "5")
        StubServer.answers["GET import/t"] = Self.review(version: "v9", other: #""include":true,"fate":"discard""#, name: "Im Web")
        StubServer.handler = { request in
            guard request.route == "POST import/t/decide" else { return nil }
            return request.json?["version"] as? String == "v9" ? .text(Self.review(version: "v10")) : .text(Self.conflict, status: 409)
        }
        StubServer.hold("POST import/t/decide")
        review.saveIfEdited()
        await eventually("the save is under way") { StubServer.asked("POST import/t/decide").count == 1 }
        review.start()
        XCTAssertTrue(review.busy)
        StubServer.release()
        await eventually("it is said") { review.failure == ImportReview.changedElsewhere && !review.busy }
        XCTAssertEqual(StubServer.asked("POST import/t/decide").compactMap { $0.json?["start"] as? Bool }, [false])
        XCTAssertEqual(review.group("5")?.name, "Im Web")

        // seen now: the next tap starts it
        review.failure = nil
        review.start()
        await eventually("it starts") { !review.busy }
        XCTAssertEqual(StubServer.asked("POST import/t/decide").last?.json?["start"] as? Bool, true)
    }

    // MARK: - a long review

    /// Files of "Clean up" come from anywhere: the menu shows the albums beside the first of them, not the first twelve of the review.
    @MainActor
    func testTheMenuBeginsAtTheFirstFile() {
        let groups = (0 ..< 400).map { (number: Int) in
            ImportGroup(id: "\(number)", position: number, name: "\(number)", startDate: nil, endDate: nil, place: nil, reason: nil, reasonText: nil, include: true,
                        existingAlbum: nil, itemCount: 0, items: [], fate: nil)
        }
        XCTAssertTrue(ImportMoveMenu.near(groups, to: nil, beside: "300").contains { $0.id == "300" })
        XCTAssertEqual(ImportMoveMenu.near(groups, to: nil, beside: "300").count, 12)
        XCTAssertEqual(ImportMoveMenu.near(groups, to: nil).first?.id, "0")
    }

    /// The question stands above the albums made: it does not wait until the person has scrolled past all of them.
    @MainActor
    func testTheQuestionIsAskedWithALongResult() async throws {
        let asked = ImportAutoSortQuestion.asked
        defer { ImportAutoSortQuestion.asked = asked }
        ImportAutoSortQuestion.asked = false
        let albums = (0 ..< 120).map { #"{"library":"1","path":"\#($0)","name":"\#($0)","count":1,"cover":null}"# }.joined(separator: ",")
        let text = #"{"token":"t","state":"done","total":120,"done":120,"imported":120,"skipped":0,"failed":0,"groups":[],"albums":[\#(albums)]}"#
        let run = try JSONDecoder().decode(ImportRun.self, from: Data(text.utf8))
        let review = ImportReview(token: "t", api: StubServer.api)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Form {
            ImportResult(review: review, run: run, library: nil, autoSort: ImportAutoSortQuestion { nil }) {}
        })
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        await eventually("the question is asked") { ImportAutoSortQuestion.asked }
    }

    // MARK: - the number that waits

    private func folder(_ json: String) throws -> ImportWaiting {
        try JSONDecoder().decode(ImportWaiting.self, from: Data(json.utf8))
    }

    /// While MatPhoto sorts by itself only the reviews left open call: not the portion it works on just now.
    func testAPortionBeingSortedCallsNobody() throws {
        let sorting = try folder(#"""
        {"library":"1","path":"Imports/A","name":"A","kind":"device","device":7,"count":9000,"held":1550,"review":"r24","autoSort":true,
         "periods":[{"year":2026,"count":5000,"held":1500},{"year":2024,"count":4000,"held":50,"review":"r24"}]}
        """#)
        XCTAssertEqual(WaitingCall.of([sorting]).photos, 50)
        // a review of everything, and a folder without years: all that is held
        let whole = try folder(#"{"library":"1","path":"Imports/A","name":"A","kind":"device","count":0,"held":80,"review":"all","periods":[{"year":2026,"count":0,"held":80}]}"#)
        XCTAssertEqual(WaitingCall.of([whole]).photos, 80)
        let web = try folder(#"{"library":"1","path":"Imports/W","name":"W","kind":"web","count":0,"held":3,"review":"w"}"#)
        XCTAssertEqual(WaitingCall.of([web]).photos, 3)
    }

    /// Which folder is the one of this iPhone could not be asked: nothing is said of this MatPhoto rather than something wrong (`rows` fails, and the list keeps
    /// what it had). Taken for the folder of another device, its 15,500 photos would have become one review.
    @MainActor
    func testTheOwnFolderIsNeverTakenForAnother() async throws {
        StubServer.answers["GET import/waiting"] = #"""
        [{"library":"1","path":"Imports/Backup iPhone","name":"Backup iPhone","kind":"device","device":7,"count":15500,"autoSort":false,"periods":[{"year":2026,"count":15500}]}]
        """#
        let connection = Connection(id: "review-safety", kind: .matphoto, name: "MatPhoto")
        let target = BackupTarget(connectionID: connection.id, library: "1")
        StubServer.refusals = ["GET backup/device": (503, #"{"message":"Gleich wieder da."}"#)]
        do {
            let rows = try await WaitingList.rows(of: connection, api: StubServer.api, backup: target)
            XCTFail("\(rows.map(\.own))")
        } catch {
            XCTAssertEqual((error as? MatAPIError)?.status, 503)
        }

        // a MatPhoto that does not know the device yet: another one's folder
        StubServer.refusals = ["GET backup/device": (404, "{}")]
        let rows = try await WaitingList.rows(of: connection, api: StubServer.api, backup: target)
        XCTAssertEqual(rows.map(\.own), [false])
    }

    /// A MatPhoto that cannot be asked takes nothing back of what the person put off: the line would return with every start without a network.
    @MainActor
    func testWhatWasPutOffStaysSoWhileAServerIsAway() async throws {
        let list = WaitingList()
        defer { list.show([], sources: 0) }
        let connection = Connection(id: "review-safety", kind: .matphoto, name: "MatPhoto")
        let waiting = try folder(#"{"library":"1","path":"Imports/A","name":"A","kind":"device","count":300}"#)
        list.show([.init(connection: connection, folder: waiting, own: true)], sources: 1)
        list.putOff()
        // (no key of it is kept on this device: signed out)
        await list.load([connection])
        XCTAssertEqual(list.putOffAt, 300)
        list.show([], sources: 1)
        XCTAssertEqual(list.putOffAt, 0, "sorted: the next ones count again")
    }

    // MARK: - the first target

    /// "Not automatically" that did not reach MatPhoto is said: a new one sorts a new device by itself.
    @MainActor
    func testSortingThatCouldNotBeSwitchedOffIsSaid() async {
        StubServer.answers = ["PUT backup/device": #"{"id":"3","name":"iPhone","library":"7","folder":"Imports/Backup iPhone","counts":{},"autoSort":true}"#]
        StubServer.refusals = ["PATCH backup/device": (500, #"{"message":"Gerade nicht."}"#)]
        let made = await NewTarget.make(BackupTarget(connectionID: "c", library: "7"), sorts: false, api: StubServer.api) { _ in }
        guard case .made(let note?) = made else { return XCTFail("\(made)") }
        XCTAssertTrue(note.contains("Gerade nicht."), note)
        XCTAssertEqual(StubServer.asked("PATCH backup/device").last?.json?["autoSort"] as? Bool, false)
    }
}
