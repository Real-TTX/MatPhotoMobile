import XCTest

/// Walks through the app against a real MatPhoto and keeps a screenshot of every screen. The server and a token of the device sign-in come from the
/// environment of xcodebuild (`TEST_RUNNER_MATPHOTO_SERVER`, `TEST_RUNNER_MATPHOTO_TOKEN`); `TEST_RUNNER_SCREENSHOT_DIR` is where the PNGs go.
final class ScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(signedIn: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        if signedIn {
            app.launchEnvironment["MATPHOTO_SERVER"] = environment["MATPHOTO_SERVER"]
            app.launchEnvironment["MATPHOTO_TOKEN"] = environment["MATPHOTO_TOKEN"]
        }
        app.launch()
        return app
    }

    func test1SignIn() throws {
        let app = launch(signedIn: false)
        XCTAssertTrue(app.textFields["server"].waitForExistence(timeout: 10))
        shot(app, "01-sign-in")
    }

    func test2Tour() throws {
        try XCTSkipIf(environment["MATPHOTO_SERVER"] == nil || environment["MATPHOTO_TOKEN"] == nil, "no MatPhoto to walk through")
        let app = launch(signedIn: true)

        let tile = app.descendants(matching: .any).matching(identifier: "tile").firstMatch
        expect(tile, in: app, "02-timeline", timeout: 60)
        sleep(3) // the thumbnails
        shot(app, "02-timeline")

        // the second photo: the newest of the samples is a nearly empty screenshot
        app.descendants(matching: .any).matching(identifier: "tile").element(boundBy: 1).tap()
        sleep(3) // the preview
        shot(app, "03-viewer")
        let info = app.buttons["info"]
        if info.waitForExistence(timeout: 5) {
            info.tap()
            sleep(2)
            shot(app, "04-info")
            let closeInfo = app.buttons["closeInfo"]
            closeInfo.tap()
            XCTAssertTrue(closeInfo.waitForNonExistence(timeout: 5), "the info did not close")
        }
        // the viewer covers the tab bar: a tab tapped while it is open would hit its buttons
        let closeViewer = app.buttons["closeViewer"]
        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 5), "the viewer did not close")

        app.tabBars.buttons.element(boundBy: 1).tap()
        let album = app.descendants(matching: .any).matching(identifier: "album").firstMatch
        expect(album, in: app, "05-albums")
        sleep(2)
        shot(app, "05-albums")
        album.tap()
        sleep(3)
        shot(app, "06-album")

        app.tabBars.buttons.element(boundBy: 2).tap()
        sleep(2)
        shot(app, "07-backup")

        app.tabBars.buttons.element(boundBy: 3).tap()
        sleep(1)
        shot(app, "08-settings")
    }

    /// Waits for the element; when it does not come, keeps what the screen showed and its tree of elements (`<name>-failed.png/.txt`).
    private func expect(_ element: XCUIElement, in app: XCUIApplication, _ name: String, timeout: TimeInterval = 10) {
        guard !element.waitForExistence(timeout: timeout) else { return }
        shot(app, name + "-failed")
        if let folder = environment["SCREENSHOT_DIR"] {
            try? app.debugDescription.write(toFile: folder + "/" + name + "-failed.txt", atomically: true, encoding: .utf8)
        }
        XCTFail("\(name): \(element) did not appear")
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = environment["SCREENSHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }
}
