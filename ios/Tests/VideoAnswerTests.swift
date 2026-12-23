import MatKit
import XCTest
@testable import MatPhoto

/// What MatPhoto says when a video is asked for (`GET …/play`, its docs/APP-API.md): one no browser plays is made ready first.
final class VideoAnswerTests: XCTestCase {
    override func setUp() {
        StubServer.reset()
    }

    private func read(_ status: Int, _ body: String = "", again: String? = nil) -> VideoAnswer? {
        VideoAnswer.read(status: status, retryAfter: again, body: Data(body.utf8))
    }

    func testAVideoThatPlays() {
        XCTAssertEqual(read(206), .ready)
        XCTAssertEqual(read(200), .ready, "a server without ranges")
    }

    func testAVideoBeingMadeReadySaysHowFarItIsAndWhenToAskAgain() {
        XCTAssertEqual(read(202, #"{"state":"pending","phase":"video","progress":40.7,"queue":0}"#, again: "2"), .preparing(percent: 40, again: 2))
        XCTAssertEqual(read(202, #"{"state":"pending","phase":"waiting","progress":0,"queue":3}"#, again: "5"), .preparing(percent: nil, again: 5), "its turn")
        XCTAssertEqual(read(202, #"{"state":"pending","progress":null}"#), .preparing(percent: nil, again: 2))
        XCTAssertEqual(read(202, "", again: "Wed, 21 Oct 2026 07:28:00 GMT"), .preparing(percent: nil, again: 2), "a date is not reckoned with")
        XCTAssertEqual(read(202, "{}", again: "0"), .preparing(percent: nil, again: 1), "never without a pause")
        XCTAssertEqual(read(202, "{}", again: "3600"), .preparing(percent: nil, again: 30), "nobody waits for an hour in front of a black picture")
    }

    func testAStorageThatDoesNotAnswerIsAskedAgainLater() {
        XCTAssertEqual(read(503, #"{"state":"unavailable","retryAfter":15}"#, again: "15"), .unavailable(again: 15))
        XCTAssertEqual(read(503), .unavailable(again: 10))
        XCTAssertEqual(read(503, again: "0"), .unavailable(again: 2))
    }

    func testAVideoThatCannotBeMadeSaysWhyInMatPhotosWords() {
        XCTAssertEqual(read(422, #"{"message":"Das Video ist beschädigt.","field":"play"}"#), .failed("Das Video ist beschädigt."))
        XCTAssertEqual(read(422, "<html>"), .failed(nil))
    }

    func testAnyOtherAnswerIsAnError() {
        XCTAssertNil(read(401))
        XCTAssertNil(read(404))
        XCTAssertNil(read(500))
        XCTAssertNil(read(302))
    }

    // MARK: - edited in MatPhoto

    private func video(_ facts: String, length: String = "10000") throws -> Media {
        try JSONDecoder().decode(Media.self, from: Data(#"""
        {"id":"65","albumPath":"A","fileName":"MOV_1.MOV","kind":"video","takenDate":"2026-07-14T10:00:00","durationMs":\#(length),
         "video":{"durationMs":\#(length),"play":"direct"\#(facts)}}
        """#.utf8))
    }

    /// What was cut off there was to be seen in the app, and a sound taken away to be heard.
    func testAVideoPlaysAsItWasEditedInMatPhoto() throws {
        let part = VideoPlan(source: .play, start: 2000, end: 5000, isMuted: true)
        let cut = try video(#","trimStartMs":2000,"trimEndMs":5000,"mute":true,"rotation":0,"flipHorizontal":false"#)
        XCTAssertEqual(VideoPlan.ways(for: cut), [part])
        XCTAssertEqual(cut.duration, 3000)
        XCTAssertTrue(VideoPlan.isEdited(cut))

        // the iPhone cannot turn it: MatPhoto makes a file of it, and where that does not work it plays as the camera was held
        for turn in [#""rotation":1,"flipHorizontal":false"#, #""rotation":0,"flipHorizontal":true"#] {
            let turned = try video(#","trimStartMs":2000,"trimEndMs":5000,"mute":true,"# + turn)
            XCTAssertEqual(VideoPlan.ways(for: turned), [VideoPlan(source: .render), part], turn)
            XCTAssertEqual(turned.duration, 3000, turn)
            XCTAssertTrue(VideoPlan.isEdited(turned), turn)
        }

        // nothing was done to it, or an older MatPhoto says nothing about it
        for facts in [#","trimStartMs":0,"trimEndMs":null,"mute":false,"rotation":0,"flipHorizontal":false"#, ""] {
            let plain = try video(facts)
            XCTAssertEqual(VideoPlan.ways(for: plain), [VideoPlan(source: .play)])
            XCTAssertEqual(plain.duration, 10_000)
            XCTAssertFalse(VideoPlan.isEdited(plain))
        }
    }

    /// The part that is left, read like on the pages of MatPhoto.
    func testThePartOfAVideoThatIsLeft() throws {
        func part(_ start: Int, _ end: Int?, length: String = "10000") throws -> [Int?] {
            let media = try video(#","trimStartMs":\#(start),"trimEndMs":\#(end.map(String.init) ?? "null")"#, length: length)
            let way = try XCTUnwrap(VideoPlan.ways(for: media).first)
            return [way.start, way.end, media.duration]
        }

        XCTAssertEqual(try part(2000, nil), [2000, nil, 8000])
        XCTAssertEqual(try part(0, 5000), [0, 5000, 5000])
        XCTAssertEqual(try part(2000, 12_000), [2000, nil, 8000], "an end behind that of the file")
        XCTAssertEqual(try part(5000, 5050), [0, nil, 10_000], "less than a tenth of a second is no part")
        XCTAssertEqual(try part(9950, nil), [0, nil, 10_000])
        XCTAssertEqual(try part(2000, 5000, length: "null"), [2000, 5000, 3000])
        XCTAssertEqual(try part(2000, nil, length: "null"), [2000, nil, nil], "nobody has measured it")
    }

    /// One that was turned is asked for like any other; a MatPhoto that makes none says that it is not there, and the video plays the other way.
    func testATurnedVideoIsMadeByMatPhoto() async throws {
        StubServer.handler = { _ in
            StubServer.Answer(status: 202, headers: ["Retry-After": "3"], body: Data(#"{"state":"pending","progress":50}"#.utf8))
        }
        let pending = try await StubServer.api.askVideo("1", "65", .render)
        XCTAssertEqual(pending, .preparing(percent: 50, again: 3))
        XCTAssertEqual(StubServer.asked("GET libraries/1/media/65/render").count, 1)
        XCTAssertEqual(StubServer.api.video("1", "65", .render).lastPathComponent, "render")
        XCTAssertEqual(StubServer.api.video("1", "65", .play).lastPathComponent, "play")

        StubServer.handler = { _ in .refused(404) }
        let none = try await StubServer.api.askVideo("1", "65", .render)
        XCTAssertEqual(none, .failed(nil))
    }

    /// Asked with the token and for two bytes only – a GET, for a HEAD does not have MatPhoto make the video.
    func testAskingLoadsNoVideo() async throws {
        let play = "GET libraries/1/media/65/play"
        StubServer.handler = { _ in StubServer.Answer(status: 206, headers: ["Content-Type": "video/mp4"], body: Data([0, 0])) }
        let ready = try await StubServer.api.askVideo("1", "65")
        XCTAssertEqual(ready, .ready)
        let asked = try XCTUnwrap(StubServer.asked(play).first)
        XCTAssertEqual(asked.headers["Range"], "bytes=0-1")
        XCTAssertEqual(asked.headers["Authorization"], StubServer.api.authorizationHeaders["Authorization"])

        StubServer.handler = { _ in
            StubServer.Answer(status: 202, headers: ["Retry-After": "4"], body: Data(#"{"state":"pending","progress":12}"#.utf8))
        }
        let pending = try await StubServer.api.askVideo("1", "65")
        XCTAssertEqual(pending, .preparing(percent: 12, again: 4))

        StubServer.handler = { _ in .refused(404, "Dieses Foto gibt es nicht mehr.") }
        do {
            _ = try await StubServer.api.askVideo("1", "65")
            XCTFail("a video that is gone")
        } catch {
            XCTAssertEqual((error as? MatAPIError)?.status, 404)
            XCTAssertEqual(ErrorText.of(error), "Dieses Foto gibt es nicht mehr.")
        }
    }
}
