import MatKit
import SwiftUI
import XCTest
@testable import MatPhoto

/// "Improve": the looks and the sliders set the development of MatPhoto and nothing else, the pictures come one at a time, and only what changed is saved.
@MainActor
final class ImproveTests: XCTestCase {
    private let develop = "GET libraries/1/media/1/develop"
    private let draft = "GET libraries/1/media/1/draft"
    private let save = "PUT libraries/1/media/1/develop"
    private var server = FakeMatPhoto()

    override func setUp() async throws {
        StubServer.reset()
        PhotoLibrary.cleanUp(keeping: [])
        server = FakeMatPhoto()
        server.add(["1", "2"])
        server.shelf().canDevelop = true
        StubServer.handler = { [server] in server.answer($0) }
    }

    private func library() async -> PhotoLibrary {
        let library = PhotoLibrary(api: StubServer.api, store: LibraryStore(connection: "c", in: scratchFolder()), delay: .milliseconds(20))
        await library.sync()
        return library
    }

    private func photo(_ id: String = "1", in library: PhotoLibrary) throws -> PhotoItem {
        try XCTUnwrap(library.index.byID["1/" + id], "no photo \(id)")
    }

    private func development(_ json: String) throws -> Development {
        try JSONDecoder().decode(Development.self, from: Data(json.utf8))
    }

    /// The tone the pictures were asked for with, one text for each.
    private var tones: [String] { StubServer.asked(draft).filter { $0.query["edge"] != "240" }.map { $0.query["s"] ?? "" } }

    // MARK: - the values

    func testALookReplacesTheToneAndLeavesTheTurnAndTheCrop() throws {
        var draft = try development(#"{"exposure":0.5,"grain":20,"sky":0,"grayscale":true,"rotation":1,"cropRight":0.5,"flipHorizontal":true}"#)
        draft.wear(try development(#"{"enhance":35,"sky":70,"exposure":0,"rotation":3,"cropRight":1}"#))
        XCTAssertEqual(draft["sky"], 70)
        XCTAssertEqual(draft["exposure"], 0)
        XCTAssertEqual(draft["grain"], 0, "what the look does not name is 0")
        XCTAssertEqual(draft.values["grayscale"], .bool(false))
        XCTAssertEqual(draft["rotation"], 1)
        XCTAssertEqual(draft["cropRight"], 0.5)
        XCTAssertEqual(draft.values["flipHorizontal"], .bool(true))

        // MatPhoto names every value; one it left out is taken from the look all the same
        var empty = Development()
        empty.wear(try development(#"{"enhance":70,"sky":0,"rotation":1}"#))
        XCTAssertEqual(empty.values, ["enhance": .number(70)])
    }

    func testOnlyWhatIsAnotherValueIsSaved() throws {
        let opened = try development(#"{"exposure":0.5,"sky":0,"rotation":1}"#)
        var draft = opened
        draft["sky"] = 40
        XCTAssertEqual(draft.changes(since: opened), ["sky": .number(40)])
        draft["sky"] = 0
        XCTAssertEqual(draft.changes(since: opened), [:], "back where it was: nothing to save")
        draft.wear(PhotoLook.original.develop)
        XCTAssertEqual(draft.changes(since: opened), ["exposure": .number(0)])
    }

    /// Lightroom writes it beside every RAW: it is no tone, and "Reset" does not take it away.
    func testTheColourNoiseOfLightroomIsNoTone() throws {
        var draft = try development(#"{"colorNoiseReduction":25,"exposure":1}"#)
        XCTAssertEqual(draft.tone, ["exposure": .number(1)])
        draft.wear(PhotoLook.original.develop)
        XCTAssertEqual(draft["colorNoiseReduction"], 25)
        XCTAssertNil(draft.toneText)
        XCTAssertEqual(try development(#"{"colorNoiseReduction":60}"#).tone.count, 1)
    }

    func testTheSlidersGoInWholeNumbersAndTheExposureInTwentieths() throws {
        let sliders = Dictionary(uniqueKeysWithValues: ToneSlider.all.map { ($0.field, $0) })
        XCTAssertEqual(ToneSlider.all.map(\.field), ["enhance", "sky", "goldenHour", "dehaze", "foliage", "exposure", "vignette"])
        let exposure = try XCTUnwrap(sliders["exposure"]), dehaze = try XCTUnwrap(sliders["dehaze"]), sky = try XCTUnwrap(sliders["sky"])
        XCTAssertEqual(exposure.rounded(0.331), 0.35, accuracy: 0.0001)
        XCTAssertEqual(exposure.rounded(9), 5)
        XCTAssertEqual(dehaze.rounded(-12.4), -12)
        XCTAssertEqual(sky.rounded(-3), 0)
        XCTAssertEqual(dehaze.rounded(-0.2).sign, .plus, "no -0")
        XCTAssertEqual(sky.text(70), "70")
        XCTAssertEqual(dehaze.text(12), "+12")
        XCTAssertEqual(exposure.text(0.35), "+" + 0.35.formatted(.number.precision(.fractionLength(2))))
    }

    /// A MatPhoto that knows a look the app does not: its own name for it.
    func testALookIsCalledInTheLanguageOfTheIPhone() {
        XCTAssertEqual(PhotoLook(key: "dramatic-sky", name: "x", develop: Development()).title, String(localized: "Dramatic sky"))
        XCTAssertEqual(PhotoLook(key: "new-one", name: "Neu", develop: Development()).title, "Neu")
    }

    // MARK: - who may

    func testOnlyAPhotoOfALibraryThatCanIsImproved() async throws {
        var library = await library()
        XCTAssertTrue(library.canDevelop(try photo(in: library)))
        let video = try JSONDecoder().decode(Media.self, from: Data(#"{"id":"1","albumPath":"A","fileName":"A.MOV","kind":"video","takenDate":"2026-07-14T10:00:00"}"#.utf8))
        XCTAssertFalse(library.canDevelop(PhotoItem(library: "1", media: video)))

        // a MatPhoto of before says nothing of it, a Viewer gets a no
        for answer in [nil, false] {
            server.shelf().canDevelop = answer
            library = await self.library()
            XCTAssertFalse(library.canDevelop(try photo(in: library)))
        }
    }

    // MARK: - the pictures

    func testItOpensWithTheValuesOfThePhotoAndTheLooks() async throws {
        server.change("1") { $0.develop = ["enhance": 35, "sky": 70, "exposure": 0, "rotation": 1] }
        let library = await library()
        let model = ImproveModel(item: try photo(in: library), api: StubServer.api)
        try await model.load()
        XCTAssertEqual(model.draft["sky"], 70)
        XCTAssertEqual(model.looks.map(\.key), ["original", "auto", "dramatic-sky"])
        XCTAssertEqual(model.worn, "dramatic-sky", "whatever way it is turned")
        XCTAssertEqual(Set(model.tiles.keys), ["original", "auto", "dramatic-sky"])
        XCTAssertEqual(tones, [#"{"enhance":35,"sky":70}"#], "the tone alone, without the turn")
        XCTAssertNotNil(model.picture)
        XCTAssertTrue(model.changes.isEmpty)
    }

    /// A finger on a slider asks for far more pictures than MatPhoto can make: the one on its way, then the newest.
    func testOnePictureAtATimeAndThenTheNewest() async throws {
        let library = await library()
        let model = ImproveModel(item: try photo(in: library), api: StubServer.api)
        try await model.load()
        XCTAssertEqual(tones, [""])

        StubServer.hold(draft)
        for value in 1...30 {
            model.set("sky", Double(value), sliding: true)
            await Task.yield()
        }
        await until("the first one is asked for") { self.tones.count == 2 }
        model.rest()
        StubServer.release()
        await until("the last one is there") { self.tones.last == #"{"sky":30}"# && StubServer.asked(self.draft).last?.query["edge"] == "1280" }
        XCTAssertLessThanOrEqual(tones.count, 4)
        XCTAssertFalse(model.failed)
    }

    func testAPictureThatDoesNotComeIsSaidAndAskedForAgain() async throws {
        let library = await library()
        let model = ImproveModel(item: try photo(in: library), api: StubServer.api)
        try await model.load()
        StubServer.refusals[draft] = (503, "")
        model.wear(model.looks[1])
        await until("said") { model.failed }
        XCTAssertNotNil(model.picture, "the last one stays")
        StubServer.refusals[draft] = nil
        try await model.load()
        XCTAssertFalse(model.failed)
        XCTAssertEqual(tones.last, #"{"enhance":70}"#)
    }

    // MARK: - saving

    func testSavingSendsTheChangesAndThePhotoHasItsNewPicture() async throws {
        server.change("1") { $0.develop = ["exposure": 0.5, "sky": 0, "rotation": 1] }
        let library = await library()
        let item = try photo(in: library)
        let saved = try await library.develop(item, ["sky": .number(40)])
        XCTAssertEqual(StubServer.asked(save).last?.json as? [String: Double], ["sky": 40])
        XCTAssertEqual(server.photo("1")?.develop["exposure"] as? Double, 0.5)
        XCTAssertNotEqual(saved.media.pictureVersion, item.media.pictureVersion)
        XCTAssertEqual(library.current(item)?.media.pictureVersion, saved.media.pictureVersion)
        XCTAssertNotEqual(ImagePipeline.key(saved, .preview), ImagePipeline.key(item, .preview))
    }

    func testAPhotoThatIsGoneIsNotSaved() async throws {
        let library = await library()
        let item = try photo(in: library)
        server.delete(["1"])
        do {
            _ = try await library.develop(item, ["sky": .number(40)])
            XCTFail("saved")
        } catch {
            XCTAssertEqual((error as? MatAPIError)?.status, 404)
        }
    }

    // MARK: - the page

    func testThePictureFitsAndIsAskedForInSteps() {
        XCTAssertEqual(ImproveView.fit(CGSize(width: 400, height: 200), into: CGSize(width: 200, height: 300)), CGRect(x: 0, y: 100, width: 200, height: 100))
        XCTAssertEqual(ImproveView.fit(.zero, into: CGSize(width: 200, height: 300)).size, CGSize(width: 200, height: 300))
        XCTAssertEqual(ImproveView.edge(CGSize(width: 440, height: 400), scale: 3), 1440)
        XCTAssertEqual(ImproveView.edge(CGSize(width: 445, height: 400), scale: 3), 1440)
        XCTAssertEqual(ImproveView.edge(CGSize(width: 100, height: 50), scale: 1), 640)
        XCTAssertEqual(ImproveView.edge(CGSize(width: 1300, height: 1000), scale: 2), 1920)
    }

    private func until(_ what: String, _ done: @escaping () -> Bool) async {
        for _ in 0..<300 where !done() {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(done(), what)
    }
}
