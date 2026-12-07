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

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                RemoteImage(item: item, kind: .thumb, api: api)
            }
            .clipped()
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
