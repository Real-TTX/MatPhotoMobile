import XCTest

/// Walks through the app against a real MatPhoto (and a NAS) and keeps a screenshot of every screen. Every `MATPHOTO_*` of the environment of xcodebuild
/// (`TEST_RUNNER_MATPHOTO_…`: the server and a token of the device sign-in, the test NAS, the targets of the backup) goes to the app; `SCREENSHOT_DIR` is
/// where the PNGs go. It writes too: three stars, three photos onto the list "Fotobuch Gardasee" (`SCREENSHOT_LIST` names another), an import that waits.
final class ScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(signedIn: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        if signedIn {
            for (name, value) in environment where name.hasPrefix("MATPHOTO_") {
                app.launchEnvironment[name] = value
            }
        } else {
            app.launchEnvironment["MATPHOTO_RESET"] = "1"
        }

        app.launch()
        return app
    }

    func test1SignIn() throws {
        let app = launch(signedIn: false)
        let server = app.textFields["server"]
        XCTAssertTrue(server.waitForExistence(timeout: 10))
        shot(app, "01-sign-in")

        // no address yet: said under the field while it is typed
        server.tap()
        server.typeText("photo example")
        expect(app.descendants(matching: .any).matching(identifier: "addressProblem").firstMatch, in: app, "01b-sign-in-address")
        XCTAssertFalse(app.buttons["connect"].isEnabled)
        shot(app, "01b-sign-in-address")

        app.swipeUp()
        app.buttons["setUpNAS"].tap()
        expect(app.textFields["nasHost"], in: app, "01c-nas-setup")
        shot(app, "01c-nas-setup")
        app.terminate()
    }

    /// The pages that need no MatPhoto: one that cannot be reached is connected, and a backup target of it with made-up numbers. "Not reachable" with the way to
    /// try again, the backup with its switches, the history, the schedule, the settings, the connection, "About", a new NAS.
    func test1bPagesOutOfReach() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        // (whichever connection a run of the unit tests left as the one shown)
        app.launchArguments += ["-connections.current", "test-matphoto"]
        // (nothing listens on this port of the simulator's own Mac: the answer is a refusal at once)
        for (name, value) in ["MATPHOTO_SERVER": "http://127.0.0.1:9", "MATPHOTO_TOKEN": "none", "MATPHOTO_FORGET": "1", "MATPHOTO_BACKUP_LIBRARY": "1", "MATPHOTO_DEMO_STATS": "1",
                              "MATPHOTO_APPEARANCE": environment["MATPHOTO_APPEARANCE"] ?? "light"] {
            app.launchEnvironment[name] = value
        }
        app.launch()
        let tabs = app.tabBars.buttons
        // (iOS itself may just have started the app for the uploads of an earlier run, without these variables: once more)
        for _ in 0..<2 where !tabs.element(boundBy: 4).waitForExistence(timeout: 10) {
            app.terminate()
            app.launch()
        }
        expect(app.buttons["tryAgain"], in: app, "23-out-of-reach", timeout: 30)
        shot(app, "23-out-of-reach")

        tabs.element(boundBy: 3).tap()
        sleep(3)
        shot(app, "23b-backup")
        let history = app.buttons["history"]
        for _ in 0..<4 where !(history.exists && history.isHittable) {
            app.swipeUp()
        }
        shot(app, "23c-backup-end")
        if history.exists {
            history.tap()
            let days = app.descendants(matching: .any).matching(identifier: "backupDays").firstMatch
            for _ in 0..<6 where !(days.exists && days.isHittable && days.frame.maxY < app.frame.maxY - 120) {
                app.swipeUp()
            }
            app.buttons["Datenmenge"].firstMatch.tap()
            sleep(1)
            shot(app, "23d-history-data")
            back(app)
        }
        app.buttons["backupSettings"].tap()
        sleep(1)
        shot(app, "23e-backup-settings")
        let schedule = app.buttons["schedule"]
        if schedule.waitForExistence(timeout: 5) && schedule.isHittable {
            schedule.tap()
            expect(app.buttons["Nachts"].firstMatch, in: app, "23f-schedule")
            shot(app, "23f-schedule")
            back(app)
        }
        back(app)

        tabs.element(boundBy: 4).tap()
        sleep(1)
        shot(app, "23g-settings")
        app.buttons["connection"].firstMatch.tap()
        sleep(1)
        shot(app, "23h-connection")
        back(app)
        let about = app.buttons["about"]
        for _ in 0..<4 where !(about.exists && about.isHittable) {
            app.swipeUp()
        }
        shot(app, "23j-crash-reports")
        about.tap()
        expect(app.descendants(matching: .any).matching(identifier: "privacyPolicy").firstMatch, in: app, "23i-about")
        shot(app, "23i-about")
        app.terminate()
    }

    func test2Tour() throws {
        // build.sh hands both on as empty texts when there is no MatPhoto to walk through
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to walk through")
        let app = launch(signedIn: true)
        let tabs = app.tabBars.buttons

        let tile = app.descendants(matching: .any).matching(identifier: "tile").firstMatch
        expect(tile, in: app, "02-timeline", timeout: 60)
        sleep(3) // the thumbnails
        shot(app, "02-timeline")

        // choosing photos: the bar of what they may get, and three of them onto the list
        let select = app.buttons["select"]
        if select.waitForExistence(timeout: 5) {
            select.tap()
            for index in [1, 2, 5] {
                app.descendants(matching: .any).matching(identifier: "tile").element(boundBy: index).tap()
            }
            sleep(1)
            shot(app, "03-select")
            let addToList = app.buttons["addToList"]
            if addToList.waitForExistence(timeout: 3) {
                addToList.tap()
                let list = app.buttons.matching(NSPredicate(format: "label == %@", environment["SCREENSHOT_LIST"] ?? "Fotobuch Gardasee")).firstMatch
                if list.waitForExistence(timeout: 3) {
                    list.tap()
                    XCTAssertTrue(addToList.waitForNonExistence(timeout: 10), "the photos did not go onto the list")
                } else {
                    app.tap()
                    select.tap()
                }
            } else {
                select.tap()
            }
            sleep(1)
        }

        // the second photo: the newest of the samples is a nearly empty screenshot
        app.descendants(matching: .any).matching(identifier: "tile").element(boundBy: 1).tap()
        sleep(3) // the preview
        shot(app, "04-viewer")
        let info = app.buttons["info"]
        if info.waitForExistence(timeout: 5) {
            info.tap()
            sleep(2)
            let star = app.buttons["star3"]
            if star.waitForExistence(timeout: 3) {
                star.tap()
                sleep(2)
            }
            shot(app, "05-info")
            let closeInfo = app.buttons["closeInfo"]
            closeInfo.tap()
            XCTAssertTrue(closeInfo.waitForNonExistence(timeout: 5), "the info did not close")
        }
        // the viewer covers the tab bar: a tab tapped while it is open would hit its buttons
        let closeViewer = app.buttons["closeViewer"]
        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 5), "the viewer did not close")

        // albums, an album, the lists, a list
        tabs.element(boundBy: 1).tap()
        // the tab remembers albums or lists: albums first
        if app.segmentedControls["collectionsSwitch"].waitForExistence(timeout: 5) {
            app.segmentedControls["collectionsSwitch"].buttons.element(boundBy: 0).tap()
        }
        let album = app.descendants(matching: .any).matching(identifier: "album").firstMatch
        expect(album, in: app, "06-albums")
        sleep(2)
        shot(app, "06-albums")
        album.tap()
        sleep(3)
        shot(app, "07-album")
        tabs.element(boundBy: 1).tap() // back to the albums
        sleep(1)
        let switcher = app.segmentedControls["collectionsSwitch"]
        if switcher.waitForExistence(timeout: 5) {
            switcher.buttons.element(boundBy: 1).tap()
            sleep(2)
            shot(app, "08-lists")
            let list = app.descendants(matching: .any).matching(identifier: "list").firstMatch
            if list.waitForExistence(timeout: 3) {
                list.tap()
                sleep(3)
                shot(app, "09-list")
                tabs.element(boundBy: 1).tap()
                sleep(1)
            }
            app.segmentedControls["collectionsSwitch"].buttons.element(boundBy: 0).tap()
            sleep(1)
        }

        // "+" of the albums: new album, new list, import
        let add = app.buttons["add"]
        let importButton = app.buttons["import"]
        if add.waitForExistence(timeout: 3) {
            add.tap()
            sleep(1)
            shot(app, "07b-add-menu")
        }
        if importButton.waitForExistence(timeout: 3) {
            importButton.tap()
            sleep(3)
            shot(app, "10-import")
            // MatPhoto reads the folder and suggests albums (nothing is imported: the import waits in its review)
            let analyse = app.buttons["importStart"]
            if scroll(to: analyse, in: app) && analyse.isEnabled {
                analyse.tap()
                if app.buttons["importNow"].waitForExistence(timeout: 90) {
                    sleep(3)
                    shot(app, "10b-import-review")
                    // a suggested album with all its files (its name, action, album above them)
                    let group = app.buttons["importGroup"].firstMatch
                    if group.waitForExistence(timeout: 5) {
                        group.tap()
                        if app.descendants(matching: .any).matching(identifier: "importTile").firstMatch.waitForExistence(timeout: 10) {
                            sleep(2)
                            shot(app, "10c-import-album")
                        }
                        back(app) // back to the review
                        sleep(1)
                    }
                }
                back(app) // back to the start of the import
                sleep(1)
            }
            app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "Schließen", "Close")).firstMatch.tap()
            sleep(1)
        }

        // explore and a place
        tabs.element(boundBy: 2).tap()
        let card = app.descendants(matching: .any).matching(identifier: "exploreCard").firstMatch
        expect(card, in: app, "11-explore", timeout: 15)
        sleep(3)
        shot(app, "11-explore")
        card.tap()
        sleep(3)
        shot(app, "12-place")
        // the heading of the places opens all of them in a grid
        app.navigationBars.buttons.firstMatch.tap()
        let allPlaces = app.descendants(matching: .any).matching(identifier: "exploreAll.places").firstMatch
        if allPlaces.waitForExistence(timeout: 5) {
            allPlaces.tap()
            sleep(3)
            shot(app, "12b-places-all")
            app.navigationBars.buttons.firstMatch.tap()
            sleep(1)
        }

        // the backup: targets, history
        tabs.element(boundBy: 3).tap()
        sleep(3)
        shot(app, "13-backup")
        // "Waiting for you": what waits in MatPhoto (this iPhone's backup, uploads, reviews left open); a row opens its review (left in its review)
        let sortWaiting = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "waitingFolder")).firstMatch
        if sortWaiting.waitForExistence(timeout: 5) {
            sortWaiting.tap()
            if app.buttons["importNow"].waitForExistence(timeout: 90) {
                sleep(2)
                shot(app, "13b-sort-review")
            }
            app.navigationBars.buttons.firstMatch.tap() // back to the backup
            sleep(2)
        }

        // further down, behind what waits
        let target = app.descendants(matching: .any).matching(identifier: "target").firstMatch
        if scroll(to: target, in: app) {
            target.tap()
            sleep(2)
            shot(app, "15-target")
            // what is backed up: the albums of the iPhone
            let choose = app.buttons["chooseAlbums"]
            if choose.waitForExistence(timeout: 3) {
                app.swipeUp()
                sleep(1)
                shot(app, "15b-target-what")
                choose.tap()
                sleep(2)
                shot(app, "15c-albums-of-iphone")
                app.navigationBars.buttons.firstMatch.tap()
                sleep(1)
            }
            tabs.element(boundBy: 3).tap()
            sleep(1)
        }

        let addTarget = app.buttons["addTarget"]
        if scroll(to: addTarget, in: app) {
            addTarget.tap()
            sleep(3) // the libraries of the server
            shot(app, "13c-add-target")
            app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "Abbrechen", "Cancel")).firstMatch.tap()
            sleep(1)
        }

        let history = app.buttons["history"]
        if scroll(to: history, in: app) {
            history.tap()
            sleep(2)
            shot(app, "14-history")
            tabs.element(boundBy: 3).tap()
            sleep(1)
        }

        // the settings: connections, the setup of a NAS
        tabs.element(boundBy: 4).tap()
        sleep(2)
        shot(app, "16-settings")
        let connection = app.buttons["connection"].firstMatch
        if connection.waitForExistence(timeout: 3) {
            connection.tap()
            sleep(1)
            shot(app, "16b-connection")
            back(app)
            sleep(1)
        }

        let addNAS = app.buttons["addNAS"]
        if addNAS.waitForExistence(timeout: 3) {
            addNAS.tap()
            sleep(2)
            shot(app, "17-nas-setup")
        }
    }

    /// The scrubber of the timeline: dragged, it shows the month beside the handle and the years along the right edge (a moment after it is let go
    /// too); light and dark. The handle stays 8 s here (`-ScrubberLinger`): XCUITest takes longer than a finger to find it.
    func test3Scrubber() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to walk through")
        for (name, appearance) in [("02b-scrubber", "light"), ("02c-scrubber-dark", "dark")] {
            // launched as `launch(signedIn: true)` does, with the appearance and the time the handle stays
            let app = XCUIApplication()
            app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE",
                                    "-ScrubberLinger", "8"]
            for (name, value) in environment where name.hasPrefix("MATPHOTO_") {
                app.launchEnvironment[name] = value
            }
            app.launchEnvironment["MATPHOTO_APPEARANCE"] = appearance
            app.launch()

            let tile = app.descendants(matching: .any).matching(identifier: "tile").firstMatch
            expect(tile, in: app, name, timeout: 60)
            sleep(3) // the thumbnails
            scrub(app, name)
            app.terminate()
        }
    }

    /// The people of Explore as a grid: Explore, a tap on the heading "Personen ›". Only with `SCREENSHOT_PEOPLE=1`: it runs with the connections the
    /// app has (no test MatPhoto handed over – the test MatPhoto finds no faces), writes nothing and its screen is a person's own photos – never for the docs.
    func test4People() throws {
        try XCTSkipIf(environment["SCREENSHOT_PEOPLE"] != "1", "SCREENSHOT_PEOPLE=1 looks at the people of the MatPhoto the app shows")
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        app.launch()
        let tabs = app.tabBars.buttons
        expect(tabs.element(boundBy: 2), in: app, "people", timeout: 30)
        tabs.element(boundBy: 2).tap()
        let heading = app.descendants(matching: .any).matching(identifier: "allPeople").firstMatch
        expect(heading, in: app, "people", timeout: 30)
        heading.tap()
        let card = app.descendants(matching: .any).matching(identifier: "personCard").firstMatch
        expect(card, in: app, "people", timeout: 30)
        sleep(4) // the faces
        shot(app, "people")
        app.swipeUp()
        sleep(2)
        shot(app, "people-more")
        app.terminate()
    }

    /// Sorting an import and the import rules (MatPhoto docs/INBOX-RULES.md, step 3; CONTRACT §1 of 15.12.2026): the review of the first folder waiting
    /// (Albums › + › Import), an album with all its files, a photo in the viewer, files chosen with the bar, "Clean up" opened, the files of one reason
    /// with the menu of a photo, the import rules of the library and one rule – changed, and a new one, both left without saving. The import stays in its
    /// review. Needs a test MatPhoto with the sorting API (move, merge, preview: MatPhoto feature/import-sorting), the rules and a folder waiting whose files a
    /// rule names (e.g. screenshots).
    func test5Inbox() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to walk through")
        let app = launch(signedIn: true)
        let tabs = app.tabBars.buttons
        expect(tabs.element(boundBy: 1), in: app, "15-inbox", timeout: 30)
        tabs.element(boundBy: 1).tap()
        let add = app.buttons["add"]
        expect(add, in: app, "15-inbox")
        add.tap()
        let importButton = app.buttons["import"]
        expect(importButton, in: app, "15-inbox")
        importButton.tap()
        let folder = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "waitingFolder")).firstMatch
        expect(folder, in: app, "15-inbox", timeout: 20)
        folder.tap()
        expect(app.buttons["importNow"], in: app, "15-inbox-review", timeout: 120)
        sleep(3)
        shot(app, "15-inbox-review")

        // an album with all its files; a photo large; two chosen with the bar
        let group = app.buttons["importGroup"].firstMatch
        expect(group, in: app, "15g-inbox-album")
        group.tap()
        let tiles = app.descendants(matching: .any).matching(identifier: "importTile")
        expect(tiles.firstMatch, in: app, "15g-inbox-album", timeout: 15)
        sleep(2)
        shot(app, "15g-inbox-album")
        tiles.firstMatch.tap()
        let closeViewer = app.buttons["importViewerClose"]
        if closeViewer.waitForExistence(timeout: 10) {
            sleep(3)
            shot(app, "15h-inbox-viewer")
            closeViewer.tap()
            sleep(1)
        }
        let select = app.buttons["importSelect"]
        if select.waitForExistence(timeout: 5) {
            select.tap()
            for index in 0..<min(2, tiles.count) {
                tiles.element(boundBy: index).tap()
            }
            sleep(1)
            shot(app, "15i-inbox-select")
            select.tap()
            sleep(1)
        }
        back(app) // back to the review
        sleep(1)

        let cleanup = app.descendants(matching: .any).matching(identifier: "cleanup").firstMatch
        for _ in 0..<10 where !(cleanup.exists && cleanup.isHittable) {
            app.swipeUp()
        }
        expect(cleanup, in: app, "15b-inbox-cleanup")
        cleanup.tap()
        sleep(3)
        app.swipeUp()
        sleep(2)
        shot(app, "15b-inbox-cleanup")

        // the files of one reason of "Clean up": a long press on a photo, what becomes of it
        let reason = app.buttons["cleanupReason"].firstMatch
        if reason.waitForExistence(timeout: 5) {
            reason.tap()
            expect(tiles.firstMatch, in: app, "15c-inbox-fate", timeout: 10)
            sleep(2)
            tiles.firstMatch.press(forDuration: 1.2)
            sleep(1)
            shot(app, "15c-inbox-fate")
            // the menu closes without a choice (a tap above it)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap()
            sleep(1)
            // back to the review (a first tap may only close the menu)
            for _ in 0..<3 where !app.buttons["importNow"].exists {
                back(app)
                sleep(1)
            }
        }

        // the import rules of the library
        let rules = app.buttons["importRules"]
        for _ in 0..<4 where !(rules.exists && rules.isHittable) {
            app.swipeUp()
        }
        expect(rules, in: app, "15d-inbox-rules")
        rules.tap()
        let rule = app.descendants(matching: .any).matching(identifier: "inboxRule")
        expect(rule.firstMatch, in: app, "15d-inbox-rules", timeout: 15)
        sleep(1)
        shot(app, "15d-inbox-rules")
        rule.element(boundBy: rule.count > 1 ? 1 : 0).tap()
        sleep(2)
        shot(app, "15e-inbox-rule")
        // step 4: the conditions of the image model, at the end of the rule
        for _ in 0..<4 {
            app.swipeUp()
        }
        sleep(1)
        shot(app, "15f-inbox-rule-model")

        // what is changed in a rule stays until it is saved: a rule opened over the list had the list read again, which took the change back
        let name = app.textFields["inboxRuleName"]
        for _ in 0..<6 where !(name.exists && name.isHittable) {
            app.swipeDown()
        }
        expect(name, in: app, "15j-inbox-rule-changed")
        name.tap()
        name.typeText("Tour ")
        let changed = name.value as? String ?? ""
        back(app)
        expect(app.staticTexts[changed], in: app, "15j-inbox-rule-changed")
        XCTAssertTrue(app.buttons["saveInboxRules"].isEnabled, "a changed rule can be saved")
        shot(app, "15j-inbox-rule-changed")

        // a new rule too
        let count = rule.count
        app.buttons["addInboxRule"].tap()
        sleep(1)
        XCTAssertGreaterThan(rule.count, count)
        rule.element(boundBy: rule.count - 1).tap()
        expect(name, in: app, "15k-inbox-rule-new")
        back(app)
        expect(app.buttons["saveInboxRules"], in: app, "15k-inbox-rule-new")
        XCTAssertGreaterThan(rule.count, count, "the new rule is still there")

        // left without saving: the page asks, and the test MatPhoto keeps its rules
        app.buttons["leaveInboxRules"].tap()
        // (iOS 27 lists the button of the question twice)
        let discard = app.buttons["Verwerfen"].firstMatch
        expect(discard, in: app, "15k-inbox-rule-new")
        shot(app, "15k-inbox-rule-new")
        discard.tap()
        expect(app.buttons["importNow"], in: app, "15k-inbox-rule-new")
        app.terminate()
    }

    /// "Never back up" of the backup page (MatPhoto docs/INBOX-RULES.md, step 2): the section, two photos of this iPhone marked, the marked ones only, the albums.
    /// The simulator needs photos and the access to them (`simctl addmedia`, `simctl privacy … grant photos`); the marks are taken away again at the end.
    func test6NeverBackUp() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to walk through")
        let app = launch(signedIn: true)
        let tabs = app.tabBars.buttons
        expect(tabs.element(boundBy: 3), in: app, "16-never", timeout: 30)
        tabs.element(boundBy: 3).tap()
        openBackupSettings(app)
        let photosLink = app.buttons["notBackedUpPhotos"]
        for _ in 0..<5 where !(photosLink.exists && photosLink.isHittable) {
            app.swipeUp()
        }
        expect(photosLink, in: app, "16-never")
        photosLink.tap()
        let photo = app.buttons.matching(identifier: "devicePhoto")
        expect(photo.firstMatch, in: app, "16b-never-photos", timeout: 15)
        sleep(2)
        photo.element(boundBy: 1).tap()
        photo.element(boundBy: 4).tap()
        sleep(1)
        shot(app, "16b-never-photos")
        app.segmentedControls.buttons.element(boundBy: 1).tap()
        sleep(1)
        shot(app, "16c-never-marked")
        app.navigationBars.buttons.firstMatch.tap()
        sleep(1)
        shot(app, "16-never")
        let albums = app.buttons["notBackedUpAlbums"]
        albums.tap()
        sleep(2)
        shot(app, "16d-never-albums")
        app.navigationBars.buttons.firstMatch.tap()

        // the marks go again (the next run starts the same)
        photosLink.tap()
        expect(photo.firstMatch, in: app, "16b-never-photos", timeout: 15)
        photo.element(boundBy: 1).tap()
        photo.element(boundBy: 4).tap()
        app.terminate()
    }

    /// The numbers of the backup (`MATPHOTO_DEMO_STATS=1`: a month of made-up days, so the bars have something to show; the estimate is the real one of
    /// the simulator's photos and the test MatPhoto): the backup page with how long it still needs, the details with the tiles, the bars per day (one
    /// tapped) – light and dark. Needs a backup target (`MATPHOTO_BACKUP_LIBRARY`) and the simulator's photos.
    func test7BackupStats() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to walk through")
        try XCTSkipIf((environment["MATPHOTO_BACKUP_LIBRARY"] ?? "").isEmpty, "no backup target")
        for (suffix, appearance) in [("", "light"), ("-dark", "dark")] {
            let app = XCUIApplication()
            app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
            for (name, value) in environment where name.hasPrefix("MATPHOTO_") {
                app.launchEnvironment[name] = value
            }
            app.launchEnvironment["MATPHOTO_DEMO_STATS"] = "1"
            app.launchEnvironment["MATPHOTO_APPEARANCE"] = appearance
            app.launch()

            let tabs = app.tabBars.buttons
            expect(tabs.element(boundBy: 3), in: app, "17-backup\(suffix)", timeout: 30)
            tabs.element(boundBy: 3).tap()
            let headline = app.descendants(matching: .any).matching(identifier: "backupHeadline").firstMatch
            expect(headline, in: app, "17-backup\(suffix)", timeout: 60)
            sleep(3)
            shot(app, "17-backup\(suffix)")

            let details = app.buttons["history"]
            for _ in 0..<6 where !(details.exists && details.isHittable) {
                app.swipeUp()
            }
            details.tap()
            let tiles = app.descendants(matching: .any).matching(identifier: "backupTiles").firstMatch
            expect(tiles, in: app, "17b-history\(suffix)", timeout: 15)
            sleep(2)
            shot(app, "17b-history\(suffix)")

            let days = app.descendants(matching: .any).matching(identifier: "backupDays").firstMatch
            for _ in 0..<4 where !(days.exists && days.isHittable && days.frame.maxY < app.frame.maxY - 120) {
                app.swipeUp()
            }
            sleep(1)
            shot(app, "17c-history-days\(suffix)")
            days.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.6)).tap()
            sleep(1)
            shot(app, "17d-history-day\(suffix)")
            app.terminate()
        }
    }

    /// The backup in the Dynamic Island (`MATPHOTO_DEMO_STATS=1`: a backup under way – 91 %, 11 minutes left): the app opened on the backup page starts the
    /// Live Activity, then the home screen with the island, the island held open, and the lock screen. Needs a backup target (`MATPHOTO_BACKUP_LIBRARY`).
    func test8LiveActivity() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to walk through")
        try XCTSkipIf((environment["MATPHOTO_BACKUP_LIBRARY"] ?? "").isEmpty, "no backup target")
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        for (name, value) in environment where name.hasPrefix("MATPHOTO_") {
            app.launchEnvironment[name] = value
        }
        app.launchEnvironment["MATPHOTO_DEMO_STATS"] = "1"
        app.launch()

        let tabs = app.tabBars.buttons
        expect(tabs.element(boundBy: 3), in: app, "18-island", timeout: 30)
        tabs.element(boundBy: 3).tap()
        let headline = app.descendants(matching: .any).matching(identifier: "backupHeadline").firstMatch
        expect(headline, in: app, "18-island", timeout: 60)
        sleep(4) // the activity starts with the next state the backup publishes

        XCUIDevice.shared.press(.home)
        sleep(3)
        shot(app, "18-island")

        // held, the island opens
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.028)).press(forDuration: 1.2)
        sleep(2)
        shot(app, "18b-island-open")

        // the lock screen
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(3)
        // the first Live Activity of an app: iOS asks once on the lock screen
        let allow = springboard.buttons["Erlauben"]
        if allow.waitForExistence(timeout: 3) {
            allow.tap()
            sleep(2)
        }
        shot(app, "18c-lock-screen")
    }

    /// Scrolls the grid a little (the handle shows), drags the handle down by a third of the screen and keeps the screen right after.
    /// A background task played as iOS would (`-SimulateBackground refresh`: nothing goes while the app is open, so the big button shows the photos
    /// left): the app is left, the handler sends the photos itself (not handed to the session of the system, where they would be discretionary), and the
    /// history shows the run with what it backed up, and what slows the backup down. Needs photos on the simulator not backed up yet
    /// (`simctl addmedia` of copies with bytes appended).
    func test10BackgroundBackup() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to walk through")
        try XCTSkipIf((environment["MATPHOTO_BACKUP_LIBRARY"] ?? "").isEmpty, "no backup target")
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE",
                                "-SimulateBackground", "refresh"]
        for (name, value) in environment where name.hasPrefix("MATPHOTO_") {
            app.launchEnvironment[name] = value
        }
        app.launch()

        let tabs = app.tabBars.buttons
        expect(tabs.element(boundBy: 3), in: app, "20-background", timeout: 30)
        tabs.element(boundBy: 3).tap()
        let big = app.buttons["backupNow"]
        expect(big, in: app, "20-background", timeout: 60)
        sleep(4) // the photos left are counted
        shot(app, "20-background")

        // left: the handler runs 3 s later for 22 s
        XCUIDevice.shared.press(.home)
        sleep(32)
        app.activate()
        let history = app.buttons["history"]
        for _ in 0..<6 where !history.isHittable {
            app.swipeUp()
        }
        history.tap()
        sleep(2)
        shot(app, "20b-history")
        // the runs come after the numbers: scrolled to the run of the background task, which backed up something
        let run = app.staticTexts["Hintergrundaktualisierung"].firstMatch
        for _ in 0..<8 where !run.exists {
            app.swipeUp()
        }
        expect(run, in: app, "20c-history-run", timeout: 5)
        let backedUp = app.staticTexts.matching(NSPredicate(format: "label MATCHES '^[1-9][0-9]* gesichert.*'")).firstMatch
        expect(backedUp, in: app, "20c-history-run", timeout: 5)
        shot(app, "20c-history-run")
    }

    /// The schedule of the backup in the background: the line in the settings of the backup, the page, "At night" with its time (it writes the schedule of the
    /// simulator's app; set back to automatic at the end).
    func test11Schedule() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to walk through")
        try XCTSkipIf((environment["MATPHOTO_BACKUP_LIBRARY"] ?? "").isEmpty, "no backup target")
        let app = launch(signedIn: true)
        let tabs = app.tabBars.buttons
        expect(tabs.element(boundBy: 3), in: app, "21-schedule", timeout: 30)
        tabs.element(boundBy: 3).tap()
        let link = app.buttons["schedule"]
        expect(app.buttons["backupNow"], in: app, "21-schedule", timeout: 30)
        openBackupSettings(app)
        for _ in 0..<8 where !(link.exists && link.isHittable) {
            app.swipeUp()
        }
        expect(link, in: app, "21-schedule", timeout: 5)
        shot(app, "21-schedule")
        link.tap()
        let night = app.buttons["Nachts"].firstMatch
        expect(night, in: app, "21b-schedule-page", timeout: 10)
        shot(app, "21b-schedule-page")
        night.tap()
        sleep(1)
        shot(app, "21c-schedule-night")
        app.buttons["Wann immer iOS es zulässt"].firstMatch.tap()
    }

    /// The settings of the backup, at the end of its page.
    private func openBackupSettings(_ app: XCUIApplication) {
        let settings = app.buttons["backupSettings"]
        for _ in 0..<8 where !(settings.exists && settings.isHittable) {
            app.swipeUp()
        }
        settings.tap()
        sleep(1)
    }

    /// An album skipped with a photo imported out of it (MatPhoto's rule: the file's own Importieren wins over Überspringen of its album), every other
    /// album skipped, the import and its result ("1 importiert · n warten weiter"): "Waiting for you" on the Backup tab, the viewer, the album, the review,
    /// the result. `SCREENSHOT_IMPORT_FOLDER` names a folder waiting (copies of MatPhoto's samples on the test stack); it imports one photo into a new
    /// album in "Import-Tests" of the library, the other files wait in the folder again.
    func test12ImportOutOfASkippedAlbum() throws {
        let folder = environment["SCREENSHOT_IMPORT_FOLDER"] ?? ""
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty || folder.isEmpty,
                      "no MatPhoto with a folder to import (SCREENSHOT_IMPORT_FOLDER)")
        let app = launch(signedIn: true)
        let tabs = app.tabBars.buttons
        expect(tabs.element(boundBy: 3), in: app, "22-waiting", timeout: 30)
        tabs.element(boundBy: 3).tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "waitingFolder", folder)).firstMatch
        for _ in 0..<4 where !(row.exists && row.isHittable) {
            app.swipeUp()
        }
        expect(row, in: app, "22-waiting", timeout: 20)
        shot(app, "22-waiting")
        row.tap()
        let start = app.buttons["importNow"]
        expect(start, in: app, "22d-skipped-review", timeout: 120)
        sleep(2)
        let target = app.textFields["importTargetFolder"]
        // (a review an earlier run left open has it already)
        if target.waitForExistence(timeout: 5), target.value as? String != "Import-Tests" {
            target.tap()
            target.typeText("Import-Tests\n")
        }

        // every album skipped through its page (Aktion › Überspringen); in the first one a photo imported from the viewer
        let groups = app.buttons.matching(identifier: "importGroup")
        expect(groups.firstMatch, in: app, "22d-skipped-review")
        let count = groups.count
        for index in 0..<count {
            let group = groups.element(boundBy: index)
            for _ in 0..<6 where !group.isHittable {
                app.swipeUp()
            }
            group.tap()
            let action = app.buttons["importGroupFate"]
            expect(action, in: app, "22c-skipped-album", timeout: 10)
            action.tap()
            let skip = app.buttons["Überspringen"].firstMatch
            expect(skip, in: app, "22c-skipped-album", timeout: 5)
            skip.tap()
            sleep(1)
            if index == 0 {
                // a new album under Import-Tests, never an album of the library the analysis matched
                let album = app.buttons["importGroupAlbum"]
                if album.waitForExistence(timeout: 2) {
                    album.tap()
                    let fresh = app.buttons["Neues Album"].firstMatch
                    // a tap while the menu before it still closes goes nowhere
                    if !fresh.waitForExistence(timeout: 4) { album.tap() }
                    expect(fresh, in: app, "22c-skipped-album", timeout: 8)
                    sleep(1)
                    shot(app, "22f-album-menu")
                    fresh.tap()
                    sleep(1)
                }
                let tile = app.descendants(matching: .any).matching(identifier: "importTile").firstMatch
                expect(tile, in: app, "22b-skipped-viewer", timeout: 10)
                tile.tap()
                let include = app.buttons["importViewer.include"]
                expect(include, in: app, "22b-skipped-viewer", timeout: 10)
                include.tap()
                sleep(3)
                shot(app, "22b-skipped-viewer")
                app.buttons["importViewerClose"].tap()
                sleep(2)
                shot(app, "22c-skipped-album")
            }
            back(app) // back to the review
            sleep(1)
        }

        for _ in 0..<6 {
            app.swipeDown()
        }
        sleep(1)
        shot(app, "22d-skipped-review")
        XCTAssertTrue(start.isEnabled, "an import folder starts with every album skipped")
        start.tap()
        let result = app.descendants(matching: .any).matching(identifier: "importResult").firstMatch
        expect(result, in: app, "22e-result", timeout: 120)
        sleep(1)
        shot(app, "22e-result")
        XCTAssertTrue(result.label.hasPrefix("1 "), "one photo imported: \(result.label)")
        app.buttons["importDone"].tap()
    }

    /// A video in the viewer: opened through the link of the widgets (`SCREENSHOT_VIDEO` = its media id in library 1) while a photo of the grid is open, which
    /// closes; played, the controls of the player shown by a tap, the bars of the viewer back by another.
    func test9Video() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to walk through")
        let media = try XCTUnwrap(environment["SCREENSHOT_VIDEO"], "SCREENSHOT_VIDEO names the video")
        let app = launch(signedIn: true)
        let tabs = app.tabBars.buttons
        expect(tabs.element(boundBy: 0), in: app, "19-video", timeout: 30)
        sleep(5) // the library is loaded
        let photo = app.descendants(matching: .any).matching(identifier: "tile").element(boundBy: 1)
        expect(photo, in: app, "19-video", timeout: 30)
        photo.tap()
        expect(app.buttons["closeViewer"], in: app, "19-video")
        sleep(1)
        app.open(URL(string: "matphoto://photo?connection=test-matphoto&library=1&media=\(media)")!)

        // (the simulator may speak English)
        let play = app.buttons.matching(NSPredicate(format: "label IN %@", ["Abspielen", "Play"])).firstMatch
        expect(play, in: app, "19-video", timeout: 30)
        shot(app, "19-video")
        play.tap()
        sleep(4)
        shot(app, "19b-video-playing")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(1)
        shot(app, "19c-video-tapped")
        sleep(6)
        shot(app, "19d-video-later")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(1)
        shot(app, "19e-video-tapped-again")

        // dragged along the time bar of the player: the video goes there, the viewer stays on it (no swipe to the next photo)
        let bar = app.sliders.firstMatch
        if bar.waitForExistence(timeout: 3) {
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).press(forDuration: 0.3, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
        }
        sleep(1)
        shot(app, "19f-video-scrubbed")
        XCTAssertFalse(play.exists, "the viewer swiped away from the video")

        // the photo that was open first is not below it any more
        let close = app.buttons["closeViewer"]
        if !close.exists || !close.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "another viewer is below it")
        XCTAssertTrue(photo.isHittable, "the grid does not show")
    }

    /// "Improve" of a photo (`SCREENSHOT_PHOTO` = its media id in library 1, else the first of the grid): a look, a slider, before and after, saved and seen in
    /// the viewer, held across, and back to what the camera made. It writes the development of that photo – only against a test MatPhoto.
    func test13Improve() throws {
        try XCTSkipIf((environment["MATPHOTO_SERVER"] ?? "").isEmpty || (environment["MATPHOTO_TOKEN"] ?? "").isEmpty, "no MatPhoto to walk through")
        let app = launch(signedIn: true)
        XCUIDevice.shared.orientation = .portrait
        let tile = app.descendants(matching: .any).matching(identifier: "tile").firstMatch
        expect(tile, in: app, "26-improve", timeout: 60)
        if let media = environment["SCREENSHOT_PHOTO"] {
            app.open(URL(string: "matphoto://photo?connection=test-matphoto&library=1&media=\(media)")!)
        } else {
            tile.tap()
        }

        let improve = app.buttons["improve"]
        expect(improve, in: app, "26-improve")
        sleep(2)
        shot(app, "26-improve-viewer")
        // (turned and turned back a large iPhone opened the info by itself: the inspector said it was open)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        XCTAssertFalse(app.buttons["closeInfo"].exists, "turned upright again, the info opened by itself")
        improve.tap()
        let look = app.buttons["look-dramatic-sky"]
        expect(look, in: app, "26b-improve", timeout: 20)
        sleep(4) // the small pictures
        shot(app, "26b-improve")

        look.tap()
        sleep(2)
        XCTAssertTrue(look.isSelected, "the look put on is not marked")
        shot(app, "26c-improve-look")
        app.sliders["tone-goldenHour"].adjust(toNormalizedSliderPosition: 0.6)
        sleep(2)
        XCTAssertFalse(look.isSelected, "with another value it is no longer the look")
        XCTAssertNotEqual(app.sliders["tone-goldenHour"].value as? String, "0")
        look.tap()

        app.buttons["compare"].tap()
        let line = app.descendants(matching: .any).matching(identifier: "compareLine").firstMatch
        expect(line, in: app, "26d-improve-compare")
        sleep(1)
        shot(app, "26d-improve-compare")
        app.buttons["compare"].tap()
        XCTAssertTrue(line.waitForNonExistence(timeout: 3))

        // held across: the sliders beside the photo
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot(app, "26e-improve-across")
        XCTAssertTrue(app.sliders["tone-enhance"].isHittable, "held across, the sliders cannot be reached")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot(app, "26e2-improve-upright-again")
        XCTAssertTrue(app.buttons["saveImprove"].exists, "turned upright again, the page is gone")
        XCTAssertTrue(look.isSelected, "turned upright again, the values are gone")
        XCTAssertTrue(app.buttons["resetImprove"].isHittable && app.buttons["compare"].isHittable,
                      "turned upright again, the buttons cannot be reached: \(app.buttons["resetImprove"].frame), \(app.buttons["compare"].frame) in \(app.frame)")

        // asked before the changes go
        app.buttons["cancelImprove"].tap()
        let discard = app.buttons.matching(NSPredicate(format: "label IN %@", ["Verwerfen", "Discard"])).firstMatch
        expect(discard, in: app, "26f-improve-discard", timeout: 5)
        shot(app, "26f-improve-discard")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        sleep(1)

        app.buttons["saveImprove"].tap()
        XCTAssertTrue(app.buttons["saveImprove"].waitForNonExistence(timeout: 30), "it was not saved")
        sleep(2)
        shot(app, "26g-improve-saved")

        // the values are there again, and "Reset" brings back the photo as it was
        improve.tap()
        expect(look, in: app, "26h-improve-again", timeout: 20)
        sleep(1)
        XCTAssertTrue(look.isSelected, "what was saved does not open again")
        app.buttons["resetImprove"].tap()
        sleep(1)
        XCTAssertTrue(app.buttons["look-original"].isSelected)
        app.buttons["saveImprove"].tap()
        XCTAssertTrue(app.buttons["saveImprove"].waitForNonExistence(timeout: 30), "the original was not saved")
    }

    private func scrub(_ app: XCUIApplication, _ name: String) {
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.6))
        // held at the end: no gliding on
        middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -160)), withVelocity: .slow, thenHoldForDuration: 0.3)
        let handle = app.descendants(matching: .any).matching(identifier: "scrubber").firstMatch
        expect(handle, in: app, name, timeout: 3)
        // VoiceOver: "Timeline", the month as its value
        XCTAssertTrue(["Zeitleiste", "Timeline"].contains(handle.label), "the scrubber is called \(handle.label)")
        let before = handle.value as? String
        XCTAssertFalse((before ?? "").isEmpty, "the scrubber names no month")
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: app.frame.height / 3)))
        shot(app, name)
        XCTAssertNotEqual(handle.value as? String, before, "the drag went to no other month")
    }

    /// The back button of the page on top – in the import sheet the bar of the tab under it comes first among the navigation bars.
    private func back(_ app: XCUIApplication) {
        let button = app.navigationBars.buttons["BackButton"].firstMatch
        if button.waitForExistence(timeout: 2) {
            button.tap()
        } else {
            app.navigationBars.buttons.firstMatch.tap()
        }
    }

    /// Down to a row: a list makes its rows only once they come into sight. False when there is none.
    private func scroll(to row: XCUIElement, in app: XCUIApplication) -> Bool {
        _ = row.waitForExistence(timeout: 2)
        for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp() }
        return row.exists && row.isHittable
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
