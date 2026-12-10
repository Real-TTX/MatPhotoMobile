#if DEBUG
import MatKit
import SwiftUI
import WidgetKit

/// The widgets as the lock screen, StandBy and a tinted home screen draw them (DEBUG, `MATPHOTO_WIDGET_GALLERY=1|2|3`): the views of the extension in
/// the sizes of an iPhone 18 Pro Max, fed from what the app left in the app group. Rendering mode and the dimmed always-on display are set in the
/// environment as WidgetKit sets them; the one colour of the lock screen and the tint are drawn here only roughly (the system does that itself) –
/// enough to see contrast, cut text and what is hidden while locked.
/// Page 1: the lock screen on a light and a dark wallpaper, 2: dimmed (always-on) and tinted, 3: locked (privacy).
struct WidgetGallery: View {
    let page: Int
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // the app writes the feed a few seconds after its sync: read again every two seconds
        SwiftUI.TimelineView(.periodic(from: .now, by: 2)) { context in
            let feed = WidgetStore.feed()
            let memories = PhotoTimeline.memories(at: context.date, step: 0, feed: feed)
            let backup = BackupEntry(date: context.date, summary: WidgetStore.backup())
            ScrollView {
                VStack(spacing: 18) {
                    switch page {
                    case 1:
                        section("Lock screen – light wallpaper") {
                            lockScreen(memories, backup, wallpaper: .light)
                        }
                        section("Lock screen – dark wallpaper") {
                            lockScreen(memories, backup, wallpaper: .dark)
                        }
                    case 2:
                        section("Always-on (dimmed)") {
                            lockScreen(memories, backup, wallpaper: .dimmed)
                        }
                        section("Tinted home screen") {
                            tinted(memories, backup)
                        }
                    default:
                        section("Locked: StandBy hides what is private") {
                            locked(memories, backup, feed: feed)
                        }
                    }
                }
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .accessibilityIdentifier(feed == nil ? "widgetGalleryEmpty" : "widgetGallery")
        }
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 30)
            content()
        }
    }

    private enum Wallpaper {
        case light, dark, dimmed
    }

    /// Inline above the clock, circular and rectangular below it – in one colour, as the lock screen draws them.
    private func lockScreen(_ memories: PhotoEntry, _ backup: BackupEntry, wallpaper: Wallpaper) -> some View {
        let ink: Color = wallpaper == .light ? Color.black.opacity(0.75) : .white
        return VStack(spacing: 8) {
            HStack(spacing: 14) {
                accessory(PhotoEntryView(entry: memories, forcedFamily: .accessoryInline), width: 170, height: 22)
                accessory(BackupEntryView(entry: backup, forcedFamily: .accessoryInline), width: 170, height: 22)
            }
            .font(.subheadline.weight(.semibold))
            Text(Date(), format: .dateTime.hour().minute())
                .font(.system(size: 76, weight: .semibold, design: .rounded))
            HStack(spacing: 12) {
                accessory(PhotoEntryView(entry: memories, forcedFamily: .accessoryCircular), width: 72, height: 72)
                accessory(BackupEntryView(entry: backup, forcedFamily: .accessoryCircular), width: 72, height: 72)
                accessory(PhotoEntryView(entry: memories, forcedFamily: .accessoryRectangular), width: 172, height: 76)
            }
            accessory(BackupEntryView(entry: backup, forcedFamily: .accessoryRectangular), width: 172, height: 76)
        }
        .foregroundStyle(ink)
        .saturation(0)
        .opacity(wallpaper == .dimmed ? 0.6 : 1)
        .environment(\.widgetRenderingMode, .vibrant)
        .environment(\.isLuminanceReduced, wallpaper == .dimmed)
        .environment(\.colorScheme, wallpaper == .light ? .light : .dark)
        .padding(.vertical, 16)
        .frame(width: 400)
        .background(background(wallpaper), in: RoundedRectangle(cornerRadius: 30, style: .continuous))
    }

    private func background(_ wallpaper: Wallpaper) -> some ShapeStyle {
        switch wallpaper {
        case .light: LinearGradient(colors: [Color(hex: 0xF6D5B8), Color(hex: 0xC9DDF2)], startPoint: .top, endPoint: .bottom)
        case .dark: LinearGradient(colors: [Color(hex: 0x3A2350), Color(hex: 0x0E1A2B)], startPoint: .top, endPoint: .bottom)
        case .dimmed: LinearGradient(colors: [Color.black, Color(hex: 0x0B0B12)], startPoint: .top, endPoint: .bottom)
        }
    }

    private func accessory(_ content: some View, width: CGFloat, height: CGFloat) -> some View {
        content
            .frame(width: width, height: height)
            .clipped()
            .border(Color.gray.opacity(0.25), width: 0.5)
    }

    /// StandBy and a home screen while locked: what is marked private is drawn redacted.
    private func locked(_ memories: PhotoEntry, _ backup: BackupEntry, feed: PhotoFeed?) -> some View {
        let album = feed?.albums.first { $0.photos.count >= 3 }
        let albumEntry = PhotoEntry(date: Date(), feed: feed, photos: album?.photos ?? [], kind: .album(name: album?.name ?? ""))
        return VStack(spacing: 14) {
            HStack(spacing: 14) {
                tile(PhotoEntryView(entry: memories, forcedFamily: .systemSmall), width: 170, height: 170, photo: true)
                tile(BackupEntryView(entry: backup, forcedFamily: .systemSmall), width: 170, height: 170)
            }
            tile(PhotoEntryView(entry: albumEntry, forcedFamily: .systemMedium), width: 364, height: 170, photo: true)
            tile(BackupEntryView(entry: backup, forcedFamily: .systemMedium), width: 364, height: 170)
        }
        .redacted(reason: .privacy)
        .environment(\.colorScheme, .dark)
        .padding(16)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
    }

    /// The tinted home screen (iOS 18 and later): the symbols and words in the tint, the photos in their colours (`photoRendering`).
    private func tinted(_ memories: PhotoEntry, _ backup: BackupEntry) -> some View {
        HStack(spacing: 14) {
            tile(PhotoEntryView(entry: memories, forcedFamily: .systemSmall), width: 170, height: 170, photo: true)
            tile(BackupEntryView(entry: backup, forcedFamily: .systemSmall), width: 170, height: 170, fill: Color.white.opacity(0.12))
                .saturation(0)
                .colorMultiply(Color(hex: 0xFFC58A))
        }
        .environment(\.widgetRenderingMode, .accented)
        .environment(\.colorScheme, .dark)
        .padding(16)
        .background(LinearGradient(colors: [Color(hex: 0x40250F), Color(hex: 0x120A04)], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 30, style: .continuous))
    }

    private func tile(_ content: some View, width: CGFloat, height: CGFloat, photo: Bool = false, fill: Color? = nil) -> some View {
        content
            .padding(photo ? 0 : 16)
            .frame(width: width, height: height)
            .background(fill ?? (photo ? Color.black : Color(uiColor: .secondarySystemBackground)))
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}
#endif
