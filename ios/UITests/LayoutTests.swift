import MatTestSupport
import XCTest

/// Every page of the app, on the phone and on the iPad, at its top and with its rows scrolled under the bar: no two controls lie over one another, none is cut off
/// at the edge, nothing of a row shows between the buttons of the bar (user 26.12.2026, first in MatDo: "teilweise sind die buttons in der ios app übereinander
/// oder an der falschen stelle"). What is wrong is said by `LayoutCheck`; all of it at the end, not only the first. The library is the invented one of `DemoServer`.
class LayoutTests: XCTestCase {
    fileprivate class var isDark: Bool { ProcessInfo.processInfo.environment["MATPHOTO_APPEARANCE"] == "dark" }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var wrong: [String] = []
    private var prefix = ""
    private var server = DemoServer()

    override func setUp() {
        continueAfterFailure = true
        wrong = []
        server = DemoServer()
    }

    override func tearDown() {
        server.stop()
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(wrong.isEmpty, "\n" + wrong.joined(separator: "\n"))
    }

    // each a start of its own: together they would take longer than a test may on a busy Mac
    func test1SignIn() { signIn("a", Self.usual) }
    func test2Photos() { photos("a", Self.usual) }
    func test3Choosing() { choosing("a", Self.usual) }
    func test4Viewer() { viewer("a", Self.usual) }
    func test5Improve() { improve("a", Self.usual) }
    func test6Albums() { albums("a", Self.usual) }
    func test7Lists() { lists("a", Self.usual) }
    func test8Explore() { explore("a", Self.usual) }
    func test9Backup() { backup("a", Self.usual) }
    func test10FirstBackup() { firstBackup("a", Self.usual) }
    func test11Import() { importing("a", Self.usual) }
    func test12Settings() { settings("a", Self.usual) }
    func test13Questions() { questions("a", Self.usual) }
    func test14TwoServers() { twoServers("a", Self.usual) }
    func test15SignInLargeLetters() { signIn("b", Self.large) }
    func test16PhotosLargeLetters() { photos("b", Self.large) }
    func test17ChoosingLargeLetters() { choosing("b", Self.large) }
    func test18ViewerLargeLetters() { viewer("b", Self.large) }
    func test19ImproveLargeLetters() { improve("b", Self.large) }
    func test20AlbumsLargeLetters() { albums("b", Self.large) }
    func test21ListsLargeLetters() { lists("b", Self.large) }
    func test22ExploreLargeLetters() { explore("b", Self.large) }
    func test23BackupLargeLetters() { backup("b", Self.large) }
    func test24FirstBackupLargeLetters() { firstBackup("b", Self.large) }
    func test25ImportLargeLetters() { importing("b", Self.large) }
    func test26SettingsLargeLetters() { settings("b", Self.large) }
    func test27QuestionsLargeLetters() { questions("b", Self.large) }
    func test28TwoServersLargeLetters() { twoServers("b", Self.large) }

    private static let usual = "UICTContentSizeCategoryL", large = "UICTContentSizeCategoryAccessibilityM"

    private func launch(_ size: String, signedIn: Bool = true, more: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        // (no target an earlier run kept, "[]" as data; the bar with "Undo" stays for a test that takes longer than a finger)
        app.launchArguments += ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-UIPreferredContentSizeCategoryName", size, "-connections.current", "test-matphoto",
                                "-waiting.putOffAt", "0", "-backup.targets", "<5b5d>", "-MoveBarLinger", "40"]
        var variables = ["MATPHOTO_APPEARANCE": Self.isDark ? "dark" : "light", "MATPHOTO_NO_QUESTIONS": "1", "MATPHOTO_FORGET": "1"]
        if signedIn {
            variables.merge(["MATPHOTO_SERVER": server.start(), "MATPHOTO_TOKEN": "demo", "MATPHOTO_NAME": "Familie Beispiel", "MATPHOTO_ACCOUNT": "anna@example.com"]) { $1 }
        } else {
            variables["MATPHOTO_RESET"] = "1"
        }
        for (name, value) in variables.merging(more, uniquingKeysWith: { $1 }) { app.launchEnvironment[name] = value }
        app.launch(for: self)
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        if !(signedIn ? item(app, "tile") : app.textFields["server"]).waitForExistence(timeout: 60) {
            check(app, "00-not-started")
            XCTFail("the first page did not come")
        }
        sleep(2)
        return app
    }

    // MARK: the pages

    private func signIn(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size, signedIn: false)
        look(app, "01-sign-in", steps: 2)
        toTop(app)
        app.textFields["server"].tap()
        app.textFields["server"].typeText("photo example")
        look(app, "02-sign-in-address", steps: 1)
        app.swipeUp()
        reach(app, app.buttons["setUpNAS"])
        app.buttons["setUpNAS"].tap()
        XCTAssertTrue(app.textFields["nasHost"].waitForExistence(timeout: 10))
        look(app, "03-nas")
    }

    private func photos(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        look(app, "10-photos")
        toTop(app)
        tap(app, "photoFilter")
        look(app, "11-filter", steps: 1)
        away(app)
        let field = app.searchFields.firstMatch
        for _ in 0..<4 where !(field.exists && field.isHittable) { app.swipeDown() }
        field.tap()
        field.typeText("Garda")
        XCTAssertTrue(item(app, "foundAlbum").waitForExistence(timeout: 10))
        look(app, "12-search", steps: 1)
    }

    private func choosing(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        tap(app, "select")
        look(app, "15-select", steps: 2)
        for index in 6..<9 { app.descendants(matching: .any).matching(identifier: "tile").element(boundBy: index).tap() }
        look(app, "16-chosen", steps: 1)
        tap(app, "addToList")
        look(app, "17-chosen-lists", steps: 1)
        away(app)
        tap(app, "moreChosen")
        look(app, "18-chosen-more", steps: 1)
        away(app)
        tap(app, "move")
        XCTAssertTrue(item(app, "albumChoice").waitForExistence(timeout: 10))
        look(app, "19-move")
        toTop(app)
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("Hoch")
        look(app, "19b-move-search", steps: 1)
    }

    private func viewer(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        app.descendants(matching: .any).matching(identifier: "tile").element(boundBy: 2).tap()
        XCTAssertTrue(item(app, "closeViewer").waitForExistence(timeout: 10))
        look(app, "20-viewer", steps: 1)
        tap(app, "more")
        look(app, "21-viewer-more", steps: 1)
        away(app)
        tap(app, "info")
        XCTAssertTrue(item(app, "closeInfo").waitForExistence(timeout: 10))
        look(app, "22-info", x: isPad ? 0.87 : nil)
        tap(app, "closeInfo")
        sleep(1)
        tap(app, "rejectButton")
        look(app, "23-viewer-rejected", steps: 1)
        if !isPad {
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(2)
            look(app, "24-viewer-across", steps: 1)
            XCUIDevice.shared.orientation = .portrait
            sleep(2)
        }
        tap(app, "more")
        app.buttons["In den Papierkorb"].firstMatch.tap()
        XCTAssertTrue(item(app, "undoMove").waitForExistence(timeout: 10))
        look(app, "25-viewer-bar", steps: 1)
        tap(app, "closeViewer")
        XCTAssertTrue(item(app, "closeViewer").waitForNonExistence(timeout: 5))
        look(app, "26-photos-bar", steps: 1)
    }

    private func improve(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        app.descendants(matching: .any).matching(identifier: "tile").element(boundBy: 2).tap()
        tap(app, "improve")
        XCTAssertTrue(item(app, "look-auto").waitForExistence(timeout: 20))
        look(app, "30-improve", steps: 1)
        tap(app, "look-crisp")
        tap(app, "compare")
        look(app, "31-improve-compare", steps: 1)
        let sliders = item(app, "tone-exposure")
        if sliders.exists {
            let from = item(app, "tone-sky").coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.1))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -160)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        look(app, "32-improve-sliders", steps: 1)
        XCUIDevice.shared.orientation = isPad ? .portrait : .landscapeLeft
        sleep(2)
        look(app, "33-improve-turned", steps: 1)
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        sleep(2)
        tap(app, "cancelImprove")
        let stay = app.alerts.buttons["Abbrechen"].firstMatch
        XCTAssertTrue(stay.waitForExistence(timeout: 5), "no way back")
        XCTAssertTrue(app.alerts.buttons["Verwerfen"].firstMatch.exists)
        look(app, "34-improve-discard", steps: 1)
        stay.tap()
        XCTAssertTrue(stay.waitForNonExistence(timeout: 5))
        XCTAssertTrue(item(app, "cancelImprove").isHittable, "the page went, and with it the changes")
    }

    private func albums(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        open(app, "albums")
        XCTAssertTrue(item(app, "album").waitForExistence(timeout: 10))
        look(app, "40-albums")
        toTop(app)
        tap(app, "add")
        look(app, "41-add", steps: 1)
        away(app)
        tap(app, "albumMenu")
        look(app, "42-album-menu", steps: 1)
        away(app)
        item(app, "album").tap()
        sleep(1)
        look(app, "43-folder", steps: 2)
        let long = app.descendants(matching: .any).matching(identifier: "album").matching(NSPredicate(format: "label CONTAINS 'Hochzeit'")).firstMatch
        reach(app, long)
        long.tap()
        XCTAssertTrue(item(app, "folderMenu").waitForExistence(timeout: 10))
        sleep(1)
        look(app, "44-album")
        toTop(app)
        tap(app, "folderMenu")
        look(app, "45-album-more", steps: 1)
        away(app)
        tap(app, "addPhotosToAlbum")
        XCTAssertTrue(item(app, "addPhotos").waitForExistence(timeout: 10))
        look(app, "46-add-photos", steps: 2)
        app.buttons["Abbrechen"].firstMatch.tap()
        sleep(1)
        back(app)
        back(app)
        aside(app, "rejected")
        look(app, "47-rejected", steps: 2)
        if !isPad { back(app) }
        aside(app, "trash")
        openTrash(app)
        look(app, "48-trash", steps: 2)
        app.buttons["Auswählen"].firstMatch.tap()
        look(app, "49-trash-choosing", steps: 1)
    }

    private func lists(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        openLists(app)
        look(app, "50-lists", steps: 2)
        toTop(app)
        let row = item(app, "list")
        row.swipeLeft()
        sleep(1)
        look(app, "51-list-swiped", steps: 1)
        // (a row that is swiped goes off the screen to make room for its buttons; everything else there counts)
        wrong.removeAll { $0.contains("51-list-swiped – OUT OF THE SCREEN: button “list|") }
        row.swipeRight()
        sleep(1)
        let long = app.descendants(matching: .any).matching(identifier: "list").matching(NSPredicate(format: "label CONTAINS 'Kalender'")).firstMatch
        long.tap()
        XCTAssertTrue(item(app, "tile").waitForExistence(timeout: 10))
        look(app, "52-list", steps: 2)
    }

    private func explore(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        open(app, "explore")
        XCTAssertTrue(item(app, "allPeople").waitForExistence(timeout: 10))
        look(app, "55-explore")
        toTop(app)
        // (three times: the bar stayed drawn down only once in several runs)
        for time in 1...3 {
            if time > 1 { back(app) }
            tap(app, "allPeople")
            XCTAssertTrue(item(app, "personCard").waitForExistence(timeout: 10))
            if time == 1 { look(app, "56-people", steps: 2) }
            toTop(app)
            tap(app, "peopleMenu")
            if time == 1 { look(app, "57-people-menu", steps: 1) }
            away(app)
            XCTAssertTrue(app.buttons["Ausgeblendete zeigen"].firstMatch.waitForNonExistence(timeout: 5), "the menu stays")
            searchBelowTitle(app)
        }
        let people = seen(app, "personCard")
        if people.count > 1 { people[1].tap() } else { XCTFail("no person is seen") }
        XCTAssertTrue(item(app, "personMenu").waitForExistence(timeout: 10))
        look(app, "58-person", steps: 2)
        back(app)
        back(app)
        reach(app, item(app, "exploreAll.places"))
        tap(app, "exploreAll.places")
        sleep(1)
        look(app, "59-places", steps: 2)
        toTop(app)
        if let card = seen(app, "exploreCard").first { card.tap() } else { XCTFail("no place is seen") }
        XCTAssertTrue(item(app, "tile").waitForExistence(timeout: 10))
        look(app, "60-place", steps: 2)
    }

    private func backup(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size, more: Self.targets)
        open(app, "backup")
        XCTAssertTrue(item(app, "backupHeadline").waitForExistence(timeout: 20))
        sleep(2)
        look(app, "61-backup")
        toTop(app)
        reach(app, item(app, "target"))
        item(app, "target").tap()
        XCTAssertTrue(item(app, "targetEnabled").waitForExistence(timeout: 5))
        look(app, "62-target")
        back(app)
        reach(app, item(app, "backupSettings"))
        tap(app, "backupSettings")
        look(app, "63-backup-settings", steps: 2)
        for (index, page) in ["schedule", "notBackedUpAlbums", "notBackedUpPhotos"].enumerated() {
            let row = item(app, page)
            toTop(app)
            reach(app, row)
            guard row.exists else { XCTFail("no \(page)"); continue }
            row.tap()
            sleep(2)
            look(app, "6\(index + 4)-\(page)", steps: 2)
            back(app)
        }
        back(app)
        reach(app, item(app, "history"))
        tap(app, "history")
        sleep(1)
        look(app, "67-history")
    }

    /// Without a target: the card that makes the first one, and the page to choose another.
    private func firstBackup(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        open(app, "backup")
        XCTAssertTrue(item(app, "addTarget").waitForExistence(timeout: 20))
        look(app, "70-first-backup", steps: 2)
        toTop(app)
        reach(app, item(app, "addTarget"))
        tap(app, "addTarget")
        XCTAssertTrue(item(app, "targetNAS").waitForExistence(timeout: 10))
        look(app, "71-add-target", steps: 2)
        reach(app, item(app, "targetServer"))
        tap(app, "targetServer")
        XCTAssertTrue(app.textFields["server"].waitForExistence(timeout: 5))
        look(app, "72-connect", steps: 1)
    }

    private func importing(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size)
        waiting(app)
        look(app, "73-waiting", steps: 2)
        openReview(app)
        look(app, "74-review")
        toTop(app)
        let group = item(app, "importGroup")
        reach(app, group)
        group.tap()
        XCTAssertTrue(item(app, "importSelect").waitForExistence(timeout: 10))
        look(app, "75-group", steps: 2)
        toTop(app)
        let tiles = app.descendants(matching: .any).matching(identifier: "importTile")
        tap(app, "importSelect")
        tiles.element(boundBy: 0).tap()
        tiles.element(boundBy: 1).tap()
        look(app, "76-group-chosen", steps: 2)
        tap(app, "importMove")
        look(app, "77-group-move", steps: 1)
        away(app)
        tap(app, "importSelect")
        tiles.element(boundBy: 0).tap()
        XCTAssertTrue(item(app, "importViewerClose").waitForExistence(timeout: 10))
        sleep(1)
        look(app, "78-import-viewer", steps: 1)
        tap(app, "importViewerClose")
        sleep(1)
        back(app)
        back(app)
        tap(app, "waitingClose")
        sleep(1)

        open(app, "albums")
        tap(app, "add")
        tap(app, "import")
        // (with large letters "Analyse" is below the screen)
        XCTAssertTrue(app.navigationBars["Import"].waitForExistence(timeout: 10))
        look(app, "79-import")
        app.staticTexts["Scans Oma"].firstMatch.tap()
        sleep(2)
        look(app, "79b-import-done", steps: 2)
    }

    private func settings(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size, more: Self.targets)
        open(app, "settings")
        look(app, "80-settings")
        toTop(app)
        item(app, "connection").tap()
        XCTAssertTrue(item(app, "disconnect").waitForExistence(timeout: 5))
        look(app, "81-connection", steps: 2)
        back(app)
        reach(app, item(app, "inboxRulesLink"))
        tap(app, "inboxRulesLink")
        XCTAssertTrue(item(app, "inboxRule").waitForExistence(timeout: 10))
        look(app, "82-rules", steps: 2)
        toTop(app)
        app.descendants(matching: .any).matching(identifier: "inboxRule").element(boundBy: 1).tap()
        XCTAssertTrue(item(app, "inboxRuleName").waitForExistence(timeout: 5))
        look(app, "83-rule")
        back(app)
        reach(app, item(app, "addInboxRule"))
        tap(app, "addInboxRule")
        toTop(app)
        look(app, "84-rules-changed", steps: 1)
        tap(app, "leaveInboxRules")
        look(app, "85-rules-leave", steps: 1)
        app.buttons["Verwerfen"].firstMatch.tap()
        sleep(1)
        reach(app, item(app, "about"))
        tap(app, "about")
        look(app, "86-about", steps: 2)
    }

    /// A question is in the middle with its own way back, whatever it was asked from.
    private func questions(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch(size, more: Self.targets)
        func ask(_ name: String) {
            // ("Zurück" beside "Import abbrechen")
            let no = app.alerts.buttons.matching(NSPredicate(format: "label IN {'Abbrechen', 'Zurück'}")).firstMatch
            XCTAssertTrue(no.waitForExistence(timeout: 5), "\(name): a question with a way back")
            look(app, name, steps: 1)
            if no.exists { no.tap() } else { away(app) }
            sleep(1)
        }

        open(app, "albums")
        let album = app.descendants(matching: .any).matching(identifier: "albumMenu").matching(NSPredicate(format: "label CONTAINS 'Garten'")).firstMatch
        reach(app, album)
        album.tap()
        tap(app, "trashAlbum")
        ask("90-trash-album")
        toTop(app)
        aside(app, "trash")
        openTrash(app)
        app.buttons["Papierkorb leeren"].firstMatch.tap()
        ask("91-empty-trash")

        if !isPad {
            back(app)
            if item(app, "trashOf").exists { back(app) }
        }
        openLists(app)
        item(app, "list").press(forDuration: 1.2)
        app.buttons["Liste löschen"].firstMatch.tap()
        ask("92-delete-list")

        open(app, "settings")
        item(app, "connection").tap()
        reach(app, item(app, "disconnect"))
        tap(app, "disconnect")
        ask("93-disconnect")
        back(app)

        open(app, "backup")
        reach(app, item(app, "target"))
        item(app, "target").tap()
        let enabled = app.switches["targetEnabled"].firstMatch
        XCTAssertTrue(enabled.waitForExistence(timeout: 5))
        for _ in 0..<2 { enabled.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap(); sleep(1) }
        ask("94-which-photos")
        let remove = app.buttons["Ziel entfernen"].firstMatch
        reach(app, remove)
        remove.tap()
        ask("95-remove-target")
        back(app)
        reach(app, item(app, "backupSettings"))
        tap(app, "history")
        // (only with a run to clear)
        let clear = app.buttons["Leeren"].firstMatch
        if clear.waitForExistence(timeout: 5), clear.isEnabled {
            clear.tap()
            ask("96-clear-history")
        }

        open(app, "photos")
        waiting(app)
        openReview(app)
        let cancel = item(app, "importCancel")
        reach(app, cancel, tries: 16)
        cancel.tap()
        ask("97-cancel-import")
    }

    /// Two servers and libraries with the names somebody gave them: the pages keep their buttons.
    private func twoServers(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let name = "photo.familie-mustermann.example.com"
        server.names = ["a": "Fotos der Familie Mustermann", "b": "Archiv der Familie Mustermann-Beispiel"]
        let app = launch(size, more: Self.targets.merging(["MATPHOTO_NAME": name, "MATPHOTO_SECOND": "https://zwei.familie-mustermann.invalid"]) { $1 })
        if isPad {
            reach(app, app.staticTexts["Archiv der Familie Mustermann-Beispiel"].firstMatch, x: 0.12)
            look(app, "a0-sidebar", steps: 1)
        }
        tap(app, "librarySwitcher")
        look(app, "a1-switcher", steps: 1)
        app.buttons["Fotos der Familie Mustermann"].firstMatch.tap()
        sleep(1)
        look(app, "a2-photos", steps: 2)
        for id in ["librarySwitcher", "photoFilter", "select"] { XCTAssertTrue(item(app, id).exists, "\(id) has room in the bar") }
        open(app, "albums")
        sleep(1)
        look(app, "a3-albums", steps: 2)
        for id in ["librarySwitcher", "add"] { XCTAssertTrue(item(app, id).exists, "\(id) has room in the bar") }
        openLists(app)
        look(app, "a4-lists", steps: 1)
        open(app, "backup")
        sleep(1)
        look(app, "a5-backup", steps: 2)
        open(app, "settings")
        look(app, "a6-settings", steps: 2)
        toTop(app)
        item(app, "connection").tap()
        XCTAssertTrue(item(app, "disconnect").waitForExistence(timeout: 5))
        look(app, "a7-connection", steps: 2)
        // (the library chosen is kept: the next test begins with all of them)
        open(app, "photos")
        tap(app, "librarySwitcher")
        app.buttons["Alle Bibliotheken"].firstMatch.tap()
        sleep(1)
    }

    private static let targets = ["MATPHOTO_BACKUP_LIBRARY": "a", "MATPHOTO_DEMO_STATS": "1"]

    // MARK: ways

    /// A page: a tab of the phone, a row of the iPad's sidebar.
    private func open(_ app: XCUIApplication, _ page: String) {
        if isPad {
            let row = item(app, "sidebar." + page)
            // (large letters and long names: the rows at the top are scrolled away)
            for _ in 0..<3 where !(row.exists && row.isHittable) {
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.35))
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 350)), withVelocity: .fast, thenHoldForDuration: 0)
                sleep(1)
            }
            row.tap()
        } else {
            app.tabBars.buttons.element(boundBy: ["photos", "albums", "explore", "backup", "settings"].firstIndex(of: page) ?? 0).tap()
        }
        sleep(2)
        // (which of the two is shown is kept)
        if page == "albums", !isPad { showCollections(app, "Alben") }
    }

    private func showCollections(_ app: XCUIApplication, _ name: String) {
        let change = item(app, "collectionsSwitch")
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        app.segmentedControls.buttons[name].firstMatch.tap()
        sleep(1)
    }

    private func openLists(_ app: XCUIApplication) {
        if isPad { return open(app, "lists") }
        open(app, "albums")
        showCollections(app, "Listen")
        XCTAssertTrue(item(app, "list").waitForExistence(timeout: 5))
        sleep(1)
    }

    /// "Rejected" and "Trash": at the end of the albums, on the iPad in the sidebar.
    private func aside(_ app: XCUIApplication, _ page: String) {
        if isPad { return open(app, page) }
        reach(app, item(app, page + "Link"), tries: 16)
        tap(app, page + "Link")
        sleep(1)
    }

    /// The trash of the first library, of a list of them.
    private func openTrash(_ app: XCUIApplication) {
        if item(app, "trashOf").waitForExistence(timeout: 3) { item(app, "trashOf").tap() }
        XCTAssertTrue(app.buttons["Papierkorb leeren"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
    }

    /// What the line above the photos opens.
    private func waiting(_ app: XCUIApplication) {
        XCTAssertTrue(item(app, "waitingLine").waitForExistence(timeout: 20))
        let sort = app.buttons.matching(NSPredicate(format: "label == 'Einsortieren'"))
        (0..<sort.count).map { sort.element(boundBy: $0) }.first(where: \.isHittable)?.tap()
        XCTAssertTrue(item(app, "waitingClose").waitForExistence(timeout: 10))
        sleep(1)
    }

    private func openReview(_ app: XCUIApplication) {
        let review = app.buttons.matching(NSPredicate(format: "identifier IN {'waitingFolder.review', 'waitingYear.review'}")).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        review.tap()
        XCTAssertTrue(item(app, "importGroup").waitForExistence(timeout: 20))
        sleep(1)
    }

    // MARK: helpers

    private func item(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tap(_ app: XCUIApplication, _ identifier: String) {
        let element = item(app, identifier)
        guard element.waitForExistence(timeout: 10) else { return XCTFail("no \(identifier)") }
        element.tap()
        sleep(1)
    }

    /// Beside a menu or a question without a way back.
    private func away(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        sleep(1)
    }

    private func back(_ app: XCUIApplication) {
        // (on the iPad the first button of a bar may be the one of the sidebar)
        let buttons = app.navigationBars.buttons.matching(identifier: "BackButton")
        let shown = (0..<buttons.count).map { buttons.element(boundBy: $0) }.last(where: \.isHittable)
        (shown ?? app.navigationBars.element(boundBy: max(app.navigationBars.count - 1, 0)).buttons.element(boundBy: 0)).tap()
        sleep(1)
    }

    private func toTop(_ app: XCUIApplication) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: isPad ? 0.6 : 0.5, dy: 0.35))
        for _ in 0..<4 { from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 400)), withVelocity: .fast, thenHoldForDuration: 0) }
        sleep(1)
        searchBelowTitle(app)
    }

    /// The search field of the phone stands right below the title: a bar drawn down beyond its top once stayed as high as that, and its field covered the first row of the page.
    private func searchBelowTitle(_ app: XCUIApplication) {
        guard !isPad else { return }
        for field in app.searchFields.allElementsBoundByIndex.map(\.frame) where field.height > 0 {
            // (the bar the field belongs to: that of a sheet lies below the one of the page)
            guard let bar = app.navigationBars.allElementsBoundByIndex.map(\.frame.minY).filter({ $0 <= field.minY }).max() else { continue }
            let title = app.navigationBars.staticTexts.allElementsBoundByIndex.map(\.frame).filter { $0.minY >= bar && $0.maxY <= field.minY }.map(\.maxY).max() ?? 0
            XCTAssertLessThanOrEqual(field.minY - max(bar + 44, title), 60, "a hole in the bar above the search field \(field)")
        }
    }

    /// Those that are wholly on the screen, clear of the bars (what lies outside cannot even be asked whether it can be tapped).
    private func seen(_ app: XCUIApplication, _ id: String) -> [XCUIElement] {
        let height = app.windows.firstMatch.frame.height
        return app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex.filter {
            let frame = $0.frame
            return frame.minY > 140 && frame.maxY < height * 0.86 && frame.minX > (isPad ? 340 : 0) && $0.isHittable
        }
    }

    /// Draws the page up until the element stands clear of the bars.
    private func reach(_ app: XCUIApplication, _ element: XCUIElement, x: CGFloat? = nil, tries: Int = 10) {
        let height = app.windows.firstMatch.frame.height
        _ = element.waitForExistence(timeout: 2)
        for _ in 0..<tries where !(element.exists && element.isHittable && element.frame.maxY < height * 0.86) {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: x ?? (isPad ? 0.6 : 0.5), dy: 0.6))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -height * 0.3)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
    }

    /// The page as it opens, a little scrolled (the rows under the bar) and at its end.
    private func look(_ app: XCUIApplication, _ name: String, steps: Int = 3, x: CGFloat? = nil) {
        sleep(1)
        check(app, name)
        guard steps > 1 else { return }
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: x ?? (isPad ? 0.6 : 0.5), dy: 0.62))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        check(app, name + "-scrolled")
        guard steps > 2 else { return }
        for _ in 0..<3 { from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -420)), withVelocity: .fast, thenHoldForDuration: 0) }
        sleep(1)
        check(app, name + "-end")
    }

    private func check(_ app: XCUIApplication, _ name: String) {
        let name = "\(isPad ? "ipad-" : "")\(Self.isDark ? "dark-" : "")\(prefix)\(name)"
        let picture = XCUIScreen.main.screenshot()
        if let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !folder.isEmpty {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? IPadScreenshotCase.upright(picture).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
            LayoutCheck.write(app, name, to: folder)
        }
        guard let findings = try? LayoutCheck.findings(in: app) else { return XCTFail("\(name): no snapshot") }
        wrong += findings.filter(\.isWrong).map { "\(name) – \($0)" }
    }
}

/// The same pages in the dark, with the usual letters (one run then takes the pictures of both).
final class LayoutDarkTests: LayoutTests {
    override fileprivate class var isDark: Bool { true }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(name.contains("LargeLetters"), "the usual letters are enough in the dark")
    }
}
