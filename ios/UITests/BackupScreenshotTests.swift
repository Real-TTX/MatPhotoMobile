import XCTest

/// The pages of the backup and of what waits (`SCREENSHOT_CLASS=BackupScreenshotTests`): the line above the photos and the albums with what it opens, the card of
/// the first target, the page of the backup with its settings and details. It writes nothing: nothing is started, nothing sorted. `MATPHOTO_APPEARANCE=dark`
/// for the dark look; on an iPad the sidebar instead of the tabs.
final class BackupScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var suffix: String { environment["MATPHOTO_APPEARANCE"] == "dark" ? "-dark" : "" }

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ more: [String: String] = [:], without names: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // (the line is there again after a run that put it off; no target an earlier run kept – it would back this simulator up onto the test server: "[]" as data)
        app.launchArguments += ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-waiting.putOffAt", "0", "-backup.targets", "<5b5d>"]
        // (the largest type of the accessibility settings: `SCREENSHOT_LARGE_TYPE=1`)
        if environment["SCREENSHOT_LARGE_TYPE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        for (name, value) in environment where name.hasPrefix("MATPHOTO_") && !names.contains(name) {
            app.launchEnvironment[name] = value
        }
        for (name, value) in more { app.launchEnvironment[name] = value }
        // (the question of iOS would lie over the page)
        app.launchEnvironment["MATPHOTO_NO_QUESTIONS"] = "1"
        app.launch()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        return app
    }

    private func find(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func open(_ app: XCUIApplication, _ tab: String, _ index: Int) {
        let row = find(app, "sidebar.\(tab)")
        if row.waitForExistence(timeout: 3) { row.tap() } else { app.tabBars.buttons.element(boundBy: index).tap() }
        sleep(2)
    }

    /// (On the iPad the first button of a bar is the one of the sidebar.)
    private func back(_ app: XCUIApplication) {
        let button = app.navigationBars.buttons["BackButton"].firstMatch
        if button.waitForExistence(timeout: 2) { button.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        guard let folder = environment["SCREENSHOT_DIR"] else { return }
        try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)\(suffix).png"))
    }

    private func needsServer() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to show")
    }

    /// The line above the photos and the albums, what it opens, and a review left as it is.
    func test1TheLine() throws {
        try needsServer()
        let app = launch(without: ["MATPHOTO_BACKUP_LIBRARY", "MATPHOTO_NAS_BACKUP"])
        let line = find(app, "waitingLine")
        XCTAssertTrue(line.waitForExistence(timeout: 60), "nothing waits on the test server")
        sleep(3)
        shot(app, "b01-line-photos")
        open(app, "albums", 1)
        shot(app, "b02-line-albums")
        let sort = app.buttons.matching(NSPredicate(format: "label == %@", "Einsortieren"))
        tapShown(sort)
        XCTAssertTrue(app.buttons["waitingClose"].waitForExistence(timeout: 10), "the line opens what waits")
        sleep(2)
        shot(app, "b03-line-opened")
        // (a review left open: nothing new is made on the server)
        let folder = app.buttons.matching(identifier: "waitingFolder.review").firstMatch
        if folder.waitForExistence(timeout: 5) { folder.tap() }
        if app.buttons["importNow"].waitForExistence(timeout: 120) {
            sleep(3)
            shot(app, "b04-review")
            app.buttons["importGroup"].firstMatch.tap()
            sleep(3)
            shot(app, "b05-review-album")
            let album = find(app, "importGroupAlbum")
            if album.exists {
                album.tap()
                sleep(1)
                shot(app, "b06-review-album-menu")
            }
        }
        app.terminate()
    }

    private func tapShown(_ buttons: XCUIElementQuery) {
        let all = (0..<buttons.count).map { buttons.element(boundBy: $0) }
        guard let shown = all.first(where: \.isHittable) else {
            return XCTFail("none of them can be tapped: \(all.map { "\($0.label) \($0.frame)" })")
        }
        shown.tap()
    }

    /// Weeks of photos of this iPhone that wait, at a MatPhoto that sorts by year (`SCREENSHOT_BACKLOG=1`: one that answers so, with thousands waiting and no
    /// room left): the line, the years with the one button, the sorting under way, a review, the page of the backup that has stopped.
    func test4TheBacklog() throws {
        try needsServer()
        try XCTSkipIf(environment["SCREENSHOT_BACKLOG"] != "1", "no backlog to show")
        let app = launch(["MATPHOTO_BACKUP_LIBRARY": "1"])
        XCTAssertTrue(find(app, "waitingLine").waitForExistence(timeout: 60))
        sleep(6)
        shot(app, "b30-backlog-line")
        tapShown(app.buttons.matching(NSPredicate(format: "label == %@", "Einsortieren")))
        XCTAssertTrue(app.buttons["autoSortStart"].waitForExistence(timeout: 20))
        sleep(1)
        shot(app, "b31-backlog-years")
        app.buttons["waitingYear.review"].firstMatch.tap()
        XCTAssertTrue(app.buttons["importNow"].waitForExistence(timeout: 60))
        sleep(3)
        shot(app, "b32-review")
        let first = app.buttons["importGroup"].firstMatch
        for _ in 0..<4 where !(first.exists && first.isHittable) {
            app.swipeUp()
        }
        shot(app, "b32b-review-albums")
        first.tap()
        sleep(3)
        shot(app, "b33-review-album")
        try otherAlbum(app)
        back(app)
        sleep(1)
        back(app)
        sleep(1)
        app.buttons["autoSortStart"].tap()
        sleep(4)
        shot(app, "b34-sorting")
        app.buttons["waitingClose"].tap()
        sleep(3)
        open(app, "backup", 3)
        sleep(2)
        shot(app, "b35-backup-stopped")
        app.terminate()
    }

    /// "Other album …" of a group opens the albums, and the one chosen is its album then.
    private func otherAlbum(_ app: XCUIApplication) throws {
        let album = find(app, "importGroupAlbum")
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        album.tap()
        // (by its text: a menu does not hand on the identifiers of its entries)
        let other = app.buttons["Anderes Album …"].firstMatch
        sleep(1)
        shot(app, "b36-album-menu")
        XCTAssertTrue(other.waitForExistence(timeout: 5), "a new MatPhoto takes any album")
        other.tap()
        let choice = app.buttons.matching(identifier: "albumChoice").firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 20), "the albums open")
        shot(app, "b37-other-album")
        choice.tap()
        XCTAssertTrue(find(app, "importGroupName").waitForNonExistence(timeout: 10), "an album that is there keeps its name")
        sleep(1)
        shot(app, "b38-other-album-chosen")
    }

    /// No target yet: the card with its one button (not tapped: it would make this simulator a device of the test server), and "Set up differently".
    func test2TheFirstTarget() throws {
        try needsServer()
        let app = launch(without: ["MATPHOTO_BACKUP_LIBRARY", "MATPHOTO_NAS_BACKUP"])
        sleep(8)
        open(app, "backup", 3)
        XCTAssertTrue(app.buttons["setupStart"].waitForExistence(timeout: 30))
        shot(app, "b10-setup")
        app.buttons["addTarget"].tap()
        sleep(3)
        shot(app, "b11-setup-differently")
        app.terminate()
    }

    /// The page with a target (of a server out of reach, with made-up numbers), its settings, its details, the page of the target.
    func test3ThePage() throws {
        let app = launch(["MATPHOTO_SERVER": "http://127.0.0.1:9", "MATPHOTO_TOKEN": "none", "MATPHOTO_FORGET": "1", "MATPHOTO_BACKUP_LIBRARY": "1", "MATPHOTO_DEMO_STATS": "1"])
        sleep(6)
        open(app, "backup", 3)
        XCTAssertTrue(find(app, "backupHeadline").waitForExistence(timeout: 20))
        sleep(2)
        shot(app, "b20-backup")
        find(app, "target").tap()
        sleep(2)
        app.swipeUp()
        sleep(1)
        shot(app, "b21-target")
        back(app)
        sleep(1)
        let details = app.buttons["history"]
        for _ in 0..<5 where !(details.exists && details.isHittable) { app.swipeUp() }
        app.buttons["backupSettings"].tap()
        sleep(1)
        shot(app, "b22-backup-settings")
        back(app)
        sleep(1)
        details.tap()
        sleep(1)
        shot(app, "b23-details")
        app.terminate()
    }
}
