import SwiftUI
import XCTest
@testable import MatPhoto

/// The viewer: which photo is shown after one left it, and that the photos passed do not stay in the memory.
@MainActor
final class ViewerTests: XCTestCase {
    private func items(_ ids: [String]) -> [PhotoItem] {
        ids.map { id in
            let json = #"{"id":"\#(id)","albumPath":"A","fileName":"IMG_\#(id).JPG","kind":"photo","takenDate":"2026-07-14T10:00:00"}"#
            return PhotoItem(library: "1", media: try! JSONDecoder().decode(Media.self, from: Data(json.utf8)))
        }
    }

    func testThePhotoAfterTheOneThatWentComesNext() {
        let photos = items(["1", "2", "3"])
        let left = ViewerView.remove("1/2", from: photos, current: "1/2")
        XCTAssertEqual(left.items.map(\.id), ["1/1", "1/3"])
        XCTAssertEqual(left.current, "1/3")
        XCTAssertEqual(ViewerView.remove("1/3", from: photos, current: "1/3").current, "1/2", "after the last one the one before it")
        XCTAssertEqual(ViewerView.remove("1/1", from: photos, current: nil).current, "1/2")
    }

    /// The person has swiped on while MatPhoto moved the photo into the trash: the photo looked at stays.
    func testThePhotoShownStaysWhenAnotherOneWent() {
        let photos = items(["1", "2", "3", "4"])
        let left = ViewerView.remove("1/1", from: photos, current: "1/4")
        XCTAssertEqual(left.items.map(\.id), ["1/2", "1/3", "1/4"])
        XCTAssertEqual(left.current, "1/4")
        // gone already
        XCTAssertEqual(ViewerView.remove("1/9", from: photos, current: "1/4").items.count, 4)
    }

    func testTheViewerIsEmptyAfterTheLastOne() {
        let left = ViewerView.remove("1/1", from: items(["1"]), current: "1/1")
        XCTAssertTrue(left.items.isEmpty)
        XCTAssertNil(left.current)
    }

    /// The still picture of a video lay on the whole page, the player between the bars: the picture jumped when it began.
    func testAVideoLiesBetweenTheBarsBeforeItPlays() {
        let page: ClosedRange<CGFloat> = 0...800
        XCTAssertEqual(ViewerPage.insets(video: true, bars: 100...740, frame: page), EdgeInsets(top: 100, leading: 0, bottom: 60, trailing: 0))
        XCTAssertEqual(ViewerPage.insets(video: true, bars: nil, frame: page), EdgeInsets())
        XCTAssertEqual(ViewerPage.insets(video: true, bars: 100...CGFloat.infinity, frame: page).bottom, 0, "the bars are not measured yet")
        XCTAssertEqual(ViewerPage.insets(video: false, bars: 100...740, frame: page), EdgeInsets(), "a photo has the whole page")
    }

    /// VoiceOver found no photo at all in a grid.
    func testATileSaysWhatItShows() throws {
        let json = #"{"id":"1","albumPath":"A","fileName":"IMG_1.MOV","kind":"video","takenDate":"2026-07-14T10:05:00","favorite":true,"marks":{"flag":"reject"}}"#
        let video = PhotoItem(library: "1", media: try JSONDecoder().decode(Media.self, from: Data(json.utf8)))
        let taken = try XCTUnwrap(CameraTime.moment("2026-07-14T10:05:00")).formatted(CameraTime.style(date: .long, time: .shortened))
        XCTAssertEqual(ThumbnailTile.spoken(video), [String(localized: "Video"), taken, String(localized: "Favorite"), String(localized: "Rejected")].joined(separator: ", "))
        XCTAssertTrue(ThumbnailTile.spoken(items(["2"])[0]).hasPrefix(String(localized: "Photo")))
    }

    /// The pages beside the photo are made already: VoiceOver finds the one shown, and the buttons, but no other photo.
    func testVoiceOverFindsOnlyThePhotoShown() async throws {
        let photos = try (1...5).map { minute in
            let json = #"{"id":"\#(minute)","albumPath":"A","fileName":"IMG_\#(minute).JPG","kind":"photo","takenDate":"2026-07-14T10:0\#(minute):00"}"#
            return PhotoItem(library: "1", media: try JSONDecoder().decode(Media.self, from: Data(json.utf8)))
        }
        StubServer.reset()
        let library = PhotoLibrary(api: StubServer.api, store: LibraryStore(connection: "voice-test", in: scratchFolder()))
        try Self.wakeAccessibility()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ViewerView(library: library, items: photos, start: photos[2], api: StubServer.api))
        window.isHidden = false
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }

        let names = photos.map(ThumbnailTile.spoken)
        await eventually("the photo is found") { Self.spoken(in: window).contains(names[2]) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(Self.pages(in: window), 1, "the pages beside it are there")
        let found = Self.spoken(in: window)
        XCTAssertEqual(found.filter(names.contains), [names[2]], "of the photos only the one shown")
        XCTAssertTrue(found.contains(String(localized: "Close")), "the buttons are there: \(found)")
        XCTAssertFalse(found.contains(String(localized: "Next photo")), "the keys of a keyboard are no buttons for VoiceOver")
    }

    /// SwiftUI makes its elements only once somebody may ask for them.
    private static func wakeAccessibility() throws {
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        let library = try XCTUnwrap(dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let enable = try XCTUnwrap(dlsym(library, "_AXSSetAutomationEnabled"))
        unsafeBitCast(enable, to: (@convention(c) (Int32) -> Void).self)(1)
    }

    /// How many photos lie in a view, those beside the screen included.
    private static func pages(in view: UIView) -> Int {
        view.subviews.reduce(view is ZoomScrollView ? 1 : 0) { $0 + pages(in: $1) }
    }

    /// What VoiceOver says of a view, element by element, without anything hidden from it.
    private static func spoken(in root: NSObject) -> [String] {
        if root.accessibilityElementsHidden { return [] }
        if let view = root as? UIView, view.isHidden || view.alpha < 0.01 { return [] }
        if root.isAccessibilityElement { return [root.accessibilityLabel ?? ""] }
        if let elements = root.accessibilityElements { return elements.compactMap { $0 as? NSObject }.flatMap(spoken) }
        return (root as? UIView)?.subviews.flatMap { spoken(in: $0) } ?? []
    }
}
