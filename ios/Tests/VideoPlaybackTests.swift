import AVFoundation
import XCTest
@testable import MatPhoto

/// The player of a video that was cut and silenced in MatPhoto, with a film of three seconds of which the one in the middle is left.
@MainActor
final class VideoPlaybackTests: XCTestCase {
    private var playback: VideoPlayback!

    override func setUp() async throws {
        playback = VideoPlayback(AVURLAsset(url: try await film(seconds: 3)), VideoPlan(source: .play, start: 1000, end: 2000, isMuted: true))
        await eventually("it stands at the start of the part", timeout: 20) { self.playback.item.status == .readyToPlay && self.stands(at: 1) }
    }

    override func tearDown() async throws {
        playback.player.pause()
        playback = nil
    }

    private func film(seconds: Int) async throws -> URL {
        let folder = scratchFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("film.mp4")
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for number in 0..<seconds * 10 {
            await eventually("there is room for a frame", timeout: 20) { input.isReadyForMoreMediaData }
            var frame: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(frames.pixelBufferPool), &frame)
            XCTAssertTrue(frames.append(try XCTUnwrap(frame), withPresentationTime: CMTime(value: CMTimeValue(number), timescale: 10)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return file
    }

    private var now: Double { playback.player.currentTime().seconds }

    private func stands(at seconds: Double) -> Bool {
        playback.player.rate == 0 && abs(now - seconds) < 0.05
    }

    /// Played to its end it stands at its start again: Play tapped once more goes on from where the player is.
    func testOnlyThePartThatIsLeftIsPlayed() async {
        for time in ["the first time", "once more"] {
            var latest = 0.0
            playback.player.play()
            await eventually("it plays \(time) and stands at its start again", timeout: 20) {
                latest = max(latest, self.now)
                return latest > 1.8 && self.stands(at: 1)
            }
            XCTAssertLessThan(latest, 2.2, time)
        }
    }

    /// The still picture stays until then: the player is black before.
    func testThePictureComesWithTheFirstMoment() async {
        playback.player.play()
        await playback.hasPicture()
        XCTAssertGreaterThan(now, 1)
        XCTAssertLessThan(now, 2.1)
    }

    /// One that does not start by itself is shown all the same, with its controls.
    func testAPlayerThatStandsStillIsShownAfterAMoment() async {
        let start = Date()
        await playback.hasPicture()
        XCTAssertEqual(now, 1, accuracy: 0.05)
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 2)
    }

    /// The controls of the system know the whole film: they lead into what was cut off, and have a button that gives a sound back.
    func testTheControlsLeadNowhereElse() async {
        XCTAssertTrue(playback.player.isMuted)
        playback.player.isMuted = false
        await eventually("it is silent again") { self.playback.player.isMuted }
        for (time, place) in [(0.2, 1.0), (2.7, 2.0)] {
            await playback.player.seek(to: CMTime(seconds: time, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
            await eventually("from \(time) back to \(place)") { abs(self.now - place) < 0.15 }
        }
    }
}
