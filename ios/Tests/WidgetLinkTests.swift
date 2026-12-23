import SwiftUI
import XCTest
@testable import MatPhoto

/// A widget is tapped while something is open over a page of the app: that closes, and only then what was asked for shows. It is closed for good, too – it does
/// not come back when the photo is closed, and the page opens the next thing.
@MainActor
final class WidgetLinkTests: XCTestCase {
    /// What is on the screen, by the words of the test, and what the person does there.
    @Observable
    final class Screen {
        var shown: [String] = []
        /// Closes the photo of the widget.
        var closes = 0
        /// Opens something on the page.
        var opens = 0
        /// The message on the page.
        var hasMessage = false

        func view(_ name: String) -> some View {
            Text(verbatim: name)
                .onAppear { self.shown.append(name) }
                .onDisappear { self.shown.removeAll { $0 == name } }
        }
    }

    private struct Photo: Identifiable {
        let id: String
    }

    /// As `MainView`. Over the photo it opens a sheet may be open (it is being shared).
    private struct Main<Page: View>: View {
        let model: AppModel
        let screen: Screen
        var isShared = false
        @ViewBuilder let page: Page
        @State private var opened: Photo?
        @State private var sharing = false

        var body: some View {
            TabView {
                NavigationStack { page }
            }
            .fullScreenCover(item: $opened) { photo in
                screen.view("photo \(photo.id)")
                    .sheet(isPresented: $sharing) { screen.view("shared") }
                    .onAppear { sharing = isShared }
            }
            .followsLinks($opened) { link in
                guard case let .photo(_, _, media) = link else { return nil }
                return Photo(id: media)
            }
            .onChange(of: screen.closes) { opened = nil }
            .environment(model)
        }
    }

    /// As a grid with a photo open, or the "+" with the sheet of an import – over which something else may be open, which closes by itself (a file of the
    /// import) or not (the sheets of the viewer).
    private struct Page: View {
        let screen: Screen
        var isSheet = false
        var hasMore = false
        var moreCloses = false
        var changed = false
        @State private var opened = true
        @State private var more = false

        var body: some View {
            Group {
                if isSheet {
                    screen.view("page")
                        .sheet(isPresented: $opened) { content }
                } else {
                    screen.view("page")
                        .fullScreenCover(isPresented: $opened) { content }
                }
            }
            .closesForLinks { opened = false }
            .onChange(of: screen.opens) { opened = true }
        }

        private var content: some View {
            screen.view("open")
                .fullScreenCover(isPresented: $more) { screen.view("more") }
                .closesForLinks { if moreCloses { more = false } }
                .onAppear { more = hasMore }
                .keepsChanges(changed)
        }
    }

    @discardableResult
    private func show(_ view: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: AnyView(view))
        window.isHidden = false
        addTeardownBlock { @MainActor in
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
        return window
    }

    private func tap(_ media: String, _ model: AppModel) {
        model.open(WidgetLink.photo(connection: "c", library: "1", media: media).url)
    }

    /// (`onAppear` of a sheet comes before it has moved up)
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(700))
    }

    /// Opens a page with something open over it, taps a widget, closes its photo and opens the next thing on the page.
    private func follow(from open: String, _ page: (Screen) -> Page) async throws {
        let model = AppModel()
        let screen = Screen()
        try show(Main(model: model, screen: screen) { page(screen) })
        await eventually("\(open) is open") { screen.shown.last == open }
        try await settle()
        tap("2", model)
        await eventually("the photo shows") { screen.shown.last == "photo 2" && !screen.shown.contains("open") && !screen.shown.contains("more") }
        XCTAssertNil(model.link)
        try await settle()

        screen.closes += 1
        await eventually("the photo closes") { !screen.shown.contains("photo 2") }
        try await settle()
        XCTAssertFalse(screen.shown.contains("open"), "what was open before is back")
        screen.opens += 1
        await eventually("the page opens the next thing") { screen.shown.last == open }
    }

    func testThePhotoOfAGridCloses() async throws {
        try await follow(from: "open") { Page(screen: $0) }
    }

    /// The photo of the grid is just being moved: the picker over it closes with it.
    func testThePhotoOfAGridClosesWithWhatIsOpenOverIt() async throws {
        try await follow(from: "more") { Page(screen: $0, hasMore: true) }
    }

    func testASheetCloses() async throws {
        try await follow(from: "open") { Page(screen: $0, isSheet: true) }
    }

    /// The page of a sign-in opens over its sheet.
    func testASheetClosesWithWhatIsOpenOverIt() async throws {
        try await follow(from: "more") { Page(screen: $0, isSheet: true, hasMore: true) }
    }

    /// The files of an import with one of them open: two pages, one over the other, close at once.
    func testASheetClosesWithWhatClosesOverIt() async throws {
        try await follow(from: "more") { Page(screen: $0, isSheet: true, hasMore: true, moreCloses: true) }
    }

    /// The widget of the backup: nothing opens, but what is open over the pages covers its tab.
    func testNothingCoversTheBackup() async throws {
        let model = AppModel()
        let screen = Screen()
        try show(Main(model: model, screen: screen) { Page(screen: screen) })
        await eventually("a photo is open") { screen.shown.last == "open" }
        try await settle()
        model.open(WidgetLink.backup.url)
        await eventually("it is closed") { !screen.shown.contains("open") && model.link == nil }
    }

    /// The next widget tapped while the photo of the first one is being shared.
    func testAPhotoFollowsAnother() async throws {
        let model = AppModel()
        let screen = Screen()
        try show(Main(model: model, screen: screen, isShared: true) { screen.view("page") })
        await eventually("the page shows") { screen.shown == ["page"] }
        tap("1", model)
        await eventually("it is being shared") { screen.shown.last == "shared" }
        try await settle()
        tap("2", model)
        await eventually("the second photo shows") { screen.shown.contains("photo 2") && !screen.shown.contains("photo 1") }
    }

    /// Changes nobody saved yet: their sheet stays, and the link waits.
    func testChangesNobodySavedYetStay() async throws {
        let model = AppModel()
        let screen = Screen()
        try show(Main(model: model, screen: screen) { Page(screen: screen, isSheet: true, changed: true) })
        await eventually("the sheet is open") { screen.shown.last == "open" }
        try await settle()
        tap("2", model)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(screen.shown.last, "open")
        XCTAssertNotNil(model.link)
    }

    /// A message is there to be read: the photo shows once it was answered.
    func testAMessageIsReadFirst() async throws {
        struct Message: View {
            @Bindable var screen: Screen

            var body: some View {
                screen.view("page")
                    .alert("That did not work", isPresented: $screen.hasMessage) {}
            }
        }

        let model = AppModel()
        let screen = Screen()
        screen.hasMessage = true
        try show(Main(model: model, screen: screen) { Message(screen: screen) })
        await eventually("the page shows") { screen.shown == ["page"] }
        try await settle()
        tap("2", model)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(screen.hasMessage)
        XCTAssertFalse(screen.shown.contains("photo 2"))

        screen.hasMessage = false
        await eventually("the photo shows") { screen.shown.last == "photo 2" }
    }

    /// UIKit presents the field of a search as well, but within its page: nobody has to end the search first.
    func testAnOpenSearchHoldsNothingUp() async throws {
        struct Search: View {
            let screen: Screen
            @State private var text = ""

            var body: some View {
                List { screen.view("page") }
                    .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always))
            }
        }

        func search(of controller: UIViewController?) -> UISearchController? {
            controller?.navigationItem.searchController ?? controller?.children.lazy.compactMap { search(of: $0) }.first
        }

        let model = AppModel()
        let screen = Screen()
        let window = try show(Main(model: model, screen: screen) { Search(screen: screen) })
        window.makeKey()
        await eventually("the page has its field") { search(of: window.rootViewController) != nil }
        try await settle()
        let field = search(of: window.rootViewController)?.searchBar.searchTextField
        // (without the keyboard: the simulator writes pages of errors into the log for it)
        field?.inputView = UIView()
        field?.becomeFirstResponder()
        try await settle()
        XCTAssertNotNil(search(of: window.rootViewController)?.presentingViewController, "the search is not open")
        tap("2", model)
        await eventually("the photo shows") { screen.shown.last == "photo 2" }
        screen.closes += 1
        await eventually("the photo closes") { !screen.shown.contains("photo 2") }
    }
}
