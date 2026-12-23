import UIKit
import XCTest
@testable import MatPhoto

/// The pictures of the server: loaded only while somebody waits for them, kept below a folder per connection up to a limit.
@MainActor
final class ImagePipelineTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/dev/null")

    nonisolated private static let picture: Data = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 60, height: 40), format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
        }
    }()

    override func setUp() async throws {
        StubServer.reset()
        StubServer.handler = { _ in StubServer.Answer(headers: ["Content-Type": "image/jpeg"], body: Self.picture) }
        folder = scratchFolder()
    }

    private func pipeline(limit: Int64 = 1 << 30) -> ImagePipeline {
        ImagePipeline(folder: folder, session: StubServer.session, limit: limit)
    }

    private func request(_ id: Int) -> URLRequest {
        URLRequest(url: URL(string: "https://photo.test/api/apps/v1/libraries/1/media/\(id)/thumb")!)
    }

    private func files(of connection: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(connection).path)) ?? []
    }

    /// A drag through the years: the tiles come and go before their pictures do. None of those requests goes on, and none is made later.
    func testPicturesNobodyWaitsForAreGivenUp() async throws {
        let pipeline = pipeline()
        StubServer.hold { _ in true }
        let tiles = (1...50).map { id in Task { await pipeline.image(request(id), key: "c/1/\(id)/thumb/", maxPixel: 360) } }
        await eventually("they are asked for") { StubServer.requests.count >= 6 }
        tiles.forEach { $0.cancel() }
        for tile in tiles {
            let image = await tile.value
            XCTAssertNil(image)
        }

        await eventually("MatPhoto hears of it") { StubServer.cancelled == StubServer.requests.count }
        let asked = StubServer.requests.count
        StubServer.release()
        // what is on the screen then comes at once
        let shown = await pipeline.image(request(99), key: "c/1/99/thumb/", maxPixel: 360)
        XCTAssertNotNil(shown)
        XCTAssertEqual(StubServer.requests.count, asked + 1)
    }

    /// The same picture in a tile and in the viewer over it: asked for once, and it goes on for the one who still waits.
    func testAPictureGoesOnForTheOneWhoStillWaits() async throws {
        let pipeline = pipeline()
        StubServer.hold { _ in true }
        let tile = Task { await pipeline.image(request(1), key: "c/1/1/thumb/", maxPixel: 360) }
        let page = Task { await pipeline.image(request(1), key: "c/1/1/thumb/", maxPixel: 360) }
        await eventually("it is asked for") { StubServer.requests.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        tile.cancel()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(StubServer.cancelled, 0)
        StubServer.release()
        let image = await page.value
        XCTAssertNotNil(image)
        XCTAssertEqual(StubServer.requests.count, 1)
        XCTAssertNotNil(pipeline.cached("c/1/1/thumb/"))
    }

    /// Scrolled away and back again: the picture comes, whether the first request was given up by then or not.
    func testAPictureAskedForAgainComes() async throws {
        let pipeline = pipeline()
        StubServer.hold { _ in true }
        let first = Task { await pipeline.image(request(1), key: "c/1/1/thumb/", maxPixel: 360) }
        await eventually("it is asked for") { StubServer.requests.count == 1 }
        first.cancel()
        await eventually("it is given up") { StubServer.cancelled == 1 }
        let second = Task { await pipeline.image(request(1), key: "c/1/1/thumb/", maxPixel: 360) }
        await eventually("it is asked for once more") { StubServer.requests.count == 2 }
        // at once this time
        second.cancel()
        let third = Task { await pipeline.image(request(1), key: "c/1/1/thumb/", maxPixel: 360) }
        try await Task.sleep(for: .milliseconds(50))
        StubServer.release()
        let image = await third.value
        XCTAssertNotNil(image)
    }

    /// The widgets ask for a picture as MatPhoto sends it (`data`) and keep it: one it could not develop now is none for them.
    func testAPictureNotDevelopedIsNoneForTheWidgets() async throws {
        let pipeline = pipeline()
        StubServer.handler = { _ in StubServer.Answer(headers: ["Content-Type": "image/jpeg", "X-MatPhoto-Picture": "undeveloped"], body: Self.picture) }
        let undeveloped = await pipeline.data(request(1), key: "c/1/1/preview/v")
        XCTAssertNil(undeveloped)
        StubServer.handler = { _ in StubServer.Answer(headers: ["Content-Type": "image/jpeg"], body: Self.picture) }
        let developed = await pipeline.data(request(1), key: "c/1/1/preview/v")
        XCTAssertEqual(developed, Self.picture)
        XCTAssertEqual(StubServer.requests.count, 2)
    }

    /// A tile whose picture did not come asks again as long as it is on the screen, ever more rarely.
    func testAPictureThatDidNotComeIsAskedForAgain() async {
        var asked = 0
        let image = await PictureRetry.untilThere([.milliseconds(1), .milliseconds(2)]) {
            asked += 1
            return asked == 5 ? UIImage() : nil
        }
        XCTAssertNotNil(image)
        XCTAssertEqual(asked, 5)
        XCTAssertEqual(PictureRetry.pauses, PictureRetry.pauses.sorted(), "ever longer")
    }

    /// Scrolled away: nobody asks any more.
    func testNobodyAsksForThePictureOfATileThatWent() async throws {
        var asked = 0
        let tile = Task {
            await PictureRetry.untilThere([.milliseconds(5)]) {
                asked += 1
                return nil
            }
        }
        await eventually("it asks again") { asked >= 2 }
        tile.cancel()
        let image = await tile.value
        XCTAssertNil(image)
        let before = asked
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(asked, before)
    }

    /// The pictures lie in a folder per connection, and go with it – those of the other one stay.
    func testThePicturesOfAConnectionGoWithIt() async throws {
        let pipeline = pipeline()
        for connection in ["a-1", "b-2"] {
            _ = await pipeline.image(request(1), key: "\(connection)/1/1/thumb/v", maxPixel: 360)
        }

        XCTAssertEqual(files(of: "a-1").count, 1)
        XCTAssertEqual(files(of: "b-2").count, 1)
        // one still on its way comes no more either
        StubServer.hold { _ in true }
        let late = Task { await pipeline.image(request(2), key: "a-1/1/2/thumb/v", maxPixel: 360) }
        await eventually("it is asked for") { StubServer.requests.count == 3 }
        await pipeline.forget("a-1")
        StubServer.release()
        let image = await late.value
        XCTAssertNil(image)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("a-1").path))
        XCTAssertNil(pipeline.cached("a-1/1/1/thumb/v"))
        XCTAssertEqual(files(of: "b-2").count, 1)
        let kept = await pipeline.data(request(1), key: "b-2/1/1/thumb/v")
        XCTAssertEqual(kept, Self.picture)
        XCTAssertEqual(StubServer.requests.count, 3, "it is on the iPhone")
    }

    /// The first start of this version: the pictures of before lay side by side without a word whose they are.
    func testPicturesOfNoConnectionGo() async throws {
        let pipeline = pipeline()
        _ = await pipeline.image(request(1), key: "b-2/1/1/thumb/v", maxPixel: 360)
        let old = folder.appendingPathComponent("0a1b2c.jpg")
        try Self.picture.write(to: old)
        await pipeline.cleanUp(keeping: ["b-2"])
        await eventually("the old one is gone") { !FileManager.default.fileExists(atPath: old.path) }
        XCTAssertEqual(files(of: "b-2").count, 1)
    }

    /// The files of an import are looked at once; a picture MatPhoto could not develop now is shown and asked for again.
    func testWhatIsLookedAtOnceIsNotKept() async throws {
        let pipeline = pipeline()
        let file = await pipeline.image(request(1), key: "c/import/t/1", maxPixel: 360, keep: false)
        XCTAssertNotNil(file)
        XCTAssertNotNil(pipeline.cached("c/import/t/1"))
        StubServer.handler = { _ in StubServer.Answer(headers: ["Content-Type": "image/jpeg", "X-MatPhoto-Picture": "undeveloped"], body: Self.picture) }
        let undeveloped = await pipeline.image(request(2), key: "c/1/2/thumb/v", maxPixel: 360)
        XCTAssertNotNil(undeveloped)
        XCTAssertEqual(files(of: "c"), [])
        let size = await pipeline.diskSize()
        XCTAssertEqual(size, 0)
    }

    // MARK: - the limit

    func testThePicturesNotLookedAtForTheLongestTimeGoFirst() {
        func picture(_ name: String, _ bytes: Int64, _ day: Int) -> ImagePipeline.KeptPicture {
            .init(url: URL(fileURLWithPath: "/\(name)"), bytes: bytes, seen: Date(timeIntervalSince1970: Double(day) * 86_400))
        }

        let files = [picture("new", 40, 30), picture("old", 40, 1), picture("between", 40, 15)]
        XCTAssertEqual(ImagePipeline.surplus(of: files, limit: 200), [], "there is room")
        XCTAssertEqual(ImagePipeline.surplus(of: files, limit: 120), [], "just enough")
        XCTAssertEqual(ImagePipeline.surplus(of: files, limit: 100).map(\.url.lastPathComponent), ["old"])
        XCTAssertEqual(ImagePipeline.surplus(of: files, limit: 85).map(\.url.lastPathComponent), ["old", "between"], "a tenth of the room stays free")
        XCTAssertEqual(ImagePipeline.surplus(of: files, limit: 0).count, 3)
        XCTAssertEqual(ImagePipeline.surplus(of: [], limit: 100), [])
    }

    /// Too much on the disk: the next picture kept has the oldest removed; one looked at today stays.
    func testTheFolderIsCutToItsLimit() async throws {
        let bytes = 10_000
        let connection = folder.appendingPathComponent("c")
        try FileManager.default.createDirectory(at: connection, withIntermediateDirectories: true)
        for day in 1...20 {
            let file = connection.appendingPathComponent("\(day).jpg")
            try Data(count: bytes).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(day - 21) * 86_400)], ofItemAtPath: file.path)
        }

        let pipeline = pipeline(limit: 100_000)
        _ = await pipeline.image(request(1), key: "c/1/1/thumb/v", maxPixel: 360)
        await eventually("it is cut") { await pipeline.diskSize() <= 90_000 }
        let left = Set(files(of: "c"))
        XCTAssertTrue(left.contains("20.jpg"))
        XCTAssertFalse(left.contains("1.jpg"))
        XCTAssertGreaterThanOrEqual(left.count, 8, "no more than needed")
    }

    /// A MatPhoto set up anew gives its numbers to other faces: none of before is shown any more, not one still on its way either. The photos stay, their keys say
    /// which picture it is.
    func testFacesOfBeforeAreForgotten() async throws {
        let pipeline = pipeline()
        let age = FaceAge.shared.count
        _ = await pipeline.image(request(1), key: "a-1/face/1", maxPixel: 192)
        _ = await pipeline.image(request(2), key: "a-1/1/1/thumb/v", maxPixel: 360)
        _ = await pipeline.image(request(3), key: "b-2/face/1", maxPixel: 192)
        StubServer.hold { _ in true }
        let late = Task { await pipeline.image(request(4), key: "a-1/face/2", maxPixel: 192) }
        await eventually("it is asked for") { StubServer.requests.count == 4 }

        await pipeline.forgetFaces("a-1")
        StubServer.release()
        _ = await late.value
        XCTAssertEqual(FaceAge.shared.count, age + 1, "the faces on the screen are asked for again")
        XCTAssertNil(pipeline.cached("a-1/face/1"))
        XCTAssertNil(pipeline.cached("a-1/face/2"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pipeline.file(of: "a-1/face/1").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pipeline.file(of: "a-1/1/1/thumb/v").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pipeline.file(of: "b-2/face/1").path))

        let other = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).pngData { _ in }
        StubServer.handler = { _ in StubServer.Answer(headers: ["Content-Type": "image/png"], body: other) }
        let face = await pipeline.image(request(1), key: "a-1/face/1", maxPixel: 192)
        XCTAssertEqual(face.map { $0.size.width / $0.size.height }, 1, "the face of now")
        let photo = await pipeline.data(request(2), key: "a-1/1/1/thumb/v")
        XCTAssertEqual(photo, Self.picture)
    }
}
