import XCTest
@testable import MatPhoto

/// The day a photo was taken is the one of the clock where it was taken: it stays the same wherever the iPhone goes.
@MainActor
final class CameraTimeTests: XCTestCase {
    /// The zone of the iPhone, as after a flight (the app stays open meanwhile). `NSTimeZone.default` does not change `TimeZone.current`.
    private func fly(to zone: String?) {
        if let zone {
            setenv("TZ", zone, 1)
        } else {
            unsetenv("TZ")
        }

        NSTimeZone.resetSystemTimeZone()
        if let zone { XCTAssertEqual(TimeZone.current.identifier, zone) }
    }

    override func setUp() async throws {
        let home = ProcessInfo.processInfo.environment["TZ"]
        addTeardownBlock { @MainActor in self.fly(to: home) }
    }

    private func section(_ day: String) throws -> DaySection {
        let json = #"{"id":"1","albumPath":"A","fileName":"IMG_1.JPG","kind":"photo","takenDate":"\#(day)T00:30:00"}"#
        let snapshot = LibrarySnapshot(revision: 1, media: ["1": try JSONDecoder().decode(Media.self, from: Data(json.utf8))])
        return try XCTUnwrap(LibraryIndex.build([(library: "1", snapshot: snapshot)]).sections.first)
    }

    /// Read in Berlin, looked at in New York: 24 December stays 24 December.
    func testADayStaysTheSameAfterAFlight() throws {
        fly(to: "Europe/Berlin")
        let christmas = try section("2025-12-24")
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-22T12:00:00Z"))
        let title = DayHeader.title(of: christmas, now: now)
        let taken = InfoSheet.takenText("2025-12-24T00:30:00")
        XCTAssertTrue(title.contains("24") && title.contains("2025"), title)
        XCTAssertTrue(taken.contains("24") && taken.contains("30"), taken)
        for zone in ["America/New_York", "Pacific/Kiritimati", "Pacific/Pago_Pago"] {
            fly(to: zone)
            XCTAssertEqual(DayHeader.title(of: christmas, now: now), title, zone)
            XCTAssertEqual(DayHeader.title(of: try section("2025-12-24"), now: now), title, zone)
            XCTAssertEqual(InfoSheet.takenText("2025-12-24T00:30:00"), taken, zone)
        }
    }

    /// Today and yesterday are the days it is where the iPhone is.
    func testTodayAndYesterdayAreThoseOfTheIPhone() throws {
        // 22 December in Berlin, still the 21st in New York
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T23:30:00Z"))
        fly(to: "Europe/Berlin")
        XCTAssertEqual(DayHeader.title(of: try section("2026-12-22"), now: now), String(localized: "Today"))
        XCTAssertEqual(DayHeader.title(of: try section("2026-12-21"), now: now), String(localized: "Yesterday"))
        fly(to: "America/New_York")
        XCTAssertEqual(DayHeader.title(of: try section("2026-12-21"), now: now), String(localized: "Today"))
        XCTAssertEqual(DayHeader.title(of: try section("2026-12-20"), now: now), String(localized: "Yesterday"))
        let ahead = DayHeader.title(of: try section("2026-12-22"), now: now)
        XCTAssertTrue(ahead.contains("22") && !ahead.contains("2026"), ahead)
    }

    /// 29 March 2026, 2:30: an hour the clocks of Berlin left out, which a camera set to another zone may well write.
    func testTheHourTheClocksLeaveOutIsRead() {
        fly(to: "Europe/Berlin")
        let text = InfoSheet.takenText("2026-03-29T02:30:00")
        XCTAssertTrue(text.contains("29") && text.contains("2:30"), text)
        XCTAssertFalse(text.contains("-"), "shown as it was sent: \(text)")
    }

    func testWhatIsNoDateIsShownAsItCame() {
        XCTAssertNil(CameraTime.day("kein Tag"))
        XCTAssertEqual(InfoSheet.takenText("0000"), "0000")
    }
}
