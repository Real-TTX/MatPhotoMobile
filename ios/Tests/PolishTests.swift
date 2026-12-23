import MatKit
import SwiftUI
import XCTest
@testable import MatPhoto

/// Connecting: what is said when it does not work, and what is offered then.
final class SignInProblemTests: XCTestCase {
    /// Without encryption only in the person's own network, and only when the server speaks none.
    func testWithoutEncryptionIsOfferedOnlyAtHome() throws {
        let home = try XCTUnwrap(URL(string: "https://192.168.1.20:7050")), away = try XCTUnwrap(URL(string: "https://photo.example.com"))
        let noTLS = URLError(.secureConnectionFailed)
        XCTAssertEqual(SignInProblem(noTLS, at: home)?.plain?.scheme, "http")
        let far = SignInProblem(noTLS, at: away)
        XCTAssertNotNil(far)
        XCTAssertNil(far?.plain)
        XCTAssertNil(SignInProblem(URLError(.cannotConnectToHost), at: home)?.plain, "it is only out of reach")
    }

    /// The words are the app's: the text of the system or of a proxy never shows.
    func testTheReasonIsSaidInOurWords() throws {
        let server = try XCTUnwrap(URL(string: "https://photo.example.com"))
        XCTAssertEqual(SignInProblem(MatAPIError.from(status: 404, data: Data("<html>nginx</html>".utf8)), at: server)?.text,
                       String(localized: "There is no \("MatPhoto") at this address, or the server needs an update."))
        XCTAssertEqual(SignInProblem(DeviceSignInError.expired, at: server)?.text, String(localized: "The code expired. Please connect again."))
        XCTAssertNil(SignInProblem(CancellationError(), at: server), "the person stopped it")
    }
}

/// A switch the server answers: what the person chose shows at once, and goes back only when the server did not take it.
@MainActor
final class ServerSwitchTests: XCTestCase {
    func testTheChoiceShowsWhileTheServerIsAsked() async {
        let state = ServerSwitch()
        XCTAssertFalse(state.shown(false))
        await state.set(true) {
            XCTAssertTrue(state.shown(false), "it jumped back until the answer came")
            XCTAssertTrue(state.isAsking)
            state.heard()
            XCTAssertTrue(state.shown(false), "an answer to an earlier question")
            return true
        }
        XCTAssertFalse(state.isAsking)
        XCTAssertTrue(state.shown(false), "taken: the state known follows in a moment")
        state.heard()
        XCTAssertFalse(state.shown(false), "switched off elsewhere")
    }

    func testWhatWasRefusedGoesBack() async {
        let state = ServerSwitch()
        await state.set(false) { false }
        XCTAssertTrue(state.shown(true))
        XCTAssertFalse(state.isAsking)
    }
}

/// How the pages say things: the names of libraries, numbers, times.
@MainActor
final class WordingTests: XCTestCase {
    private func target(_ connection: String, _ library: String?) -> BackupTarget {
        BackupTarget(connectionID: connection, library: library)
    }

    private func library(_ id: String, _ name: String, canWrite: Bool = true) throws -> Library {
        try JSONDecoder().decode(Library.self, from: Data(#"{"id":"\#(id)","name":"\#(name)","photoCount":1,"canWrite":\#(canWrite)}"#.utf8))
    }

    /// The ids of libraries are mere numbers: "2" was named after the library 2 of whichever MatPhoto was shown.
    func testATargetIsNamedByItsOwnServerOnly() throws {
        let list = [target("a", "2"), target("b", "2"), target("nas", nil)]
        let named = BackupTargets.named(list, [try library("1", "Archiv"), try library("2", "Familie")], of: "a")
        XCTAssertEqual(named.map(\.libraryName), ["Familie", nil, nil])
        XCTAssertEqual(BackupTargets.named(named, [try library("2", "Andere")], of: "b").map(\.libraryName), ["Familie", "Andere", nil])
        XCTAssertEqual(BackupTargets.named(named, [], of: "a"), named, "nothing read: the name stays")

        let connection = Connection(id: "a", kind: .matphoto, name: "Zuhause", server: "https://a.test", accountName: "anna")
        XCTAssertEqual(TargetDescription.text(named[0], connection: connection), "Zuhause: Familie › Imports")
    }

    /// Kept with the target; one of an older version has none and stays readable.
    func testTheNameOfTheLibraryIsKept() throws {
        var one = target("a", "2")
        one.libraryName = "Familie"
        XCTAssertEqual(try JSONDecoder().decode(BackupTarget.self, from: JSONEncoder().encode(one)).libraryName, "Familie")
        XCTAssertNil(try JSONDecoder().decode(BackupTarget.self, from: Data(#"{"id":"x","connectionID":"a","library":"2"}"#.utf8)).libraryName)
    }

    /// The line is cut at its end: with long names nobody saw how many wait.
    func testWhatWaitsNamesTheNumberFirst() throws {
        let folder = try JSONDecoder().decode(ImportWaiting.self, from: Data(#"{"library":"1","libraryName":"Familie","folder":"Imports/x","name":"x","kind":"web","count":3}"#.utf8))
        let row = WaitingList.Row(connection: Connection(id: "a", kind: .matphoto, name: "Zuhause", server: "https://a.test", accountName: "anna"), folder: folder, own: false)
        XCTAssertEqual(WaitingRowView.subtitle(row, namesConnection: true), "\(String(localized: "\(3) waiting")) · Familie · Zuhause")
    }

    func testTheNextBackupIsTheEarlierOne() {
        let soon = Date(timeIntervalSinceReferenceDate: 100), later = Date(timeIntervalSinceReferenceDate: 200)
        XCTAssertEqual(BackupScheduleView.next((long: later, short: soon)), soon)
        XCTAssertEqual(BackupScheduleView.next((long: later, short: nil)), later)
        XCTAssertNil(BackupScheduleView.next((long: nil, short: nil)))
    }

    /// "11min" and "350.000 MB" are no German.
    func testTimesAndAmountsAreWrittenOut() {
        let german = Locale(identifier: "de_DE")
        func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{a0}", with: " ").replacingOccurrences(of: "\u{202f}", with: " ") }
        XCTAssertEqual(plain(BackupEstimateCard.duration(660, locale: german)), "11 Min.")
        XCTAssertEqual(plain(BackupEstimateCard.duration(4800, locale: german)), "1 Std., 20 Min.")
        XCTAssertEqual(plain(BackupEstimateCard.duration(5, locale: german)), "1 Min.", "never nothing")
        XCTAssertEqual(plain(RunRow.length(40, locale: german)), "40 Sek.")
        XCTAssertEqual(plain(RunRow.length(300, locale: german)), "5 Min.")
        XCTAssertEqual(plain(RunRow.length(11_100, locale: german)), "3 Std., 5 Min.")
        XCTAssertEqual(BackupMeasure.bytes.text(3_500_000_000), ByteCountFormatter.string(fromByteCount: 3_500_000_000, countStyle: .file))
        XCTAssertEqual(BackupMeasure.bytes.text(0), "0")
        XCTAssertEqual(BackupMeasure.photos.text(1200), 1200.formatted())
    }

    func testOfflineSaysSinceWhen() {
        let now = Date()
        XCTAssertEqual(LibraryBanner.offline(nil), String(localized: "Offline."))
        let time = now.formatted(date: .omitted, time: .shortened)
        XCTAssertEqual(LibraryBanner.offline(now, now: now), String(localized: "Offline – as of \(time)"))
        let old = now.addingTimeInterval(-3 * 86_400)
        XCTAssertTrue(LibraryBanner.offline(old, now: now).contains(old.formatted(date: .abbreviated, time: .shortened)))
    }

    /// Whole sentences with a number, in both languages: "1 photos left", "nach 1 Tagen" and "1 Alben" were shown.
    func testSentencesCountOneAndMany() throws {
        func say(_ key: String, _ language: String, _ values: CVarArg...) throws -> String {
            let bundle = try XCTUnwrap(Bundle(path: try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))))
            let format = bundle.localizedString(forKey: key, value: "-", table: nil)
            XCTAssertNotEqual(format, "-", "\(language): \(key)")
            return String(format: format, locale: Locale(identifier: language), arguments: values)
        }

        XCTAssertEqual(try say("%lld albums", "de", 1), "1 Album")
        XCTAssertEqual(try say("%lld albums", "en", 1), "1 album")
        XCTAssertEqual(try say("%lld of %lld photos", "de", 0, 1), "0 von 1 Foto")
        XCTAssertEqual(try say("%lld of %lld photos", "en", 1200, 9400), "1,200 of 9,400 photos")
        XCTAssertEqual(try say("%lld photos left · about %@", "de", 1, "3 MB"), "Noch 1 Foto · etwa 3 MB")
        XCTAssertEqual(try say("%lld photos left · %@", "en", 2, "3 MB"), "2 photos left · 3 MB")
        XCTAssertEqual(try say("%@ · %lld photos", "de", "24.12.", 1), "24.12. · 1 Foto")
        XCTAssertEqual(try say("%lld photos · %@", "de", 12, "nur ansehen"), "12 Fotos · nur ansehen")
        XCTAssertEqual(try say("Rejected photos go to the trash after %lld days.", "de", 1), "Abgelehnte gehen nach 1 Tag in den Papierkorb.")
        XCTAssertEqual(try say("In %@, rejected photos go to the trash after %lld days.", "en", "Family", 1), "In Family, rejected photos go to the trash after 1 day.")
        XCTAssertEqual(try say("%lld photos left – you can leave the app, iOS shows the progress.", "de", 1),
                       "Noch 1 Foto – du kannst die App verlassen, iOS zeigt den Fortschritt.")
        XCTAssertEqual(try say("%lld in the background", "de", 4), "4 im Hintergrund")
    }

    // MARK: - what an account that may only look sees

    /// It could choose photos, and every button of the bar stayed grey.
    func testPhotosAreChosenOnlyWhereSomethingCanBeDone() throws {
        func section(_ libraries: [String]) throws -> [DaySection] {
            [DaySection(id: "d", date: nil, items: try libraries.enumerated().map { index, library in
                PhotoItem(library: library, media: try JSONDecoder().decode(Media.self, from: Data(
                    #"{"id":"\#(index)","albumPath":"A","fileName":"x.jpg","kind":"photo","takenDate":"2026-07-14T10:00:00"}"#.utf8)))
            })]
        }
        let mine = try library("1", "a"), shared = try library("2", "b", canWrite: false)
        XCTAssertFalse(ChosenPhotos.mayChange(try section(["2"]), in: [shared]))
        XCTAssertFalse(ChosenPhotos.mayChange(try section(["2"]), in: [mine, shared]), "the one that may be changed is not shown")
        XCTAssertTrue(ChosenPhotos.mayChange(try section(["2", "1"]), in: [mine, shared]))
        XCTAssertFalse(ChosenPhotos.mayChange([], in: [mine]))
    }

    /// The viewer stayed black without a word: it hears of every picture that did not come.
    func testAPictureThatDoesNotComeIsSaid() async {
        var said = 0, asked = 0
        let image = await PictureRetry.untilThere([.milliseconds(1)], failed: { said += 1 }) {
            asked += 1
            return asked == 3 ? UIImage() : nil
        }
        XCTAssertNotNil(image)
        XCTAssertEqual(said, 2)
        _ = await PictureRetry.untilThere([], failed: { said += 1 }) { UIImage() }
        XCTAssertEqual(said, 2)
    }
}
