import XCTest

/// Choosing photos with a finger, the choice of an album, the bar with "Undo", the page Albums and the search – against the test MatPhoto, on an iPhone and on an
/// iPad (`SCREENSHOT_CLASS=MovesScreenshotTests`). What it moves it takes back with "Undo".
final class MovesScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var look: String { (isPad ? "ipad-" : "") + (environment["MATPHOTO_APPEARANCE"] ?? "light") }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to walk through")
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE",
                                "-albums.segment", "albums", "-MoveBarLinger", "60"]
        for (name, value) in environment where name.hasPrefix("MATPHOTO_") {
            app.launchEnvironment[name] = value
        }
        app.launch()
        // (iOS itself may just have started the app, without these variables: the page to connect a server. Once more)
        if app.textFields["server"].waitForExistence(timeout: 5) {
            app.terminate()
            app.launch()
        }
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        expect(tile(app, 0), in: app, "timeline", timeout: 60)
        sleep(3)
        return app
    }

    func test1ChooseWithAFinger() throws {
        let app = launch()
        shot("40-photos")
        app.buttons["select"].tap()
        XCTAssertEqual(chosen(app), 0)
        // (the first days of the samples have a photo or two: from the first tile of a day with several, sideways and down)
        let tiles = app.descendants(matching: .any).matching(identifier: "tile").allElementsBoundByIndex.filter(\.isHittable)
        let row = Dictionary(grouping: tiles) { Int($0.frame.minY) }.values.filter { $0.count >= 3 }.min { $0[0].frame.minY < $1[0].frame.minY }
        let line = try XCTUnwrap(row, "no row of three").sorted { $0.frame.minX < $1.frame.minX }
        draw(app, from: line[0], to: line[2])
        XCTAssertEqual(chosen(app), 3, "a finger drawn over three photos")
        shot("41-drawn")
        // begun on a chosen one it takes them out again
        draw(app, from: line[2], to: line[1])
        XCTAssertEqual(chosen(app), 1)

        // up and down it scrolls, as ever
        let before = chosen(app)
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -250)))
        XCTAssertEqual(chosen(app), before, "scrolling chose something")
        middle.withOffset(CGVector(dx: 0, dy: -200)).press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 200)))

        app.buttons["dayMark"].firstMatch.tap()
        sleep(1)
        shot("42-choosing")
        app.buttons["selectAll"].tap()
        XCTAssertGreaterThan(chosen(app), 10)
        app.buttons["selectAll"].tap()
        XCTAssertEqual(chosen(app), 0)
        app.buttons["select"].tap()

        // the menu of a tile begins with "Select"
        tile(app, 1).press(forDuration: 1.2)
        expect(app.buttons["selectFromMenu"], in: app, "42b-menu")
        shot("42b-menu")
        app.buttons["selectFromMenu"].tap()
        sleep(1)
        XCTAssertEqual(chosen(app), 1)
        app.terminate()
    }

    func test2MoveAndUndo() throws {
        let app = launch()
        app.buttons["select"].tap()
        // (2 to 4: of one day, so the name of a new album begins with it)
        for index in [2, 3, 4] { tile(app, index).tap() }
        XCTAssertEqual(chosen(app), 3)
        app.buttons["move"].tap()
        expect(item(app, "albumChoice"), in: app, "43-picker")
        sleep(2)
        shot("43-picker")
        let name = app.textFields["newAlbumName"].value as? String ?? ""
        XCTAssertNotNil(name.range(of: "^[0-9]{4}[.-][0-9]{2}[.-][0-9]{2}", options: .regularExpression), "no date in the name of a new album: \(name)")
        // (on the iPad the same way down closes the sheet)
        if !isPad {
            app.swipeUp()
            sleep(1)
            shot("43b-picker-all")
            app.swipeDown()
        }

        // (on the iPad the page behind the sheet has a search as well)
        let search = app.searchFields[label("Alben suchen", "Search albums")].firstMatch
        search.tap()
        search.typeText("Polish")
        expect(app.buttons["createFound"], in: app, "44-picker-search")
        shot("44-picker-search")
        app.buttons["createFound"].tap()
        let undo = app.buttons["undoMove"]
        expect(undo, in: app, "45-moved", timeout: 40)
        shot("45-moved")

        // the text opens the album, and "Undo" works from there
        app.buttons["moveText"].firstMatch.tap()
        sleep(2)
        shot("46-album-opened")
        if undo.exists {
            undo.tap()
        } else {
            XCTFail("the bar went before the album was open")
        }
        XCTAssertTrue(undo.waitForNonExistence(timeout: 40))
        sleep(3)
        shot("47-undone")
        app.terminate()
    }

    func test3Albums() throws {
        let app = launch()
        if isPad {
            item(app, "sidebar.albums").tap()
        } else {
            app.tabBars.buttons.element(boundBy: 1).tap()
        }
        if isPad {
            XCTAssertNotNil(Int(item(app, "sidebar.trash").value as? String ?? ""), "the trash of the sidebar says no number")
            item(app, "sidebar.explore").tap()
            expect(app.navigationBars[label("Entdecken", "Explore")], in: app, "sidebar-explore", timeout: 6)
            setAside(app, "trash")
            shot("55-trash")
            setAside(app, "rejected")
            shot("55b-rejected")
            item(app, "sidebar.albums").tap()
        }
        expect(item(app, "album"), in: app, "50-albums")
        sleep(2)
        shot("50-albums")
        let menu = app.buttons["albumMenu"].firstMatch
        if menu.waitForExistence(timeout: 3) {
            menu.tap()
            sleep(1)
            shot("51-album-menu")
            if app.buttons["placeAlbum"].exists {
                app.buttons["placeAlbum"].tap()
                sleep(2)
                shot("52-album-into")
                app.buttons[label("Abbrechen", "Cancel")].firstMatch.tap()
                sleep(1)
            }
        }

        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        if search.waitForExistence(timeout: 3) {
            search.tap()
            search.typeText("2026")
            sleep(2)
            shot("53-albums-search")
            app.buttons[label("Abbrechen", "Cancel")].firstMatch.tapIfThere()
            app.buttons[label("Schließen", "Close")].firstMatch.tapIfThere()
        }

        if !isPad {
            let trash = app.buttons["trashLink"]
            for _ in 0..<12 where !(trash.exists && trash.isHittable) { app.swipeUp() }
            XCTAssertTrue(trash.exists, "no trash at the end of the albums")
            shot("54-albums-end")
            trash.tap()
            sleep(2)
            // (two libraries or more: each has a trash of its own, the first of them is opened)
            let empty = app.buttons[label("Papierkorb leeren", "Empty trash")].firstMatch
            let several = !empty.waitForExistence(timeout: 3)
            if several {
                app.collectionViews.buttons.firstMatch.tap()
                _ = empty.waitForExistence(timeout: 10)
                sleep(1)
            }
            shot("55-trash")
            if !app.staticTexts[label("Der Papierkorb ist leer", "The trash is empty")].exists {
                XCTAssertTrue(empty.isHittable, "the tab bar lies over the buttons of the trash")
            }
            app.navigationBars.buttons.firstMatch.tap()
            if several {
                sleep(1)
                app.navigationBars.buttons.firstMatch.tap()
            }
            for _ in 0..<12 { app.swipeDown() }
        } else {
            // (out of the search, with the keyboard on the screen)
            setAside(app, "trash")
            item(app, "sidebar.albums").tap()
            sleep(1)
        }

        // into the first album with photos of its own
        for _ in 0..<3 where !app.buttons["addPhotosToAlbum"].exists {
            item(app, "album").tap()
            sleep(2)
            if app.buttons["select"].exists && app.buttons["addPhotosToAlbum"].exists { break }
        }
        shot("56-album")
        XCTAssertTrue(app.navigationBars.staticTexts.allElementsBoundByIndex.contains { $0.isHittable && !$0.label.isEmpty }, "no room for the name of the album")
        app.buttons["addPhotosToAlbum"].tap()
        expect(app.buttons["addPhotos"], in: app, "57-add-photos")
        sleep(3)
        shot("57-add-photos")
        XCTAssertEqual(chosen(app), 0)
        app.terminate()
    }

    func test4Search() throws {
        let app = launch()
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 2) { app.swipeDown() }
        expect(search, in: app, "60-search")
        search.tap()
        search.typeText("2026")
        sleep(3)
        shot("60-search")
        search.typeText(" xyzzy")
        sleep(2)
        shot("61-search-nothing")
        app.terminate()
    }

    // MARK: -

    /// Opens "Trash" or "Rejected" in the sidebar of the iPad.
    private func setAside(_ app: XCUIApplication, _ row: String) {
        item(app, "sidebar.\(row)").tap()
        let title = row == "trash" ? label("Papierkorb", "Trash") : label("Abgelehnt", "Rejected")
        let bar = app.navigationBars.matching(NSPredicate(format: "identifier BEGINSWITH %@", title)).firstMatch
        expect(bar, in: app, "sidebar-\(row)", timeout: 6)
        sleep(1)
    }

    /// How many photos the title says are chosen.
    private func chosen(_ app: XCUIApplication) -> Int {
        let title = app.staticTexts["chosenCount"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "no number of the chosen photos")
        return Int(title.label.prefix { $0.isNumber }) ?? 0
    }

    private func draw(_ app: XCUIApplication, from: XCUIElement, to: XCUIElement) {
        let middle = CGVector(dx: 0.5, dy: 0.5)
        from.coordinate(withNormalizedOffset: middle).press(forDuration: 0.05, thenDragTo: to.coordinate(withNormalizedOffset: middle))
        usleep(400_000)
    }

    private func label(_ german: String, _ english: String) -> String {
        (environment["SCREENSHOT_LANGUAGE"] ?? "de") == "de" ? german : english
    }

    private func tile(_ app: XCUIApplication, _ index: Int) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "tile").element(boundBy: index)
    }

    private func item(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func expect(_ element: XCUIElement, in app: XCUIApplication, _ name: String, timeout: TimeInterval = 10) {
        guard !element.waitForExistence(timeout: timeout) else { return }
        shot(name + "-failed")
        if let folder = environment["SCREENSHOT_DIR"] {
            try? app.debugDescription.write(toFile: folder + "/" + name + "-failed.txt", atomically: true, encoding: .utf8)
        }
        XCTFail("\(name): \(element) did not appear")
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        guard let folder = environment["SCREENSHOT_DIR"], !folder.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(look).png"))
    }
}

private extension XCUIElement {
    func tapIfThere() {
        if exists && isHittable { tap() }
    }
}
