import XCTest
@testable import MatPhoto

/// Explore: the people MatPhoto found.
@MainActor
final class ExploreTests: XCTestCase {
    /// A person once hidden was to be shown again only as long as their page stayed open: they are on the page of the people when they are asked for, in a part
    /// of their own.
    func testHiddenPeopleComeWhenTheyAreAskedFor() async throws {
        StubServer.reset()
        StubServer.answers = ["GET people": #"[{"id":"1","name":"Anna","photoCount":3,"hidden":false},{"id":"2","name":"Ben","photoCount":2,"hidden":true},{"id":"3","photoCount":1}]"#]
        _ = try await StubServer.api.people()
        XCTAssertEqual(StubServer.requests.first?.query, [:])
        let people = try await StubServer.api.people(hidden: true)
        XCTAssertEqual(StubServer.requests.last?.query, ["hidden": "true"])
        let parts = PeopleView.parts(of: people)
        XCTAssertEqual(parts.shown.map(\.id), ["1", "3"])
        XCTAssertEqual(parts.hidden.map(\.id), ["2"])
    }

    /// Without a connection the switch was on, no hidden person came, and nothing was said: as if there were none.
    func testTheSwitchOfTheHiddenPeopleGoesBackWhenTheyDoNotCome() async {
        StubServer.reset()
        StubServer.answers = ["GET people": #"[{"id":"1","name":"Anna","photoCount":3}]"#]
        let list = PeopleList()
        await list.load(StubServer.api)
        XCTAssertEqual(list.people.map(\.id), ["1"])

        StubServer.refusals["GET people"] = (500, "")
        list.showsHidden = true
        await list.load(StubServer.api)
        XCTAssertNotNil(list.failure)
        XCTAssertFalse(list.showsHidden)
        XCTAssertEqual(list.people.map(\.id), ["1"])

        StubServer.refusals = [:]
        list.showsHidden = true
        await list.load(StubServer.api)
        XCTAssertNil(list.failure)
        XCTAssertTrue(list.showsHidden)
        // and back: the hidden ones are still there
        StubServer.refusals["GET people"] = (500, "")
        list.showsHidden = false
        await list.load(StubServer.api)
        XCTAssertTrue(list.showsHidden)
    }

    /// Nothing is there yet: the page says why, and "Try again" asks for what was switched on.
    func testTheSwitchStaysWhileNobodyIsThereYet() async {
        StubServer.reset()
        StubServer.refusals["GET people"] = (500, "")
        let list = PeopleList()
        list.showsHidden = true
        await list.load(StubServer.api)
        XCTAssertTrue(list.showsHidden)
        XCTAssertFalse(list.loaded)
    }
}
