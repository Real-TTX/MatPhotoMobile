import SwiftUI
import XCTest
@testable import MatPhoto

/// The pictures scrolled away leave the memory (user 15.12.2026: "die App schließt sich manchmal" – without a crash report, as when iOS ends an app that
/// takes too much). The tiles of the grid and the pages of the viewer kept every one they had shown, so the pictures still held are counted themselves.
@MainActor
final class PictureMemoryTests: XCTestCase {
    /// Makes pictures and knows which of them are still held by anyone.
    private final class Pictures {
        private struct Weak { weak var image: UIImage? }
        private var made: [Weak] = []

        var count: Int { made.count }
        var held: Int { made.filter { $0.image != nil }.count }

        func make() -> UIImage {
            let image = PictureMemoryTests.picture(CGSize(width: 36, height: 24))
            made.append(Weak(image: image))
            return image
        }
    }

    nonisolated private static func picture(_ size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// Shows a view in a window of its own and answers the scroll view in it.
    private func show(_ view: some View) async throws -> UIScrollView {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: AnyView(view))
        window.isHidden = false
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        func find(_ view: UIView) -> UIScrollView? {
            (view as? UIScrollView) ?? view.subviews.lazy.compactMap(find).first
        }
        return try XCTUnwrap(find(window))
    }

    private struct Tile: View {
        let id: Int
        let pictures: Pictures
        @State private var picture = ShownPicture()

        var body: some View {
            ZStack {
                if let image = picture.image {
                    Image(uiImage: image).resizable()
                } else {
                    Color.gray
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .shows(picture, key: "test/\(id)") { pictures.make() }
        }
    }

    /// Forty screens of tiles: held are those of the screen and some around it.
    func testTilesScrolledAwayLetGoOfTheirPictures() async throws {
        let pictures = Pictures()
        let scroll = try await show(ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 4), spacing: 2) {
                ForEach(0..<4000, id: \.self) { Tile(id: $0, pictures: pictures) }
            }
        })
        for _ in 0..<40 {
            scroll.contentOffset.y += scroll.bounds.height
            try await Task.sleep(for: .milliseconds(30))
        }

        await eventually("those scrolled away are gone") { pictures.held < 200 }
        XCTAssertGreaterThan(pictures.count, 800, "the grid was scrolled")
    }

    /// The connection is back: a tile on the screen gets its picture without being touched (it stayed grey until it was scrolled away and back).
    func testATileGetsItsPictureOnceItCanBeLoaded() async throws {
        let pictures = Pictures()
        let picture = ShownPicture()
        var asked = 0
        var isOffline = true
        _ = try await show(ScrollView {
            Color.gray.frame(height: 80).shows(picture, key: "test/offline", pauses: [.milliseconds(20)]) {
                asked += 1
                return isOffline ? nil : pictures.make()
            }
        })
        await eventually("it is asked for again") { asked > 3 }
        XCTAssertNil(picture.image)
        isOffline = false
        await eventually("it is there") { picture.image != nil }
        let before = asked
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(asked, before)
    }

    private struct Page: View {
        let id: Int
        let pictures: Pictures
        @State private var picture = ShownPicture()
        @State private var zoomed = false

        var body: some View {
            ZoomableImage(image: picture.image, zoomed: $zoomed) {}
                .shows(picture, key: "test/\(id)") { pictures.make() }
        }
    }

    func testPagesSwipedAwayLetGoOfTheirPictures() async throws {
        let pictures = Pictures()
        let scroll = try await show(ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(0..<200, id: \.self) { id in
                    Page(id: id, pictures: pictures).containerRelativeFrame([.horizontal, .vertical])
                }
            }
        })
        for _ in 0..<60 {
            scroll.contentOffset.x += scroll.bounds.width
            try await Task.sleep(for: .milliseconds(30))
        }

        await eventually("those swiped away are gone") { pictures.held < 6 }
        XCTAssertGreaterThan(pictures.count, 40, "the pages were passed")
    }

    /// The viewer itself with previews as MatPhoto sends them (15 MB each in the memory): fifty photos would take 750 MB.
    func testTheViewerDoesNotGrowWithEveryPhoto() async throws {
        StubServer.reset()
        let namespace = ImagePipeline.namespace
        let connection = "memory-test"
        ImagePipeline.namespace = connection
        addTeardownBlock { @MainActor in
            ImagePipeline.namespace = namespace
            await ImagePipeline.shared.forget(connection)
        }

        let photos = try (1...80).map { id in
            let json = #"{"id":"\#(id)","albumPath":"A","fileName":"IMG_\#(id).JPG","kind":"photo","takenDate":"2026-07-14T10:00:00","pictureVersion":"v"}"#
            return PhotoItem(library: "1", media: try JSONDecoder().decode(Media.self, from: Data(json.utf8)))
        }
        let preview = try XCTUnwrap(Self.picture(CGSize(width: 2400, height: 1600)).jpegData(compressionQuality: 0.7))
        let thumb = try XCTUnwrap(Self.picture(CGSize(width: 360, height: 240)).jpegData(compressionQuality: 0.7))
        let folder = ImagePipeline.shared.file(of: ImagePipeline.key(photos[0], .thumb)).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for photo in photos {
            try preview.write(to: ImagePipeline.shared.file(of: ImagePipeline.key(photo, .preview)))
            try thumb.write(to: ImagePipeline.shared.file(of: ImagePipeline.key(photo, .thumb)))
        }

        let library = PhotoLibrary(api: StubServer.api, store: LibraryStore(connection: connection, in: scratchFolder()))
        let scroll = try await show(ViewerView(library: library, items: photos, start: photos[0], api: StubServer.api))
        let before = Self.footprint()
        for index in 0..<50 {
            scroll.contentOffset.x += scroll.bounds.width
            let key = ImagePipeline.key(photos[index + 1], .preview)
            await eventually("photo \(index + 2) is shown") { ImagePipeline.shared.cached(key) != nil }
            try await Task.sleep(for: .milliseconds(20))
        }

        let grown = Self.footprint() - before
        XCTAssertLessThan(grown, 350, "MB (the pictures kept for coming back may take 96)")
    }

    /// What iOS ends an app by, in MB.
    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let size = Int(count)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: size) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint >> 20) : 0
    }
}
