import XCTest
@testable import MatPhoto

/// A finger drawn over the tiles while photos are chosen.
final class DrawnSelectionTests: XCTestCase {
    private let order = ["1", "2", "3", "4", "5", "6"]

    func testAFingerDrawnChoosesAllBetweenAndBackAgain() throws {
        let drawn = try XCTUnwrap(DrawnSelection(from: "2", order: order, selection: ["6"]))
        XCTAssertEqual(drawn.selection(to: "2"), ["2", "6"])
        XCTAssertEqual(drawn.selection(to: "4"), ["2", "3", "4", "6"])
        XCTAssertEqual(drawn.selection(to: "3"), ["2", "3", "6"], "drawn back, the last one is as it was")
        XCTAssertEqual(drawn.selection(to: "1"), ["1", "2", "6"])
    }

    func testBegunOnAChosenPhotoItTakesThemOut() throws {
        let drawn = try XCTUnwrap(DrawnSelection(from: "2", order: order, selection: ["1", "2", "3", "5"]))
        XCTAssertFalse(drawn.chooses)
        XCTAssertEqual(drawn.selection(to: "4"), ["1", "5"])
        XCTAssertEqual(drawn.selection(to: "2"), ["1", "3", "5"])
        XCTAssertEqual(drawn.selection(to: "9"), ["1", "2", "3", "5"], "a photo that went meanwhile changes nothing")
        XCTAssertNil(DrawnSelection(from: "9", order: order, selection: []))
    }

    /// A tile a sync has just brought lies under the finger: it is passed over, what is drawn stays.
    func testAPhotoThatCameMeanwhileIsNotKnown() throws {
        let drawn = try XCTUnwrap(DrawnSelection(from: "2", order: order, selection: []))
        XCTAssertTrue(drawn.knows("4"))
        XCTAssertFalse(drawn.knows("9"))
    }

    func testTheTileUnderTheFinger() {
        let tiles = TileFrames()
        tiles["1"] = CGRect(x: 0, y: 30, width: 100, height: 100)
        tiles["2"] = CGRect(x: 102, y: 30, width: 100, height: 100)
        tiles["3"] = CGRect(x: 0, y: 160, width: 100, height: 100)
        XCTAssertEqual(tiles.tile(at: CGPoint(x: 150, y: 50)), "2")
        XCTAssertEqual(tiles.tile(at: CGPoint(x: 101, y: 50)), "1", "between two tiles")
        XCTAssertEqual(tiles.tile(at: CGPoint(x: 350, y: 50)), "2", "beside the last of a row")
        XCTAssertEqual(tiles.tile(at: CGPoint(x: 350, y: 200)), "3")
        XCTAssertNil(tiles.tile(at: CGPoint(x: 50, y: 145)), "on the header of a day")
        tiles["3"] = nil
        XCTAssertNil(tiles.tile(at: CGPoint(x: 50, y: 200)))
    }

    func testTheGridRunsOnOnlyNearItsEdges() {
        XCTAssertEqual(EdgeScroll.speed(at: 400, in: 100...800), 0)
        XCTAssertLessThan(EdgeScroll.speed(at: 120, in: 100...800), 0)
        XCTAssertGreaterThan(EdgeScroll.speed(at: 790, in: 100...800), EdgeScroll.speed(at: 740, in: 100...800))
        XCTAssertEqual(EdgeScroll.speed(at: 2000, in: 100...800), 1100, "not faster than that")
        XCTAssertEqual(EdgeScroll.speed(at: 120, in: 100...200), 0, "a window too low for it")
    }
}
