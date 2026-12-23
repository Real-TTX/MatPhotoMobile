@testable import MatPhoto
import XCTest

/// The settings keep the identifiers of albums; Photos may have another idea of them by now. An album that is gone never means "nothing is missing", nor
/// "every photo", and never lets a photo go up that was kept back.
final class BackupChoiceTests: XCTestCase {
    private func state(_ chosen: [String], there: Set<String>) -> AlbumChoice.State {
        AlbumChoice.state(chosen: chosen, found: there)
    }

    private func stop(target: AlbumChoice.State = .complete, never: AlbumChoice.State = .notChosen, limited: Bool = false) -> BackupStop.Help? {
        AlbumChoice.stop(target: target, never: never, limited: limited)?.help
    }

    func testWhatIsLeftOfTheAlbumsChosen() {
        XCTAssertEqual(state([], there: []), .notChosen, "every photo of the iPhone")
        XCTAssertEqual(state(["a", "b"], there: ["a", "b", "c"]), .complete)
        XCTAssertEqual(state(["a", "b"], there: ["a"]), .partly(missing: 1))
        XCTAssertEqual(state(["a", "b"], there: []), .gone)
        XCTAssertEqual(state(["a"], there: ["c"]), .gone)
    }

    func testATargetWhoseAlbumsAreGoneStops() {
        XCTAssertEqual(stop(target: .gone), .chooseAlbums)
        XCTAssertNil(stop(target: .partly(missing: 1)), "the album left goes on, with a word on the page of the target")
        XCTAssertNil(stop(target: .complete))
        XCTAssertNil(stop(target: .notChosen))
    }

    /// What went up cannot be taken back: one album gone is enough, and it stops every target, also one that backs up every photo.
    func testAnAlbumGoneUnderNeverBackUpStopsEverything() {
        XCTAssertEqual(stop(target: .notChosen, never: state(["x"], there: [])), .checkNeverBackUp)
        XCTAssertEqual(stop(target: .notChosen, never: state(["x", "y"], there: ["y"])), .checkNeverBackUp)
        XCTAssertEqual(stop(target: .gone, never: .gone), .checkNeverBackUp, "first the one that protects photos")
        XCTAssertNil(stop(target: .notChosen, never: .complete))
    }

    func testWithSomePhotosAllowedTheSettingsOfTheIPhoneHelp() {
        XCTAssertEqual(stop(target: .gone, limited: true), .allowPhotos)
        XCTAssertEqual(stop(never: .gone, limited: true), .allowPhotos)
        XCTAssertNil(stop(limited: true))
        XCTAssertNotEqual(AlbumChoice.stop(target: .gone, never: .notChosen, limited: true)?.reason,
                          AlbumChoice.stop(target: .gone, never: .notChosen, limited: false)?.reason)
    }

    // MARK: - found again by its name

    private func refound(_ missing: [String], chosen: [String]? = nil, titles: [String: String], albums: [String: String]) -> [String: String] {
        AlbumChoice.refound(missing, chosen: chosen ?? missing, titles: titles, albums: albums)
    }

    func testAnAlbumIsFoundAgainByItsNameOnlyWhenThereIsOne() {
        let titles = ["old": "Urlaub", "nameless": ""]
        XCTAssertEqual(refound(["old"], titles: titles, albums: ["new": "Urlaub", "x": "Familie"]), ["old": "new"])
        XCTAssertEqual(refound(["old"], titles: titles, albums: ["new": "Urlaub", "other": "Urlaub"]), [:], "which of the two is it?")
        XCTAssertEqual(refound(["old"], titles: titles, albums: ["x": "Familie"]), [:])
        XCTAssertEqual(refound(["old"], titles: [:], albums: ["new": "Urlaub"]), [:], "the setting of an older version knows no names")
        XCTAssertEqual(refound(["nameless"], titles: titles, albums: ["new": ""]), [:])
        XCTAssertEqual(refound(["old"], chosen: ["old", "new"], titles: titles, albums: ["new": "Urlaub"]), [:], "that one is chosen already")
        XCTAssertEqual(refound(["old", "older"], titles: ["old": "Urlaub", "older": "Urlaub"], albums: ["new": "Urlaub"]).count, 1, "one album is one choice")
    }

    func testTheNamesOfAlbumsNobodyChoseAreForgotten() {
        let before = ["a": "Urlaub", "b": "Familie"]
        XCTAssertEqual(AlbumTitles.merged(before, ["a": "Urlaub 2026"], of: ["a"]), ["a": "Urlaub 2026"])
        XCTAssertEqual(AlbumTitles.merged(before, [:], of: ["a", "b"]), before, "one that is gone keeps its name")
        XCTAssertEqual(AlbumTitles.merged([:], ["a": "Urlaub"], of: ["a"]), ["a": "Urlaub"])
    }

    // MARK: - choosing

    private func tapped(_ id: String, _ chosen: [String], missing: Set<String> = [], excluding: Bool = false, limited: Bool = false) -> [String] {
        AlbumChoice.tapped(id, chosen: chosen, missing: missing, excluding: excluding, limited: limited)
    }

    func testAnAlbumThatIsGoneIsReplacedOrTakenOutButNeverByEveryPhoto() {
        XCTAssertEqual(tapped("b", ["a"]), ["a", "b"])
        XCTAssertEqual(tapped("a", ["a", "b"]), ["b"])
        XCTAssertEqual(tapped("a", ["a"]), [], "the person takes the last living album away: every photo, as the page says")
        XCTAssertEqual(tapped("new", ["gone"], missing: ["gone"]), ["new"])
        XCTAssertEqual(tapped("new", ["gone", "a"], missing: ["gone"]), ["a", "new"])
        XCTAssertEqual(tapped("gone", ["gone", "a"], missing: ["gone"]), ["a"])
        XCTAssertEqual(tapped("gone", ["gone"], missing: ["gone"]), ["gone"], "empty would be every photo of the iPhone")
        XCTAssertEqual(tapped("gone", ["gone", "gone2"], missing: ["gone", "gone2"]), ["gone2"])
        XCTAssertEqual(tapped("new", ["hidden"], missing: ["hidden"], limited: true), ["hidden", "new"], "the app only may not see it")
    }

    func testUnderNeverBackUpOneAfterTheOtherIsTakenOut() {
        XCTAssertEqual(tapped("gone", ["gone"], missing: ["gone"], excluding: true), [])
        XCTAssertEqual(tapped("new", ["gone"], missing: ["gone"], excluding: true), ["gone", "new"], "only a tap on it lets its photos go up")
    }

    // MARK: - a stop

    func testOnlyAStopThatMayBeOverIsTriedAgain() {
        XCTAssertNil(BackupStop.whenTriedAgain(nil))
        XCTAssertNil(BackupStop.whenTriedAgain(BackupStop(reason: "Das NAS ist voll.", passes: true)))
        let signedOut = BackupStop(reason: "Abgemeldet")
        XCTAssertEqual(BackupStop.whenTriedAgain(signedOut), signedOut, "a wrong password again and again locks an account")
    }

    /// The settings of an older version: no names beside the albums, the same fields as before.
    func testSettingsWithoutTheNamesOfTheAlbumsAreRead() throws {
        let json = #"[{"id":"t","connectionID":"c","albums":["A/L0/040"],"includeVideos":true,"wifiOnly":true,"enabled":true}]"#
        let target = try XCTUnwrap(JSONDecoder().decode([BackupTarget].self, from: Data(json.utf8)).first)
        XCTAssertEqual(target.albums, ["A/L0/040"])
        XCTAssertEqual(AlbumChoice.state(chosen: target.albums, found: []), .gone)
        XCTAssertEqual(refound(target.albums, titles: [:], albums: ["B/L0/040": "Urlaub"]), [:])
    }
}
