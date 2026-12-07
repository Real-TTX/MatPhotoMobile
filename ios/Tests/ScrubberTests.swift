import XCTest
@testable import MatPhoto

/// The track of the scrubber: the months of a grid, where they are along it, the years written on it, the steps of VoiceOver.
final class ScrubberTests: XCTestCase {
    /// Photos of those days (newest first), `count` each, as the timeline makes its sections of them.
    private func sections(_ days: [(String, Int)]) -> [DaySection] {
        var items: [PhotoItem] = []
        for (day, count) in days {
            for index in 0..<count {
                let text = """
                {"id":"\(day)-\(index)","albumPath":"A","fileName":"IMG_\(index).JPG","kind":"photo","takenDate":"\(day)T12:00:00"}
                """
                let media = try! JSONDecoder().decode(Media.self, from: Data(text.utf8))
                items.append(PhotoItem(library: "1", media: media))
            }
        }

        return LibraryIndex.sections(of: items)
    }

    /// Four columns of 100 points (and 2 between them), headers of 30: a day is 32 + 102 per row.
    private var track: ScrubberTrack {
        ScrubberTrack(sections: sections([("2026-12-07", 5), ("2026-12-01", 2), ("2026-11-20", 4), ("2025-06-01", 9), ("2023-01-05", 1)]),
                      layout: ScrubberTrack.Layout(columns: 4, width: 406, dayHeader: 30), locale: Locale(identifier: "de_DE"))
    }

    func testTheMonthsStartWhereTheirNewestDayStarts() {
        let track = track
        XCTAssertEqual(track.months.map(\.key), ["2026-12", "2026-11", "2025-06", "2023-01"])
        XCTAssertEqual(track.months.map(\.section), ["2026-12-07", "2026-11-20", "2025-06-01", "2023-01-05"])
        // 2026-12-07: 2 rows, 2026-12-01: 1 row, 2026-11-20: 1 row, 2025-06-01: 3 rows, 2023-01-05: 1 row
        XCTAssertEqual(track.months.map(\.top), [0, 370, 504, 842])
        XCTAssertEqual(track.height, 976)
        XCTAssertEqual(track.years, [0, 2, 3])
        XCTAssertEqual(track.months.map(\.label), ["Dezember 2026", "November 2026", "Juni 2025", "Januar 2023"])
    }

    func testAMonthIsNamedInTheLanguageOfThePhone() {
        XCTAssertEqual(ScrubberTrack.label(ofMonth: "2026-12", locale: Locale(identifier: "en_US")), "December 2026")
        XCTAssertEqual(ScrubberTrack.label(ofMonth: "2024-03", locale: Locale(identifier: "de_DE")), "März 2024")
        XCTAssertEqual(ScrubberTrack.label(ofMonth: "2024-13", locale: Locale(identifier: "de_DE")), "2024-13")
    }

    func testTheTrackFollowsTheScrollRange() {
        let track = track
        let frame = ScrubberTrack.Frame(content: 976, visible: 200)
        XCTAssertEqual(track.position(0, frame), 0)
        XCTAssertEqual(track.position(1, frame), 370 / 776, accuracy: 0.0001)
        XCTAssertEqual(track.position(2, frame), 504 / 776, accuracy: 0.0001)
        // the last month starts on the last screen: at the end
        XCTAssertEqual(track.position(3, frame), 1)

        XCTAssertEqual(track.month(at: 0, frame), 0)
        XCTAssertEqual(track.month(at: 0.47, frame), 0)
        XCTAssertEqual(track.month(at: 0.47, frame, tolerance: 24), 1)
        XCTAssertEqual(track.month(at: 0.5, frame), 1)
        XCTAssertEqual(track.month(at: 0.99, frame), 2)
        XCTAssertEqual(track.month(at: 1, frame), 3)

        // the grid measured is twice as high as reckoned: the months move along
        XCTAssertEqual(track.position(1, ScrubberTrack.Frame(content: 1952, visible: 200)), 740 / 1752, accuracy: 0.0001)
    }

    func testVoiceOverStepsOverTheMonthsSharingTheEnd() {
        let track = track
        // a screen of 500: November 2026 at 0.78, June 2025 and January 2023 both at the end
        let frame = ScrubberTrack.Frame(content: 976, visible: 500)
        XCTAssertEqual(track.position(2, frame), 1)
        XCTAssertEqual(track.month(at: 1, frame), 3)
        XCTAssertEqual(track.older(than: 0, frame), 1)
        XCTAssertEqual(track.older(than: 1, frame), 3)
        XCTAssertNil(track.older(than: 3, frame))
        XCTAssertEqual(track.newer(than: 3, frame), 1)
        XCTAssertEqual(track.newer(than: 1, frame), 0)
        XCTAssertNil(track.newer(than: 0, frame))
    }

    func testYearByYear() {
        let track = track
        XCTAssertNil(track.year(from: 1, step: -1))
        XCTAssertEqual(track.year(from: 1, step: 1), 2)
        XCTAssertEqual(track.year(from: 2, step: 1), 3)
        XCTAssertEqual(track.year(from: 3, step: -1), 2)
        XCTAssertNil(track.year(from: 3, step: 1))
    }

    func testYearsTooCloseToTheOneAboveAreLeftOut() {
        let track = track
        let frame = ScrubberTrack.Frame(content: 976, visible: 200)
        XCTAssertEqual(track.yearMarks(length: 100, spacing: 26, frame).map(\.year), ["2026", "2025", "2023"])
        // 2025 at 39, 2023 at 60: too close
        XCTAssertEqual(track.yearMarks(length: 60, spacing: 26, frame).map(\.year), ["2026", "2025"])
    }

    func testOnlyALongGridOfSeveralMonthsHasAScrubber() {
        let track = track
        XCTAssertTrue(track.useful(ScrubberTrack.Frame(content: 976, visible: 300)))
        XCTAssertFalse(track.useful(ScrubberTrack.Frame(content: 976, visible: 400)))
        XCTAssertFalse(track.useful(ScrubberTrack.Frame(content: 976, visible: 0)))

        let oneMonth = ScrubberTrack(sections: sections([("2026-12-07", 40), ("2026-12-01", 40)]), layout: ScrubberTrack.Layout(columns: 4, width: 406))
        XCTAssertEqual(oneMonth.months.count, 1)
        XCTAssertFalse(oneMonth.useful(ScrubberTrack.Frame(content: oneMonth.height, visible: 300)))
    }

    func testTensOfThousandsOfPhotosAreReckonedQuickly() {
        // 40 000 photos on 4 000 days (eleven years)
        var days: [(String, Int)] = []
        var date = Date(timeIntervalSince1970: 1_790_000_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        for _ in 0..<4000 {
            days.append((formatter.string(from: date), 10))
            date = date.addingTimeInterval(-86_400)
        }

        let sections = sections(days)
        let start = Date()
        let track = ScrubberTrack(sections: sections, layout: ScrubberTrack.Layout(columns: 4, width: 406))
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        XCTAssertEqual(track.months.count, Set(days.map { $0.0.prefix(7) }).count)
        XCTAssertEqual(track.years.count, Set(days.map { $0.0.prefix(4) }).count)
        let frame = ScrubberTrack.Frame(content: track.height, visible: 700)
        XCTAssertEqual(track.month(at: 1, frame), track.months.count - 1)
    }
}
