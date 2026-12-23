import MatKit
import XCTest
@testable import MatPhoto

/// What is done with photos of a grid: those chosen while a sync takes some of them away, and originals loaded to be handed on.
@MainActor
final class PhotoBrowserTests: XCTestCase {
    private func item(_ id: String, in library: String = "1", name: String = "IMG_1.JPG") throws -> PhotoItem {
        let json = #"{"id":"\#(id)","albumPath":"A","fileName":"\#(name)","kind":"photo","takenDate":"2026-07-14T10:00:00"}"#
        return PhotoItem(library: library, media: try JSONDecoder().decode(Media.self, from: Data(json.utf8)))
    }

    private func section(_ day: String, _ items: [PhotoItem]) -> DaySection {
        DaySection(id: day, date: nil, items: items)
    }

    // MARK: - the photos chosen

    /// Three are chosen, one of them was deleted on another device meanwhile: two count, and two go into the trash.
    func testAPhotoThatWentIsNoLongerChosen() throws {
        let sections = [section("2026-07-15", [try item("4"), try item("3")]), section("2026-07-14", [try item("1")])]
        let chosen = ChosenPhotos(["1/1", "1/2", "1/3"], in: sections)
        XCTAssertEqual(chosen.items.map(\.id), ["1/3", "1/1"], "in the order of the grid")
        XCTAssertEqual(chosen.count, 2)
        XCTAssertEqual(chosen.ids, ["1/1", "1/3"])
        XCTAssertEqual(chosen.library, "1")
        XCTAssertEqual(ChosenPhotos(["1/2"], in: sections).count, 0)
        XCTAssertEqual(ChosenPhotos([], in: sections).count, 0)
    }

    /// An album or a list belongs to one library.
    func testPhotosOfTwoLibrariesHaveNoneInCommon() throws {
        let sections = [section("2026-07-14", [try item("1"), try item("1", in: "2")])]
        let chosen = ChosenPhotos(["1/1", "2/1"], in: sections)
        XCTAssertEqual(chosen.libraries, ["1", "2"])
        XCTAssertNil(chosen.library)
        XCTAssertNil(ChosenPhotos([], in: sections).library)
    }

    // MARK: - originals handed on

    private func answer(_ answer: StubServer.Answer) {
        StubServer.reset()
        StubServer.answers = [:]
        StubServer.handler = { $0.route == "GET libraries/1/media/1/original" ? answer : nil }
    }

    /// The original comes under its own name, and goes with its folder once it was handed on.
    func testAnOriginalIsLoadedAndGoes() async throws {
        let root = scratchFolder()
        answer(.text("the picture"))
        let file = try await OriginalFiles.load(item("1", name: "See & Berge.HEIC"), api: StubServer.api, in: root)
        XCTAssertEqual(file.lastPathComponent, "See & Berge.HEIC")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "the picture")
        XCTAssertEqual(StubServer.requests.first?.headers["Authorization"], "Bearer x")

        await OriginalFiles.remove(file, after: .zero).value
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    /// A video that was cut in MatPhoto went out whole. As it was edited, MatPhoto makes it first; its name says that it is not what the camera made.
    func testAnEditedVideoIsHandedOnAsItWasEdited() async throws {
        let root = scratchFolder()
        StubServer.reset()
        var asked = 0
        StubServer.handler = { request in
            guard request.route == "GET libraries/1/media/1/render" else { return nil }
            asked += 1
            return asked == 1 ? StubServer.Answer(status: 202, headers: ["Retry-After": "1"], body: Data(#"{"progress":30}"#.utf8)) : .text("the part that is left")
        }
        var heard: [VideoAnswer] = []
        let video = try item("1", name: "See.MOV")
        let file = try await OriginalFiles.loadEdited(video, api: StubServer.api, in: root) { heard.append($0) }
        XCTAssertEqual(heard, [.preparing(percent: 30, again: 1)])
        XCTAssertEqual(file.lastPathComponent, String(localized: "\("See") (edited)") + ".mp4")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "the part that is left")
        XCTAssertEqual(StubServer.requests.last?.headers["Authorization"], "Bearer x")
        XCTAssertNil(StubServer.requests.last?.headers["Range"], "all of it")

        // MatPhoto cannot make it: why in its words, where it has any
        for (answer, words) in [(StubServer.Answer.refused(422, "Das Video ist beschädigt."), "Das Video ist beschädigt."),
                                (StubServer.Answer.refused(404), String(localized: "MatPhoto cannot make the edited video."))] {
            StubServer.handler = { _ in answer }
            do {
                _ = try await OriginalFiles.loadEdited(video, api: StubServer.api, in: root) { _ in }
                XCTFail("it came")
            } catch {
                XCTAssertEqual(ErrorText.of(error), words)
            }
        }
    }

    /// No connection, or MatPhoto refuses it: an error for the person, and nothing stays behind.
    func testAnOriginalThatDoesNotComeSaysWhy() async throws {
        let root = scratchFolder()
        func failure(_ answer: StubServer.Answer) async throws -> String? {
            self.answer(answer)
            do {
                _ = try await OriginalFiles.load(item("1"), api: StubServer.api, in: root)
                XCTFail("it came")
                return nil
            } catch {
                return ErrorText.of(error)
            }
        }

        let refused = try await failure(.refused(404, "Das Original fehlt im Speicher."))
        XCTAssertEqual(refused, "Das Original fehlt im Speicher.")
        let offline = try await failure(.lost(.notConnectedToInternet))
        XCTAssertFalse((offline ?? "").isEmpty)
        let empty = try await failure(.init(status: 500))
        XCTAssertFalse((empty ?? "").isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    /// The viewer is closed while the original is on its way: no message about it.
    func testAnOriginalNobodyWaitsForIsNoError() async throws {
        let root = scratchFolder()
        answer(.text("the picture"))
        StubServer.hold { _ in true }
        let photo = try item("1")
        let load = Task { try await OriginalFiles.load(photo, api: StubServer.api, in: root) }
        await eventually("it is asked for") { !StubServer.requests.isEmpty }
        load.cancel()
        do {
            _ = try await load.value
            XCTFail("it came")
        } catch {
            XCTAssertNil(ErrorText.of(error))
        }
    }

    /// What an earlier run of the app left goes at a start: everything ever dragged into another app stayed. Nothing else is touched, nor what was loaded
    /// a moment ago (it may just be read).
    func testWhatAnEarlierRunLeftGoes() throws {
        let root = scratchFolder()
        let files = FileManager.default
        let now = Date()
        func make(_ folder: String, hoursAgo: Double) throws {
            let url = root.appendingPathComponent(folder, isDirectory: true)
            try files.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url.appendingPathComponent("IMG_1.MOV"))
            try files.setAttributes([.modificationDate: now.addingTimeInterval(-hoursAgo * 3600)], ofItemAtPath: url.path)
        }

        for folder in ["Share", "Drag-1", "Drag-2", "Original-1", "NAS", "Shared"] {
            try make(folder, hoursAgo: 2)
        }

        try make("Original-2", hoursAgo: 0.5)
        OriginalFiles.cleanUp(in: root, now: now)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path).sorted(), ["NAS", "Original-2", "Shared"])
    }
}
