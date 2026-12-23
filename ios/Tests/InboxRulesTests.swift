import MatKit
import XCTest
@testable import MatPhoto

/// The import rules while they are edited: a page opened over the list has the list appear anew, and nothing changed may be lost by that.
@MainActor
final class InboxRulesTests: XCTestCase {
    private let read = "GET libraries/1/inbox-rules"
    private let write = "PUT libraries/1/inbox-rules"
    private static let rules = #"""
    {"custom":true,"canChange":true,"imageModel":{"enabled":false,"available":true,"done":0,"total":10},
     "rules":[{"name":"Bildschirmfotos","enabled":true,"when":{"kinds":["screenshots"]},"then":"reject"},
              {"name":"Kassenzettel","enabled":true,"when":{"contents":["receipt"]},"then":"discard"}]}
    """#

    override func setUp() async throws {
        StubServer.reset()
        StubServer.answers = [read: Self.rules]
    }

    private func edit() -> InboxRulesEdit {
        InboxRulesEdit(api: StubServer.api, library: "1")
    }

    /// A rule changed, a new one: both are there when the list appears again, and can be saved.
    func testAChangeSurvivesTheListAppearingAgain() async throws {
        let edit = edit()
        await edit.load()
        XCTAssertEqual(edit.rules.map(\.name), ["Bildschirmfotos", "Kassenzettel"])
        XCTAssertFalse(edit.changed)
        edit.rules[0].name = "Screenshots"
        edit.rules.append(InboxRule(kinds: ["videos"]))
        await edit.load()
        XCTAssertEqual(edit.rules.map(\.name), ["Screenshots", "Kassenzettel", ""])
        XCTAssertTrue(edit.changed)
        XCTAssertEqual(StubServer.asked(read).count, 1)
    }

    /// Changed and changed back, moved and moved back: nothing to save.
    func testWhatIsAsBeforeIsNoChange() async throws {
        let edit = edit()
        await edit.load()
        edit.rules[0].enabled = false
        XCTAssertTrue(edit.changed)
        edit.rules[0].enabled = true
        XCTAssertFalse(edit.changed)
        edit.rules.swapAt(0, 1)
        XCTAssertTrue(edit.changed)
        edit.rules.swapAt(0, 1)
        XCTAssertFalse(edit.changed)
    }

    /// Not reachable: the page says so and reads again – by its button or when it is back.
    func testAFailedLoadIsTriedAgain() async throws {
        StubServer.refusals = [read: (500, #"{"message":"Der Speicher ist nicht erreichbar."}"#)]
        let edit = edit()
        await edit.load()
        XCTAssertEqual(edit.loadFailure, "Der Speicher ist nicht erreichbar.")
        XCTAssertFalse(edit.loaded)
        StubServer.refusals = [:]
        await edit.load()
        XCTAssertNil(edit.loadFailure)
        XCTAssertEqual(edit.rules.count, 2)
    }

    /// The page went before MatPhoto answered: that is no error, and the next time it reads.
    func testALoadBrokenOffSaysNothing() async throws {
        let edit = edit()
        StubServer.hold(read)
        let load = Task { await edit.load() }
        await eventually("it is asked") { !StubServer.asked(self.read).isEmpty }
        load.cancel()
        await load.value
        XCTAssertNil(edit.loadFailure)
        XCTAssertFalse(edit.loaded)
        StubServer.release()
        await edit.load()
        XCTAssertTrue(edit.loaded)
    }

    func testAnOlderMatPhotoHasNoRules() async throws {
        StubServer.answers = [:]
        let edit = edit()
        await edit.load()
        XCTAssertTrue(edit.outdated)
        XCTAssertNil(edit.loadFailure)
    }

    func testSavingSendsEveryRuleAndTakesTheAnswer() async throws {
        let edit = edit()
        await edit.load()
        edit.rules[1].when.contents = ["receipt", "bill"]
        StubServer.answers[write] = Self.rules.replacingOccurrences(of: #"["receipt"]"#, with: #"["receipt","bill"]"#)
        let saved = await edit.save()
        XCTAssertTrue(saved)
        let sent = try XCTUnwrap(StubServer.asked(write).last?.json?["rules"] as? [[String: Any]])
        XCTAssertEqual(sent.map { $0["name"] as? String }, ["Bildschirmfotos", "Kassenzettel"])
        XCTAssertEqual((sent[1]["when"] as? [String: Any])?["contents"] as? [String], ["receipt", "bill"])
        XCTAssertFalse(edit.changed)
        XCTAssertFalse(edit.saving)
    }

    /// A refusal names its rule, and the changes stay.
    func testARefusedSaveKeepsTheChanges() async throws {
        let edit = edit()
        await edit.load()
        edit.rules[1].when.contents = []
        StubServer.refusals = [write: (400, #"{"message":"Eine Regel braucht eine Bedingung.","field":"rules[1].when"}"#)]
        let saved = await edit.save()
        XCTAssertFalse(saved)
        XCTAssertEqual(edit.failure, String(localized: "Rule \(2): \("Eine Regel braucht eine Bedingung.")"))
        XCTAssertTrue(edit.changed)
        XCTAssertEqual(edit.rules[1].when.contents, [])
    }

    /// Back to the default gives up the rules of its own (`null`) – not when they were edited after it.
    func testBackToTheDefaultSendsNoRulesOfItsOwn() async throws {
        let edit = edit()
        await edit.load()
        edit.backToDefault()
        XCTAssertTrue(edit.changed)
        StubServer.answers[write] = #"{"custom":false,"canChange":true,"rules":[{"name":"","enabled":true,"when":{"kinds":["screenshots"]},"then":"suggest"}]}"#
        await edit.save()
        XCTAssertTrue(StubServer.asked(write).last?.json?["rules"] is NSNull)
        XCTAssertFalse(edit.custom)

        edit.backToDefault()
        edit.rules[0].then = "discard"
        await edit.save()
        XCTAssertEqual((StubServer.asked(write).last?.json?["rules"] as? [[String: Any]])?.first?["then"] as? String, "discard")
    }

    /// The switch of the image model goes at once and leaves the rules being edited alone.
    func testTheImageModelLeavesTheRulesAlone() async throws {
        let edit = edit()
        await edit.load()
        edit.rules.removeFirst()
        StubServer.answers[write] = Self.rules.replacingOccurrences(of: #""enabled":false,"available""#, with: #""enabled":true,"available""#)
        await edit.switchImageModel(true)
        XCTAssertEqual(edit.imageModel?.enabled, true)
        XCTAssertEqual(edit.rules.map(\.name), ["Kassenzettel"])
        XCTAssertTrue(edit.changed)
    }
}
