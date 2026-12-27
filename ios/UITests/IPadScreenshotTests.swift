import MatTestSupport
import XCTest

/// The iPad's layout against the test MatPhoto (`SCREENSHOT_CLASS=IPadScreenshotTests`, on an iPad simulator of its own): the sidebar beside the
/// timeline, an album, Explore, the viewer with the info as the inspector, the settings and the backup no wider than a page – held across and upright,
/// light and dark – and a narrow window (Slide Over, a third of the screen: `MATPHOTO_NARROW=1`) with the tabs of the phone. It writes nothing.
final class IPadScreenshotTests: IPadScreenshotCase {
    override var prefix: String { "MATPHOTO_" }

    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = XCUIApplication.noWaitForCrashReports
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to show")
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

    /// An album opened from the search, the iPad turned: the page must fill the screen. iPadOS laid other pages out as if the keyboard were still up, which no frame
    /// says, only the picture (`.matPushedPage()`) – so the tiles are large and the album (`SCREENSHOT_ALBUM`, Gardasee) has enough of them to reach the end.
    func test4OpenedFromTheSearchAndTurned() throws {
        let app = launch("light")
        app.launchArguments += ["-timeline.columns", "2"]
        app.launch(for: self)
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(tile(app), in: app, "ipad-12-found-album-across", timeout: 60)
        let search = app.searchFields.firstMatch
        expect(search, in: app, "ipad-12-found-album-across")
        search.tap()
        search.typeText(environment["SCREENSHOT_ALBUM"] ?? "Gardasee")
        let album = item(app, "foundAlbum")
        expect(album, in: app, "ipad-12-found-album-across")
        album.tap()
        sleep(3)
        shot(app, "ipad-12-found-album-across")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        shot(app, "ipad-13-found-album-upright")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot(app, "ipad-14-found-album-across-again")
    }

    /// "Improve" on the iPad (`SCREENSHOT_PHOTO` as in `ScreenshotTests.test13Improve`): the sliders beside the photo held across, below it upright. Nothing is
    /// saved.
    func test5Improve() throws {
        let app = launch("light")
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(tile(app), in: app, "ipad-15-improve-across", timeout: 60)
        if let media = environment["SCREENSHOT_PHOTO"] {
            app.open(URL(string: "matphoto://photo?connection=test-matphoto&library=1&media=\(media)")!)
        } else {
            tile(app).tap()
        }

        expect(app.buttons["improve"], in: app, "ipad-15-improve-across")
        sleep(2)
        app.buttons["improve"].tap()
        let look = app.buttons["look-dramatic-sky"]
        expect(look, in: app, "ipad-15-improve-across", timeout: 20)
        look.tap()
        sleep(4)
        shot(app, "ipad-15-improve-across")
        XCTAssertGreaterThan(app.sliders["tone-vignette"].frame.minX, app.images["improvedPhoto"].frame.maxX - 1, "held across, the sliders lie beside the photo")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        shot(app, "ipad-16-improve-upright")
        XCTAssertTrue(app.sliders["tone-vignette"].isHittable, "upright, the last slider is out of sight")
        XCTAssertTrue(look.isSelected, "turned upright, the values are gone")
        app.buttons["compare"].tap()
        sleep(2)
        shot(app, "ipad-17-improve-compare")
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

        // the photo lies beside its info, and swiping goes on there photo by photo
        let closeInfo = app.buttons["closeInfo"], photo = shownPhoto(app)
        let first = photo.label
        XCTAssertLessThanOrEqual(photo.frame.maxX, closeInfo.frame.minX, "held across, the info lies over the photo")
        photo.swipeLeft()
        sleep(2)
        let next = shownPhoto(app).label
        XCTAssertNotEqual(next, first, "a swipe beside the info goes to the next photo")
        shot(app, "ipad-06b-viewer-info-next-across-\(look)")

        // upright: the photo and its info narrower, then the timeline
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        shot(app, "ipad-07-viewer-info-upright-\(look)")
        XCTAssertEqual(shownPhoto(app).label, next, "turned, the photo stays")
        XCTAssertLessThanOrEqual(shownPhoto(app).frame.maxX, closeInfo.frame.minX, "upright, the info lies over the photo")
        closeInfo.tap()
        sleep(1)
        XCTAssertEqual(shownPhoto(app).label, next, "without its info the photo stays")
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
        expectReadable(app, "ipad-10-backup-across-\(look)")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        shot(app, "ipad-11-backup-upright-\(look)")
    }

    private func tile(_ app: XCUIApplication) -> XCUIElement {
        item(app, "tile")
    }

    /// The photo on the screen. The pages beside it are found as well: XCUITest lists what the app hides from VoiceOver, too.
    private func shownPhoto(_ app: XCUIApplication) -> XCUIElement {
        let pages = app.descendants(matching: .any).matching(identifier: "viewerPhoto").allElementsBoundByIndex
        return pages.first(where: \.isHittable) ?? item(app, "viewerPhoto")
    }
}
