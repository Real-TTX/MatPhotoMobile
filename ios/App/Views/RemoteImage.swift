import SwiftUI

/// A picture of MatPhoto (thumbnail or preview) with a quiet placeholder until it is there.
struct RemoteImage: View {
    let item: PhotoItem
    let kind: PictureKind
    let api: PhotoAPI
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?

    init(item: PhotoItem, kind: PictureKind, api: PhotoAPI, contentMode: ContentMode = .fill) {
        self.item = item
        self.kind = kind
        self.api = api
        self.contentMode = contentMode
        _image = State(initialValue: ImagePipeline.shared.cached(ImagePipeline.key(item, kind)))
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Rectangle()
                    .fill(Color(.secondarySystemFill))
            }
        }
        .task(id: ImagePipeline.key(item, kind)) {
            let key = ImagePipeline.key(item, kind)
            if let cached = ImagePipeline.shared.cached(key) {
                image = cached
                return
            }

            let request = api.picture(item.library, item.media.id, kind)
            image = await ImagePipeline.shared.image(request, key: key, maxPixel: kind == .thumb ? 360 : 2400)
        }
    }
}

/// A square tile of the grid: the thumbnail filling it, the length of a video in a corner.
struct ThumbnailTile: View {
    let item: PhotoItem
    let api: PhotoAPI
    /// An album or a list shows its rejected photos dimmed (MatPhoto's web does the same).
    var dimRejected = false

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
                        if let duration = item.media.duration {
                            Text(Duration.milliseconds(duration).formatted(.time(pattern: duration >= 3_600_000 ? .hourMinuteSecond : .minuteSecond)))
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
                    .padding(4)
                }
            }
            .contentShape(Rectangle())
    }
}

/// A picture of the API that is no photo of the library (the face of a person, a file of an import), through the same cache.
struct AuthImage: View {
    let request: URLRequest
    let key: String
    var maxPixel: CGFloat = 360

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Rectangle()
                    .fill(Color(.secondarySystemFill))
            }
        }
        .task(id: key) {
            if let cached = ImagePipeline.shared.cached(ImagePipeline.namespace + "/" + key) {
                image = cached
                return
            }

            image = await ImagePipeline.shared.image(request, key: ImagePipeline.namespace + "/" + key, maxPixel: maxPixel)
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
                AuthImage(request: api.facePicture(faceId), key: "face/\(faceId)", maxPixel: 192)
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}
