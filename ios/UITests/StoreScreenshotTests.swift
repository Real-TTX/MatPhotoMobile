import MatTestSupport
import XCTest

/// The raw pictures of the App Store (`scripts/store-shots.sh`, on an iPhone Pro Max and an iPad Pro 13"): the same scenes in German and English against the demo
/// server of the App Review (invented data only; `MATPHOTO_SERVER` + `MATPHOTO_TOKEN`). `store/render.mjs` puts their headings above them.
final class StoreScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var isEnglish: Bool { environment["SCREENSHOT_LANGUAGE"] == "en" }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(environment["SCREENSHOT_CLASS"] == "StoreScreenshotTests", "the pictures of the App Store: only when asked for")
        // XCTest waits five minutes at the end of every UI test for crash reports that never come on the Mac mini
        let nothing: @convention(block) (AnyObject) -> Void = { _ in }
        if let method = class_getClassMethod(XCTestCase.self, NSSelectorFromString("waitForPendingCrashReports")) {
            method_setImplementation(method, imp_implementationWithBlock(nothing))
        }
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func text(_ german: String, _ english: String) -> String { isEnglish ? english : german }

    private func launch(_ variables: [String: String] = [:], look: String = "light", arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"] + arguments
        for (name, value) in environment where name.hasPrefix("MATPHOTO_") { app.launchEnvironment[name] = value }
        app.launchEnvironment["MATPHOTO_NAME"] = text("Zuhause", "Home")
        for (name, value) in variables { app.launchEnvironment[name] = value.isEmpty ? nil : value }
        app.launchEnvironment["MATPHOTO_APPEARANCE"] = look
        app.launchEnvironment["MATPHOTO_NO_BROWSER"] = "1"
        app.launch()
        return app
    }

    private func item(_ app: XCUIApplication, _ identifier: String, _ label: String? = nil) -> XCUIElement {
        let all = app.descendants(matching: .any).matching(identifier: identifier)
        return label.map { all.matching(NSPredicate(format: "label CONTAINS %@", $0)).firstMatch } ?? all.firstMatch
    }

    private func expect(_ element: XCUIElement, _ app: XCUIApplication, _ name: String, timeout: TimeInterval = 40) {
        guard !element.waitForExistence(timeout: timeout) else { return }
        shot(name + "-failed")
        if let folder = environment["SCREENSHOT_DIR"] { try? app.debugDescription.write(toFile: folder + "/\(name)-failed.txt", atomically: true, encoding: .utf8) }
        XCTFail("\(name): \(element) did not appear")
    }

    private func page(_ app: XCUIApplication, _ index: Int, _ name: String) {
        if isPad { item(app, "sidebar.\(name)").tap() } else { app.tabBars.buttons.element(boundBy: index).tap() }
    }

    private func shot(_ name: String) {
        guard let folder = environment["SCREENSHOT_DIR"], !folder.isEmpty else { return XCTFail("SCREENSHOT_DIR is missing") }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let file = URL(fileURLWithPath: folder).appendingPathComponent("store-\(isPad ? "ipad" : "iphone")-\(isEnglish ? "en" : "de")-\(name).png")
        XCTAssertNoThrow(try IPadScreenshotCase.upright(XCUIScreen.main.screenshot()).write(to: file), "the picture was not saved: is the disk full?")
    }

    private var lake: String { text("Gardasee", "Lake Garda") }

    func test1Photos() throws {
        let app = launch()
        expect(item(app, "tile"), app, "1-photos", timeout: 60)
        sleep(6)
        shot("1-photos")
    }

    func test2Albums() throws {
        let app = launch()
        expect(item(app, "tile"), app, "2-albums", timeout: 60)
        page(app, 1, "albums")
        expect(item(app, "album"), app, "2-albums")
        sleep(5)
        shot("2-albums")
    }

    /// A photo with its info: stars, the day, the camera, the place.
    func test3Info() throws {
        let app = launch(look: "dark")
        expect(item(app, "tile"), app, "3-info", timeout: 60)
        page(app, 1, "albums")
        expect(item(app, "album", lake), app, "3-info")
        item(app, "album", lake).tap()
        sleep(3)
        expect(item(app, "tile"), app, "3-info")
        // (the second photo is upright: it fills the iPhone above its info)
        app.descendants(matching: .any).matching(identifier: "tile").element(boundBy: isPad ? 0 : 1).tap()
        expect(app.buttons["info"], app, "3-info")
        sleep(2)
        app.buttons["info"].tap()
        let star = app.buttons["star5"]
        if star.waitForExistence(timeout: 5), !star.isSelected { star.tap() }
        sleep(4)
        shot("3-info")
    }

    func test4Explore() throws {
        let app = launch()
        expect(item(app, "tile"), app, "4-explore", timeout: 60)
        page(app, 2, "explore")
        expect(item(app, "exploreCard"), app, "4-explore")
        sleep(5)
        shot("4-explore")
    }

    /// Everything is backed up (invented: `MATPHOTO_DEMO_STATS`).
    func test5Backup() throws {
        let app = launch(["MATPHOTO_DEMO_STATS": "done"])
        expect(item(app, "tile"), app, "5-backup", timeout: 60)
        page(app, 3, "backup")
        expect(item(app, "backupHeadline", text("Alles gesichert", "Everything backed up")), app, "5-backup", timeout: 60)
        sleep(2)
        shot("5-backup")
    }

    func test6Album() throws {
        try XCTSkipIf(isPad, "one row of photos on the iPad")
        let app = launch()
        expect(item(app, "tile"), app, "6-album", timeout: 60)
        page(app, 1, "albums")
        expect(item(app, "album", lake), app, "6-album")
        item(app, "album", lake).tap()
        sleep(6)
        shot("6-album")
    }
}
