import AVKit
import Combine
import SwiftUI

/// A video of MatPhoto, played from the server (with the token in the header of the player), as it was edited there (`VideoPlan`). Played with sound also when
/// the iPhone is on silent (it was started by a tap on Play, as in Photos); music of another app pauses and goes on afterwards. One MatPhoto has to make ready
/// first says how far that is and starts by itself; one that does not play says so.
struct VideoPage: View {
    let item: PhotoItem
    let api: PhotoAPI
    /// A tap where no player is.
    let tap: () -> Void

    @State private var stage = Stage.asking
    @State private var player: AVPlayer?
    @State private var attempt = 0
    /// The player shows a picture: until then the still one stays below it.
    @State private var isShown = false

    private enum Stage: Equatable {
        case asking
        case preparing(percent: Int?)
        case unavailable
        case failed(String, passes: Bool)
    }

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
                    .opacity(isShown ? 1 : 0)
            }

            if player == nil || !isShown {
                notice
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // (words over a bright picture)
                    .background(Color.black.opacity(stage == .asking ? 0 : 0.6))
                    .contentShape(Rectangle())
                    .onTapGesture(perform: tap)
            }
        }
        // (it ends with the page: nobody waits for a video that is not shown any more)
        .task(id: attempt) { await run() }
        .onDisappear {
            player?.pause()
            player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private var notice: some View {
        VStack(spacing: 12) {
            switch stage {
            case .asking:
                ProgressView()
            case .preparing(let percent):
                ProgressView()
                if let percent {
                    Text("Preparing the video … \((Double(percent) / 100).formatted(.percent))")
                } else {
                    Text("Preparing the video …")
                }
            case .unavailable:
                ProgressView()
                Text("The storage of this video does not answer right now. The app keeps trying.")
            case let .failed(text, passes):
                Image(systemName: "video.slash")
                    .font(.largeTitle)
                    .accessibilityHidden(true)
                Text(text)
                if passes {
                    Button("Try again") { attempt += 1 }
                        .buttonStyle(.bordered)
                }
            }
        }
        .tint(.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("videoNotice")
    }

    /// Plays the video as soon as it is ready, the best way MatPhoto can give it.
    private func run() async {
        var words: String?
        for way in VideoPlan.ways(for: item.media) {
            stage = .asking
            words = nil
            // (the original of these plays as it is)
            var isReady = way.source == .play && ["direct", "browser"].contains(item.media.video?.play ?? "")
            // One that fails all the same is asked for and tried once more: what MatPhoto made of it may be gone by now.
            for _ in 1...2 {
                if !isReady {
                    guard let answer = await ask(way.source) else { return }
                    if case .failed(let why) = answer {
                        words = why
                        break
                    }
                }

                await play(way)
                guard !Task.isCancelled else { return }
                isReady = false
            }
        }

        stage = .failed(words ?? String(localized: "This video cannot be played."), passes: false)
    }

    /// Asks MatPhoto until the video plays or never will. Nil: it cannot be asked for (what is shown says so), or the page is gone.
    private func ask(_ source: VideoSource) async -> VideoAnswer? {
        do {
            return try await api.waitForVideo(item.library, item.media.id, source) { answer in
                if case .preparing(let percent, _) = answer {
                    stage = .preparing(percent: percent)
                } else {
                    stage = .unavailable
                }
            }
        } catch {
            if let text = ErrorText.of(error) {
                stage = .failed(text, passes: true)
            }

            return nil
        }
    }

    /// Plays the video; done when the player gives up on it or the page goes.
    private func play(_ way: VideoPlan) async {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
        let asset = AVURLAsset(url: api.video(item.library, item.media.id, way.source), options: ["AVURLAssetHTTPHeaderFieldsKey": api.authorizationHeaders])
        let playback = VideoPlayback(asset, way)
        isShown = false
        player = playback.player
        playback.player.play()
        let showing = Task { @MainActor in
            await playback.hasPicture()
            if !Task.isCancelled { isShown = true }
        }
        for await status in playback.item.publisher(for: \.status).values where status == .failed {
            break
        }

        showing.cancel()
        playback.player.pause()
        player = nil
        isShown = false
        stage = .asking
    }
}

/// The player of a video that keeps to what is shown of it. The controls of the system know the whole file: they lead into what was cut off, and they have a
/// button that gives back a sound taken away – the player goes back to where it belongs each time. After its end it stands at its start again.
@MainActor
final class VideoPlayback {
    let player: AVPlayer
    let item: AVPlayerItem
    private let way: VideoPlan
    private var watching: Set<AnyCancellable> = []
    private var clock: Any?
    private var isMoving = false

    init(_ asset: AVAsset, _ way: VideoPlan) {
        self.way = way
        item = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: item)
        if way.isMuted {
            player.isMuted = true
            player.publisher(for: \.isMuted).filter { !$0 }.receive(on: DispatchQueue.main)
                .sink { [weak player] _ in player?.isMuted = true }
                .store(in: &watching)
        }

        if way.start > 0 || way.end != nil {
            keepToThePart()
        }
    }

    deinit {
        if let clock {
            player.removeTimeObserver(clock)
        }
    }

    /// Waits until the player has a picture to show: its time runs. One that does not start by itself is shown a moment after it is ready, with its controls.
    func hasPicture() async {
        var ready = 0
        while !Task.isCancelled && ready < 60 {
            if item.status == .readyToPlay {
                if player.timeControlStatus == .playing && player.currentTime().seconds * 1000 > Double(way.start) { return }
                ready += 1
            }

            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func keepToThePart() {
        let start = Self.time(way.start)
        item.reversePlaybackEndTime = start
        if let end = way.end {
            item.forwardPlaybackEndTime = Self.time(end)
        }

        // (a player that knows nothing of its video yet starts there; it could not say when it is there)
        player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item).receive(on: DispatchQueue.main)
            .sink { [weak self, way] _ in self?.move(to: way.start) }
            .store(in: &watching)
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.keepToThePart(at: time) }
        }
    }

    private func keepToThePart(at time: CMTime) {
        guard item.status == .readyToPlay, time.isNumeric, !isMoving else { return }
        // (a frame before or after counts for nothing)
        let now = Int(time.seconds * 1000)
        if now < way.start - 100 {
            move(to: way.start)
        } else if let end = way.end, now > end + 100 {
            move(to: end)
        }
    }

    private func move(to milliseconds: Int) {
        guard item.status == .readyToPlay else { return }
        isMoving = true
        player.seek(to: Self.time(milliseconds), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.isMoving = false }
        }
    }

    private static func time(_ milliseconds: Int) -> CMTime {
        CMTime(value: CMTimeValue(milliseconds), timescale: 1000)
    }
}
