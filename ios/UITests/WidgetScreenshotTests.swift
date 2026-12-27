import XCTest

/// The widgets on the home screen of the simulator: the app is opened against the test MatPhoto (it leaves the photos for the widgets in the app group),
/// then the widgets are added through the editing of the home screen and photographed. Run on a simulator of its own (it changes its home screen):
/// `SCREENSHOT_ONLY=WidgetScreenshotTests scripts/mac.sh screenshots` (build.sh `widget-shots` light and dark).
final class WidgetScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        _ = XCUIApplication.noWaitForCrashReports
        continueAfterFailure = false
    }

    /// The app fills the feed of the widgets, then they are added (once: the home screen keeps them).
    func test1AddWidgets() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty, "no MatPhoto for the photos of the widgets")
        let app = XCUIApplication()
        for (name, value) in environment where name.hasPrefix("MATPHOTO_") {
            app.launchEnvironment[name] = value
        }
        app.launch(for: self)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "tile").firstMatch.waitForExistence(timeout: 60), "no photos")
        // the feed after the sync, then the pictures it names
        sleep(25)
        XCUIDevice.shared.press(.home)
        sleep(2)

        for (index, group) in groups.enumerated() {
            home(page: index)
            // a new widget goes to the top of the page: the last one first
            for page in group.reversed() {
                try addWidget(page: page)
            }

            done()
        }

        let album = environment["SCREENSHOT_ALBUM"] ?? "Gardasee"
        if !album.isEmpty, let last = groups.indices.last {
            home(page: last)
            configureAlbum(album)
        }

        sleep(8)
        for index in groups.indices {
            home(page: index)
            shot("widgets-\(index + 1)")
        }

        // a tap on the photo of the small widget opens it in the app (page 1: memories medium, then the photo small at the left)
        home(page: 0)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.42)).tap()
        let viewer = XCUIApplication().buttons["closeViewer"]
        XCTAssertTrue(viewer.waitForExistence(timeout: 20), "the tap on the widget did not open the photo")
        sleep(3)
        shot("widget-opened")
    }

    /// The lock screen, StandBy while locked and a tinted home screen: the app's gallery of the widget views (`MATPHOTO_WIDGET_GALLERY`), light and dark.
    func test3Gallery() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty, "no MatPhoto for the photos of the widgets")
        for page in [1, 2, 3] {
            for look in ["light", "dark"] {
                let app = XCUIApplication()
                for (name, value) in environment where name.hasPrefix("MATPHOTO_") {
                    app.launchEnvironment[name] = value
                }
                app.launchEnvironment["MATPHOTO_WIDGET_GALLERY"] = "\(page)"
                app.launchEnvironment["MATPHOTO_APPEARANCE"] = look
                app.launch(for: self)
                // the feed of the widgets once the app has synced (the gallery reads it every two seconds), then its pictures
                XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "widgetGallery").firstMatch.waitForExistence(timeout: 90), "no feed")
                sleep(page == 1 && look == "light" ? 20 : 6)
                shot("gallery-\(page)-\(look)")
            }
        }
    }

    /// "People, albums and more" on the large photo widget of the last page (added by `test1AddWidgets`): its edit dialog, an album and a keyword
    /// (`SCREENSHOT_ALBUM`, `SCREENSHOT_KEYWORD`), a new photo every 15 minutes – then the widget. `WIDGET_TESTS=selection` (the home screen stays).
    func test4Selection() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty, "no MatPhoto for the photos of the widgets")
        let app = XCUIApplication()
        for (name, value) in environment where name.hasPrefix("MATPHOTO_") {
            app.launchEnvironment[name] = value
        }
        app.launch(for: self)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "tile").firstMatch.waitForExistence(timeout: 60), "no photos")
        // the feed with the people, keywords and lists to choose from
        sleep(20)
        guard let last = groups.indices.last else { return }
        home(page: last)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.53)).press(forDuration: 1.5)
        let edit = button(["Edit Widget", "Widget bearbeiten"])
        check(edit, "selection-edit-widget")
        edit.tap()
        sleep(2)
        let source = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@ OR label CONTAINS[c] %@",
                                                              "Zufällig", "By chance", "Personen, Alben")).firstMatch
        check(source, "selection-source")
        if !source.label.contains("Personen, Alben") {
            source.tap()
            sleep(1)
            let choice = springboard.descendants(matching: .any)
                .matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@", "Personen, Alben und mehr", "People, albums and more")).firstMatch
            check(choice, "selection-choice")
            choice.tap()
            sleep(2)
        }

        shot("widget-edit-selection")
        dump("widget-edit-selection")
        choose(row: "Alben", entry: environment["SCREENSHOT_ALBUM"] ?? "Gardasee")
        if let keyword = environment["SCREENSHOT_KEYWORD"], !keyword.isEmpty {
            choose(row: "Stichwörter", entry: keyword)
        }

        if let interval = scrolled(to: { self.springboard.buttons.matching(NSPredicate(format: "label ==[c] %@", "Jede Stunde")).firstMatch }, "selection-interval") {
            interval.tap()
            sleep(1)
            let quarter = springboard.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@", "Alle 15 Minuten")).firstMatch
            if soft(quarter, "selection-quarter") {
                quarter.tap()
                sleep(2)
            }
        }

        shot("widget-edit-selection-set")
        dump("widget-edit-selection-set")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        sleep(8)
        // chosen since the app last ran: the widget asks for it, the app makes the photos of the selection when it comes to the front
        shot("widget-selection-open-app")
        app.activate()
        sleep(25)
        home(page: last)
        sleep(6)
        shot("widget-selection")
    }

    /// The list `row` of the edit dialog (a section with "Neues Objekt hinzufügen"): `entry` added to it. The dialog is scrolled until the button of
    /// the section is there.
    private func choose(row: String, entry: String) {
        guard let add = scrolled(to: { self.addButton(below: row) }, "row-\(row)") else { return }
        add.tap()
        sleep(2)
        dump("row-\(row)")
        let item = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", entry)).firstMatch
        guard soft(item, "entry-\(row)") else { return }
        item.tap()
        sleep(2)
        shot("widget-edit-\(row)")
        dump("row-\(row)-chosen")
    }

    /// The "add" button of the section `header` that is on the screen.
    private func addButton(below header: String) -> XCUIElement? {
        let title = springboard.otherElements.matching(NSPredicate(format: "label ==[c] %@", header)).firstMatch
        guard title.exists else { return nil }
        let adds = springboard.buttons.matching(identifier: "editor.list.add-item").allElementsBoundByIndex
            .filter { $0.frame.minY > title.frame.minY && $0.isHittable }
            .sorted { $0.frame.minY < $1.frame.minY }
        return adds.first
    }

    /// Scrolls the edit dialog up a little at a time until `find` finds its element.
    private func scrolled(to find: () -> XCUIElement?, _ name: String) -> XCUIElement? {
        for _ in 0..<12 {
            if let element = find(), element.isHittable {
                return element
            }

            // a short drag held at its end: the dialog stops there (a swipe carries it past a section)
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
                .press(forDuration: 0.3, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.54)), withVelocity: .slow,
                       thenHoldForDuration: 0.5)
            sleep(1)
        }

        shot("soft-" + name)
        dump("soft-" + name)
        return nil
    }

    private func dump(_ name: String) {
        if let folder = environment["SCREENSHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? springboard.debugDescription.write(toFile: folder + "/tree-" + name + ".txt", atomically: true, encoding: .utf8)
        }
    }

    /// The home screen as it is (after the appearance was changed outside).
    func test2Shot() throws {
        for index in groups.indices {
            home(page: index)
            sleep(index == 0 ? 6 : 2)
            shot("widgets-\(index + 1)-\(environment["SCREENSHOT_SUFFIX"] ?? "now")")
        }
    }

    /// The pages of the gallery of MatPhoto (0–2 memories small/medium/large, 3–5 the photo, 6–7 the backup) per page of the home screen, top to bottom:
    /// `SCREENSHOT_WIDGETS=1,3,6;2,7;4,5`. The top widget of the last page is set to the album `SCREENSHOT_ALBUM` (Gardasee).
    private var groups: [[Int]] {
        (environment["SCREENSHOT_WIDGETS"] ?? "1,3,6;2,7;4,5").split(separator: ";").map { $0.split(separator: ",").compactMap { Int($0) } }
    }

    /// The first page of the home screen, then `page` pages to the right.
    private func home(page: Int) {
        XCUIDevice.shared.press(.home)
        sleep(1)
        XCUIDevice.shared.press(.home)
        sleep(1)
        for _ in 0..<page {
            springboard.swipeLeft()
            sleep(1)
        }
    }

    // MARK: - the editing of the home screen

    private func button(_ labels: [String]) -> XCUIElement {
        // "Widget hinzufügen" comes with a symbol before it
        let predicate = NSPredicate(format: labels.map { _ in "label ENDSWITH[c] %@" }.joined(separator: " OR "), argumentArray: labels)
        return springboard.buttons.matching(predicate).firstMatch
    }

    /// Adds the widget of the gallery's page `page` of MatPhoto (its widgets one after the other, each in its sizes).
    private func addWidget(page: Int) throws {
        if !button(["Done", "Fertig"]).exists {
            // a long press on the home screen between the apps
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.86)).press(forDuration: 2)
            sleep(1)
        }

        let edit = button(["Edit", "Bearbeiten"])
        if edit.waitForExistence(timeout: 4) {
            edit.tap()
            let add = button(["Add Widget", "Widget hinzufügen"])
            check(add, "add-widget")
            add.tap()
        } else {
            let plus = button(["Add Widget", "Widget hinzufügen", "Add", "Hinzufügen"])
            check(plus, "plus")
            plus.tap()
        }

        sleep(2)
        let search = springboard.searchFields.firstMatch
        check(search, "search")
        search.tap()
        search.typeText("MatPhoto")
        sleep(2)
        let result = springboard.cells.containing(NSPredicate(format: "label CONTAINS[c] 'MatPhoto'")).firstMatch
        let anyResult = result.exists ? result : springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'MatPhoto'")).element(boundBy: 0)
        check(anyResult, "result")
        anyResult.tap()
        sleep(2)
        for _ in 0..<page {
            springboard.swipeLeft()
            usleep(700_000)
        }

        let add = button(["Add Widget", "Widget hinzufügen"])
        check(add, "gallery-add-\(page)")
        add.tap()
        sleep(2)
    }

    /// "Edit Widget" on the top widget of the page: an album instead of photos by chance. Leaves it as it is when a step is not found.
    private func configureAlbum(_ album: String) {
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.19)).press(forDuration: 1.5)
        guard soft(button(["Edit Widget", "Widget bearbeiten"]), "edit-widget") else { return }
        button(["Edit Widget", "Widget bearbeiten"]).tap()
        sleep(2)
        let random = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@", "Zufällig", "By chance")).firstMatch
        guard soft(random, "source") else { return }
        random.tap()
        sleep(1)
        let choice = springboard.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@", "Ein Album", "An album")).firstMatch
        guard soft(choice, "album-choice") else { return }
        choice.tap()
        sleep(2)
        let pick = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@", "Auswählen", "Choose")).firstMatch
        guard soft(pick, "album-pick") else { return }
        pick.tap()
        sleep(2)
        let entry = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", album)).firstMatch
        guard soft(entry, "album-entry") else { return }
        entry.tap()
        sleep(2)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        sleep(4)
    }

    /// Whether the element appears; if not, a screenshot and the tree of the home screen are kept (`soft-<name>`).
    private func soft(_ element: XCUIElement, _ name: String) -> Bool {
        if element.waitForExistence(timeout: 6) { return true }
        shot("soft-" + name)
        if let folder = environment["SCREENSHOT_DIR"] {
            try? springboard.debugDescription.write(toFile: folder + "/soft-" + name + ".txt", atomically: true, encoding: .utf8)
        }
        return false
    }

    private func done() {
        let done = button(["Done", "Fertig"])
        if done.waitForExistence(timeout: 3) {
            done.tap()
        }
    }

    private func check(_ element: XCUIElement, _ name: String) {
        guard !element.waitForExistence(timeout: 6) else { return }
        shot("failed-" + name)
        if let folder = environment["SCREENSHOT_DIR"] {
            try? springboard.debugDescription.write(toFile: folder + "/failed-" + name + ".txt", atomically: true, encoding: .utf8)
        }
        XCTFail("\(name) did not appear")
    }

    private func shot(_ name: String) {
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
