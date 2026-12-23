import Foundation
import MatKit

/// A way to play a video, so that it shows what the pages of MatPhoto show of it.
struct VideoPlan: Equatable, Sendable {
    let source: VideoSource
    /// The part played, in milliseconds of the file (no end: up to its end).
    var start = 0
    var end: Int? = nil
    var isMuted = false

    /// The ways to play a video, the best one first – the next one when MatPhoto cannot give that. What was cut off or silenced the app leaves out itself;
    /// one that was turned MatPhoto has to make, else it plays the way the camera was held.
    static func ways(for media: Media) -> [VideoPlan] {
        let length = media.durationMs ?? media.video?.durationMs
        let part = media.video?.part(of: length) ?? (start: 0, end: length)
        let file = VideoPlan(source: .play, start: part.start, end: part.end == length ? nil : part.end, isMuted: media.video?.mute == true)
        return media.video?.isTurned == true ? [VideoPlan(source: .render), file] : [file]
    }

    /// What MatPhoto shows of a video is not all the camera made: it was cut, silenced, turned or mirrored.
    static func isEdited(_ media: Media) -> Bool {
        media.isVideo && ways(for: media).first != VideoPlan(source: .play)
    }
}

/// What MatPhoto says when it is asked for a video (`GET …/play`, `GET …/render`, its docs/APP-API.md). One the original of which no browser plays (AVI, MTS,
/// MKV) is made into one that plays first, and so is an edited one – from the moment somebody asks for it.
enum VideoAnswer: Equatable, Sendable {
    /// It plays.
    case ready
    /// It is being made: how far that is (nil: it waits for its turn), and after how many seconds to ask again.
    case preparing(percent: Int?, again: TimeInterval)
    /// Its storage did not answer a moment ago.
    case unavailable(again: TimeInterval)
    /// It cannot be made: why in MatPhoto's words (nil: it does not say).
    case failed(String?)

    /// Nil: any other answer is an error like that of every request.
    static func read(status: Int, retryAfter: String?, body: Data) -> VideoAnswer? {
        let again = retryAfter.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
        switch status {
        case 200, 206:
            return .ready
        case 202:
            struct Pending: Decodable { let progress: Double? }
            let progress = (try? JSONDecoder().decode(Pending.self, from: body))?.progress ?? 0
            return .preparing(percent: progress > 0 ? min(Int(progress), 100) : nil, again: min(max(again ?? 2, 1), 30))
        case 503:
            return .unavailable(again: min(max(again ?? 10, 2), 60))
        case 422:
            let error = MatAPIError.from(status: status, data: body)
            return .failed(error.hasOwnMessage ? error.message : nil)
        default:
            return nil
        }
    }
}

extension PhotoAPI {
    /// Asks for a video until it is there or never will be (`.ready`, `.failed`); `waits` hears what MatPhoto says until then.
    func waitForVideo(_ library: String, _ media: String, _ source: VideoSource = .play, waits: @MainActor (VideoAnswer) -> Void) async throws -> VideoAnswer {
        while true {
            let answer = try await askVideo(library, media, source)
            switch answer {
            case .ready, .failed:
                return answer
            case let .preparing(_, again), let .unavailable(again):
                await waits(answer)
                try await Task.sleep(for: .seconds(again))
            }
        }
    }

    /// Asks whether a video is there, without loading it: the first two bytes of it are enough. (A HEAD would not have MatPhoto make it ready.)
    func askVideo(_ library: String, _ media: String, _ source: VideoSource = .play) async throws -> VideoAnswer {
        var request = client.request("libraries/\(library)/media/\(media)/\(source.rawValue)")
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let (bytes, response) = try await client.session.bytes(for: request)
        // a server that ignores the range sends all of the video
        defer { bytes.task.cancel() }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var body = Data()
        if ![200, 206].contains(status) {
            for try await byte in bytes.prefix(65_536) {
                body.append(byte)
            }
        }

        let again = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
        if let answer = VideoAnswer.read(status: status, retryAfter: again, body: body) { return answer }
        // (an older MatPhoto makes no edited videos, and none of sound alone that was silenced)
        if source == .render && status == 404 { return .failed(nil) }
        throw MatAPIError.from(status: status, data: body)
    }
}
