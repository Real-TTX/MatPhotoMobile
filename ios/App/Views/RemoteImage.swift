import SwiftUI

/// The picture a view in a lazy stack shows, held only while the view is on the screen.
///
/// SwiftUI may keep the state of a view off the screen, and a `@State` set in `onDisappear` does not change it any more. It did for the tiles of the grid and
/// the pages of the viewer: every thumbnail of a drag through the years, every preview of 15 MB swiped past stayed in the memory until the page was closed
/// (iOS 27.2, 22.12.2026: 4188 of 4188 and 121 of 121; a plain image in a bare `LazyVGrid`, `LazyVStack` or `List` was let go of). So the state is this
/// object, and the picture is taken out of it.
@Observable
final class ShownPicture {
    var image: UIImage?
}

/// Asks for a picture again while it does not come. A tile asked once, when it came onto the screen, and stayed grey long after the connection was back.
@MainActor
enum PictureRetry {
    /// How long it waits before it asks again, the last of them from then on.
    nonisolated static let pauses: [Duration] = [.seconds(5), .seconds(15), .seconds(60)]

    /// Nil when nobody waits any more (the view is off the screen: its task was cancelled).
    /// `failed`: called each time it did not come, before the wait.
    static func untilThere(_ pauses: [Duration] = PictureRetry.pauses, failed: () -> Void = {}, _ load: () async -> UIImage?) async -> UIImage? {
        var waits = pauses[...]
        while !Task.isCancelled {
            if let image = await load() { return image }
            if !Task.isCancelled { failed() }
            guard let pause = waits.first else { return nil }
            if waits.count > 1 { waits.removeFirst() }
            try? await Task.sleep(for: pause)
        }

        return nil
    }
}

extension View {
    /// Loads the picture of a view while it is on the screen – one in the memory shows at once – and lets go of it afterwards.
    func shows(_ picture: ShownPicture, key: String, pauses: [Duration] = PictureRetry.pauses, load: @escaping () async -> UIImage?) -> some View {
        onAppear {
            if picture.image == nil {
                picture.image = ImagePipeline.shared.cached(key)
            }
        }
        .task(id: key) {
            if let cached = ImagePipeline.shared.cached(key) {
                picture.image = cached
                return
            }

            let loaded = await PictureRetry.untilThere(pauses, load)
            // off the screen by now, or another picture is wanted
            guard !Task.isCancelled else { return }
            picture.image = loaded
        }
        .onDisappear { picture.image = nil }
    }
}

/// A picture of MatPhoto (thumbnail or preview) with a quiet placeholder until it is there.
struct RemoteImage: View {
    let item: PhotoItem
    let kind: PictureKind
    let api: PhotoAPI
    var contentMode: ContentMode = .fill

    @State private var picture = ShownPicture()

    var body: some View {
        ZStack {
            if let image = picture.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    // (it is larger than the square it fills: a tap at the edge went to the photo beside it. The shape of a tile is what is tapped)
                    .allowsHitTesting(false)
            } else {
                Rectangle()
                    .fill(Color(.secondarySystemFill))
            }
        }
        .shows(picture, key: ImagePipeline.key(item, kind)) {
            await ImagePipeline.shared.image(api.picture(item.library, item.media.id, kind), key: ImagePipeline.key(item, kind),
                                             maxPixel: kind == .thumb ? 360 : 2400)
        }
    }
}

/// A square tile of the grid: the thumbnail filling it, the length of a video in a corner.
struct ThumbnailTile: View {
    let item: PhotoItem
    let api: PhotoAPI
    /// An album or a list shows its rejected photos dimmed (MatPhoto's web does the same).
    var dimRejected = false
    /// How long a video is. Not on a small tile while photos are chosen: the time would lie on the mark.
    var showsLength = true

    /// What VoiceOver says of a photo: what it is and when it was taken, and the marks a tile shows.
    static func spoken(_ item: PhotoItem) -> String {
        var parts = [item.media.isVideo ? String(localized: "Video") : String(localized: "Photo"),
                     CameraTime.moment(item.media.takenDate)?.formatted(CameraTime.style(date: .long, time: .shortened)) ?? item.media.fileName]
        if item.media.favorite == true { parts.append(String(localized: "Favorite")) }
        if item.media.isRejected { parts.append(String(localized: "Rejected")) }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                RemoteImage(item: item, kind: .thumb, api: api)
                    .opacity(dimRejected && item.media.isRejected ? 0.35 : 1)
            }
            .clipped()
            .overlay(alignment: .topLeading) {
                if dimRejected && item.media.isRejected {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(4)
                        .accessibilityLabel("Rejected")
                }
            }
            .overlay(alignment: .topTrailing) {
                if item.media.favorite == true {
                    Image(systemName: "heart.fill")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.media.isVideo {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill")
                        if showsLength, let duration = item.media.duration {
                            Text(Duration.milliseconds(duration).formatted(.time(pattern: duration >= 3_600_000 ? .hourMinuteSecond : .minuteSecond)))
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
                    .padding(4)
                }
            }
            // (a tile stays as large as it is: with larger letters its marks lay over one another)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .contentShape(Rectangle())
    }
}

/// A picture of the API that is no photo of the library (the face of a person, a file of an import), through the same cache.
struct AuthImage: View {
    let request: URLRequest
    let key: String
    var maxPixel: CGFloat = 360
    /// Also on the disk (the files of an import are looked at once).
    var keep = true

    @State private var picture = ShownPicture()

    private var fullKey: String { ImagePipeline.namespace + "/" + key }

    var body: some View {
        ZStack {
            if let image = picture.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .allowsHitTesting(false)
            } else {
                Rectangle()
                    .fill(Color(.secondarySystemFill))
            }
        }
        .shows(picture, key: fullKey) {
            await ImagePipeline.shared.image(request, key: fullKey, maxPixel: maxPixel, keep: keep)
        }
    }
}

/// The face of a person, round.
struct FaceImage: View {
    let faceId: String?
    let api: PhotoAPI
    var size: CGFloat = 64

    var body: some View {
        Group {
            if let faceId {
                Self.picture(of: faceId, api)
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .contentShape(Circle())
    }

    /// The picture of a face. Its key is a mere number (`ImagePipeline.forgetFaces`).
    static func picture(of faceId: String, _ api: PhotoAPI) -> some View {
        AuthImage(request: api.facePicture(faceId), key: "face/\(faceId)", maxPixel: 192)
            .id(FaceAge.shared.count)
    }
}
