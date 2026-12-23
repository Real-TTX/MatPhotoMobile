import ImageIO
import MatKit
import SwiftUI
import UIKit
import WidgetKit

/// Reads a picture of the app group no larger than the widget shows it (WidgetKit refuses a picture larger than the widget).
enum WidgetImage {
    /// The picture for a cell of `size` points: large enough to fill it, but never more pixels than the cell has (else WidgetKit refuses to draw the
    /// widget and shows its placeholder – a 4:3 photo filling a medium widget would need half again as many).
    static func load(_ url: URL, filling size: CGSize, scale: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? CGFloat) ?? 1
        let height = (properties?[kCGImagePropertyPixelHeight] as? CGFloat) ?? 1
        let cell = CGSize(width: size.width * scale, height: size.height * scale)
        // the long edge that fills the cell, then smaller until it has no more pixels than the cell
        let aspect = max(width, height) / max(1, min(width, height))
        var long = max(width >= height ? cell.width : cell.height, width >= height ? cell.height * aspect : cell.width * aspect)
        long = min(long, (cell.width * cell.height * aspect).squareRoot())
        return load(url, maxPixel: long.rounded(.down))
    }

    static func load(_ url: URL, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

extension Image {
    /// A photo stays a photo on a tinted home screen (iOS 18 and later).
    @ViewBuilder
    func photoRendering() -> some View {
        if #available(iOS 18.0, *) {
            widgetAccentedRenderingMode(.fullColor)
        } else {
            self
        }
    }
}

enum WidgetColors {
    /// The tile of the mark of the photo family: evening orange to orchid.
    static let evening = Color(hex: 0xF07D3A)
    static let tile = LinearGradient(colors: [evening, MatTheme.orchid], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// The gradient of the photo family, where a picture is not there (yet).
struct PlaceholderTile: View {
    var body: some View {
        ZStack {
            WidgetColors.tile
            Image(systemName: "camera.aperture")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.white.opacity(0.75))
        }
    }
}

/// A photo filling its frame (cut to it), a video with its mark.
struct PhotoTile: View {
    let url: URL?
    var video = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottomTrailing) {
                if let url, let image = WidgetImage.load(url, filling: geometry.size, scale: scale) {
                    Image(uiImage: image)
                        .resizable()
                        .photoRendering()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        // a photo of the person: hidden while the iPhone is locked (StandBy shows the widgets of the home screen)
                        .privacySensitive()
                } else {
                    PlaceholderTile()
                }

                if video {
                    Image(systemName: "play.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(6)
                }
            }
        }
    }
}

/// The words on a photo: a small line above (`kicker`), the title, a line below – white on a shadow rising from the bottom.
struct Caption: View {
    var kicker: Text?
    var kickerIcon: String?
    var title: Text?
    var detail: Text?
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let kicker {
                HStack(spacing: 3) {
                    if let kickerIcon {
                        Image(systemName: kickerIcon)
                    }
                    kicker
                }
                .font(.caption2.weight(.semibold))
                .textCase(.uppercase)
                .opacity(0.9)
            }

            if let title {
                title
                    .font(compact ? .subheadline.weight(.semibold) : .headline)
                    .lineLimit(1)
            }

            if let detail {
                detail
                    .font(.caption)
                    .lineLimit(1)
                    .opacity(0.9)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(compact ? 10 : 12)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                .padding(.top, -24)
        }
    }
}

/// A photo of the widget with what a tap opens.
struct PhotoCell: View {
    let photo: WidgetPhoto?
    let feed: PhotoFeed?

    var body: some View {
        if let photo, let feed {
            Link(destination: WidgetLink.photo(photo, in: feed).url) {
                PhotoTile(url: feed.picture(photo), video: photo.video)
            }
        } else {
            PlaceholderTile()
        }
    }
}

/// One photo (small), or one large with a few beside it (medium) or below it (large) – each opens itself; the words lie on the large one.
struct Collage<CaptionView: View>: View {
    let family: WidgetFamily
    let photos: [WidgetPhoto]
    let feed: PhotoFeed?
    /// One photo in every size (the widget "by chance").
    var single = false
    @ViewBuilder let caption: (WidgetPhoto?) -> CaptionView

    private let gap: CGFloat = 2

    var body: some View {
        let hero = photos.first
        let rest = Array(photos.dropFirst())
        switch family {
        case .systemMedium where !single && rest.count >= 2:
            GeometryReader { geometry in
                HStack(spacing: gap) {
                    heroView(hero)
                        .frame(width: (geometry.size.width - gap) * 2 / 3)
                    VStack(spacing: gap) {
                        PhotoCell(photo: rest[0], feed: feed)
                        PhotoCell(photo: rest[1], feed: feed)
                    }
                }
            }
        case .systemExtraLarge where !single && rest.count >= 2:
            // the iPad's widget across: the photo on the left, up to four beside it
            GeometryReader { geometry in
                HStack(spacing: gap) {
                    heroView(hero)
                        .frame(width: (geometry.size.width - gap) * 0.6)
                    let side = Array(rest.prefix(4))
                    VStack(spacing: gap) {
                        ForEach(Array(stride(from: 0, to: side.count, by: 2)), id: \.self) { start in
                            HStack(spacing: gap) {
                                ForEach(Array(side[start..<min(start + 2, side.count)].enumerated()), id: \.offset) { _, photo in
                                    PhotoCell(photo: photo, feed: feed)
                                }
                            }
                        }
                    }
                }
            }
        case .systemLarge where !single && !rest.isEmpty, .systemExtraLarge where !single && !rest.isEmpty:
            GeometryReader { geometry in
                VStack(spacing: gap) {
                    heroView(hero)
                        .frame(height: (geometry.size.height - gap) * 0.68)
                    HStack(spacing: gap) {
                        ForEach(Array(rest.prefix(3).enumerated()), id: \.offset) { _, photo in
                            PhotoCell(photo: photo, feed: feed)
                        }
                    }
                }
            }
        case .systemSmall:
            // a small widget opens one thing: the photo
            PhotoTile(url: hero.flatMap { photo in feed?.picture(photo) }, video: hero?.video ?? false)
                .overlay(alignment: .bottomLeading) { caption(hero) }
                .widgetURL(hero.flatMap { photo in feed.map { WidgetLink.photo(photo, in: $0).url } })
        default:
            heroView(hero)
        }
    }

    private func heroView(_ hero: WidgetPhoto?) -> some View {
        PhotoCell(photo: hero, feed: feed)
            .overlay(alignment: .bottomLeading) {
                caption(hero)
                    .allowsHitTesting(false)
            }
    }
}

/// A widget with nothing to show: a symbol, a title and what to do.
struct MessageView: View {
    let icon: String
    let title: Text
    var detail: Text?
    var family: WidgetFamily = .systemMedium

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(family == .systemSmall ? .title2 : .title)
                .foregroundStyle(MatTheme.orchidText)
                .widgetAccentable()
            title
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
            if let detail {
                detail
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(family == .systemSmall ? 4 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension WidgetPhoto {
    /// The day it was taken in words (`10. Dezember 2023`).
    var dayText: Text? {
        date.map { Text(verbatim: $0.formatted(CameraTime.style().day().month(.wide).year())) }
    }
}
