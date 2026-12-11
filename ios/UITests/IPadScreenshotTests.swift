import XCTest

/// The iPad's layout against the test MatPhoto (`SCREENSHOT_CLASS=IPadScreenshotTests`, on an iPad simulator of its own): the sidebar beside the
/// timeline, an album, Explore, the viewer with the info as the inspector, the settings and the backup no wider than a page – held across and upright,
/// light and dark – and a narrow window (Slide Over, a third of the screen: `MATPHOTO_NARROW=1`) with the tabs of the phone. It writes nothing.
final class IPadScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the layout of the iPad: on an iPad simulator only")
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to show")
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    func test1Light() throws {
        tour("light")
    }

    func test2Dark() throws {
        tour("dark")
    }

    func test3Narrow() throws {
        let app = launch("light", narrow: true)
        XCUIDevice.shared.orientation = .portrait
        // a narrow window is the phone: the tabs, no sidebar
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 30), "a narrow window shows the tabs")
        XCTAssertFalse(item(app, "sidebar.photos").exists)
        _ = tile(app).waitForExistence(timeout: 60)
        sleep(3)
        shot(app, "ipad-30-narrow")
    }

    private func tour(_ look: String) {
        let app = launch(look)
        XCUIDevice.shared.orientation = .landscapeLeft

        // across: the sidebar stays beside the page
        expect(tile(app), in: app, "ipad-01-photos-across-\(look)", timeout: 60)
        XCTAssertTrue(item(app, "sidebar.photos").waitForExistence(timeout: 5), "held across, the sidebar is shown")
        sleep(3) // the thumbnails
        shot(app, "ipad-01-photos-across-\(look)")

        item(app, "sidebar.albums").tap()
        let album = item(app, "album")
        expect(album, in: app, "ipad-02-albums-across-\(look)")
        sleep(2)
        shot(app, "ipad-02-albums-across-\(look)")
        album.tap()
        sleep(3)
        shot(app, "ipad-03-album-across-\(look)")

        item(app, "sidebar.explore").tap()
        sleep(4)
        shot(app, "ipad-04-explore-across-\(look)")

        // the viewer across, the info beside the photo (the inspector)
        item(app, "sidebar.photos").tap()
        expect(tile(app), in: app, "ipad-05-viewer-across-\(look)")
        app.descendants(matching: .any).matching(identifier: "tile").element(boundBy: 1).tap()
        sleep(3)
        shot(app, "ipad-05-viewer-across-\(look)")
        app.buttons["info"].tap()
        sleep(3)
        shot(app, "ipad-06-viewer-info-across-\(look)")

        // upright: the photo and its info narrower, then the timeline without the sidebar
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        shot(app, "ipad-07-viewer-info-upright-\(look)")
        let closeInfo = app.buttons["closeInfo"]
        if closeInfo.exists {
            closeInfo.tap()
            sleep(1)
        }
        app.buttons["closeViewer"].tap()
        XCTAssertTrue(app.buttons["closeViewer"].waitForNonExistence(timeout: 5), "the viewer did not close")
        sleep(2)
        shot(app, "ipad-08-photos-upright-\(look)")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        item(app, "sidebar.settings").tap()
        sleep(2)
        shot(app, "ipad-09-settings-across-\(look)")
        item(app, "sidebar.backup").tap()
        sleep(3)
        shot(app, "ipad-10-backup-across-\(look)")
        // a form no wider than a page (MatLayout.readableWidth, 680 points): its rows narrower than the page beside the sidebar
        let row = app.cells.firstMatch
        if row.exists {
            let width = row.frame.width
            let window = app.windows.firstMatch.frame.width
            XCTAssertLessThanOrEqual(width, 700, "the rows of the form are \(width) wide in a window \(window) wide")
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        shot(app, "ipad-11-backup-upright-\(look)")
    }

    private func launch(_ look: String, narrow: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        for (name, value) in environment where name.hasPrefix("MATPHOTO_") {
            app.launchEnvironment[name] = value
        }
        app.launchEnvironment["MATPHOTO_APPEARANCE"] = look
        if narrow {
            app.launchEnvironment["MATPHOTO_NARROW"] = "1"
        }

        app.launch()
        return app
    }

    private func item(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tile(_ app: XCUIApplication) -> XCUIElement {
        item(app, "tile")
    }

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
            try? Self.upright(screenshot).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }

    /// The screen as a person sees it: XCUIScreen gives the picture of a device held across as the upright panel, turned by a quarter.
    static func upright(_ screenshot: XCUIScreenshot) -> Data {
        let image = screenshot.image
        let orientation = XCUIDevice.shared.orientation
        guard orientation.isLandscape else {
            return screenshot.pngRepresentation
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        if image.size.width > image.size.height {
            // the turn is in the image's orientation (its PNG is the panel): drawn, it is applied
            return UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in image.draw(at: .zero) }
        }

        let size = CGSize(width: image.size.height, height: image.size.width)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            let cg = context.cgContext
            if orientation == .landscapeLeft {
                cg.translateBy(x: 0, y: size.height)
                cg.rotate(by: -.pi / 2)
            } else {
                cg.translateBy(x: size.width, y: 0)
                cg.rotate(by: .pi / 2)
            }
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}
